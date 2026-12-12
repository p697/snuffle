import Foundation

/// HogQL for 问问's PostHog tools, counted the way the project's card counts (`PeopleScope`, `PostHogQueries`). These
/// run on the person's own PostHog bill, so each reads only its time range, caps what it returns, and makes one query
/// per tool call; first-seen people look back no further than the card's own first-seen numbers.
public enum AskQueries {
    /// Unmatched events in a grouped query, or the tail of an additive breakdown.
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

        var plain: String {
            if function == "sum", let argument { return PostHogQueries.checkedSum(argument) }
            return "\(function)(\(argument ?? ""))"
        }

        /// The same aggregate over the rows where `condition` holds.
        func when(_ condition: String) -> String {
            if function == "sum", let argument { return PostHogQueries.checkedSum(argument, during: condition) }
            return argument.map { "\(function)If(\($0), \(condition))" } ?? "\(function)If(\(condition))"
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
        var groups: [AskGroup] = []
        var groupsOnly = false
        var order: AskWindowOrder = .current
        var isAdditive = false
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
        // A custom property with the same text as a reserved sender selector cannot override the actual OS.
        let fallback = platform.hasPrefix("app:") ? "''" : scope.platform
        return "if(\(PostHogQueries.condition(.app(library: nil, systems: systems))), \(PostHogQueries.literal(platform)), \(fallback))"
    }

    /// The systems `platform` names when it is "ios" or "android" and the project's surfaces have no platform by that
    /// name; nil otherwise.
    static func systems(_ platform: String, settings: MetricSettings) -> [String]? {
        if platform == "app:mobile" { return ["iOS", "iPadOS", "Android"] }
        if platform == "app:ios" { return ["iOS", "iPadOS"] }
        if platform == "app:android" { return ["Android"] }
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
        var scan = aggregate(measure, settings: settings)
        scan?.groups = measure.groups
        scan?.groupsOnly = measure.groupsOnly
        scan?.order = measure.order
        scan?.isAdditive = measure.isAdditive
        return scan
    }

    private static func aggregate(_ measure: AskMeasure, settings: MetricSettings) -> Scan? {
        let scope = PeopleScope(settings)
        switch measure.metric {
        case .activeUsers:
            return Scan(value: Aggregate(function: "uniqExact", argument: scope.unit), filter: scope.activeFilter)
        case .newUsers:
            switch settings.newUsers {
            case .event(let name):
                return Scan(value: Aggregate(function: "uniqExact", argument: "person_id"), filter: sends(of: name, measure.filters), property: measure.property)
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
        let dimension = dimension(breakdown, scope: scope, property: scan.property).map { AskGroup.expression($0, groups: scan.groups) }
        let expression = platform.map { platformExpression(settings, asked: $0) }
        func selected(_ column: String?) -> String? {
            guard scan.groupsOnly, let column else { return nil }
            let labels = scan.groups.map { PostHogQueries.literal($0.label) }.joined(separator: ", ")
            return "\(column) IN (\(labels))"
        }
        if let people = scan.firstSeen {
            // Filter the original first event after the lookback. Upgrading to a selected version never
            // makes a returning person new again.
            let table = firstUse(people, from: start, until: end, dimension: dimension, platform: expression)
            let filter = [platform.map { "p = \(PostHogQueries.literal($0))" }, selected("dim")].compactMap { $0 }
            return (table, "first", filter.isEmpty ? nil : filter.joined(separator: " AND "), dimension == nil ? nil : "dim")
        }
        let onPlatform = platform.map { "\(named(platformExpression(settings, asked: $0))) = \(PostHogQueries.literal($0))" }
        let filter = [scan.filter, onPlatform, selected(dimension)].compactMap { $0 }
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
    /// whole span, the rest combined only for additive measures). The total is read in the same scan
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
        // At most five explicit groups plus missing, unmatched and the independent total. No post-count folding.
        if !scan.groups.isEmpty {
            return "SELECT day, b, value FROM (\(grouped)) WHERE day != '' ORDER BY day, b LIMIT \(AskSpan.maxDays * (scan.groups.count + 3))"
        }
        // Values ranked by their sum over the span; rolled-up rows (empty value) last.
        let ranked = "SELECT day, b, value, dense_rank() OVER (ORDER BY b = '', total DESC, b) AS position FROM "
            + "(SELECT day, b, value, sum(value) OVER (PARTITION BY b) AS total FROM (\(grouped)) WHERE day != '')"
        let limit = (AskSpan.maxDays + 1) * (dailyTop + 2)
        if !scan.isAdditive {
            // A ninth distinct value signals truncation. Adding up that tail would double-count people.
            return "SELECT day, b, value FROM (\(ranked)) WHERE b = '' OR position <= \(dailyTop + 1) ORDER BY day, b LIMIT \(limit)"
        }
        let folded = "if(b = '' OR position <= \(dailyTop), b, \(PostHogQueries.literal(other)))"
        let total = scan.value.function == "sum" ? PostHogQueries.checkedSum("value") : "sum(value)"
        return "SELECT day, \(folded) AS v, \(total) AS value FROM (\(ranked)) GROUP BY day, v ORDER BY day, v "
            + "LIMIT \(limit)"
    }

    /// `metric_window`: the count over `pair.current` and over `pair.previous` in one scan; with a breakdown, the
    /// total first (empty value, from ROLLUP) and the `windowTop` values with most in the current window, one more
    /// row telling whether there are others.
    static func window(_ scan: Scan, settings: MetricSettings, pair: AskWindowPair, breakdown: AskBreakdown, platform: String?, includeEventCounts: Bool = false) -> String {
        let start = min(pair.previous.start, pair.current.start)
        let end = max(pair.previous.end, pair.current.end)
        let read = source(scan, settings: settings, breakdown: breakdown, platform: platform, start: start, end: end)
        let value = scan.firstSeen == nil ? scan.value : Aggregate(function: "count", argument: nil)
        let current = between(read.time, pair.current.start, pair.current.end)
        let previous = between(read.time, pair.previous.start, pair.previous.end)
        var columns = ["\(value.when(current)) AS current", "\(value.when(previous)) AS previous"]
        if includeEventCounts { columns += ["countIf(\(current)) AS current_events", "countIf(\(previous)) AS previous_events"] }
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
            + "GROUP BY ROLLUP(b) ORDER BY b = '' DESC, \(scan.order.sql) LIMIT \(windowTop + 2)"
    }

    /// The days after someone's first day that `retention` by day reads: each of the first two weeks, then day 30.
    public static let retentionDays = Array(0...14) + [30]

    /// A platform is a property of the particular send, not of the person across all steps.
    private static func scoped(_ filter: String, platform: String?, settings: MetricSettings) -> String {
        guard let platform else { return filter }
        if let systems = systems(platform, settings: settings) {
            return "(\(filter)) AND (\(PostHogQueries.condition(.app(library: nil, systems: systems))))"
        }
        return "(\(filter)) AND \(named(platformExpression(settings, asked: platform))) = \(PostHogQueries.literal(platform))"
    }

    /// One bounded event scan for first matching entry and distinct return dates per person.
    /// The lookback excludes repeat entrants. The entry end never cuts off later returns.
    static func retention(settings: MetricSettings, span: AskSpan, mode: Int, clock: ProjectClock,
                          arguments: RetentionTool.Arguments) -> String {
        let entryScope = PeopleScope(counting(settings, platform: arguments.entrySurface))
        let returnScope = PeopleScope(counting(settings, platform: arguments.returnSurface))
        let zone = PostHogQueries.literal(clock.timeZone.identifier)
        let day = "toDate(toTimeZone(timestamp, \(zone)))"
        let event = arguments.entryEvent(settings)
        let entry = scoped(event.map { sends(of: $0, arguments.startFilters) } ?? entryScope.activeFilter ?? "1",
                           platform: arguments.entrySurface, settings: settings)
        let activity = arguments.returning.map { sends(of: $0, arguments.returnFilters) }
            ?? ([returnScope.activeFilter ?? "1"] + arguments.returnFilters.map(condition)).joined(separator: " AND ")
        let back = scoped(activity, platform: arguments.returnSurface, settings: settings)
        let unit = event == nil ? entryScope.unit : "person_id"
        let from = entryScope.lookback(from: span.start)
        let since = "timestamp >= \(PostHogQueries.at(span.start))"
        let followDays = arguments.byDay ? retentionDays.last! : 7 * arguments.weeks - 1
        let until = min(clock.now, span.last.adding(days: followDays + 1, in: clock.timeZone).start(in: clock.timeZone))
        let conditions = ["timestamp >= \(PostHogQueries.at(from))", "timestamp < \(PostHogQueries.at(until))",
                          "((\(entry)) OR ((\(back)) AND \(since)))"]
        let people = "SELECT \(unit) AS u, minIf(\(day), \(entry)) AS d0, groupUniqArrayIf(\(day), \(back) AND \(since)) AS days FROM events "
            + "WHERE \(conditions.joined(separator: " AND ")) GROUP BY u HAVING d0 >= toDate(\(PostHogQueries.literal(span.first.description))) "
            + "AND d0 <= toDate(\(PostHogQueries.literal(span.last.description))) AND countIf(\(entry)) > 0"
        if arguments.byDay {
            let today = "toDate(\(PostHogQueries.literal(clock.dayKey(clock.todayStart))))"
            let days = retentionDays.map(String.init).joined(separator: ", ")
            return "SELECT toString(toStartOfWeek(d0, \(mode))) AS cohort, k, countIf(k = 0 OR addDays(d0, k) < \(today)) AS eligible, "
                + "countIf(k > 0 AND addDays(d0, k) < \(today) AND has(days, addDays(d0, k))) AS back FROM (\(people)) "
                + "ARRAY JOIN [\(days)] AS k GROUP BY cohort, k ORDER BY cohort, k LIMIT \(15 * retentionDays.count)"
        }
        // Each person's weeks after their own (0 always, for the cohort itself), from the days they came back.
        let laters = "arrayConcat([0], arrayFilter(l -> l > 0, arrayDistinct(arrayMap(x -> intDiv(dateDiff('day', w0, toStartOfWeek(x, \(mode))), 7), "
            + "arrayFilter(x -> x >= d0, days)))))"
        return "SELECT toString(w0) AS cohort, later, count() AS people FROM "
            + "(SELECT toStartOfWeek(d0, \(mode)) AS w0, \(laters) AS laters FROM (\(people))) "
            + "ARRAY JOIN laters AS later WHERE later < \(arguments.weeks) GROUP BY w0, later ORDER BY w0, later LIMIT 200"
    }

    /// `engagement`: over the whole days of `span`, per platform (as the card names each event's) and in total
    /// (`total` 1): person-days, people, sessions, and each person-day's minutes, the first to last event of each
    /// session that started that day added up: mean, median, 90th percentile and days under a minute. Only events
    /// with a session count; with an activity event, a session's minutes run over all its events but only days it was
    /// sent on count. One scan: each person-day's sessions go to its platform and to the total.
    static func engagement(settings: MetricSettings, span: AskSpan, platform: String?, clock: ProjectClock) -> String {
        let settings = counting(settings, platform: platform)
        let scope = PeopleScope(settings)
        let expression = named(platform.map { platformExpression(settings, asked: $0) } ?? scope.platform)
        let session = present("properties.$session_id")
        var conditions = [between("timestamp", span.start, span.end), "\(session) IS NOT NULL"] + [scope.filter].compactMap { $0 }
        if let platform { conditions.append("\(expression) = \(PostHogQueries.literal(platform))") }
        let counted = scope.activity.map { ", max(\($0)) AS counted" } ?? ""
        let sessions = "SELECT \(expression) AS p, \(scope.unit) AS u, toDate(toTimeZone(min(timestamp), \(PostHogQueries.literal(clock.timeZone.identifier)))) AS d, "
            + "dateDiff('second', min(timestamp), max(timestamp)) AS seconds\(counted) FROM events WHERE \(conditions.joined(separator: " AND ")) GROUP BY p, u, \(session)"
        let (part, both) = platform == nil ? ("if(total = 1, '', p) AS q, total", " ARRAY JOIN [0, 1] AS total") : ("p AS q, 0 AS total", "")
        let active = scope.activity == nil ? "" : " HAVING max(counted) = 1"
        let days = "SELECT \(part), u, d, sum(seconds) / 60 AS minutes, count() AS n FROM (\(sessions))\(both) GROUP BY q, total, u, d\(active)"
        return "SELECT q, total, count() AS personDays, uniqExact(u) AS people, sum(n) AS sessions, avg(minutes) AS mean, quantile(0.5)(minutes) AS median, "
            + "quantile(0.9)(minutes) AS p90, countIf(minutes < 1) AS short FROM (\(days)) GROUP BY q, total ORDER BY total DESC, people DESC LIMIT 30"
    }

    /// `funnel`: people (person_id) by the week they first did the first step within `span`, and how many of them went
    /// on through each later step in order within `windowDays` (`windowFunnel`, which needs whole-second times).
    /// Only entry is limited to the span unless `throughEnd` caps every step at the same local midnight.
    static func funnel(steps: [AskStep], span: AskSpan, windowDays: Int, mode: Int, clock: ProjectClock,
                       settings: MetricSettings, throughEnd: Bool = false) -> String {
        let zone = PostHogQueries.literal(clock.timeZone.identifier)
        func condition(_ step: AskStep) -> String {
            scoped(sends(of: step.event, step.filters), platform: step.platform, settings: settings)
        }
        let entry = "\(condition(steps[0])) AND timestamp < \(PostHogQueries.at(span.end))"
        let conditions = [entry] + steps.dropFirst().map(condition)
        let until = min(throughEnd ? span.end : span.end.addingTimeInterval(Double(windowDays) * 86_400), clock.now)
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
