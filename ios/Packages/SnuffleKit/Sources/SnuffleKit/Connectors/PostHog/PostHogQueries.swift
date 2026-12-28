import Foundation

/// Who a project's people numbers count, as HogQL pieces: one unit per person or installation, the events that belong
/// to the product, the event that means someone used it, and how platforms are named.
public struct PeopleScope: Sendable, Equatable {
    /// `person_id` or `distinct_id`.
    public var unit: String
    /// The users' surfaces and the conditions: which events belong to the product at all. Nil keeps every event.
    public var filter: String?
    /// `filter` with the surfaces watched alone (`SurfaceRole.alone`) too: what a query by surface reads.
    public var shown: String?
    /// The users' surfaces by id, which a query by surface adds up into the total.
    public var users: [String]
    /// The condition that makes an event count as using the product; nil counts any event.
    public var activity: String?
    /// A string expression naming each event's platform: the surface, or the project's own platform property.
    public var platform: String
    /// The surface each event belongs to (`PostHogQueries.surface`); nil before the project's surfaces were found.
    public var surface: String?
    /// The shown surfaces whose people are also counted by system (`ProjectSurface.splitBySystem`).
    public var split: [String]
    /// The first day totals and first-seen people count from.
    public var since: Date?

    public init(_ settings: MetricSettings) {
        unit = settings.unit == .install ? "distinct_id" : "person_id"
        surface = settings.surfaces.map(PostHogQueries.surface)
        // Until a project's surfaces are found, it counts as earlier builds did.
        let counting = settings.surfaces ?? Surface.surfaces(leavingOut: settings.excludedSurfaces ?? [.visitors])
        func keeping(_ kept: [ProjectSurface]) -> String? {
            let parts = [PostHogQueries.scope(counting, keeping: kept)].compactMap { $0 } + settings.conditions.map { "(\($0))" }
            return parts.isEmpty ? nil : parts.joined(separator: " AND ")
        }
        filter = keeping(counting.counted)
        shown = keeping(counting.shown)
        users = counting.counted.map(\.id)
        activity = settings.activityEvent.map { "event = \(PostHogQueries.literal($0))" }
        platform = settings.platformProperty.map { "toString(\(PostHogQueries.property($0)))" } ?? surface ?? PostHogQueries.anySurface
        split = settings.surfaces?.shown.filter { $0.splitBySystem && $0.rule.spansSystems }.map(\.id) ?? []
        since = settings.since
    }

    /// Events that count as using the product.
    var activeFilter: String? {
        let parts = [filter, activity].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    /// Events that count as using a shown surface.
    var shownActive: String? {
        let parts = [shown, activity].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    /// What the fortnight's scan reads (`PostHogQueries.daysColumns`): the events that count as using the product and
    /// its page views, which a custom activity event would leave out. Its people columns keep to the activity event;
    /// its visits are the sessions these events belong to.
    var fortnight: String? { Self.joined(filter, activityOrViews) }

    /// `fortnight` on the shown surfaces: what the scan by surface reads.
    var shownFortnight: String? { Self.joined(shown, activityOrViews) }

    private var activityOrViews: String? { activity.map { "(\($0) OR \(PostHogTraffic.pageviewCondition))" } }

    private static func joined(_ parts: String?...) -> String? {
        let kept = parts.compactMap { $0 }
        return kept.isEmpty ? nil : kept.joined(separator: " AND ")
    }

    /// Where a first-seen scan starts for numbers from `start` on: `lookbackDays` earlier, so someone back after a
    /// short break is not new again, or from the counting's first day, at most half a year back.
    func lookback(from start: Date, days: Int = PostHogQueries.firstSeenLookbackDays) -> Date {
        if let since { return max(since, start.addingTimeInterval(-180 * 86_400)) }
        return start.addingTimeInterval(-Double(days) * 86_400)
    }
}

/// HogQL for every number Snuffle shows. Kept separate from the transport so tests can check the SQL itself. Every
/// timestamp is passed as Unix seconds, so "today" is decided by `ProjectClock`, not by the server's zone; people are
/// counted exactly (`uniqExact`), as PostHog's own charts count them.
public enum PostHogQueries {
    /// Escapes a value for a single-quoted HogQL string literal.
    public static func literal(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    /// A property reference that works for any name, including ones with spaces or `$`.
    public static func property(_ name: String) -> String {
        "properties[\(literal(name))]"
    }

    static func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970.rounded(.down)) }

    static func at(_ date: Date) -> String { "fromUnixTimestamp(\(seconds(date)))" }

    static func and(_ condition: String?) -> String { condition.map { " AND \($0)" } ?? "" }

    /// The day an event falls on in the project's zone, as "yyyy-MM-dd", so history days match `ProjectClock`
    /// even if PostHog's own project zone has since changed.
    static func day(_ column: String, clock: ProjectClock) -> String {
        "toString(toDate(toTimeZone(\(column), \(literal(clock.timeZone.identifier)))))"
    }

    /// How far back a person must be unseen to count as new, when the counting has no first day.
    public static let firstSeenLookbackDays = 30
    /// How far back a person must be unseen to be added to the total once their first day is over.
    public static let tallyLookbackDays = 365
    /// Days of activity a card draws, and the scan every refresh makes for its people numbers.
    public static let recentDays = 14
    /// HogQL returns 100 rows to a query without a LIMIT (and `PostHogClient.query` fails then), so a query of many
    /// rows ends in its own: this one for rows by an open-ended key, such as a day and a platform or a country.
    static let rowLimit = 10_000
    static let manyRows = " LIMIT \(rowLimit)"

    // MARK: Surfaces

    static let nativeLibraries = ["posthog-ios", "posthog-android"]
    static let sharedLibraries = ["posthog-react-native", "posthog-flutter"]
    static let mobileLibraries = nativeLibraries + sharedLibraries
    static let serverLibraries = ["posthog-node", "posthog-python", "posthog-ruby", "posthog-go", "posthog-java", "posthog-php", "posthog-dotnet", "posthog-elixir", "posthog-rs"]

    // The properties PostHog's SDKs set themselves, never null.
    static let lib = "ifNull(toString(properties.$lib), '')"
    static let host = "lower(ifNull(toString(properties.$host), ''))"
    static let os = "ifNull(toString(properties.$os), '')"
    static let identified = "ifNull(toString(properties.$is_identified), '')"

    /// A browser extension's page: Chrome and Edge name the host by the extension's id, Firefox and Safari by a UUID.
    public static let extensionHost = "^([a-p]{32}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$"
    /// An extension's host, with the length test first so the pattern only runs on hosts as long as an id.
    static var extensionCheck: String { "length(\(host)) IN (32, 36) AND match(\(host), \(literal(extensionHost)))" }
    /// A host that is not the product in use: the machine itself or a local network, a local name, a tunnel, or a
    /// subdomain named like a test environment (`preview.example.com`, `app-staging.example.com`). A site's own name
    /// never counts as one (`test-prep.com`, `dev.to`): the name must be followed by two more labels.
    public static let testHost = #"^(localhost|127\.|0\.0\.0\.0|\[::1\]|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)|\.(local|localhost|test|internal)(:[0-9]+)?$|ngrok|(^|[.-])(preview|staging|stage|stg|dev|develop|development|int|integration|test|testing|qa|uat|sandbox|local)[0-9]*\.([a-z0-9-]+\.)+[a-z0-9-]+(:[0-9]+)?$"#

    /// What an event takes to belong to `rule` (one part, never a merge).
    static func condition(_ rule: SurfaceRule) -> String {
        func list(_ values: [String]) -> String { values.map(literal).joined(separator: ", ") }
        switch rule {
        case .condition(let condition):
            return "(\(condition))"
        case .browserExtension:
            return extensionCheck
        case .testHosts:
            return "\(lib) = 'web' AND match(\(host), \(literal(testHost)))"
        case .web(let hosts, let visitors):
            var parts = ["\(lib) = 'web'"]
            if !hosts.isEmpty { parts.append("\(host) IN (\(list(hosts)))") }
            // Only a visit the SDK says was anonymous is a visitor's: one it says nothing about counts as signed in.
            switch visitors {
            case true?: parts.append("\(identified) = 'false'")
            case false?: parts.append("\(identified) != 'false'")
            case nil: break
            }
            return parts.joined(separator: " AND ")
        case .app(let library, let systems):
            var parts = [library.map { "\(lib) = \(literal($0))" } ?? "\(lib) IN (\(list(mobileLibraries)))"]
            if !systems.isEmpty { parts.append("\(os) IN (\(list(systems)))") }
            return parts.joined(separator: " AND ")
        case .server:
            return "(\(lib) = '' OR \(lib) IN (\(list(serverLibraries))))"
        case .other:
            return "1"
        case .merged(let rules):
            return rules.map { "(\(condition($0)))" }.joined(separator: " OR ")
        }
    }

    /// The id of the surface each event belongs to, as a HogQL string expression: the first rule, by rank, that takes
    /// it. An event none takes (a project without "其他来源") is "-", which no surface is.
    public static func surface(_ surfaces: [ProjectSurface]) -> String {
        let branches = surfaces.enumerated()
            .flatMap { index, surface in surface.rule.parts.map { (rank: $0.rank, index: index, rule: $0, id: surface.id) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
        var arguments: [String] = []
        var rest = literal(unclaimed)
        for branch in branches {
            if branch.rule == .other {
                rest = literal(branch.id)
                break
            }
            arguments += [condition(branch.rule), literal(branch.id)]
        }
        return arguments.isEmpty ? rest : "multiIf(\(arguments.joined(separator: ", ")), \(rest))"
    }

    static let unclaimed = "-"

    /// The condition that keeps the events of `kept` (the users' surfaces unless said), or nil when every event is
    /// kept.
    public static func scope(_ surfaces: [ProjectSurface], keeping kept: [ProjectSurface]? = nil) -> String? {
        let kept = kept ?? surfaces.counted
        guard kept.count < surfaces.count || !surfaces.contains(where: { $0.rule.parts.contains(.other) }) else { return nil }
        guard !kept.isEmpty else { return "0" }
        return "\(surface(surfaces)) IN (\(kept.map(\.id).map(literal).joined(separator: ", ")))"
    }

    /// Platforms before a project's surfaces were found: the web, iOS, Android and the rest.
    static let anySurface = surface([
        ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)),
        ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS", "iPadOS"])),
        ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])),
        ProjectSurface(id: "other", rule: .other)
    ])

    /// People of the last 30 days by where their events came from (`SurfaceSighting`), to find a project's surfaces.
    /// With `reaching`, a last column counts only the people whose events that condition keeps
    /// (`PostHogParsing.sightings(_:kept:)`), to see which surfaces a counting reaches.
    public static func sightings(clock: ProjectClock, reaching keep: String? = nil) -> String {
        let kind = "multiIf(\(extensionCheck), 'extension', \(lib) = 'web' AND match(\(host), \(literal(testHost))), 'test', "
            + "\(lib) = 'web', 'web', \(condition(.app(library: nil, systems: []))), 'app', \(condition(.server)), 'server', 'other')"
        return "SELECT \(kind) AS k, multiIf(k = 'web', \(host), k IN ('app', 'other'), \(lib), '') AS d, "
            + "if(k = 'app', multiIf(\(os) IN ('iOS', 'iPadOS'), 'iOS', \(os) = 'Android', 'Android', ''), '') AS sys, "
            + "if(k = 'web', \(identified), '') AS signed, uniq(person_id) AS people"
            + (keep.map { ", uniqIf(person_id, \($0)) AS kept" } ?? "") + " FROM events "
            + "WHERE timestamp >= \(at(clock.now.addingTimeInterval(-30 * 86_400))) GROUP BY k, d, sys, signed ORDER BY people DESC LIMIT 1000"
    }

    /// Today's people on each surface, whatever its role. Keeps the counting's conditions and activity.
    public static func surfaceToday(_ settings: MetricSettings, surfaces: [ProjectSurface], clock: ProjectClock) -> String {
        var scope = settings
        scope.surfaces = nil
        let people = PeopleScope(scope)
        return "SELECT \(surface(surfaces)) AS s, uniqExact(\(people.unit)) AS people FROM events "
            + "WHERE timestamp >= \(at(clock.todayStart))\(and(people.activeFilter)) GROUP BY s\(manyRows)"
    }

    /// `s`, `o` and `g` of a query by surface: each shown surface, for those split by system each system ("-" for
    /// an event on none), and whether the surface is a users' one (`g` "u") or watched alone ("a"). Rolled up to each
    /// surface's own row (`o` empty) and each group's total (`s` empty), of which the users' is the project's: one
    /// scan reads the rows and the total, and people watched alone never join the total.
    static func bySurface(_ scope: PeopleScope, _ columns: [String], from start: Date, reading condition: String?) -> String? {
        guard let surface = scope.surface else { return nil }
        let system = scope.split.isEmpty ? nil
            : "if(s IN (\(scope.split.map(literal).joined(separator: ", "))), multiIf(\(os) IN ('iOS', 'iPadOS'), 'iOS', \(os) = 'Android', 'Android', '-'), '-')"
        let group = scope.users.isEmpty ? "'a'" : "if(s IN (\(scope.users.map(literal).joined(separator: ", "))), 'u', 'a')"
        let select = ["\(surface) AS s", "\(system ?? "''") AS o", "\(group) AS g"] + columns
        return "SELECT \(select.joined(separator: ", ")) FROM events WHERE timestamp >= \(at(start))\(and(condition)) "
            + "GROUP BY ROLLUP(g, s\(system == nil ? "" : ", o"))\(manyRows)"
    }

    // MARK: Every refresh

    /// What one column of `counts` holds.
    public enum CountsColumn: Hashable, Sendable {
        case newToday, newYesterday, newWeek, newWeekBefore
        case rolling(Metric), priorRolling(Metric)
        case metric(Metric)
        /// What `metric` is set against (`ProjectSnapshot.previous`).
        case previous(Metric)
    }

    /// The refresh clock is shared across queries and projects. Do not round to local hours or calendar days.
    static func lastDay(_ clock: ProjectClock, column: String = "timestamp", previous: Bool = false) -> String {
        let end = clock.now.addingTimeInterval(previous ? -86_400 : 0)
        return "\(column) >= \(at(end.addingTimeInterval(-86_400))) AND \(column) < \(at(end))"
    }

    /// People who did `event` while `condition` holds: a person who signs up twice is still one new user.
    static func people(did event: String, _ condition: String) -> String {
        "uniqExactIf(person_id, event = \(literal(event)) AND \(condition))"
    }

    /// Event-based counts in one scan: new users by their event (today, yesterday by now and, when `week`, the last
    /// 7 days and the 7 before), revenue and orders today and over the last 7 and 30 days (revenue also over the 7 and
    /// 30 before) when an event carries revenue, and each event metric in `events`. Only the revenue event is read 60
    /// days back; the others from yesterday or 14 days back. The columns say what each position holds.
    public static func counts(settings: MetricSettings, events: [Metric], week: Bool, clock: ProjectClock, rolling: Bool = false) -> (sql: String, columns: [CountsColumn])? {
        let today = at(clock.todayStart)
        let days = clock.dayStarts(days: recentDays)
        var columns: [(CountsColumn, String)] = []
        var names: Set<String> = []

        if case .event(let name) = settings.newUsers {
            names.insert(name)
            columns.append((.newToday, people(did: name, "timestamp >= \(today)")))
            columns.append((.newYesterday, people(did: name, "timestamp >= \(at(clock.yesterdayStart)) AND timestamp < \(at(clock.sameTimeYesterday))")))
            if week {
                columns.append((.newWeek, people(did: name, "timestamp >= \(at(days[7]))")))
                columns.append((.newWeekBefore, people(did: name, "timestamp >= \(at(days[0])) AND timestamp < \(at(days[7]))")))
            }
        }
        var revenueEvent: String?
        if case .posthogEvent(let name, let valueProperty) = settings.revenue {
            revenueEvent = name
            func during(_ from: Int, _ to: Int?) -> String {
                "event = \(literal(name)) AND timestamp >= \(at(clock.historyStart(days: from)))" + (to.map { " AND timestamp < \(at(clock.historyStart(days: $0)))" } ?? "")
            }
            let amount = "toFloat(\(property(valueProperty)))"
            columns += [
                (.metric(.revenue), "sumIf(\(amount), \(during(1, nil)))"),
                (.metric(.revenueWeek), "sumIf(\(amount), \(during(7, nil)))"),
                (.previous(.revenueWeek), "sumIf(\(amount), \(during(14, 7)))"),
                (.metric(.revenueMonth), "sumIf(\(amount), \(during(30, nil)))"),
                (.previous(.revenueMonth), "sumIf(\(amount), \(during(SalesWindows.lookbackDays, 30)))"),
                (.metric(.orders), "countIf(\(during(1, nil)))"),
                (.metric(.ordersWeek), "countIf(\(during(7, nil)))"),
                (.metric(.ordersMonth), "countIf(\(during(30, nil)))")
            ]
        }
        for metric in events {
            guard case .event(let name, let byPeople) = metric else { continue }
            names.insert(name)
            let condition = "timestamp >= \(today)"
            columns.append((.metric(metric), byPeople ? people(did: name, condition) : "countIf(event = \(literal(name)) AND \(condition))"))
        }
        if rolling {
            for previous in [false, true] {
                let window = lastDay(clock, previous: previous)
                func key(_ metric: Metric) -> CountsColumn { previous ? .priorRolling(metric) : .rolling(metric) }
                if case .event(let name) = settings.newUsers {
                    columns.append((key(.newUsers), people(did: name, window)))
                }
                if case .posthogEvent(let name, let property) = settings.revenue {
                    let paid = "event = \(literal(name)) AND \(window)"
                    columns.append((key(.revenue), "sumIf(toFloat(\(self.property(property))), \(paid))"))
                    columns.append((key(.orders), "countIf(\(paid))"))
                }
            }
        }
        guard !columns.isEmpty else { return nil }
        let earliest = rolling ? min(clock.yesterdayStart, clock.now.addingTimeInterval(-172_800)) : clock.yesterdayStart
        let start = columns.contains { $0.0 == .newWeek } ? days[0] : earliest
        var reads: [String] = []
        if let revenueEvent { names.remove(revenueEvent) }
        if !names.isEmpty {
            reads.append("(timestamp >= \(at(start)) AND event IN (\(names.sorted().map(literal).joined(separator: ", "))))")
        }
        if let revenueEvent {
            reads.append("(timestamp >= \(at(clock.historyStart(days: SalesWindows.lookbackDays))) AND event = \(literal(revenueEvent)))")
        }
        let select = columns.enumerated().map { "\($1.1) AS c\($0)" }.joined(separator: ", ")
        return ("SELECT \(select) FROM events WHERE \(reads.joined(separator: " OR "))", columns.map(\.0))
    }

    /// Which of these events the project sent since `since`, to choose defaults when a project is added.
    public static func eventsSeen(_ names: [String], since: Date) -> String {
        let list = names.map(literal).joined(separator: ", ")
        return "SELECT DISTINCT event FROM events WHERE timestamp >= fromUnixTimestamp(\(seconds(since))) AND event IN (\(list))"
    }

    /// Events with a positive amount under one of `RevenueEvent.amountProperties` since `since`, one row per event: per
    /// property how many sends carry a positive amount, their sum and how many of those carry a currency, then, given
    /// `surfaces`, which of them it came from. Each property is read as `properties.<name>`, which PostHog reads fast;
    /// a dynamic key (`JSONHas(properties, k)` over an `ARRAY JOIN`) times out on a large project even over one day.
    public static func revenueEvents(since: Date, surfaces: [ProjectSurface]?) -> String {
        let columns = RevenueEvent.amountProperties.enumerated().map { index, key in
            let amount = "toFloat(properties.\(key))"
            return "countIf(\(amount) > 0) AS n\(index), sumIf(\(amount), \(amount) > 0) AS s\(index), "
                + "countIf(\(amount) > 0 AND properties.currency IS NOT NULL) AS c\(index)"
        }.joined(separator: ", ")
        let any = RevenueEvent.amountProperties.map { "toFloat(properties.\($0)) > 0" }.joined(separator: " OR ")
        let reach = surfaces.map { ", groupUniqArray(20)(\(surface($0))) AS sf" } ?? ""
        return "SELECT event, \(columns)\(reach) FROM events WHERE timestamp >= \(at(since)) AND NOT startsWith(event, '$') "
            + "AND (\(any)) GROUP BY event ORDER BY count() DESC LIMIT 100"
    }

    /// Events whose name says a payment went through (`PaymentEvent`) since `since`, one row each: how many, which
    /// surfaces sent them (given `surfaces`) and how many carry a positive amount under each of
    /// `RevenueEvent.amountProperties`. Picked by name first, so only their own sends are read.
    public static func paymentEvents(since: Date, surfaces: [ProjectSurface]?) -> String {
        let amounts = RevenueEvent.amountProperties.enumerated().map { index, key in
            "countIf(toFloat(replaceAll(JSONExtractRaw(properties, \(literal(key))), '\"', '')) > 0) AS a\(index)"
        }.joined(separator: ", ")
        let reach = surfaces.map { "groupUniqArray(20)(\(surface($0)))" } ?? "[]"
        func matches(_ pattern: String) -> String { "match(event, \(literal("(?i)" + pattern)))" }
        return "SELECT event, count() AS n, \(reach) AS sf, \(amounts) FROM events WHERE timestamp >= \(at(since)) "
            + "AND NOT startsWith(event, '$') AND (\(matches(PaymentEvent.plain)) OR (\(matches(PaymentEvent.payment)) "
            + "AND \(matches(PaymentEvent.done)))) AND NOT \(matches(PaymentEvent.undone)) GROUP BY event ORDER BY n DESC LIMIT 20"
    }

    /// Today's people and adjacent rolling days in one scan: active today and yesterday by now, online in the last
    /// minute and visits today (`PostHogTraffic.visitKey`). Online and visits count any event of the product, actives
    /// only its activity event.
    public static func peopleToday(_ scope: PeopleScope, clock: ProjectClock, compareRolling: Bool = true) -> String {
        let activity = and(scope.activity)
        let rolling24 = lastDay(clock)
        var start = clock.yesterdayStart
        var columns = [
            "uniqExactIf(\(scope.unit), timestamp >= \(at(clock.todayStart))\(activity)) AS active_today",
            "uniqExactIf(\(scope.unit), timestamp >= \(at(clock.yesterdayStart)) AND timestamp < \(at(clock.sameTimeYesterday))\(activity)) AS active_yesterday",
            "uniqExactIf(\(scope.unit), timestamp >= now() - INTERVAL 1 MINUTE) AS online",
            "\(PostHogTraffic.visits(where: "timestamp >= \(at(clock.todayStart))")) AS views",
            "uniqExactIf(\(scope.unit), \(rolling24)\(activity)) AS active_24h",
            "\(PostHogTraffic.visits(where: "timestamp >= \(at(clock.yesterdayStart)) AND timestamp < \(at(clock.sameTimeYesterday))")) AS views_yesterday",
            "\(PostHogTraffic.visits(where: rolling24)) AS views_24h"
        ]
        if compareRolling {
            let prior = lastDay(clock, previous: true)
            start = min(start, clock.now.addingTimeInterval(-172_800))
            columns.append("uniqExactIf(\(scope.unit), \(prior)\(activity)) AS active_previous_24h")
            columns.append("\(PostHogTraffic.visits(where: prior)) AS views_previous_24h")
        }
        return "SELECT \(columns.joined(separator: ", ")) FROM events WHERE timestamp >= \(at(start))\(and(scope.filter))"
    }

    /// The last 14 days' active people and visits in one scan of the activity event and page views alone (cheap:
    /// events are stored by name): the last 7 days counting today and the 7 before, then each day, today last. Whole
    /// days in the project's zone, as PostHog's charts count them.
    public static func peopleDays(_ scope: PeopleScope, clock: ProjectClock) -> String {
        "SELECT \(daysColumns(scope, clock: clock).joined(separator: ", ")) FROM events WHERE timestamp >= \(at(clock.dayStarts(days: recentDays)[0]))\(and(scope.fortnight))"
    }

    /// `peopleDays` for each shown surface (and system, `bySurface`) in the same scan, with the users' total: what a
    /// card with a row per surface reads instead. Nil before the project's surfaces were found.
    public static func peopleDaysBySurface(_ scope: PeopleScope, clock: ProjectClock) -> String? {
        bySurface(scope, daysColumns(scope, clock: clock), from: clock.dayStarts(days: recentDays)[0], reading: scope.shownFortnight)
    }

    /// The fortnight's columns over `PeopleScope.fortnight`: people by the activity event, then visits on each day they were active and over the week, the week before, the
    /// rolling 24 hours and yesterday by now, each counted on its own so a visit across midnight is one visit of the week.
    static func daysColumns(_ scope: PeopleScope, clock: ProjectClock) -> [String] {
        let days = clock.dayStarts(days: recentDays)
        let activity = and(scope.activity)
        func people(_ condition: String, _ name: String) -> String { "uniqExactIf(\(scope.unit), \(condition)\(activity)) AS \(name)" }
        func dayBounds(_ index: Int) -> String {
            "timestamp >= \(at(days[index]))" + (index + 1 < days.count ? " AND timestamp < \(at(days[index + 1]))" : "")
        }
        var columns = [
            people("timestamp >= \(at(days[7]))", "week"),
            people("timestamp < \(at(days[7]))", "week_before")
        ]
        columns += days.indices.map { people(dayBounds($0), "d\($0)") }
        columns.append(people("timestamp >= \(at(clock.now.addingTimeInterval(-86_400)))", "active_24h"))
        columns.append(people("timestamp >= \(at(clock.yesterdayStart)) AND timestamp < \(at(clock.sameTimeYesterday))", "active_yesterday_same"))
        columns += days.indices.map { index in "\(PostHogTraffic.visits(where: dayBounds(index))) AS pv\(index)" }
        columns += [
            "\(PostHogTraffic.visits(where: "timestamp >= \(at(days[7]))")) AS pv_week",
            "\(PostHogTraffic.visits(where: "timestamp < \(at(days[7]))")) AS pv_week_before",
            "\(PostHogTraffic.visits(where: "timestamp >= \(at(clock.now.addingTimeInterval(-86_400)))")) AS pv_24h",
            "\(PostHogTraffic.visits(where: "timestamp >= \(at(clock.yesterdayStart)) AND timestamp < \(at(clock.sameTimeYesterday))")) AS pv_yesterday_same"
        ]
        return columns
    }

    /// When each person within reach first used the product and on which platform, as `first` and `p`.
    static func firstUse(_ scope: PeopleScope, from start: Date, until end: Date? = nil, lookbackDays: Int = firstSeenLookbackDays) -> String {
        let until = end.map { " AND timestamp < \(at($0))" } ?? ""
        return "(SELECT min(timestamp) AS first, argMin(\(scope.platform), timestamp) AS p FROM events "
            + "WHERE timestamp >= \(at(scope.lookback(from: start, days: lookbackDays)))\(until)\(and(scope.activeFilter)) GROUP BY \(scope.unit))"
    }

    /// People who started using the product in the last 14 days, one row per platform: today, yesterday by now, the
    /// last 7 days and the 7 before, the two rolling days, followed by 14 daily counts and yesterday/today hourly counts for traffic curves.
    public static func firstSeen(_ scope: PeopleScope, clock: ProjectClock) -> String {
        let days = clock.dayStarts(days: recentDays)
        let hoursToday = max(1, min(24, clock.hoursSoFar))
        var columns = [
            "countIf(first >= \(at(clock.todayStart))) AS today",
            "countIf(first >= \(at(clock.yesterdayStart)) AND first < \(at(clock.sameTimeYesterday))) AS yesterday",
            "countIf(first >= \(at(days[7]))) AS week",
            "countIf(first < \(at(days[7]))) AS week_before",
            "countIf(\(lastDay(clock, column: "first"))) AS first_24h",
            "countIf(\(lastDay(clock, column: "first", previous: true))) AS first_previous_24h"
        ]
        for (index, start) in days.enumerated() {
            let end = index + 1 < days.count ? " AND first < \(at(days[index + 1]))" : ""
            columns.append("countIf(first >= \(at(start))\(end)) AS d\(index)")
        }
        for hour in 0..<(24 + hoursToday) {
            let start = hour < 24
                ? clock.yesterdayStart.addingTimeInterval(Double(hour) * 3600)
                : clock.todayStart.addingTimeInterval(Double(hour - 24) * 3600)
            let end = hour + 1 < 24 + hoursToday
                ? (hour + 1 < 24
                    ? clock.yesterdayStart.addingTimeInterval(Double(hour + 1) * 3600)
                    : clock.todayStart.addingTimeInterval(Double(hour + 1 - 24) * 3600))
                : nil
            let bound = end.map { " AND first < \(at($0))" } ?? ""
            columns.append("countIf(first >= \(at(start))\(bound)) AS h\(hour)")
        }
        return "SELECT p, \(columns.joined(separator: ", ")) FROM \(firstUse(scope, from: days[0])) WHERE first >= \(at(days[0])) GROUP BY p\(manyRows)"
    }

    // MARK: Hourly and daily

    /// People active over the last 30 days counting today. One scan of the window, so it is read hourly.
    public static func month(_ scope: PeopleScope, clock: ProjectClock) -> String {
        "SELECT uniqExact(\(scope.unit)) FROM events WHERE timestamp >= \(at(clock.historyStart(days: 30)))\(and(scope.activeFilter))"
    }

    /// `month` for each shown surface (and system) in the same scan, with the users' total.
    public static func monthBySurface(_ scope: PeopleScope, clock: ProjectClock) -> String? {
        bySurface(scope, ["uniqExact(\(scope.unit)) AS people"], from: clock.historyStart(days: 30), reading: scope.shownActive)
    }

    /// Everyone counted before `date` (since the counting's first day), by the platform each was first seen on. Scans
    /// the whole history, so it runs once per project and counting; `tallyMove` carries it forward.
    public static func tally(before date: Date, _ scope: PeopleScope) -> String {
        let since = scope.since.map { " AND timestamp >= \(at($0))" } ?? ""
        return "SELECT p, count() FROM (SELECT argMin(\(scope.platform), timestamp) AS p FROM events "
            + "WHERE timestamp < \(at(date))\(since)\(and(scope.activeFilter)) GROUP BY \(scope.unit)) GROUP BY p\(manyRows)"
    }

    /// People first seen from `since` up to today's start (not in the year before), by platform: what moves a tally
    /// from `since` to today.
    public static func tallyMove(since: Date, _ scope: PeopleScope, clock: ProjectClock) -> String {
        "SELECT p, count() FROM \(firstUse(scope, from: since, until: clock.todayStart, lookbackDays: tallyLookbackDays)) WHERE first >= \(at(since)) GROUP BY p\(manyRows)"
    }

    // MARK: Board

    /// Active people per day and platform over the last `days` days.
    public static func boardActive(_ scope: PeopleScope, clock: ProjectClock, days: Int) -> String {
        "SELECT \(day("timestamp", clock: clock)) AS day, \(scope.platform) AS p, uniqExact(\(scope.unit)) FROM events "
            + "WHERE timestamp >= \(at(clock.historyStart(days: days)))\(and(scope.activeFilter)) GROUP BY day, p\(manyRows)"
    }

    /// First-seen people per day and platform over the last `days` days.
    public static func boardFirstSeen(_ scope: PeopleScope, clock: ProjectClock, days: Int) -> String {
        let start = clock.historyStart(days: days)
        return "SELECT \(day("first", clock: clock)) AS day, p, count() FROM \(firstUse(scope, from: start)) WHERE first >= \(at(start)) GROUP BY day, p\(manyRows)"
    }

    /// People who sent the new-user event per day and platform, wherever they sent it from.
    public static func boardSignups(event: String, platform: String, clock: ProjectClock, days: Int) -> String {
        "SELECT \(day("timestamp", clock: clock)) AS day, \(platform) AS p, uniqExact(person_id) FROM events "
            + "WHERE event = \(literal(event)) AND timestamp >= \(at(clock.historyStart(days: days))) GROUP BY day, p\(manyRows)"
    }

    /// Revenue per day from the event that carries it.
    public static func boardRevenue(event: String, valueProperty: String, clock: ProjectClock, days: Int) -> String {
        "SELECT \(day("timestamp", clock: clock)) AS day, sum(toFloat(\(property(valueProperty)))) FROM events "
            + "WHERE event = \(literal(event)) AND timestamp >= \(at(clock.historyStart(days: days))) GROUP BY day\(manyRows)"
    }

    /// People active each week since `firstWeek`, split by whether it was their first week. Weeks start on Sunday
    /// (`mode` 0) or Monday (`mode` 1), as the PostHog project says.
    public static func weeks(_ scope: PeopleScope, clock: ProjectClock, firstWeek: Date, mode: Int) -> String {
        let zone = literal(clock.timeZone.identifier)
        let pairs = "SELECT \(scope.unit) AS u, toStartOfWeek(toTimeZone(timestamp, \(zone)), \(mode)) AS week FROM events "
            + "WHERE timestamp >= \(at(scope.lookback(from: firstWeek)))\(and(scope.activeFilter)) GROUP BY u, week"
        return "SELECT toString(week) AS start, countIf(week = fw) AS new, countIf(week > fw) AS returning FROM "
            + "(SELECT week, min(week) OVER (PARTITION BY u) AS fw FROM (\(pairs))) "
            + "WHERE week >= toDate(\(literal(clock.dayKey(firstWeek)))) GROUP BY week ORDER BY week"
    }

    // MARK: Pickers and detail lists

    /// Events of the last 7 days with how many people sent each and how often, most people first.
    public static func eventStats(since: Date, limit: Int = 200) -> String {
        "SELECT event, uniq(person_id) AS people, count() AS times FROM events WHERE timestamp >= fromUnixTimestamp(\(seconds(since))) "
            + "GROUP BY event ORDER BY people DESC LIMIT \(limit)"
    }

    /// How many of the last day's events a condition keeps, to check a condition typed by hand before using it.
    public static func conditionCheck(_ condition: String, clock: ProjectClock) -> String {
        "SELECT countIf(\(condition)), count() FROM events WHERE timestamp >= \(at(clock.now.addingTimeInterval(-86_400)))"
    }

    /// Orders since `since`, newest first. Product names come from whichever common property the event carries.
    /// The properties a product is named from (`productName`), as columns.
    static let productFields = ["product_name", "product", "plan", "plan_tier", "billing_interval", "product_id", "sku"]
        .map { "toString(\(property($0)))" }
        .joined(separator: ", ")

    /// The orders of the last `days` days by the project's clock, newest first, at most `perDay` of each day:
    /// `PostHogParsing.orders` reads them.
    public static func orders(event: String, valueProperty: String, clock: ProjectClock, days: Int, perDay: Int = 20) -> String {
        "SELECT toString(uuid), toString(timestamp), toFloat(\(property(valueProperty))), toString(properties.$geoip_country_code), \(productFields) "
            + "FROM events WHERE event = \(literal(event)) AND timestamp >= \(at(clock.historyStart(days: days))) "
            + "ORDER BY timestamp DESC LIMIT \(perDay) BY \(day("timestamp", clock: clock)) LIMIT \(perDay * days)"
    }

    /// HogQL can return null when a sumIf has no matching events. A real payment without a usable amount
    /// must instead invalidate that aggregate, including any independent ROLLUP total.
    static func checkedSum(_ amount: String, during condition: String? = nil) -> String {
        let missing = (condition.map { "(\($0)) AND " } ?? "") + "isNull(\(amount))"
        let total = condition.map { "ifNull(sumIf(\(amount), \($0)), 0)" } ?? "sum(\(amount))"
        return "if(countIf(\(missing)) > 0, NULL, \(total))"
    }

    /// Each day's orders and money of the last `days` days by country and product (`productFields`), for the 收入
    /// tab's days: `PostHogParsing.salesDays` reads them.
    public static func salesDays(event: String, valueProperty: String, clock: ProjectClock, days: Int) -> String {
        salesDays(event: event, clock: clock, total: "sum(toFloat(\(property(valueProperty))))",
                  range: "timestamp >= \(at(clock.historyStart(days: days)))")
    }

    /// Ask compares exactly two periods. Missing amounts elsewhere in the revenue tab must not affect either.
    static func salesDays(event: String, valueProperty: String, clock: ProjectClock, comparing: (Range<Int>, Range<Int>)) -> String {
        func bounds(_ offsets: Range<Int>) -> String {
            let start = clock.historyStart(days: offsets.upperBound)
            let end = offsets.lowerBound == 0 ? clock.now : clock.historyStart(days: offsets.lowerBound)
            return "(timestamp >= \(at(start)) AND timestamp < \(at(end)))"
        }
        return salesDays(event: event, clock: clock, total: checkedSum("toFloat(\(property(valueProperty)))"),
                         range: "(\(bounds(comparing.0)) OR \(bounds(comparing.1)))")
    }

    private static func salesDays(event: String, clock: ProjectClock, total: String, range: String, bucket: String? = nil) -> String {
        "SELECT \(bucket ?? day("timestamp", clock: clock)) AS day, toString(properties.$geoip_country_code), \(productFields), count(), \(total) "
            + "FROM events WHERE event = \(literal(event)) AND \(range) GROUP BY day, 2, 3, 4, 5, 6, 7, 8, 9\(manyRows)"
    }

    /// The month an event falls in, in the project's zone, as "yyyy-MM-dd" of its first day.
    static func month(_ column: String, clock: ProjectClock) -> String {
        "toString(toStartOfMonth(toTimeZone(\(column), \(literal(clock.timeZone.identifier)))))"
    }

    /// Each month's orders and money since `RevenueMonths.earliest`: with `splits`, by country and product, as
    /// `salesDays` lays them out (`PostHogParsing.salesMonths` reads both); without, one row a month.
    public static func salesMonths(event: String, valueProperty: String, clock: ProjectClock, splits: Bool) -> String {
        let total = "sum(toFloat(\(property(valueProperty))))"
        let earliest = RevenueMonths.monthStarts(now: clock.now, in: clock.timeZone).last ?? clock.todayStart
        let range = "timestamp >= \(at(earliest)) AND timestamp <= \(at(clock.now))"
        guard splits else {
            return "SELECT \(month("timestamp", clock: clock)) AS month, count(), \(total) FROM events WHERE event = \(literal(event)) AND \(range) "
                + "GROUP BY month\(manyRows)"
        }
        return salesDays(event: event, clock: clock, total: total, range: range, bucket: month("timestamp", clock: clock))
    }

    /// "Pro 月付" / "Pro 年付" in the person's language.
    static func planName(_ tier: String, yearly: Bool) -> String {
        yearly ? String(localized: "\(tier) 年付", bundle: .module) : String(localized: "\(tier) 月付", bundle: .module)
    }

    /// Readable product name from the order row's property columns.
    public static func productName(_ values: [String?]) -> String? {
        let named = values.prefix(3).compactMap { $0 }.first { !$0.isEmpty && $0 != "null" }
        if let named { return named }
        let tier = values[3].flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
        let interval = values[4].flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
        if let tier {
            let label = tier.prefix(1).uppercased() + tier.dropFirst()
            switch interval?.lowercased() {
            case "month", "monthly": return planName(label, yearly: false)
            case "year", "yearly", "annual", "annually": return planName(label, yearly: true)
            default: return label
            }
        }
        return values.dropFirst(5).compactMap { $0 }.first { !$0.isEmpty && $0 != "null" }
    }
}

/// Turns query rows into the pieces of a snapshot.
public enum PostHogParsing {
    /// The event names returned by `PostHogQueries.eventsSeen`.
    public static func eventNames(_ rows: [[JSONValue]]) -> Set<String> {
        Set(rows.compactMap { row in
            if case .string(let name)? = row.first { return name }
            return nil
        })
    }

    /// The rows of `PostHogQueries.revenueEvents`, one event each under the property most of its sends carry (the
    /// earlier in `RevenueEvent.amountProperties` on a tie), ordered by `RevenueEvent.ordered`.
    public static func revenueEvents(_ rows: [[JSONValue]]) -> [RevenueEvent] {
        let keys = RevenueEvent.amountProperties
        var found: [RevenueEvent] = []
        for row in rows {
            guard row.count >= 1 + 3 * keys.count, let event = row[0].string else { continue }
            var surfaces: [String] = []
            if row.count > 1 + 3 * keys.count, case .array(let list) = row[1 + 3 * keys.count] {
                surfaces = list.compactMap(\.string).filter { $0 != PostHogQueries.unclaimed }
            }
            // The first property with the most sends.
            let best = keys.indices.max { (row[1 + 3 * $0].int ?? 0, -$0) < (row[1 + 3 * $1].int ?? 0, -$1) }
            guard let index = best, let count = row[1 + 3 * index].int, count > 0 else { continue }
            found.append(RevenueEvent(event: event, property: keys[index], hasCurrency: (row[3 + 3 * index].int ?? 0) * 2 > count, count: count,
                                      sum: row[2 + 3 * index].double ?? 0, surfaces: surfaces))
        }
        return RevenueEvent.ordered(found)
    }

    /// The rows of `PostHogQueries.paymentEvents`, most sent first; an amount property counts when most sends carry it.
    public static func paymentEvents(_ rows: [[JSONValue]]) -> [PaymentEvent] {
        rows.compactMap { row in
            guard row.count >= 3 + RevenueEvent.amountProperties.count, let event = row[0].string, let count = row[1].int, count > 0 else { return nil }
            var surfaces: [String] = []
            if case .array(let list) = row[2] { surfaces = list.compactMap(\.string).filter { $0 != PostHogQueries.unclaimed }.sorted() }
            let amount = RevenueEvent.amountProperties.indices.first { (row[3 + $0].int ?? 0) * 2 > count }.map { RevenueEvent.amountProperties[$0] }
            return PaymentEvent(event: event, amount: amount, surfaces: surfaces, count: count)
        }
    }

    public struct Counts: Equatable, Sendable {
        var rolling: [Metric: Double] = [:]
        var priorRolling: [Metric: Double] = [:]

        func pair(_ metric: Metric) -> RollingPair? {
            rolling[metric].map { RollingPair($0, previous: priorRolling[metric]) }
        }

        public var values: [Metric: Double] = [:]
        public var previous: [Metric: Double] = [:]
    }

    /// Reads a `counts` row by its columns: new users, revenue and orders land under their metrics or references.
    public static func counts(_ row: [JSONValue], columns: [PostHogQueries.CountsColumn]) -> Counts {
        var counts = Counts()
        for (column, value) in zip(columns, row) {
            switch column {
            case .rolling(let metric): counts.rolling[metric] = value.double
            case .priorRolling(let metric): counts.priorRolling[metric] = value.double
            case .newToday: counts.values[.newUsers] = value.double
            case .newYesterday: counts.previous[.newUsers] = value.double
            case .newWeek: counts.values[.newWeek] = value.double
            case .newWeekBefore: counts.previous[.newWeek] = value.double
            case .metric(let metric): counts.values[metric] = value.double ?? 0
            case .previous(let metric): counts.previous[metric] = value.double ?? 0
            }
        }
        return counts
    }

    public struct People: Equatable, Sendable {
        public var values: [Metric: Double] = [:]
        public var previous: [Metric: Double] = [:]
        public var daily: [Int] = []
        public var active24h: Int?
        var previousActive24h: Int?
        var previousViews24h: Int?
        public var viewsYesterday: Int?
        public var views24h: Int?
        public var dailyPV: [Int] = []
        /// Visits of the last 7 days and of the 7 before, counted as wholes rather than summed from days.
        public var weekPV: Int?
        public var weekBeforePV: Int?
    }

    /// The `peopleToday` row (today, yesterday by now, online, views, optional rolling 24h & yesterday views) and the
    /// `peopleDays` row (the week, the week before, 14 days of UV, 24h/yesterday UV, 14 days of visits, then the week's and the week before's visits).
    public static func people(today: [JSONValue], days: [JSONValue]) -> People {
        var people = People()
        if today.count >= 4 {
            people.values[.activeToday] = today[0].double
            people.previous[.activeToday] = today[1].double
            people.values[.online] = today[2].double
            people.values[.pageviews] = today[3].double
        }
        if today.count >= 7 {
            people.active24h = today[4].int
            people.viewsYesterday = today[5].int
            people.views24h = today[6].int
        }
        if today.count >= 9 {
            people.previousActive24h = today[7].int
            people.previousViews24h = today[8].int
        }
        if days.count >= 2 {
            people.values[.activeWeek] = days[0].double
            people.previous[.activeWeek] = days[1].double
            people.daily = days.dropFirst(2).prefix(PostHogQueries.recentDays).map { $0.int ?? 0 }
            let pvStart = 2 + PostHogQueries.recentDays + 2
            if days.count >= pvStart + PostHogQueries.recentDays {
                people.dailyPV = days[pvStart..<(pvStart + PostHogQueries.recentDays)].map { $0.int ?? 0 }
            }
            let weekStart = pvStart + PostHogQueries.recentDays
            if days.count >= weekStart + 2 {
                people.weekPV = days[weekStart].int
                people.weekBeforePV = days[weekStart + 1].int
            }
        }
        return people
    }

    public struct FirstSeen: Equatable, Sendable {
        var rolling = 0
        var priorRolling = 0
        public var today = 0
        public var yesterday = 0
        public var week = 0
        public var weekBefore = 0
        public var todayByPlatform: [String: Int] = [:]
        public var daily: [Int] = []
        public var dailyByPlatform: [String: [Int]] = [:]
        public var hourly: [Int] = []
        public var hourlyByPlatform: [String: [Int]] = [:]
    }

    /// The `firstSeen` rows, one per platform, added up.
    public static func firstSeen(_ rows: [[JSONValue]]) -> FirstSeen {
        var result = FirstSeen()
        let dayStart = 7
        let hourStart = dayStart + PostHogQueries.recentDays
        for row in rows where row.count >= 5 {
            let platform = row[0].string ?? ""
            let today = row[1].int ?? 0
            result.today += today
            result.yesterday += row[2].int ?? 0
            result.week += row[3].int ?? 0
            result.weekBefore += row[4].int ?? 0
            if row.count >= dayStart {
                result.rolling += row[5].int ?? 0
                result.priorRolling += row[6].int ?? 0
            }
            if today > 0 { result.todayByPlatform[platform, default: 0] += today }
            if row.count >= hourStart {
                if result.daily.isEmpty { result.daily = Array(repeating: 0, count: PostHogQueries.recentDays) }
                var pDays = result.dailyByPlatform[platform] ?? Array(repeating: 0, count: PostHogQueries.recentDays)
                for index in 0..<PostHogQueries.recentDays {
                    let count = row[dayStart + index].int ?? 0
                    result.daily[index] += count
                    pDays[index] += count
                }
                if !platform.isEmpty { result.dailyByPlatform[platform] = pDays }
            }
            if row.count > hourStart {
                let slots = row.count - hourStart
                if result.hourly.count < slots { result.hourly += Array(repeating: 0, count: slots - result.hourly.count) }
                var pHours = result.hourlyByPlatform[platform] ?? Array(repeating: 0, count: slots)
                if pHours.count < slots { pHours += Array(repeating: 0, count: slots - pHours.count) }
                for index in 0..<slots {
                    let count = row[hourStart + index].int ?? 0
                    result.hourly[index] += count
                    pHours[index] += count
                }
                if !platform.isEmpty { result.hourlyByPlatform[platform] = pHours }
            }
        }
        return result
    }

    /// Rows of a platform and a count (`tally`, `tallyMove`).
    public static func platformCounts(_ rows: [[JSONValue]]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for row in rows where row.count >= 2 {
            counts[row[0].string ?? "", default: 0] += row[1].int ?? 0
        }
        return counts
    }

    /// Rows of a day, a platform and a count, by day key ("yyyy-MM-dd").
    public static func dailyByPlatform(_ rows: [[JSONValue]]) -> [String: [String: Int]] {
        var days: [String: [String: Int]] = [:]
        for row in rows where row.count >= 3 {
            guard let key = row[0].string?.prefix(10) else { continue }
            days[String(key), default: [:]][row[1].string ?? "", default: 0] += row[2].int ?? 0
        }
        return days
    }

    /// Rows of a day and an amount, by day key.
    public static func dailyAmounts(_ rows: [[JSONValue]]) -> [String: Double] {
        var days: [String: Double] = [:]
        for row in rows where row.count >= 2 {
            guard let key = row[0].string?.prefix(10) else { continue }
            days[String(key), default: 0] += row[1].double ?? 0
        }
        return days
    }

    /// The rows of `PostHogQueries.sightings`; `kept`: with only the people its condition keeps.
    public static func sightings(_ rows: [[JSONValue]], kept: Bool = false) -> [SurfaceSighting] {
        let people = kept ? 5 : 4
        return rows.compactMap { row in
            guard row.count > people, let kind = row[0].string.flatMap(SurfaceSighting.Kind.init(rawValue:)) else { return nil }
            let signed = row[3].string
            return SurfaceSighting(
                kind: kind,
                detail: row[1].string ?? "",
                system: row[2].string ?? "",
                signedIn: signed == "true" ? true : signed == "false" ? false : nil,
                people: row[people].int ?? 0
            )
        }
    }

    /// The rows of `PostHogQueries.surfaceToday`: each surface's people.
    public static func surfaceToday(_ rows: [[JSONValue]]) -> [String: Int] {
        var people: [String: Int] = [:]
        for row in rows where row.count >= 2 {
            if let id = row[0].string, !id.isEmpty { people[id] = row[1].int ?? 0 }
        }
        return people
    }

    /// The rows of a query by surface (`PostHogQueries.bySurface`): the users' total's values, and each surface's and
    /// system's. Without a users' row (nobody on their surfaces) the total is empty.
    public static func bySurface(_ rows: [[JSONValue]]) -> (total: [JSONValue], rows: [(id: String, system: String, values: [JSONValue])]) {
        var total: [JSONValue] = []
        var found: [(id: String, system: String, values: [JSONValue])] = []
        for row in rows where row.count >= 4 {
            let id = row[0].string ?? ""
            let system = row[1].string ?? ""
            let values = Array(row.dropFirst(3))
            if id.isEmpty { if row[2].string == "u" { total = values } }
            else if system.isEmpty { found.append((id, "", values)) }
            else if system != PostHogQueries.unclaimed { found.append((id, system, values)) }
        }
        return (total, found)
    }

    /// Each surface's and system's last 14 days from `peopleDaysBySurface`, by the order of `bySurface`. A row the
    /// scan found by its page views alone had nobody active: it stays out, as it would have without them.
    public static func surfaceDays(_ rows: [(id: String, system: String, values: [JSONValue])]) -> [SurfaceNumbers] {
        rows.compactMap { row in
            guard row.values.prefix(2 + PostHogQueries.recentDays).contains(where: { ($0.int ?? 0) > 0 }) else { return nil }
            return SurfaceNumbers(
                id: row.id,
                system: row.system,
                daily: row.values.dropFirst(2).prefix(PostHogQueries.recentDays).map { $0.int ?? 0 },
                week: row.values.first?.int ?? 0,
                weekBefore: row.values.dropFirst().first?.int
            )
        }
    }

    /// Extra per-surface traffic numbers carried in the tail of `peopleDaysBySurface`: rolling 24h UV, yesterday same-time
    /// UV, 14 days of visits, then visits of the week, the week before, the rolling 24h and yesterday by now.
    public struct SurfaceTrafficExtras: Equatable, Sendable {
        public var active24h: Int?
        public var activeYesterdaySame: Int?
        public var dailyPV: [Int]
        public var weekPV: Int?
        public var weekBeforePV: Int?
        public var pv24h: Int?
        public var pvYesterdaySame: Int?

        public init(active24h: Int?, activeYesterdaySame: Int?, dailyPV: [Int], weekPV: Int? = nil, weekBeforePV: Int? = nil, pv24h: Int? = nil, pvYesterdaySame: Int? = nil) {
            self.active24h = active24h
            self.activeYesterdaySame = activeYesterdaySame
            self.dailyPV = dailyPV
            self.weekPV = weekPV
            self.weekBeforePV = weekBeforePV
            self.pv24h = pv24h
            self.pvYesterdaySame = pvYesterdaySame
        }
    }

    public static func surfaceTrafficExtras(_ rows: [(id: String, system: String, values: [JSONValue])]) -> [String: SurfaceTrafficExtras] {
        let extraStart = 2 + PostHogQueries.recentDays
        let pvStart = extraStart + 2
        var result: [String: SurfaceTrafficExtras] = [:]
        for row in rows where row.system.isEmpty {
            let active24h = row.values.count > extraStart ? row.values[extraStart].int : nil
            let activeYest = row.values.count > extraStart + 1 ? row.values[extraStart + 1].int : nil
            let dailyPV = row.values.count >= pvStart + PostHogQueries.recentDays
                ? row.values[pvStart..<(pvStart + PostHogQueries.recentDays)].map { $0.int ?? 0 }
                : []
            let tail = pvStart + PostHogQueries.recentDays
            func at(_ offset: Int) -> Int? { row.values.count > tail + offset ? row.values[tail + offset].int : nil }
            result[row.id] = SurfaceTrafficExtras(
                active24h: active24h, activeYesterdaySame: activeYest, dailyPV: dailyPV,
                weekPV: at(0), weekBeforePV: at(1), pv24h: at(2), pvYesterdaySame: at(3)
            )
        }
        return result
    }

    public static func eventStats(_ rows: [[JSONValue]]) -> [EventStat] {
        rows.compactMap { row in
            guard row.count >= 3, let name = row[0].string, !EventStat.hidden.contains(name) else { return nil }
            return EventStat(name: name, people: row[1].int ?? 0, times: row[2].int ?? 0)
        }
    }

    public static func orders(_ rows: [[JSONValue]], projectId: UUID) -> [Order] {
        rows.compactMap { row in
            guard row.count >= 4, let id = row[0].string, let dateText = row[1].string, let date = ISO8601.parse(dateText) else { return nil }
            return Order(
                id: id,
                projectId: projectId,
                date: date,
                amount: row[2].double ?? 0,
                product: product(row.dropFirst(4)),
                country: country(row[3])
            )
        }
    }

    /// A product's name from its `PostHogQueries.productFields` columns.
    static func product(_ columns: ArraySlice<JSONValue>) -> String? {
        let props = columns.prefix(7).map { value -> String? in
            guard let text = value.string, text != "null" else { return nil }
            return text
        }
        return PostHogQueries.productName(Array(props) + Array(repeating: nil, count: max(0, 7 - props.count)))
    }

    static func country(_ value: JSONValue) -> String? {
        value.string.flatMap { $0 == "null" || $0.isEmpty ? nil : $0 }
    }

    static var incompleteRevenue: SourceError {
        .invalidResponse(.posthog, "Missing or invalid payment amount. Full revenue is unknown.")
    }

    static func validAmount(_ cell: JSONValue) -> Bool {
        switch cell {
        case .number(let value): value.isFinite
        case .string(let text): Double(text)?.isFinite == true
        default: false
        }
    }

    /// The months of `PostHogQueries.salesMonths` rows: by country and product when split (11 columns), else month,
    /// orders and money. Fails rather than undercount when the rows hit the limit.
    public static func salesMonths(_ rows: [[JSONValue]], projectId: UUID, clock: ProjectClock) throws -> RevenueMonths {
        guard rows.count < PostHogQueries.rowLimit else { throw SourceError.invalidResponse(.posthog, "Too many revenue rows") }
        var byMonth: [String: RevenueDetail.Day] = [:]
        for row in rows {
            guard let key = row.first?.string.map({ String($0.prefix(7)) }) else { continue }
            if row.count >= 11 {
                let count = row[9].int ?? 0, amount = row[10].double ?? 0
                let slice = RevenueDetail.Slice(revenue: amount, orders: count)
                byMonth[key, default: RevenueDetail.Day()].add(RevenueDetail.Day(revenue: amount, orders: count, split: [
                    .country: [country(row[1]) ?? "unknown": slice],
                    .plan: [product(row[2..<9]) ?? "unknown": slice]
                ]))
            } else if row.count >= 3 {
                byMonth[key, default: RevenueDetail.Day()].add(RevenueDetail.Day(revenue: row[2].double ?? 0, orders: row[1].int ?? 0))
            }
        }
        return RevenueMonths.from(byMonth, projectId: projectId, now: clock.now, in: clock.timeZone)
    }

    /// The 收入 tab's days, today first, from `PostHogQueries.salesDays` rows, with the `orders` listed for each; a day
    /// with more orders than listed ends in one row for the rest.
    public static func salesDays(_ rows: [[JSONValue]], orders: [Order], projectId: UUID, clock: ProjectClock, days: Int) -> [RevenueDetail.Day] {
        let starts = Array(clock.dayStarts(days: days).reversed())
        let index = Dictionary(uniqueKeysWithValues: starts.enumerated().map { (clock.dayKey($0.element), $0.offset) })
        var result = starts.map { _ in RevenueDetail.Day() }
        for row in rows where row.count >= 11 {
            guard let key = row[0].string, let offset = index[String(key.prefix(10))] else { continue }
            let count = row[9].int ?? 0, amount = row[10].double ?? 0
            let slice = RevenueDetail.Slice(revenue: amount, orders: count)
            result[offset].add(RevenueDetail.Day(revenue: amount, orders: count, split: [
                .country: [country(row[1]) ?? "unknown": slice],
                .plan: [product(row[2..<9]) ?? "unknown": slice]
            ]))
        }
        for order in orders {
            guard let offset = index[clock.dayKey(order.date)] else { continue }
            result[offset].sales.append(order)
        }
        for offset in result.indices {
            let day = result[offset]
            let listed = day.sales.reduce(0) { $0 + $1.orders }
            guard day.orders > listed else { continue }
            let unlisted = day.revenue - day.sales.reduce(0) { $0 + $1.amount }
            result[offset].sales.append(Order(
                id: "ph:\(clock.dayKey(starts[offset])):rest", projectId: projectId, date: starts[offset],
                amount: (unlisted * 100).rounded() / 100, product: nil, country: nil, count: day.orders - listed, dayOnly: true
            ))
        }
        return result
    }
}
