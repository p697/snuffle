import Foundation
import Synchronization

/// Reads PostHog's dashboard JSON into tiles, and works out from them how the dashboard counts people.
public enum DashboardReading {
    // MARK: Tiles

    /// The tiles of a dashboard (`GET /api/projects/:id/dashboards/:id/`) in the order it lays them out: by row, then
    /// column, with tiles that have no layout last in the order PostHog lists them. Charts keep what PostHog last
    /// computed for them, read only when asked (`DashboardDetail.cachedResult`).
    public static func detail(_ json: JSONValue, ref: DashboardRef) -> DashboardDetail {
        guard case .array(let tiles)? = json["tiles"] else { return DashboardDetail(ref: ref, tiles: []) }
        var insights: [Int: JSONValue] = [:]
        let placed = tiles.enumerated().compactMap { index, tile -> (y: Int, x: Int, index: Int, tile: InsightTile)? in
            guard tile["deleted"] != .bool(true) else { return nil }
            let layout = tile["layouts"]?["sm"]
            let y = layout?["y"]?.int ?? Int.max
            let x = layout?["x"]?.int ?? 0
            if let insight = tile["insight"], case .object = insight {
                guard insight["deleted"] != .bool(true), let id = insight["id"]?.int else { return nil }
                let found = self.tile(insight, id: id, dashboard: ref)
                if found.canDraw { insights[id] = insight }
                return (y, x, index, found)
            }
            if let body = tile["text"]?["body"]?.string, let id = tile["id"]?.int {
                return (y, x, index, InsightTile(id: -id, name: "", kind: .text, text: body, query: nil, dashboard: ref))
            }
            return nil
        }
        let ordered = placed.sorted { ($0.y, $0.x, $0.index) < ($1.y, $1.x, $1.index) }.map(\.tile)
        return DashboardDetail(ref: ref, tiles: ordered, cache: .posthog(insights))
    }

    static func tile(_ insight: JSONValue, id: Int, dashboard: DashboardRef) -> InsightTile {
        let rawName = insight["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedName = insight["derived_name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false ? rawName : nil) ?? (derivedName?.isEmpty == false ? derivedName : nil) ?? "#\(id)"
        let rawDetail = insight["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = rawDetail?.isEmpty == false ? rawDetail : nil
        let tags: [String] = if case .array(let items)? = insight["tags"] { items.compactMap(\.string) } else { [] }
        let dashboards: [Int] = if case .array(let items)? = insight["dashboards"] { items.compactMap(\.int) } else { [] }
        let query = insight["query"]
        let wrapped = ["InsightVizNode", "DataVisualizationNode", "DataTableNode"].contains(query?["kind"]?.string ?? "")
        let source = wrapped ? query?["source"] : query
        let kind = InsightTile.Kind(query: source?["kind"]?.string)
        switch kind {
        case .table:
            let settings = query?["chartSettings"]
            return InsightTile(
                id: id, name: name, detail: detail, kind: .table, display: query?["display"]?.string, chartSettings: settings, query: source,
                dashboard: dashboard, tags: tags, dashboards: dashboards
            )
        case .trends, .stickiness:
            let filter = source?[kind == .trends ? "trendsFilter" : "stickinessFilter"]
            return InsightTile(id: id, name: name, detail: detail, kind: kind, display: filter?["display"]?.string, query: source, dashboard: dashboard, tags: tags, dashboards: dashboards)
        case .funnel:
            let viz = source?["funnelsFilter"]?["funnelVizType"]?.string ?? "steps"
            return InsightTile(id: id, name: name, detail: detail, kind: .funnel, display: viz, query: source, dashboard: dashboard, tags: tags, dashboards: dashboards)
        case .retention, .lifecycle, .paths:
            return InsightTile(id: id, name: name, detail: detail, kind: kind, query: source, dashboard: dashboard, tags: tags, dashboards: dashboards)
        case .text, .unsupported:
            return InsightTile(id: id, name: name, detail: detail, kind: .unsupported, query: nil, dashboard: dashboard, tags: tags, dashboards: dashboards)
        }
    }

    /// Saved insights returned by PostHog's search endpoint (`GET /api/projects/:id/insights/?search=…`), keeping any
    /// result PostHog already holds without computing anything.
    public static func searchHits(_ json: JSONValue) -> [InsightSearchHit] {
        guard case .array(let results)? = json["results"] else { return [] }
        return results.compactMap { insight -> InsightSearchHit? in
            guard insight["deleted"] != .bool(true), let id = insight["id"]?.int else { return nil }
            let tile = self.tile(insight, id: id, dashboard: DashboardRef(id: 0, name: ""))
            let cached = cachedResult(insight, for: tile)
            return InsightSearchHit(tile: tile, cachedResult: cached)
        }
    }

    /// The result PostHog keeps for a chart on its dashboard, read without computing anything; nil when it has none.
    static func cachedResult(_ insight: JSONValue, for tile: InsightTile) -> InsightResult? {
        guard tile.canDraw, let result = insight["result"], result != .null,
              let computed = insight["last_refresh"]?.string.flatMap(ISO8601.parse) else { return nil }
        // A table needs its columns to mean anything.
        if tile.kind == .table, insight["columns"] == nil || insight["columns"] == .null { return nil }
        return InsightResult.parse(insight, kind: tile.kind, at: computed)
    }

    /// The dashboards of a project (`GET /api/projects/:id/dashboards/`), pinned ones first.
    public static func summaries(_ json: JSONValue, primary: Int? = nil) -> [DashboardSummary] {
        guard case .array(let results)? = json["results"] else { return [] }
        return results.compactMap { item -> DashboardSummary? in
            guard item["deleted"] != .bool(true), let id = item["id"]?.int, let name = item["name"]?.string else { return nil }
            let tags: [String] = if case .array(let tags)? = item["tags"] { tags.compactMap(\.string) } else { [] }
            let rawDesc = item["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            let description = rawDesc?.isEmpty == false ? rawDesc : nil
            return DashboardSummary(
                id: id, name: name, description: description, pinned: item["pinned"] == .bool(true), primary: id == primary,
                generated: item["creation_mode"]?.string == "template", tags: tags,
                lastSeen: (item["last_viewed_at"]?.string ?? item["last_accessed_at"]?.string).flatMap(ISO8601.parse)
            )
        }
        .sorted { ($0.pinned ? 0 : 1, $0.name) < ($1.pinned ? 0 : 1, $1.name) }
    }

    // MARK: Counting

    /// How a dashboard counts people, read from its charts: the event that means using the product, the conditions
    /// its charts share, people or installations, the platform property and the first day.
    public struct Counting: Hashable, Sendable {
        public var activityEvent: String?
        public var conditions: [String]
        public var unit: PeopleUnit
        public var platformProperty: String?
        /// "yyyy-MM-dd": the earliest day the dashboard's totals count from.
        public var since: String?
        public var dashboard: DashboardRef
        /// The charts it was read from.
        public var sources: [String]

        /// Chosen on purpose: a custom activity event, or conditions. PostHog's own starter charts count `$pageview`
        /// with neither.
        public var isDeliberate: Bool {
            !conditions.isEmpty || (activityEvent.map { !$0.hasPrefix("$") } ?? false)
        }

        /// `settings` counting people this way. Website visitors are no longer left out by surface: the dashboard's
        /// conditions say who counts.
        public func applied(to settings: MetricSettings, timeZone: TimeZone) -> MetricSettings {
            var next = settings
            next.activityEvent = activityEvent
            next.conditions = conditions
            next.unit = unit
            next.platformProperty = platformProperty
            next.since = since.flatMap { Self.dayStart($0, in: timeZone) }
            next.dashboard = dashboard
            next.countEverySurface()
            return next
        }

        static func dayStart(_ key: String, in zone: TimeZone) -> Date? {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
    }

    /// People math in a trends series: unique people a day, week or month.
    static let peopleMath: Set<String> = ["dau", "weekly_active", "monthly_active", "unique_group"]

    /// Reads the counting from a dashboard's charts, or nil when none of them counts people.
    public static func counting(_ detail: DashboardDetail) -> Counting? {
        var events: [String: Int] = [:]
        var conditionSets: [[String]] = []
        var platforms: [String] = []
        var sources: [String] = []
        var installs = 0
        var persons = 0
        var since: [String] = []

        for tile in detail.tiles {
            guard let query = tile.query else { continue }
            switch tile.kind {
            case .trends:
                let series = seriesEvents(query)
                guard series.contains(where: { peopleMath.contains($0.math ?? "") }) else { continue }
                for item in series where peopleMath.contains(item.math ?? "") {
                    if let event = item.event { events[event, default: 0] += 1 }
                }
                conditionSets.append(conditions(query["properties"]))
                if let property = breakdownProperty(query) { platforms.append(property) }
                persons += 1
                sources.append(tile.name)
            case .table:
                guard let sql = query["query"]?.string, let people = HogQLScan(sql), people.countsPeople else { continue }
                for event in people.events { events[event, default: 0] += 1 }
                if people.countsInstalls { installs += 1 } else { persons += 1 }
                if let property = people.platformProperty { platforms.append(property) }
                if let day = people.since { since.append(day) }
                conditionSets.append(people.conditions)
                sources.append(tile.name)
            case .funnel, .retention, .lifecycle, .stickiness, .paths, .text, .unsupported:
                continue
            }
        }
        guard !sources.isEmpty else { return nil }
        // Conditions every people chart keeps to; charts read from structured filters win over ones parsed from SQL.
        let shared = conditionSets.filter { !$0.isEmpty }
        let common = shared.first.map { first in first.filter { condition in shared.allSatisfy { $0.contains(condition) } } } ?? []
        return Counting(
            activityEvent: activity(events),
            conditions: common,
            unit: installs > persons ? .install : .person,
            platformProperty: mostCommon(platforms),
            since: since.min(),
            dashboard: detail.ref,
            sources: sources
        )
    }

    /// The event most people charts count; one that sounds like opening the product wins a tie.
    static func activity(_ events: [String: Int]) -> String? {
        let opening = ["open", "launch", "screen", "pageview", "session", "active", "visit"]
        return events.max { a, b in
            let scoreA = a.value * 10 + (opening.contains { a.key.lowercased().contains($0) } ? 5 : 0)
            let scoreB = b.value * 10 + (opening.contains { b.key.lowercased().contains($0) } ? 5 : 0)
            return (scoreA, b.key) < (scoreB, a.key)
        }?.key
    }

    static func mostCommon(_ names: [String]) -> String? {
        Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    struct SeriesEvent { var event: String?; var math: String? }

    static func seriesEvents(_ query: JSONValue) -> [SeriesEvent] {
        guard case .array(let series)? = query["series"] else { return [] }
        return series.flatMap { node -> [SeriesEvent] in
            if case .array(let nodes)? = node["nodes"] {
                return nodes.map { SeriesEvent(event: $0["event"]?.string, math: node["math"]?.string ?? $0["math"]?.string) }
            }
            return [SeriesEvent(event: node["event"]?.string, math: node["math"]?.string)]
        }
    }

    /// The platform a people chart is broken down by. Only a property named like a platform counts: dashboards break
    /// people down by plenty else (version, screen, source), and none of those says which platform someone uses.
    static func breakdownProperty(_ query: JSONValue) -> String? {
        let filter = query["breakdownFilter"]
        let names: [String] = if case .array(let breakdowns)? = filter?["breakdowns"] {
            breakdowns.filter { $0["type"]?.string == "event" }.compactMap { $0["property"]?.string }
        } else if filter?["breakdown_type"]?.string == "event" {
            [filter?["breakdown"]?.string].compactMap { $0 }
        } else {
            []
        }
        return names.first(where: isPlatformProperty)
    }

    /// `$os`, or a property with "platform" in its name (`app_platform`, `client_platform`).
    static func isPlatformProperty(_ name: String) -> Bool {
        name == "$os" || name.lowercased().contains("platform")
    }

    // MARK: Property filters

    /// HogQL conditions from a query's `properties`: a list of filters or a group of them. The parts of an AND are
    /// conditions of their own, so each can be switched off; an OR stays one condition in brackets, since its parts
    /// only mean something together.
    static func conditions(_ properties: JSONValue?) -> [String] {
        guard let properties else { return [] }
        var found: [String] = []
        func add(_ condition: String) {
            for part in splitAnd(condition).map(HogQLScan.canonical) where !found.contains(part) { found.append(part) }
        }
        func walk(_ node: JSONValue) {
            switch node {
            case .array(let items):
                items.forEach(walk)
            case .object:
                if node["type"]?.string == "AND", let values = node["values"] {
                    walk(values)
                } else if let condition = expression(node) {
                    add(condition)
                }
            default:
                break
            }
        }
        walk(properties)
        return found
    }

    /// A filter or a group of them as one HogQL expression; nil when nothing in it has a plain condition.
    static func expression(_ node: JSONValue) -> String? {
        guard let type = node["type"]?.string, type == "AND" || type == "OR", case .array(let values)? = node["values"] else {
            return condition(node)
        }
        let parts = values.compactMap(expression)
        // A part that cannot be written would change what an OR keeps: leave the whole group out.
        guard !parts.isEmpty, type == "AND" || parts.count == values.count else { return nil }
        return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: type == "AND" ? " AND " : " OR ") + ")"
    }

    /// One property filter as a HogQL condition; nil for kinds that have no plain condition (cohorts, elements).
    static func condition(_ filter: JSONValue) -> String? {
        let type = filter["type"]?.string
        if type == "hogql" { return filter["key"]?.string }
        guard let key = filter["key"]?.string, type == "event" || type == "person" else { return nil }
        let field = (type == "person" ? "person." : "") + PostHogQueries.property(key)
        let values: [JSONValue] = if case .array(let list)? = filter["value"] { list } else { filter["value"].map { [$0] } ?? [] }
        let literals = values.compactMap(literal)
        let list = literals.joined(separator: ", ")
        switch filter["operator"]?.string ?? "exact" {
        case "exact":
            guard !literals.isEmpty else { return nil }
            return literals.count == 1 ? "\(field) = \(literals[0])" : "\(field) IN (\(list))"
        case "is_not":
            guard !literals.isEmpty else { return nil }
            return literals.count == 1 ? "ifNull(\(field) != \(literals[0]), 1)" : "ifNull(\(field) NOT IN (\(list)), 1)"
        case "icontains":
            return values.first?.string.map { "toString(\(field)) ILIKE \(PostHogQueries.literal("%\($0)%"))" }
        case "not_icontains":
            return values.first?.string.map { "ifNull(toString(\(field)) NOT ILIKE \(PostHogQueries.literal("%\($0)%")), 1)" }
        case "regex":
            return values.first?.string.map { "match(toString(\(field)), \(PostHogQueries.literal($0)))" }
        case "not_regex":
            return values.first?.string.map { "ifNull(NOT match(toString(\(field)), \(PostHogQueries.literal($0))), 1)" }
        case "gt", "gte", "lt", "lte":
            let symbol = ["gt": ">", "gte": ">=", "lt": "<", "lte": "<="][filter["operator"]?.string ?? ""]!
            return values.first?.double.map { "toFloat(\(field)) \(symbol) \(Format.plain($0))" }
        case "is_set":
            return "isNotNull(\(field))"
        case "is_not_set":
            return "isNull(\(field))"
        default:
            return nil
        }
    }

    static func literal(_ value: JSONValue) -> String? {
        switch value {
        case .string(let text): PostHogQueries.literal(text)
        case .number(let number): Format.plain(number)
        case .bool(let flag): flag ? "true" : "false"
        default: nil
        }
    }

    /// Splits `a AND b AND c` at the top level (outside brackets and quotes), so each part can be switched on and off.
    public static func splitAnd(_ condition: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        var index = condition.startIndex
        while index < condition.endIndex {
            let character = condition[index]
            if let open = quote {
                current.append(character)
                if character == "\\", condition.index(after: index) < condition.endIndex {
                    index = condition.index(after: index)
                    current.append(condition[index])
                } else if character == open {
                    quote = nil
                }
            } else if character == "'" || character == "\"" || character == "`" {
                quote = character
                current.append(character)
            } else if character == "(" {
                depth += 1
                current.append(character)
            } else if character == ")" {
                depth -= 1
                current.append(character)
            } else if depth == 0, condition[index...].uppercased().hasPrefix(" AND "), !current.uppercased().contains("BETWEEN") {
                parts.append(current)
                current = ""
                index = condition.index(index, offsetBy: 5)
                continue
            } else {
                current.append(character)
            }
            index = condition.index(after: index)
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

/// What a dashboard's HogQL says about counting people, found by reading its text.
struct HogQLScan {
    var countsPeople: Bool
    var countsInstalls: Bool
    var events: [String]
    var conditions: [String]
    var platformProperty: String?
    var since: String?

    init?(_ sql: String) {
        let flat = sql.replacingOccurrences(of: "\n", with: " ")
        countsInstalls = flat.range(of: #"uniq(Exact)?(If)?\(\s*distinct_id"#, options: .regularExpression) != nil
            || flat.range(of: #"GROUP BY\s+distinct_id"#, options: [.regularExpression, .caseInsensitive]) != nil
        let countsPersons = flat.range(of: #"uniq(Exact)?(If)?\(\s*person_id"#, options: .regularExpression) != nil
        countsPeople = countsInstalls || countsPersons
        guard countsPeople else { return nil }
        events = Self.matches(#"event\s*=\s*'([^']+)'"#, in: flat)
        conditions = Self.groups(Self.simpleCondition, in: flat)
            .map(Self.canonical(parts:))
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        platformProperty = Self.matches(#"properties\.([A-Za-z_$]*platform[\w$]*)"#, in: flat).first
        since = Self.matches(#"timestamp\s*>=\s*toDateTime\('(\d{4}-\d{2}-\d{2})"#, in: flat).min()
    }

    /// `properties.name` compared with a literal or a list of them: the name, the operator and the value.
    static let simpleCondition = #"properties\.([A-Za-z_$][\w$]*)\s*(=|!=|NOT\s+IN|IN)\s*('[^']*'|\([^)]*\)|-?\d+(?:\.\d+)?)"#

    /// A simple condition written the way filters from a chart's settings are (`DashboardReading.condition`), so the
    /// same condition typed in SQL and picked in a chart's filters counts as one when the dashboard's shared conditions
    /// are found. Anything else is kept as written.
    static func canonical(_ condition: String) -> String {
        groups("^\\s*\(simpleCondition)\\s*$", in: condition).first.map(canonical(parts:)) ?? condition
    }

    static func canonical(parts: [String]) -> String {
        var op = parts[1].uppercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var value = parts[2]
        if value.hasPrefix("(") {
            let items = listItems(String(value.dropFirst().dropLast()))
            if items.count == 1, op == "IN" {
                op = "="
                value = items[0]
            } else {
                value = "(" + items.joined(separator: ", ") + ")"
            }
        }
        return "\(PostHogQueries.property(parts[0])) \(op) \(value)"
    }

    /// The items of a SQL list, split at commas outside quotes.
    static func listItems(_ list: String) -> [String] {
        var items: [String] = []
        var current = ""
        var quoted = false
        for character in list {
            if character == "'" { quoted.toggle() }
            if character == ",", !quoted {
                items.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        items.append(current)
        return items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        groups(pattern, in: text).map { $0[0] }
    }

    private static let regexCache = Mutex<[String: NSRegularExpression]>([:])

    /// Every match's capture groups, in order.
    static func groups(_ pattern: String, in text: String) -> [[String]] {
        let regex: NSRegularExpression? = regexCache.withLock { cache in
            if let hit = cache[pattern] { return hit }
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
            cache[pattern] = compiled
            return compiled
        }
        guard let regex else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            let found = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
            return found.count == match.numberOfRanges - 1 ? found : nil
        }
    }
}
