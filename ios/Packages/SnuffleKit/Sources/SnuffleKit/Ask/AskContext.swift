import Foundation

/// What a question carries about the projects in its scope (`server/PROTOCOL.md`, "Context"): how each one counts,
/// what it is connected to and the numbers of its last refresh, so the model answers easy questions without a tool.
/// Aggregates only, like the tools.
public enum AskContext {
    /// A project's id in questions and tool arguments: the last 8 hex characters of its UUID (the demo's projects
    /// share their first ones).
    public static func id(_ project: Project) -> String {
        String(project.id.uuidString.suffix(8)).lowercased()
    }

    /// The project `id` names; an id two projects share names neither.
    public static func project(_ id: String, in projects: [Project]) -> Project? {
        let wanted = id.trimmingCharacters(in: .whitespaces).lowercased()
        let matching = projects.filter { Self.id($0) == wanted }
        return matching.count == 1 ? matching[0] : nil
    }

    /// The context JSON for `projects`, from what `cache` holds. `name` is what a project's card calls a number.
    public static func make(projects: [Project], cache: RefreshCache, now: Date, name: (Metric, Project) -> String = { metric, _ in metric.title }) -> String {
        // A 14-point preview includes one partial day. Share at most four full previews'
        // worth of dated samples fairly. A longer range is available through metric_daily.
        let samples = 52 / max(1, projects.count)
        let body: JSONValue = .object([
            "now": .string(stamp(now)),
            "projects": .array(projects.map { describe($0, cache: cache, now: now, sampleLimit: samples, name: name) })
        ])
        return encode(body)
    }

    /// A follow-up's context while everything but `now` is as in the previous question's (`earlier`): that `now`
    /// alone, marked unchanged. Nil when anything else differs.
    static func unchanged(_ context: String, since earlier: String) -> String? {
        guard case .object(var current)? = JSONValue.parse(context), case .object(var before)? = JSONValue.parse(earlier),
              let now = current.removeValue(forKey: "now") else { return nil }
        before.removeValue(forKey: "now")
        return current == before ? encode(.object(["now": now, "unchanged": .bool(true)])) : nil
    }

    static func describe(_ project: Project, cache: RefreshCache, now: Date, sampleLimit: Int = 13, name: (Metric, Project) -> String) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id(project)),
            "name": .string(project.name),
            "sources": .array(project.connectors.map { .string($0.rawValue) }),
            "notConnected": .array(Connectors.ids.filter { !project.connectors.contains($0) }.map { .string($0.rawValue) }),
            "counting": counting(project)
        ]
        if project.posthog != nil {
            let zone = AskOutput.zone(project)
            fields["timeZone"] = .string(project.posthog?.timeZone ?? zone.identifier)
            var calendar = Calendar(identifier: .iso8601)
            calendar.timeZone = zone
            if let week = calendar.dateInterval(of: .weekOfYear, for: now) {
                let monday = AskDay(week.start, in: zone)
                fields["lastFullWeek"] = [
                    "from": .string(monday.adding(days: -7, in: zone).description),
                    "to": .string(monday.adding(days: -1, in: zone).description)
                ]
            }
        }
        if project.metrics.revenue != .none {
            fields["currency"] = project.askRevenueCurrency.map(JSONValue.string) ?? .null
        } else if let currency = project.posthog?.baseCurrency {
            fields["currency"] = .string(currency)
        }
        if let snapshot = cache.snapshots[project.id] {
            fields["refreshedAt"] = .string(stamp(snapshot.fetchedAt))
            fields["numbers"] = .array(numbers(snapshot, project: project) { name($0, project) })
            if let partial = snapshot.dailyActive.last {
                // The tail is incomplete even after midnight: the refresh, not the question,
                // fixes its date. Keep it out of the comparable series and cap legacy arrays.
                let zone = AskOutput.zone(project)
                let day = AskDay(snapshot.dayStart, in: zone)
                let whole = snapshot.dailyActive.suffix(14).dropLast().suffix(sampleLimit)
                var daily: [String: JSONValue] = [
                    "partial": ["day": .string(day.description), "value": .number(Double(partial))]
                ]
                if !whole.isEmpty {
                    // Never make the reader count positions from a start date. JSON keys
                    // sort chronologically and stay attached to their value across month ends.
                    var dated: [String: JSONValue] = [:]
                    for (offset, people) in whole.reversed().enumerated() {
                        let date = day.adding(days: -offset - 1, in: zone)
                        dated[date.description] = .number(Double(people))
                    }
                    daily["complete"] = .object(dated)
                }
                fields["dailyActive"] = .object(daily)
            }
            if !snapshot.platforms.isEmpty {
                // Everyone ever counted (the total users), not who is active now.
                let counts = Dictionary(snapshot.platforms.map { ($0.name.isEmpty ? "unknown" : $0.name, $0.count) }, uniquingKeysWith: +)
                fields["lifetimeUsersByPlatform"] = .object(counts.mapValues { .number(Double($0)) })
            }
            let failing = snapshot.failures.map { failure -> JSONValue in
                .object(["source": .string(failure.connector.rawValue), "signIn": .bool(failure.kind?.needsSignIn == true)])
            }
            if !failing.isEmpty { fields["failing"] = .array(failing) }
        }
        let stores = stores(project, cache: cache, now: now)
        if !stores.isEmpty { fields["stores"] = .array(stores) }
        return .object(fields)
    }

    static func counting(_ project: Project) -> JSONValue {
        let settings = project.metrics
        var fields: [String: JSONValue] = [:]
        if project.posthog != nil {
            fields["people"] = .string(settings.unit == .install ? "install" : "person")
            fields["active"] = .string(settings.activityEvent.map { "event \($0)" } ?? "any event")
            switch settings.newUsers {
            case .event(let name):
                let origin = settings.platformProperty.map { "platform property: \($0)" }
                    ?? "for origin by platform inspect event_properties, then filter new_users with where"
                fields["newUsers"] = .string("distinct people on \(name) across senders; \(origin)")
            case .firstSeen: fields["newUsers"] = .string("first seen")
            }
            if !settings.conditions.isEmpty { fields["conditions"] = .array(settings.conditions.map(JSONValue.string)) }
            if let since = settings.since { fields["since"] = .string(stamp(since)) }
            if let property = settings.platformProperty { fields["platformProperty"] = .string(property) }
            if let dashboard = settings.dashboard { fields["followsDashboard"] = .string(dashboard.name) }
            if let surfaces = settings.surfaces {
                fields["platforms"] = .array(surfaces.counted.map { .string($0.id) })
                // Shown on the card with their own numbers but never counted as users (`SurfaceRole.alone`).
                let alone = surfaces.filter { $0.role == .alone }
                if !alone.isEmpty { fields["watchedAlone"] = .array(alone.map { .string($0.id) }) }
            }
        }
        switch settings.revenue {
        case .posthogEvent(let event, let property): fields["revenue"] = .string("PostHog event \(event), property \(property)")
        case .stripe: fields["revenue"] = .string("Stripe captured payments less refunds, by UTC day")
        case .revenueCat: fields["revenue"] = .string("RevenueCat totals can include one-time sales. For subscription revenue use revenue_breakdown.subscriptions.")
        case .none:
            // "none" alone read as "no payments to see": models answered without looking at the events.
            fields["revenue"] = .string(project.posthog == nil ? "none" : "no billing source: check PostHog for payment signals only")
        }
        if project.posthog != nil, let payments = project.payments?.events, !payments.isEmpty {
            // Read alone, counting.revenue's one event hid an app's own purchase event (no amount, another platform).
            fields["paymentEvents"] = .array(payments.map { payment in
                let amount = payment.amount.map { "amount \($0)" } ?? "no amount"
                let from = payment.surfaces.isEmpty ? "" : "; from \(payment.surfaces.joined(separator: ", "))"
                return .string("\(payment.event) (\(amount)\(from))")
            })
        }
        return .object(fields)
    }

    /// The numbers the last refresh read, each named as the card names it and with what it is set against.
    static func numbers(_ snapshot: ProjectSnapshot, project: Project, name: (Metric) -> String) -> [JSONValue] {
        snapshot.values
            .filter { $0.key.isAvailable(in: project) && $0.key != .online }
            .sorted { $0.key.id < $1.key.id }
            .map { metric, value in
                var fields: [String: JSONValue] = [
                    "metric": .string(metric.id),
                    "label": .string(name(metric)),
                    "value": .number(rounded(value))
                ]
                if case .surface(let id, _) = metric { fields["surface"] = .string(id) }
                if let previous = snapshot.previous[metric], let against = against(metric) {
                    fields["previous"] = .number(rounded(previous))
                    fields["against"] = .string(against)
                }
                return .object(fields)
            }
    }

    static func against(_ metric: Metric) -> String? {
        switch metric.reference {
        case .today: "total before today"
        case .sameTimeYesterday: "yesterday by the same time"
        case .previousPeriod: "the window just before"
        case .threshold: "Google Play bad-behaviour threshold"
        case nil: nil
        }
    }

    static func stores(_ project: Project, cache: RefreshCache, now: Date) -> [JSONValue] {
        let listings = cache.listings[project.id]
        let reviews = cache.reviews[project.id] ?? []
        var result: [JSONValue] = []
        for (platform, listing) in [(ConnectorID.appStore, listings?.appStore), (.googlePlay, listings?.googlePlay)] {
            guard platform == .appStore ? project.appStore != nil : project.googlePlay != nil else { continue }
            var fields: [String: JSONValue] = ["store": .string(platform.rawValue)]
            if let rating = listing?.rating { fields["rating"] = .number(rounded(rating)) }
            if let count = listing?.ratingCount { fields["ratings"] = .number(Double(count)) }
            if let listing {
                let snapshot = AskRating(listing, platform: platform, now: now)
                if let date = listing.readAt { fields["ratingsReadAt"] = .string(date.formatted(.iso8601)) }
                if snapshot.stale { fields["ratingsStale"] = true }
                if let status = snapshot.splitStatus { fields["starsStatus"] = .string(status) }
                if let stars = snapshot.stars { fields["starsOneToFive"] = .array(stars.map { .number(Double($0)) }) }
                if let low = snapshot.low { fields["ratingsOneOrTwoStars"] = .number(Double(low)) }
            }
            if let listing, let version = listing.version {
                fields["version"] = .string(version)
                if platform == .appStore, !listing.hasFreshVersion(at: now) { fields["versionStale"] = .bool(true) }
            }
            let mine = reviews.filter { $0.platform == platform }
            fields["scope"] = "cumulative ratings include votes without text, reviews only those saved on device"
            fields["toAnswer"] = .number(Double(mine.count { cache.waitsForReply($0, at: now) }))
            let week = mine.filter { now.timeIntervalSince($0.createdAt) < 7 * 86_400 }
            fields["reviewsLast7Days"] = .number(Double(week.count))
            fields["lowReviewsLast7Days"] = .number(Double(week.count { $0.rating <= 2 }))
            result.append(.object(fields))
        }
        return result
    }

    static func rounded(_ value: Double) -> Double {
        abs(value) >= 100 ? value.rounded() : (value * 100).rounded() / 100
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
