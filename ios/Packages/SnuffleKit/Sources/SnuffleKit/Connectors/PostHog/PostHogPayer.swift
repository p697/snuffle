import Foundation

// Who paid a PostHog order: the order is an event, so its person is known exactly. Two queries run side by side when
// the order is opened, each finding the person by the order's event: their payments with their properties (quick:
// one event's sends), and a year of everything they did (it scans the project's year, as `person_id` is not in
// PostHog's sort key, so a cold read can take seconds).

extension PostHogQueries {
    /// Payments read for a payer: more is a payer whose count is not shown.
    public static let payerPaymentLimit = 200
    /// The person's own events listed, most sent first.
    public static let payerTopEvents = 5

    /// The person of the order's event, found by its uuid within a day of its time, as the time read back may be in
    /// the project's zone rather than UTC.
    static func orderPerson(_ order: Order, event: String) -> String {
        "SELECT person_id FROM events WHERE event = \(literal(event)) AND uuid = \(literal(order.id)) "
            + "AND timestamp >= \(at(order.date.addingTimeInterval(-86_400))) AND timestamp <= \(at(order.date.addingTimeInterval(86_400))) LIMIT 1"
    }

    /// The person's properties a payer shows, as the event recorded them; the first of each pair that is set wins.
    static let payerFields = ["email", "$email", "name", "$name", "$geoip_country_code", "$geoip_city_name", "$initial_utm_source", "$initial_referring_domain"]
        .map { "toString(person.properties[\(literal($0))])" }
        .joined(separator: ", ")

    /// Every send of the revenue event by the order's person, newest first, each with its money, product and the
    /// person's properties at the time: `PostHogParsing.payer` reads them.
    public static func payerPayments(of order: Order, event: String, valueProperty: String) -> String {
        "SELECT toString(uuid), toString(timestamp), toFloat(\(property(valueProperty))), toString(properties.$geoip_country_code), \(productFields), "
            + "toString(person_id), toString(person.created_at), \(payerFields) FROM events "
            + "WHERE event = \(literal(event)) AND person_id IN (\(orderPerson(order, event: event))) "
            + "ORDER BY timestamp DESC LIMIT \(payerPaymentLimit + 1)"
    }

    /// The order's person's last `PayerActivity.days` days in one row: first and last event, events, sessions, active
    /// days in the year and lately, and events by surface and by name: `PostHogParsing.payerActivity` reads it.
    public static func payerActivity(of order: Order, event: String, surfaces: [ProjectSurface]?, clock: ProjectClock) -> String {
        let day = day("timestamp", clock: clock)
        let surface = surfaces.map { self.surface($0) } ?? anySurface
        let recent = clock.now.addingTimeInterval(-Double(PayerActivity.recentDays) * 86_400)
        return "SELECT toString(min(timestamp)), toString(max(timestamp)), count(), uniqExact(properties.$session_id), uniqExact(\(day)), "
            + "uniqExactIf(\(day), timestamp >= \(at(recent))), sumMap([\(surface)], [1]), sumMapIf([event], [1], NOT startsWith(event, '$')) "
            + "FROM events WHERE person_id IN (\(orderPerson(order, event: event))) "
            + "AND timestamp >= \(at(clock.now.addingTimeInterval(-Double(PayerActivity.days) * 86_400)))"
    }
}

extension PostHogParsing {
    /// The payer of `order` from `PostHogQueries.payerPayments` rows; nil when the order's event has no person.
    public static func payer(_ rows: [[JSONValue]], order: Order, projectId: UUID) -> Payer? {
        let fields = 4 + 7
        let rows = rows.filter { $0.count >= fields + 2 + 8 }
        guard let newest = rows.first, let id = text(newest[fields]) else { return nil }
        let orders = orders(rows.prefix(PostHogQueries.payerPaymentLimit).map { Array($0.prefix(fields)) }, projectId: projectId)
        let payments = orders.map { Payer.Payment(id: $0.id, kind: $0.isRefund ? .refund : .purchase, date: $0.date, amount: $0.amount, product: $0.product, country: $0.country) }
        let person = newest.suffix(8).map(text)
        let paid = payments.first { $0.id == order.id }
            ?? Payer.Payment(id: order.id, kind: .purchase, date: order.date, amount: order.amount, product: order.product, country: order.country)
        let firstSeen = text(newest[fields + 1]).flatMap(ISO8601.parse) ?? payments.last?.date ?? order.date
        return Payer(
            id: id, email: person[0] ?? person[1], name: person[2] ?? person[3], firstSeen: firstSeen, lastSeen: nil,
            country: person[4] ?? order.country, platform: nil, appVersion: nil,
            payments: payments, order: paid, renewing: nil, city: person[5], source: person[6] ?? person[7],
            complete: rows.count <= PostHogQueries.payerPaymentLimit
        )
    }

    /// The `PostHogQueries.payerActivity` row; nil for a person with no event in the year.
    public static func payerActivity(_ rows: [[JSONValue]], in project: Project) -> PayerActivity? {
        guard let row = rows.first, row.count >= 8, let events = row[2].int, events > 0 else { return nil }
        let surfaces = tallies(row[6]).compactMap { tally -> PayerActivity.Use? in
            guard tally.name != PostHogQueries.unclaimed else { return nil }
            if let surface = project.metrics.surfaces?[id: tally.name] {
                return surface.shown ? PayerActivity.Use(title: surface.title, icon: surface.shownIcon, count: tally.count) : nil
            }
            // A project whose surfaces were never found is split as `PostHogQueries.anySurface`.
            let icon: SurfaceIcon = switch tally.name {
            case "web": .web
            case "ios", "android": .phone
            default: .other
            }
            return PayerActivity.Use(title: AskOutput.platformName(tally.name, in: project), icon: icon, count: tally.count)
        }
        return PayerActivity(
            firstSeen: text(row[0]).flatMap(ISO8601.parse), lastSeen: text(row[1]).flatMap(ISO8601.parse), events: events,
            sessions: row[3].int ?? 0, activeDays: row[4].int ?? 0, recentDays: row[5].int ?? 0, surfaces: surfaces,
            top: Array(tallies(row[7]).prefix(PostHogQueries.payerTopEvents))
        )
    }

    /// A `sumMap` of names to counts, most first, then by name.
    static func tallies(_ value: JSONValue) -> [PayerActivity.Tally] {
        guard case .array(let pair) = value, pair.count == 2, case .array(let names) = pair[0], case .array(let counts) = pair[1] else { return [] }
        return zip(names, counts)
            .compactMap { name, count in text(name).map { PayerActivity.Tally(name: $0, count: count.int ?? 0) } }
            .filter { $0.count > 0 }
            .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    /// A text column that is set: not null, empty or "null".
    static func text(_ value: JSONValue) -> String? {
        value.string.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
    }
}

extension PostHogClient {
    /// Who paid `order`, an event of `event`: its person with their payments (`PostHogQueries.payerPayments`).
    public func payer(of order: Order, event: String, valueProperty: String, projectId: Int, project: UUID) async throws -> Payer.Lookup {
        let rows = try await query(projectId: projectId, PostHogQueries.payerPayments(of: order, event: event, valueProperty: valueProperty), name: "snuffle_payer")
        return PostHogParsing.payer(rows, order: order, projectId: project).map(Payer.Lookup.person) ?? .notFound
    }

    /// What the person who paid `order` did in the last year (`PostHogQueries.payerActivity`).
    public func payerActivity(of order: Order, event: String, project: Project, projectId: Int, clock: ProjectClock) async throws -> PayerActivity? {
        let hogql = PostHogQueries.payerActivity(of: order, event: event, surfaces: project.metrics.surfaces, clock: clock)
        return PostHogParsing.payerActivity(try await query(projectId: projectId, hogql, name: "snuffle_payer_activity"), in: project)
    }
}
