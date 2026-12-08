import Foundation

/// HogQL for 问问's PostHog tools, counted the way the project's card counts (`PeopleScope`, `PostHogQueries`). These
/// run on the person's own PostHog bill, so each reads only its time range, caps what it returns, and makes one query
/// per tool call; first-seen people look back no further than the card's own first-seen numbers.
public enum AskQueries {
    /// Values of a breakdown past those shown, added together.
    public static let other = "(other)"
    /// A breakdown value the event does not carry.
    public static let missing = "(none)"
    /// Breakdown values `metric_daily` shows a column for, and `metric_window` and `traffic_sources` a row for.
    public static let dailyTop = 8
    public static let windowTop = 15
    public static let eventsLimit = 60

    // MARK: Pieces

    /// An aggregate and what it reads: `uniqExact(person_id)`, `count()`, `sum(toFloat(…))`.
    struct Aggregate: Equatable, Sendable {
        var function: String
        var argument: String?

        var plain: String { "\(function)(\(argument ?? ""))" }

        /// The same aggregate over the rows where `condition` holds.
        func when(_ condition: String) -> String {
            argument.map { "\(function)If(\($0), \(condition))" } ?? "\(function)If(\(condition))"
        }
    }

    /// Where a count reads its rows: the events themselves, or each person's first use (first-seen new users).
    struct Scan: Equatable, Sendable {
        var value: Aggregate
        /// Events: the metric's condition. First use: nil (the subquery already keeps the counted activity).
        var filter: String?
        /// First-seen people: the activity that counts, the unit, and how far back someone must be unseen.
        var firstSeen: PeopleScope?
        /// The event property breakdown `property` splits by.
        var property: String?
    }

    /// The counting a question kept to `platform` reads: the project's, with that surface counted when it is watched
    /// alone (`SurfaceRole.alone`), whose people no other counting holds.
    public static func counting(_ settings: MetricSettings, platform: String?) -> MetricSettings {
        guard let platform, let index = settings.surfaces?.firstIndex(where: { $0.id == platform && $0.role == .alone }) else { return settings }
        var kept = settings
        kept.surfaces?[index].role = .user
        return kept
    }

    /// What a question kept to `platform` compares with it: the card's platform (a surface id, or the project's
    /// platform property), except that "ios" or "android" no surface is named after keeps what any app sent from
    /// that system, so a React Native app's iPhones count with a native iOS app's.
    static func platformExpression(_ settings: MetricSettings, asked platform: String) -> String {
        let scope = PeopleScope(settings)
        guard let systems = systems(platform, settings: settings) else { return scope.platform }
        return "if(\(PostHogQueries.condition(.app(library: nil, systems: systems))), \(PostHogQueries.literal(platform)), \(scope.platform))"
    }

    /// The systems `platform` names when it is "ios" or "android" and the project's surfaces have no platform by that
    /// name; nil otherwise.
    static func systems(_ platform: String, settings: MetricSettings) -> [String]? {
        guard settings.platformProperty == nil, let surfaces = settings.surfaces, !surfaces.contains(where: { $0.id == platform }) else { return nil }
        switch platform.lowercased() {
        case "ios": return ["iOS", "iPadOS"]
        case "android": return ["Android"]
        default: return nil
        }
    }

    /// Refuses a platform the project's surfaces have no name for, which would read nothing.
    static func check(platform: String?, settings: MetricSettings) throws(ToolInvalid) {
        guard let platform, settings.platformProperty == nil, let surfaces = settings.surfaces,
              !surfaces.contains(where: { $0.id == platform }), systems(platform, settings: settings) == nil else { return }
        let names = surfaces.filter { $0.role != .hidden }.map(\.id) + ["ios", "android"]
        throw ToolInvalid(detail: "This project has no platform \"\(platform)\": use one of \(names.joined(separator: ", ")) (ios and android: what any of its apps sent from that system).")
    }

    /// The count `measure` makes for a project counted under `settings`; nil for revenue that no PostHog event carries.
    static func scan(_ measure: AskMeasure, settings: MetricSettings) -> Scan? {
        let scope = PeopleScope(settings)
        switch measure.metric {
        case .activeUsers:
            return Scan(value: Aggregate(function: "uniqExact", argument: scope.unit), filter: scope.activeFilter)
        case .newUsers:
            switch settings.newUsers {
            case .event(let name):
                return Scan(value: Aggregate(function: "uniqExact", argument: "person_id"), filter: "event = \(PostHogQueries.literal(name))")
            case .firstSeen:
                return Scan(value: Aggregate(function: "count", argument: nil), filter: nil, firstSeen: scope)
            }
        case .pageviews:
            return Scan(value: Aggregate(function: "count", argument: nil), filter: ([scope.filter].compactMap { $0 } + ["event IN ('$pageview', '$screen')"]).joined(separator: " AND "))
        case .event:
            let value = Aggregate(function: measure.people ? "uniqExact" : "count", argument: measure.people ? "person_id" : nil)
            return Scan(value: value, filter: sends(of: measure.event ?? "", measure.filters), property: measure.property)
        case .revenue, .orders:
            guard case .posthogEvent(let event, let property) = settings.revenue else { return nil }
            let value = measure.metric == .revenue
                ? Aggregate(function: "sum", argument: "toFloat(\(PostHogQueries.property(property)))")
                : Aggregate(function: "count", argument: nil)
            return Scan(value: value, filter: "event = \(PostHogQueries.literal(event))")
        }
    }

    /// A breakdown value as text, never empty or null: what the event does not carry reads `(none)`, so a rolled-up
    /// total row (whose value is empty) is never mistaken for one.
    static func named(_ expression: String) -> String {
        "coalesce(\(present(expression)), \(PostHogQueries.literal(missing)))"
    }

    /// Null for a value that is absent, empty or the text "null".
    static func present(_ expression: String) -> String {
        "nullIf(nullIf(toString(\(expression)), ''), 'null')"
    }

    /// What `breakdown` splits by, read from one event. Platforms are named as the card names them: by surface, or by
    /// the project's own platform property.
    static func dimension(_ breakdown: AskBreakdown, scope: PeopleScope, property: String?) -> String? {
        switch breakdown {
        case .none: nil
        case .property: property.map { named(PostHogQueries.property($0)) }
        case .platform: named(scope.platform)
        case .appVersion: named("properties.$app_version")
        case .country: named("properties.$geoip_country_code")
        case .product: product
        }
    }

    /// The product an order was for, from whichever property the event carries, as `PostHogQueries.orders` reads it:
    /// a name, else the plan tier with its billing interval ("pro / month"), else an id.
    static var product: String {
        func field(_ name: String) -> String { present(PostHogQueries.property(name)) }
        let tier = "if(isNull(\(field("plan_tier"))), NULL, concat(\(field("plan_tier")), ifNull(concat(' / ', \(field("billing_interval"))), '')))"
        let choices = [field("product_name"), field("product"), field("plan"), tier, field("product_id"), field("sku"), PostHogQueries.literal(missing)]
        return "coalesce(\(choices.joined(separator: ", ")))"
    }

    /// Each person's (or installation's) first use within reach, with the platform and breakdown value of that first
    /// event: someone counts as new when they did nothing counted in the lookback before `start`, as the card's first
    /// seen does (`PeopleScope.lookback`).
    static func firstUse(_ scope: PeopleScope, from start: Date, until end: Date, dimension: String?, platform: String?) -> String {
        var columns = ["min(timestamp) AS first"]
        if let platform { columns.append("argMin(\(named(platform)), timestamp) AS p") }
        if let dimension { columns.append("argMin(\(dimension), timestamp) AS dim") }
        return "(SELECT \(columns.joined(separator: ", ")) FROM events WHERE timestamp >= \(PostHogQueries.at(scope.lookback(from: start))) "
            + "AND timestamp < \(PostHogQueries.at(end))\(PostHogQueries.and(scope.activeFilter)) GROUP BY \(scope.unit))"
    }

    /// The table, time column, condition and breakdown expression a count reads between `start` and `end`.
    private static func source(_ scan: Scan, settings: MetricSettings, breakdown: AskBreakdown, platform: String?, start: Date, end: Date)
        -> (table: String, time: String, filter: String?, dimension: String?) {
        let scope = PeopleScope(settings)
        let dimension = dimension(breakdown, scope: scope, property: scan.property)
        let expression = platform.map { platformExpression(settings, asked: $0) }
        if let people = scan.firstSeen {
            let table = firstUse(people, from: start, until: end, dimension: dimension, platform: expression)
            return (table, "first", platform.map { "p = \(PostHogQueries.literal($0))" }, dimension == nil ? nil : "dim")
        }
        let onPlatform = platform.map { "\(named(platformExpression(settings, asked: $0))) = \(PostHogQueries.literal($0))" }
        let filter = [scan.filter, onPlatform].compactMap { $0 }
        return ("events", "timestamp", filter.isEmpty ? nil : filter.joined(separator: " AND "), dimension)
    }

    static func between(_ column: String, _ start: Date, _ end: Date) -> String {
        "\(column) >= \(PostHogQueries.at(start)) AND \(column) < \(PostHogQueries.at(end))"
    }

    // MARK: Tools

    /// `events`: the events of the last `days` days counting today, most people first, PostHog's bookkeeping events
    /// left out. Event metrics are what they name wherever they were sent from, as on the card, so no surface applies.
    public static func events(days: Int, clock: ProjectClock, search: [String] = [], platform: String? = nil, settings: MetricSettings? = nil) -> String {
        let hidden = EventStat.hidden.sorted().map(PostHogQueries.literal).joined(separator: ", ")
        var conditions = ["timestamp >= \(PostHogQueries.at(clock.historyStart(days: days)))", "event NOT IN (\(hidden))"]
        if !search.isEmpty {
            conditions.append("(" + search.map { "positionCaseInsensitiveUTF8(event, \(PostHogQueries.literal($0))) > 0" }.joined(separator: " OR ") + ")")
        }
        if let platform, let settings {
            conditions.append("\(named(platformExpression(counting(settings, platform: platform), asked: platform))) = \(PostHogQueries.literal(platform))")
        }
        return "SELECT event, uniqExact(person_id) AS people, count() AS times FROM events WHERE \(conditions.joined(separator: " AND ")) "
            + "GROUP BY event ORDER BY people DESC, times DESC, event LIMIT \(eventsLimit)"
    }

    /// `metric_daily`: one row per day of `span` (and, with a breakdown, per value: the `dailyTop` values over the
    /// whole span, the rest as `(other)`, each day's total as an empty value). The total is read in the same scan
    /// (ROLLUP), so a day's people are counted once however many values they had.
    static func daily(_ scan: Scan, settings: MetricSettings, span: AskSpan, breakdown: AskBreakdown, platform: String?, clock: ProjectClock) -> String {
        let read = source(scan, settings: settings, breakdown: breakdown, platform: platform, start: span.start, end: span.end)
        let value = scan.firstSeen == nil ? scan.value.plain : "count()"
        let day = PostHogQueries.day(read.time, clock: clock)
        let range = between(read.time, span.start, span.end) + PostHogQueries.and(read.filter)
        guard let dimension = read.dimension else {
            return "SELECT \(day) AS day, \(value) AS value FROM \(read.table) WHERE \(range) GROUP BY day ORDER BY day LIMIT \(AskSpan.maxDays + 1)"
        }
        let grouped = "SELECT \(day) AS day, \(dimension) AS b, \(value) AS value FROM \(read.table) WHERE \(range) GROUP BY ROLLUP(day, b)"
        // Values ranked by their sum over the span; rolled-up rows (empty value) last.
        let ranked = "SELECT day, b, value, dense_rank() OVER (ORDER BY b = '', total DESC, b) AS position FROM "
            + "(SELECT day, b, value, sum(value) OVER (PARTITION BY b) AS total FROM (\(grouped)) WHERE day != '')"
        let folded = "if(b = '' OR position <= \(dailyTop), b, \(PostHogQueries.literal(other)))"
        return "SELECT day, \(folded) AS v, sum(value) AS value FROM (\(ranked)) GROUP BY day, v ORDER BY day, v "
            + "LIMIT \((AskSpan.maxDays + 1) * (dailyTop + 2))"
    }

    /// `metric_window`: the count over `pair.current` and over `pair.previous` in one scan; with a breakdown, the
    /// total first (empty value, from ROLLUP) and the `windowTop` values with most in the current window, one more
    /// row telling whether there are others.
    static func window(_ scan: Scan, settings: MetricSettings, pair: AskWindowPair, breakdown: AskBreakdown, platform: String?) -> String {
        let start = min(pair.previous.start, pair.current.start)
        let end = max(pair.previous.end, pair.current.end)
        let read = source(scan, settings: settings, breakdown: breakdown, platform: platform, start: start, end: end)
        let value = scan.firstSeen == nil ? scan.value : Aggregate(function: "count", argument: nil)
        let columns = [
            "\(value.when(between(read.time, pair.current.start, pair.current.end))) AS current",
            "\(value.when(between(read.time, pair.previous.start, pair.previous.end))) AS previous"
        ]
        // Events between two windows apart (this month so far against the same days of the last) are not read; first
        // use needs every event in between, so its subquery reads them anyway.
        let apart = scan.firstSeen == nil && pair.previous.end < pair.current.start
        let range = (apart
            ? "(\(between(read.time, pair.previous.start, pair.previous.end)) OR \(between(read.time, pair.current.start, pair.current.end)))"
            : between(read.time, start, end)) + PostHogQueries.and(read.filter)
        guard let dimension = read.dimension else {
            return "SELECT \(columns.joined(separator: ", ")) FROM \(read.table) WHERE \(range)"
        }
        return "SELECT \(dimension) AS b, \(columns.joined(separator: ", ")) FROM \(read.table) WHERE \(range) "
            + "GROUP BY ROLLUP(b) ORDER BY b = '' DESC, current DESC, previous DESC, b LIMIT \(windowTop + 2)"
    }

    /// `retention`: weekly cohorts since `firstWeek` and how many of each were active in each later week, rows of
    /// cohort, weeks after (0 is the cohort itself) and people. Weeks start on Sunday (`mode` 0) or Monday (1), as the
    /// PostHog project says. Cohorts are new users as the project counts them: people who first sent its new-user
    /// event that week, or people first seen that week (nothing counted in the lookback before); returning is any
    /// counted activity. One scan of the weeks, keeping only the events that matter.
    static func retention(settings: MetricSettings, firstWeek: Date, mode: Int, clock: ProjectClock) -> String {
        let scope = PeopleScope(settings)
        let zone = PostHogQueries.literal(clock.timeZone.identifier)
        let week = "toStartOfWeek(toTimeZone(timestamp, \(zone)), \(mode))"
        let active = scope.activeFilter ?? "1"
        let pairs: String
        let first: String
        switch settings.newUsers {
        case .event(let name):
            let signup = "event = \(PostHogQueries.literal(name))"
            pairs = "SELECT person_id AS u, \(week) AS week, max(\(signup)) AS joined, max(\(active)) AS active FROM events "
                + "WHERE timestamp >= \(PostHogQueries.at(firstWeek)) AND (\(signup) OR \(active)) GROUP BY u, week"
            first = "minIf(week, joined) OVER (PARTITION BY u)"
        case .firstSeen:
            pairs = "SELECT \(scope.unit) AS u, \(week) AS week, 1 AS joined, 1 AS active FROM events "
                + "WHERE timestamp >= \(PostHogQueries.at(scope.lookback(from: firstWeek)))\(PostHogQueries.and(scope.activeFilter)) GROUP BY u, week"
            first = "min(week) OVER (PARTITION BY u)"
        }
        // The cohort's week is `fw` inside: naming it `cohort` would let the output alias shadow it.
        return "SELECT toString(fw) AS cohort, intDiv(dateDiff('day', fw, week), 7) AS later, count() AS people FROM "
            + "(SELECT week, active, \(first) AS fw FROM (\(pairs))) "
            + "WHERE fw >= toDate(\(PostHogQueries.literal(clock.dayKey(firstWeek)))) AND week >= fw AND (week = fw OR active) "
            + "GROUP BY fw, later ORDER BY fw, later LIMIT 200"
    }

    /// `funnel`: people (person_id) by the week they first did the first step within `span`, and how many of them went
    /// on through each later step in order within `windowDays` (`windowFunnel`, which needs whole-second times).
    /// Later steps may come after the span, up to `windowDays` later or now. Event steps are what they name, wherever
    /// sent from, like the card's event numbers; a step with conditions counts only the sends that meet them.
    static func funnel(steps: [AskStep], span: AskSpan, windowDays: Int, mode: Int, clock: ProjectClock) -> String {
        let zone = PostHogQueries.literal(clock.timeZone.identifier)
        let entry = "\(sends(of: steps[0].event, steps[0].filters)) AND timestamp < \(PostHogQueries.at(span.end))"
        let conditions = [entry] + steps.dropFirst().map { sends(of: $0.event, $0.filters) }
        let until = min(span.end.addingTimeInterval(Double(windowDays) * 86_400), max(clock.now, span.end))
        let reached = (1...steps.count).map { "countIf(level >= \($0)) AS step\($0)" }
        let names = Array(Set(steps.map(\.event))).sorted().map(PostHogQueries.literal).joined(separator: ", ")
        return "SELECT toString(week) AS week, \(reached.joined(separator: ", ")) FROM "
            + "(SELECT person_id AS u, windowFunnel(\(windowDays * 86_400))(toDateTime(timestamp), \(conditions.joined(separator: ", "))) AS level, "
            + "toStartOfWeek(toTimeZone(minIf(timestamp, \(entry)), \(zone)), \(mode)) AS week FROM events "
            + "WHERE \(between("timestamp", span.start, until)) AND event IN (\(names)) GROUP BY u) "
            + "WHERE level >= 1 GROUP BY week ORDER BY week LIMIT 20"
    }

    /// `traffic_sources`: web sessions in `span` by where their first page view came from, with the people (visitors)
    /// and sessions of each; the total first (empty value, from ROLLUP), then the `windowTop` largest and one more row
    /// telling whether there are others. Web pages only (posthog-js), without local or test hosts and extensions, and
    /// without the project's surfaces: the marketing site's visitors are what this is about.
    static func traffic(_ breakdown: AskTrafficBreakdown, span: AskSpan) -> String {
        let property = switch breakdown {
        case .referringDomain: "properties.$referring_domain"
        case .utmSource: "properties.utm_source"
        case .country: "properties.$geoip_country_code"
        }
        let web = "\(PostHogQueries.lib) = 'web' AND NOT match(\(PostHogQueries.host), \(PostHogQueries.literal(PostHogQueries.testHost))) AND NOT (\(PostHogQueries.extensionCheck))"
        let session = "ifNull(\(present("properties.$session_id")), toString(person_id))"
        let sessions = "SELECT \(session) AS sid, argMin(\(named(property)), timestamp) AS source, argMin(person_id, timestamp) AS u FROM events "
            + "WHERE \(between("timestamp", span.start, span.end)) AND event = '$pageview' AND \(web) GROUP BY sid"
        return "SELECT source, uniqExact(u) AS visitors, count() AS sessions FROM (\(sessions)) "
            + "GROUP BY ROLLUP(source) ORDER BY source = '' DESC, visitors DESC, sessions DESC, source LIMIT \(windowTop + 2)"
    }
}
