import Foundation

/// A dashboard in a PostHog project, as listed for picking.
public struct DashboardSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var description: String?
    public var pinned: Bool
    /// The project's home dashboard.
    public var primary: Bool
    /// Made by PostHog, e.g. one per feature flag.
    public var generated: Bool
    public var tags: [String]
    /// When the person last opened it in PostHog, else when anyone on the team did.
    public var lastSeen: Date?

    public init(id: Int, name: String, description: String? = nil, pinned: Bool = false, primary: Bool = false, generated: Bool = false, tags: [String] = [], lastSeen: Date? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.pinned = pinned
        self.primary = primary
        self.generated = generated
        self.tags = tags
        self.lastSeen = lastSeen
    }

    public var ref: DashboardRef { DashboardRef(id: id, name: name) }
}

/// One tile on a PostHog dashboard: a chart with the query it was saved with, or a text card. Snuffle runs a chart's
/// query as it is (the dashboard's own filters already folded in by PostHog), so the numbers are the dashboard's own.
public struct InsightTile: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// A HogQL query: columns and rows, drawn as a table or by its chart settings.
        case table
        /// A trends query: one series per event or breakdown value.
        case trends
        /// Steps and how many people reached each.
        case funnel
        /// Cohorts and how many of them came back each period.
        case retention
        /// New, returning, resurrecting and dormant people per period.
        case lifecycle
        /// People by how many periods they were active in.
        case stickiness
        /// What people did one after another.
        case paths
        /// A text card: notes, often a section heading. Never run.
        case text
        /// Anything else: opened in PostHog instead.
        case unsupported

        /// The kind of a PostHog query node (`TrendsQuery`, `FunnelsQuery`, `HogQLQuery`, …).
        public init(query kind: String?) {
            self = switch kind {
            case "TrendsQuery": .trends
            case "FunnelsQuery": .funnel
            case "RetentionQuery": .retention
            case "LifecycleQuery": .lifecycle
            case "StickinessQuery": .stickiness
            case "PathsQuery": .paths
            case "HogQLQuery": .table
            default: .unsupported
            }
        }
    }

    /// The insight's id; a text card, which has none, takes its dashboard tile's id negated so the two never meet.
    public var id: Int
    public var name: String
    public var detail: String?
    public var kind: Kind
    /// PostHog's display: `BoldNumber`, `ActionsLineGraph`, `ActionsBar`, `ActionsStackedBar`, `ActionsPie`, … For a
    /// funnel, its `funnelVizType`: `steps`, `trends` or `time_to_convert`.
    public var display: String?
    /// A HogQL chart's settings as PostHog saved them (`chartSettings`: axes, labels, number formats, a column to
    /// split series by, stacking to 100%).
    public var chartSettings: JSONValue?
    /// A text card's Markdown.
    public var text: String?
    /// What to post to PostHog's query API; nil when the insight has no query Snuffle can run.
    public var query: JSONValue?
    public var dashboard: DashboardRef
    public var tags: [String]
    /// Every PostHog dashboard id this insight sits on, when PostHog returned them.
    public var dashboards: [Int]

    public init(
        id: Int, name: String, detail: String? = nil, kind: Kind, display: String? = nil,
        chartSettings: JSONValue? = nil, text: String? = nil, query: JSONValue?, dashboard: DashboardRef,
        tags: [String] = [], dashboards: [Int] = []
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.kind = kind
        self.display = display
        self.chartSettings = chartSettings
        self.text = text
        self.query = query
        self.dashboard = dashboard
        self.tags = tags
        self.dashboards = dashboards
    }

    enum CodingKeys: String, CodingKey {
        case id, name, detail, kind, display, chartSettings, text, query, dashboard, tags, dashboards
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        kind = try container.decode(Kind.self, forKey: .kind)
        display = try container.decodeIfPresent(String.self, forKey: .display)
        chartSettings = try container.decodeIfPresent(JSONValue.self, forKey: .chartSettings)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        query = try container.decodeIfPresent(JSONValue.self, forKey: .query)
        dashboard = try container.decode(DashboardRef.self, forKey: .dashboard)
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        dashboards = try container.decodeIfPresent([Int].self, forKey: .dashboards) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(detail, forKey: .detail)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(display, forKey: .display)
        try container.encodeIfPresent(chartSettings, forKey: .chartSettings)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(query, forKey: .query)
        try container.encode(dashboard, forKey: .dashboard)
        if !tags.isEmpty { try container.encode(tags, forKey: .tags) }
        if !dashboards.isEmpty { try container.encode(dashboards, forKey: .dashboards) }
    }

    /// A chart Snuffle can run and draw. Text cards draw from `text` and are never run.
    public var canDraw: Bool { kind != .unsupported && kind != .text && query != nil }

    /// The insight's page in PostHog.
    public func url(host: URL, projectId: Int) -> URL {
        host.appending(path: "project/\(projectId)/insights/\(id)")
    }
}

/// A dashboard with its tiles (charts and text cards), in the order the dashboard lays them out.
public struct DashboardDetail: Hashable, Sendable {
    /// What PostHog last computed for the charts, kept as it came: only a chart asked about is read.
    enum Cache: Hashable, Sendable {
        /// The dashboard's insights by chart id, as PostHog returned them.
        case posthog([Int: JSONValue])
        /// The demo's charts, worked out when asked as if computed at `at`.
        case demo(board: ProjectBoard, snapshot: ProjectSnapshot?, at: Date)
    }

    public var ref: DashboardRef
    public var tiles: [InsightTile]
    var cache: Cache

    public init(ref: DashboardRef, tiles: [InsightTile]) {
        self.init(ref: ref, tiles: tiles, cache: .posthog([:]))
    }

    init(ref: DashboardRef, tiles: [InsightTile], cache: Cache) {
        self.ref = ref
        self.tiles = tiles
        self.cache = cache
    }

    /// The result PostHog last computed for a chart, when it still has one; `InsightResult.fetchedAt` says when.
    /// Reading it computes nothing, so a viewer can show it at once and run only the charts without one. It is read
    /// on every call: keep what is shown.
    public func cachedResult(for tile: InsightTile) -> InsightResult? {
        guard tile.canDraw else { return nil }
        switch cache {
        case .posthog(let insights):
            return insights[tile.id].flatMap { DashboardReading.cachedResult($0, for: tile) }
        case .demo(let board, let snapshot, let at):
            return DemoDashboards.result(tile, board: board, snapshot: snapshot, now: at)
        }
    }
}

/// What running an insight returned, kept in a form that draws without the original JSON.
public struct InsightResult: Codable, Hashable, Sendable {
    public struct Series: Codable, Hashable, Sendable {
        public var label: String
        /// Which of the chart's series this is, the same for its period before: the event's place in the query and
        /// the breakdown value. Labels can repeat (one event counted two ways), so they cannot pair a series with its
        /// period before.
        public var key: String
        /// The x-axis labels: days ("2026-11-26", "2026-11-26 13:00:00"), or how many periods for stickiness.
        public var labels: [String]
        public var values: [Double]
        /// PostHog's own total for the series (unique people over the range for people math), when it gives one.
        public var total: Double?
        /// The comparison period of a "vs previous" chart.
        public var isPrevious: Bool
        /// A lifecycle series: `new`, `returning`, `resurrecting` or `dormant`.
        public var status: String?

        /// `key` defaults to the label.
        public init(
            label: String, key: String? = nil, labels: [String] = [], values: [Double] = [], total: Double? = nil, isPrevious: Bool = false,
            status: String? = nil
        ) {
            self.label = label
            self.key = key ?? label
            self.labels = labels
            self.values = values
            self.total = total
            self.isPrevious = isPrevious
            self.status = status
        }

        /// The series as one number: PostHog's total, else its values added up.
        public var number: Double { total ?? values.reduce(0, +) }
    }

    /// One step of a funnel: how many people reached it.
    public struct FunnelStep: Codable, Hashable, Sendable {
        public var name: String
        public var count: Double
        /// How long people took from the step before, at the median.
        public var medianSeconds: Double?
        /// The breakdown value these people share, when the funnel is broken down.
        public var breakdown: String?

        public init(name: String, count: Double, medianSeconds: Double? = nil, breakdown: String? = nil) {
            self.name = name
            self.count = count
            self.medianSeconds = medianSeconds
            self.breakdown = breakdown
        }
    }

    /// People who started in one period, and how many of them came back in each period after (the first is all).
    public struct Cohort: Codable, Hashable, Sendable {
        /// When the period started on the project's clock, read as UTC like every PostHog label.
        public var date: Date?
        /// How far the project's clock was ahead of UTC then, from the zone PostHog writes the date with.
        public var utcOffset: TimeInterval
        public var counts: [Double]
        public var breakdown: String?

        public init(date: Date?, utcOffset: TimeInterval = 0, counts: [Double], breakdown: String? = nil) {
            self.date = date
            self.utcOffset = utcOffset
            self.counts = counts
            self.breakdown = breakdown
        }
    }

    /// People who went from one step of a path to the next. Steps are numbered: "1_/home" → "2_/pricing".
    public struct PathLink: Codable, Hashable, Sendable {
        public var source: String
        public var target: String
        public var value: Double

        public init(source: String, target: String, value: Double) {
            self.source = source
            self.target = target
            self.value = value
        }
    }

    public var columns: [String]
    public var rows: [[JSONValue]]
    public var series: [Series]
    /// A funnel's steps: one list without a breakdown, one per breakdown value with one.
    public var funnels: [[FunnelStep]]
    public var cohorts: [Cohort]
    public var links: [PathLink]
    /// When PostHog computed it (its cache time), or when it was read when PostHog does not say.
    public var fetchedAt: Date

    public init(
        columns: [String] = [], rows: [[JSONValue]] = [], series: [Series] = [], funnels: [[FunnelStep]] = [],
        cohorts: [Cohort] = [], links: [PathLink] = [], fetchedAt: Date
    ) {
        self.columns = columns
        self.rows = rows
        self.series = series
        self.funnels = funnels
        self.cohorts = cohorts
        self.links = links
        self.fetchedAt = fetchedAt
    }

    /// PostHog's names for the breakdown values it groups as the rest, and for events without the property.
    static let otherBreakdown = "$$_posthog_breakdown_other_$$"
    static let nullBreakdown = "$$_posthog_breakdown_null_$$"

    /// Reads a chart's result: the query API's answer (`results`, and `columns` for HogQL) or an insight as a
    /// dashboard returns it (`result` and `columns`), with `last_refresh` when PostHog says when it was computed.
    public static func parse(_ json: JSONValue, kind: InsightTile.Kind, at date: Date) -> InsightResult {
        var result = InsightResult(fetchedAt: json["last_refresh"]?.string.flatMap(ISO8601.parse) ?? date)
        let results = json["results"] ?? json["result"]
        switch kind {
        case .table:
            guard case .array(let rows)? = results, case .array(let columns)? = json["columns"] else { break }
            result.columns = columns.map { $0.string ?? "" }
            result.rows = rows.compactMap { row in
                if case .array(let cells) = row { return cells }
                return nil
            }
        case .funnel:
            switch results {
            case .array(let items) where items.first.map(isArray) ?? false:
                result.funnels = items.compactMap { item in
                    if case .array(let steps) = item { return steps.compactMap(funnelStep) }
                    return nil
                }
            case .array(let items) where items.first?["data"] != nil:
                // Conversion over time: a series of percentages.
                result.series = series(items)
            case .array(let items):
                result.funnels = [items.compactMap(funnelStep)]
            case .object:
                // Time to convert: bins of [seconds, people].
                guard case .array(let bins)? = results?["bins"] else { break }
                let pairs = bins.compactMap { bin -> (Double, Double)? in
                    guard case .array(let pair) = bin, pair.count == 2, let seconds = pair[0].double, let people = pair[1].double else { return nil }
                    return (seconds, people)
                }
                result.series = [Series(label: "", labels: pairs.map { Format.plain($0.0) }, values: pairs.map(\.1))]
            default:
                break
            }
        case .retention:
            guard case .array(let items)? = results else { break }
            result.cohorts = items.compactMap { item in
                guard case .array(let values)? = item["values"] else { return nil }
                // "2026-11-01T00:00:00+08:00": the 1st on the project's clock, whatever the phone's zone.
                let text = item["date"]?.string
                let date = text.flatMap(day)
                let instant = text.flatMap(ISO8601.parse)
                let offset = if let date, let instant { date.timeIntervalSince(instant) } else { 0.0 }
                return Cohort(date: date, utcOffset: offset, counts: values.map { $0["count"]?.double ?? 0 }, breakdown: breakdown(item["breakdown_value"]))
            }
        case .paths:
            guard case .array(let items)? = results else { break }
            result.links = items.compactMap { item in
                guard let source = item["source"]?.string, let target = item["target"]?.string, let value = item["value"]?.double else { return nil }
                return PathLink(source: source, target: target, value: value)
            }
        case .trends, .lifecycle, .stickiness:
            guard case .array(let items)? = results else { break }
            result.series = series(items)
        case .text, .unsupported:
            break
        }
        return result
    }

    private static func isArray(_ value: JSONValue) -> Bool {
        if case .array = value { return true }
        return false
    }

    /// Trends-like series. A series broken down is named by its breakdown value, with the event's name in front when
    /// the chart counts more than one event.
    private static func series(_ items: [JSONValue]) -> [Series] {
        let objects = items.filter { if case .object = $0 { true } else { false } }
        let several = Set(objects.compactMap(order)).count > 1
        // Without an order, a series' place among the current (or previous) ones pairs it: PostHog lists both alike.
        var places: [Bool: Int] = [:]
        return objects.map { item in
            let name = item["custom_name"]?.string ?? item["action"]?["custom_name"]?.string ?? item["label"]?.string ?? ""
            let value = breakdown(item["breakdown_value"])
            let label: String = if let value {
                several ? name + " · " + value : value
            } else {
                name
            }
            let isPrevious = item["compare_label"]?.string == "previous"
            let place = places[isPrevious, default: 0]
            places[isPrevious] = place + 1
            let values: [Double] = if case .array(let data)? = item["data"] { data.map { $0.double ?? 0 } } else { [] }
            // Days ("2026-11-26", or how many days for stickiness) draw better than PostHog's English labels.
            let labels: [String] = if case .array(let days)? = item["days"], !days.isEmpty {
                days.compactMap(\.string)
            } else if case .array(let names)? = item["labels"] {
                names.compactMap(\.string)
            } else {
                []
            }
            let total = item["aggregated_value"]?.double ?? (values.isEmpty ? item["count"]?.double : nil)
            return Series(
                label: label, key: "\(order(item) ?? place)|\(value ?? "")", labels: labels, values: values, total: total, isPrevious: isPrevious,
                status: item["status"]?.string
            )
        }
    }

    /// A series' event's place in the query.
    private static func order(_ item: JSONValue) -> Int? {
        item["action"]?["order"]?.int ?? item["order"]?.int
    }

    private static func funnelStep(_ item: JSONValue) -> FunnelStep? {
        guard case .object = item, let count = item["count"]?.double else { return nil }
        let name = item["custom_name"]?.string ?? item["name"]?.string ?? ""
        return FunnelStep(name: name, count: count, medianSeconds: item["median_conversion_time"]?.double, breakdown: breakdown(item["breakdown_value"]))
    }

    /// A breakdown value as text; several (a breakdown by more than one property) joined.
    static func breakdown(_ value: JSONValue?) -> String? {
        let parts: [String] = switch value {
        case .array(let values)?: values.map { $0.string ?? nullBreakdown }
        case .some(.null), nil: []
        case let value?: [value.string ?? nullBreakdown]
        }
        guard !parts.isEmpty else { return nil }
        return parts.map(breakdownName).joined(separator: " · ")
    }

    /// PostHog's own breakdown values read as words.
    static func breakdownName(_ value: String) -> String {
        switch value {
        case otherBreakdown: String(localized: "其他", bundle: .module)
        case nullBreakdown: String(localized: "未设置", bundle: .module)
        default: value
        }
    }
}
