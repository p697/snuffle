import Foundation

/// What a demo event's sends carry: each kind of send a share of them, with every property's value. Lumen Notes'
/// flashcard reviews carry a deck, a score and whether it passed; the other demo events carry none.
struct DemoSends: Sendable {
    struct Cell: Sendable {
        var share: Double
        var values: [String: AskFilter.Value]
    }

    var cells: [Cell]

    /// Groups of sends, each a share with fixed values and numbers spread over values (value, weight); spreads are
    /// independent within a group.
    init(_ groups: [(share: Double, values: [String: AskFilter.Value], spread: [String: [(Double, Double)]])]) {
        cells = groups.flatMap { group in
            group.spread.sorted { $0.key < $1.key }.reduce([Cell(share: group.share, values: group.values)]) { cells, spread in
                let total = spread.value.reduce(0) { $0 + $1.1 }
                return cells.flatMap { cell in
                    spread.value.map { value, weight in
                        var values = cell.values
                        values[spread.key] = .number(value)
                        return Cell(share: cell.share * weight / total, values: values)
                    }
                }
            }
        }
    }

    /// The share of sends that meet every condition.
    func share(_ filters: [AskFilter]) -> Double {
        matching(filters).reduce(0) { $0 + $1.share }
    }

    func matching(_ filters: [AskFilter]) -> [Cell] {
        cells.filter { cell in filters.allSatisfy { Self.meets(cell.values[$0.property], $0) } }
    }

    /// As HogQL compares: a send without the property meets only `!=`.
    static func meets(_ value: AskFilter.Value?, _ filter: AskFilter) -> Bool {
        guard let value else { return filter.op == .notEquals }
        switch (value, filter.value) {
        case (.number(let left), .number(let right)):
            switch filter.op {
            case .equals: return left == right
            case .notEquals: return left != right
            case .greater: return left > right
            case .greaterOrEqual: return left >= right
            case .less: return left < right
            case .lessOrEqual: return left <= right
            case .startsWith: return false
            }
        default:
            if filter.op == .startsWith { return text(value).hasPrefix(text(filter.value)) }
            let equal = text(value) == text(filter.value)
            return filter.op == .notEquals ? !equal : equal
        }
    }

    /// A value as PostHog's `toString` writes it.
    static func text(_ value: AskFilter.Value) -> String {
        switch value {
        case .text(let text): text
        case .number(let number): AskJSON.plain(number)
        case .bool(let flag): flag ? "true" : "false"
        }
    }

    static func kind(_ value: AskFilter.Value) -> EventProperty.Kind {
        switch value {
        case .text: .text
        case .number: .number
        case .bool: .boolean
        }
    }

    /// The demo events that carry properties, by project.
    static let all: [UUID: [String: DemoSends]] = [DemoWorld.lumenId: lumen, DemoWorld.atlasId: atlas]

    private static let decks: [(name: String, share: Double, pass: Double)] = [
        ("Spanish verbs", 0.38, 0.81), ("Biology 101", 0.27, 0.88), ("Kanji N4", 0.2, 0.61), ("SAT words", 0.15, 0.77)
    ]
    private static let cards: [(Double, Double)] = [(10, 0.5), (20, 0.35), (30, 0.15)]

    private static let lumen: [String: DemoSends] = [
        "trial_activated": DemoSends([
            (0.25, ["started_on": .text("iPhone app")], [:]),
            (0.15, ["started_on": .text("Android app")], [:]),
            (0.60, ["started_on": .text("browser")], [:])
        ]),
        "review_started": DemoSends(decks.map { deck in
            (deck.share, ["deck": .text(deck.name)], ["cards": cards])
        }),
        "review_finished": DemoSends(decks.flatMap { deck -> [(share: Double, values: [String: AskFilter.Value], spread: [String: [(Double, Double)]])] in
            [
                (deck.share * deck.pass, ["deck": .text(deck.name), "passed": .bool(true)],
                 ["score": [(65, 0.15), (75, 0.3), (85, 0.3), (95, 0.2), (100, 0.05)], "cards": cards]),
                (deck.share * (1 - deck.pass), ["deck": .text(deck.name), "passed": .bool(false)],
                 ["score": [(30, 0.15), (40, 0.3), (50, 0.55)], "cards": cards])
            ]
        }),
        // Kanji is where people give up most.
        "review_quit": DemoSends([("Spanish verbs", 0.3), ("Biology 101", 0.18), ("Kanji N4", 0.4), ("SAT words", 0.12)].map { deck in
            (deck.1, ["deck": .text(deck.0)], ["answered": [(1, 0.18), (2, 0.14), (3, 0.12), (4, 0.1), (5, 0.1), (6, 0.08), (8, 0.1), (10, 0.08), (12, 0.05), (15, 0.05)]])
        }),
        "review_shared": DemoSends([(0.7, ["card": .text("score")], [:]), (0.3, ["card": .text("deck")], [:])])
    ]

    /// The app reports a purchase with its product and period, never its price.
    private static let atlas: [String: DemoSends] = [
        "subscription_purchased": DemoSends([
            (0.7, ["product_id": .text("atlas.pro.monthly"), "period": .text("monthly")], [:]),
            (0.3, ["product_id": .text("atlas.pro.yearly"), "period": .text("yearly")], [:])
        ])
    ]
}

extension AskDemo {
    /// The event's sends with properties, nil for an event that carries none.
    private func sends(_ event: String, project: Project) -> DemoSends? {
        DemoSends.all[project.id]?[event]
    }

    private func perDay(_ event: String, project: Project) -> (perDay: Double, peopleShare: Double)? {
        DemoWorld.askEvents(project.id).first { $0.name == event }.map { ($0.perDay, $0.peopleShare) }
    }

    /// What the event carries, as `event_properties` reads it from the newest sends.
    func catalog(_ event: String, project: Project) -> EventCatalog {
        guard let rate = perDay(event, project: project) else { return EventCatalog(event: event, sampled: 0, properties: [], hasSenders: false) }
        let sampled = min(EventCatalog.sample, Int(rate.perDay * Double(EventCatalog.days)))
        var properties: [EventProperty] = []
        let cells = sends(event, project: project)?.cells ?? []
        for name in Set(cells.flatMap(\.values.keys)).sorted() {
            var values: [String: Double] = [:]
            var carried = 0.0
            var kind = EventProperty.Kind.text
            for cell in cells {
                guard let value = cell.values[name] else { continue }
                values[DemoSends.text(value), default: 0] += cell.share
                carried += cell.share
                kind = DemoSends.kind(value)
            }
            let top = values.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(EventCatalog.topValues)
            properties.append(EventProperty(
                name: name, kind: kind, sends: Int((Double(sampled) * carried).rounded()), distinctValues: values.count, rare: 0,
                top: top.map { EventProperty.Value(value: $0.key, sends: Int((Double(sampled) * $0.value).rounded())) }
            ))
        }
        properties.sort { ($0.sends, $1.name) > ($1.sends, $0.name) }
        let surface = DemoWorld.onlyOn[project.id]?[event]
        let reported = surface.flatMap { Self.sdk[$0] }.map { [EventProperty.Value(value: $0, sends: sampled)] } ?? []
        return EventCatalog(event: event, sampled: sampled, properties: properties, reportingSDKs: reported, hasSenders: false)
    }

    func properties(_ event: String, project: Project) -> AskOutcome {
        guard project.posthog != nil else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.posthog?.timeZone)
        let catalog = catalog(event, project: project)
        return AskOutput.catalog(catalog, project: project, query: AskQueries.catalog(event: event, names: catalog.properties.map(\.name), clock: clock))
    }

    /// `measure` with its conditions and split checked against the demo event, as live checks them.
    func checked(_ input: AskMeasure, project: Project) throws(ToolInvalid) -> AskMeasure {
        var measure = try input.resolvingEvent(in: project.metrics)
        guard let event = measure.event, !measure.filters.isEmpty || measure.property != nil else { return measure }
        let catalog = catalog(event, project: project)
        measure.filters = try catalog.check(measure.filters)
        if let property = measure.property { _ = try catalog.split(property) }
        return measure
    }

    /// The share of an event's sends that meet `filters`: all of them without conditions.
    func share(_ event: String?, _ filters: [AskFilter], project: Project) -> Double {
        guard let event, !filters.isEmpty else { return 1 }
        return sends(event, project: project)?.share(filters) ?? 0
    }

    /// How the sends that meet the measure's conditions split by its property, `(none)` for those without it.
    func propertyShares(_ measure: AskMeasure, project: Project) -> [(String, Double)] {
        guard let event = measure.event, let property = measure.property, let sends = sends(event, project: project) else { return [] }
        let cells = sends.matching(measure.filters)
        let total = cells.reduce(0) { $0 + $1.share }
        guard total > 0 else { return [] }
        var shares: [String: Double] = [:]
        for cell in cells { shares[cell.values[property].map(DemoSends.text) ?? AskQueries.missing, default: 0] += cell.share / total }
        return shares.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
    }

    func propertyStats(_ arguments: PropertyStatsTool.Arguments, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.posthog?.timeZone)
        let span = try AskSpan.resolve(arguments.range, defaultDays: 30, now: now, zone: clock.timeZone)
        let (property, filters) = try PropertyStatsTool.check(arguments, in: catalog(arguments.event, project: project))
        let query = AskQueries.propertyStats(event: arguments.event, property: property, filters: filters, by: arguments.by, span: span, order: arguments.order)
        // Sends and people as metric_window counts the event over the same days.
        let board = board(project, reaching: span.first, zone: clock.timeZone)
        func daily(people: Bool) -> [Double] {
            span.dayList(in: clock.timeZone).map {
                parts(AskMeasure(.event, event: arguments.event, people: people), day: board[$0], project: project, platform: nil).values.sorted().reduce(0, +)
            }
        }
        let sent = daily(people: false).reduce(0, +)
        let days = daily(people: true)
        let people = days.count <= 1 ? days.reduce(0, +) : days.reduce(0, +) / Double(days.count) * Self.distinct(Double(days.count))
        let cells = (sends(arguments.event, project: project)?.matching(filters) ?? []).filter { $0.values[property.name] != nil }

        /// A group of cells as a row: its sends, people and the property's spread.
        func row(_ value: String, _ cells: [DemoSends.Cell]) -> PropertyStats.Row {
            let share = cells.reduce(0) { $0 + $1.share }
            var row = PropertyStats.Row(value: value, sends: Int((sent * share).rounded()), people: Int(min(sent * share, people * share).rounded()))
            switch property.kind {
            case .number:
                let values = cells.compactMap { cell -> (Double, Double)? in
                    guard case .number(let number) = cell.values[property.name] else { return nil }
                    return (number, cell.share)
                }.sorted { $0.0 < $1.0 }
                guard share > 0, let low = values.first?.0, let high = values.last?.0 else { break }
                func quantile(_ level: Double) -> Double {
                    var seen = 0.0
                    for (number, weight) in values {
                        seen += weight
                        if seen / share >= level - 1e-9 { return number }
                    }
                    return high
                }
                row.mean = values.reduce(0) { $0 + $1.0 * $1.1 } / share
                (row.median, row.p90, row.min, row.max) = (quantile(0.5), quantile(0.9), low, high)
            case .boolean:
                let yes = cells.filter { $0.values[property.name] == .bool(true) }.reduce(0) { $0 + $1.share }
                row.yes = Int((sent * yes).rounded())
            case .text: break
            }
            return row
        }

        var read = PropertyStats(total: row("", cells), order: arguments.order)
        func grouped(_ key: (DemoSends.Cell) -> String) -> [PropertyStats.Row] {
            Dictionary(grouping: cells, by: key).map { row($0.key, $0.value) }.sorted(by: arguments.order.precedes)
        }
        if let by = arguments.by {
            let rows = grouped { $0.values[by].map(DemoSends.text) ?? AskQueries.missing }
            read.rows = Array(rows.prefix(AskQueries.windowTop))
            read.more = rows.count > AskQueries.windowTop
        } else if property.kind == .number {
            let width = PropertyStats.width(low: read.total.min, high: read.total.max, whole: cells.allSatisfy {
                if case .number(let number) = $0.values[property.name] { number == number.rounded() } else { true }
            })
            read.width = width
            read.rows = grouped { cell in
                guard case .number(let number) = cell.values[property.name] else { return "" }
                return AskJSON.plain((number / width).rounded(.down) * width)
            }.sorted { (Double($0.value) ?? 0) < (Double($1.value) ?? 0) }
        } else if property.kind == .text {
            let rows = grouped { $0.values[property.name].map(DemoSends.text) ?? "" }
            read.rows = Array(rows.prefix(AskQueries.windowTop))
            read.more = rows.count > AskQueries.windowTop
        }
        return AskOutput.propertyStats(read, event: arguments.event, property: property, filters: filters, by: arguments.by, project: project, span: span, query: query)
    }
}
