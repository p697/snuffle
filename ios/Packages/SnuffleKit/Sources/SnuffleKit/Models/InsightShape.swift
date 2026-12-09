import Foundation

/// How a chart writes its numbers, as saved in PostHog: a trends chart's axis format, or a HogQL column's formatting.
public struct ValueFormat: Codable, Hashable, Sendable {
    public enum Unit: String, Codable, Hashable, Sendable {
        case number
        /// 0–100, written as a percentage.
        case percent
        /// 0–1, written as a percentage.
        case fraction
        case seconds
        case milliseconds
        /// An amount: in the PostHog project's base currency, or with the prefix or suffix the chart gives.
        case money
        /// Large numbers shortened: "1.2K".
        case short
    }

    public var unit: Unit
    public var prefix: String
    public var suffix: String
    public var decimals: Int?
    /// The PostHog project's base currency ("USD"), which amounts are in; nil when not known.
    public var currency: String?

    public init(unit: Unit = .number, prefix: String = "", suffix: String = "", decimals: Int? = nil, currency: String? = nil) {
        self.unit = unit
        self.prefix = prefix
        self.suffix = suffix
        self.decimals = decimals
        self.currency = currency
    }

    public static let number = ValueFormat()
    public static let percent = ValueFormat(unit: .percent)
    public static let fraction = ValueFormat(unit: .fraction)

    /// Whether periods of it add up to a total: counts and amounts do, shares and durations do not.
    public var addsUp: Bool { unit == .number || unit == .short || unit == .money }

    /// A trends chart's `trendsFilter`.
    init(trends filter: JSONValue?, currency: String? = nil) {
        let unit: Unit = switch filter?["aggregationAxisFormat"]?.string {
        case "percentage": .percent
        case "percentage_scaled": .fraction
        case "duration": .seconds
        case "duration_ms": .milliseconds
        case "currency": .money
        case "short": .short
        default: .number
        }
        self.init(
            unit: unit, prefix: filter?["aggregationAxisPrefix"]?.string ?? "", suffix: filter?["aggregationAxisPostfix"]?.string ?? "",
            decimals: filter?["decimalPlaces"]?.int, currency: currency
        )
    }

    /// A HogQL column's `settings` in a chart's `yAxis`.
    init(column settings: JSONValue?, currency: String? = nil) {
        let formatting = settings?["formatting"]
        let unit: Unit = switch formatting?["style"]?.string {
        case "percent": .percent
        case "currency": .money
        default: .number
        }
        self.init(
            unit: unit, prefix: formatting?["prefix"]?.string ?? "", suffix: formatting?["suffix"]?.string ?? "", decimals: formatting?["decimalPlaces"]?.int,
            currency: currency
        )
    }

    /// The number as the chart writes it; `compact` shortens it for an axis or a crowded line.
    public func text(_ value: Double, compact: Bool = false) -> String {
        let body = switch unit {
        case .number: Format.decimal(value, digits: decimals, compact: compact)
        case .short: Format.decimal(value, digits: decimals, compact: true)
        case .percent: Format.percent(value / 100)
        case .fraction: Format.percent(value)
        case .seconds: Format.duration(value)
        case .milliseconds: Format.duration(value / 1000)
        case .money:
            if !prefix.isEmpty || !suffix.isEmpty {
                // The chart names its currency itself ("€", "$").
                Format.decimal(value, digits: decimals ?? 2, compact: compact)
            } else if let currency {
                compact ? Format.compactMoney(value, currency: currency) : Format.money(value, currency: currency)
            } else {
                // No symbol rather than a wrong one.
                Format.decimal(value, digits: decimals, compact: compact)
            }
        }
        return prefix + body + suffix
    }
}

extension InsightTile {
    /// How the chart writes single numbers, ranks and parts, amounts in `currency`.
    func valueFormat(currency: String?) -> ValueFormat {
        switch kind {
        case .trends:
            ValueFormat(trends: query?["trendsFilter"], currency: currency)
        case .table:
            if case .array(let axes)? = chartSettings?["yAxis"], let first = axes.first {
                ValueFormat(column: first["settings"], currency: currency)
            } else {
                .number
            }
        default:
            .number
        }
    }
}

extension InsightResult {
    /// How a tile draws this result.
    public enum Shape: Hashable, Sendable {
        /// Single numbers with their names, and the previous period's when the chart compares.
        case numbers([NamedNumber], ValueFormat)
        /// Parts of a whole, e.g. installs by platform.
        case split([NamedNumber], ValueFormat)
        /// Values largest first, e.g. people by version or country: drawn as rows, which fit a phone.
        case ranking([NamedNumber], ValueFormat)
        /// Bars, lines or areas along an axis.
        case chart(Chart)
        case table(columns: [String], rows: [[String]])
        case funnel(Funnel)
        case retention(Retention)
        case lifecycle(Lifecycle)
        /// The paths most people took, most first.
        case paths([Path])
        case empty
    }

    public struct NamedNumber: Hashable, Sendable {
        public var name: String
        public var value: Double
        public var previous: Double?

        public init(name: String, value: Double, previous: Double? = nil) {
            self.name = name
            self.value = value
            self.previous = previous
        }
    }

    public struct NamedSeries: Hashable, Sendable {
        public var name: String
        public var values: [Double]

        public init(name: String, values: [Double]) {
            self.name = name
            self.values = values
        }
    }

    public struct Chart: Hashable, Sendable {
        public enum Style: Hashable, Sendable {
            case stackedBars, groupedBars, lines, areas
        }

        /// What the labels along the bottom are.
        public enum Axis: Hashable, Sendable {
            /// Periods: `hour`, `day`, `week` or `month`; labels are "2026-11-26" or "2026-11-26 13:00:00".
            case dates(interval: String)
            case categories
            /// How many periods, for stickiness: "1", "2", …
            case counts(interval: String)
            /// Seconds, for a funnel's time to convert.
            case durations
        }

        public var style: Style
        public var axis: Axis
        public var labels: [String]
        public var series: [NamedSeries]
        /// The period before, for a line chart comparing with it: the shown series' own, in the same order.
        public var previous: [NamedSeries]
        /// Stacked to 100%: each bar shows shares.
        public var percentStack: Bool
        /// Series left out to keep the chart readable.
        public var hidden: Int
        public var format: ValueFormat

        public init(
            style: Style, axis: Axis, labels: [String], series: [NamedSeries], previous: [NamedSeries] = [], percentStack: Bool = false,
            hidden: Int = 0, format: ValueFormat = .number
        ) {
            self.style = style
            self.axis = axis
            self.labels = labels
            self.series = series
            self.previous = previous
            self.percentStack = percentStack
            self.hidden = hidden
            self.format = format
        }

        /// Each series' values as drawn, one per label: its own, or in a 100% stack its share of the point. A point
        /// where every series is 0 stays 0 rather than dividing by zero.
        public var plotted: [[Double]] {
            let values = series.map { item in labels.indices.map { item.values.indices.contains($0) ? item.values[$0] : 0 } }
            guard percentStack else { return values }
            let totals = labels.indices.map { index in values.reduce(0) { $0 + $1[index] } }
            return values.map { row in row.indices.map { totals[$0] != 0 ? row[$0] / totals[$0] : 0 } }
        }

        /// Series drawn on top of each other, which add up to each period's whole.
        public var isStacked: Bool { series.count > 1 && (style == .stackedBars || style == .areas || percentStack) }

        /// The series that speaks for a chart of several side by side (`totals`); nil when they add up or there is one.
        public var leadSeries: String? { series.count > 1 && !isStacked ? series.first?.name : nil }

        /// Each period's number: stacked series add up to the period's whole; side by side, the first series speaks
        /// for the chart.
        public var totals: [Double] {
            guard let first = series.first else { return [] }
            guard isStacked else { return first.values }
            return first.values.indices.map { index in series.reduce(0) { $0 + (index < $1.values.count ? $1.values[index] : 0) } }
        }
    }

    public struct Funnel: Codable, Hashable, Sendable {
        public struct Step: Codable, Hashable, Sendable {
            public var name: String
            public var count: Double
            /// How long people took from the step before, at the median.
            public var medianSeconds: Double?

            public init(name: String, count: Double, medianSeconds: Double? = nil) {
                self.name = name
                self.count = count
                self.medianSeconds = medianSeconds
            }
        }

        /// One breakdown value: how many entered the funnel and how many finished it.
        public struct Breakdown: Codable, Hashable, Sendable {
            public var name: String
            public var entered: Double
            public var converted: Double

            public init(name: String, entered: Double, converted: Double) {
                self.name = name
                self.entered = entered
                self.converted = converted
            }

            public var conversion: Double? { entered > 0 ? converted / entered : nil }
        }

        /// The steps; a funnel broken down adds its breakdown values up.
        public var steps: [Step]
        /// Largest first; empty without a breakdown.
        public var breakdowns: [Breakdown]

        public init(steps: [Step], breakdowns: [Breakdown] = []) {
            self.steps = steps
            self.breakdowns = breakdowns
        }

        /// Of everyone who entered, the share who reached the last step.
        public var conversion: Double? {
            guard let first = steps.first, let last = steps.last, first.count > 0 else { return nil }
            return last.count / first.count
        }
    }

    public struct Retention: Codable, Hashable, Sendable {
        public struct Row: Codable, Hashable, Sendable {
            /// A breakdown value; empty for a cohort, which goes by its date.
            public var label: String
            public var date: Date?
            public var size: Double
            /// The share of the row's people back in each period after the first, the first being 1; nil for a
            /// period still to come.
            public var rates: [Double?]
            /// The period under way, whose share is still filling up; nil when every period shown is over.
            public var partial: Int?

            public init(label: String = "", date: Date? = nil, size: Double, rates: [Double?], partial: Int? = nil) {
                self.label = label
                self.date = date
                self.size = size
                self.rates = rates
                self.partial = partial
            }
        }

        /// PostHog's period: `Hour`, `Day`, `Week` or `Month`.
        public var period: String
        /// Cohorts oldest first, or one row per breakdown value.
        public var rows: [Row]
        /// Every row together, per period: what the chart's "mean" row shows.
        public var mean: [Double?]

        public init(period: String, rows: [Row], mean: [Double?]) {
            self.period = period
            self.rows = rows
            self.mean = mean
        }
    }

    /// People per period by how they relate to the product; dormant is negative, drawn below zero.
    public struct Lifecycle: Hashable, Sendable {
        public var interval: String
        public var labels: [String]
        public var new: [Double]
        public var returning: [Double]
        public var resurrecting: [Double]
        public var dormant: [Double]

        public init(interval: String, labels: [String], new: [Double], returning: [Double], resurrecting: [Double], dormant: [Double]) {
            self.interval = interval
            self.labels = labels
            self.new = new
            self.returning = returning
            self.resurrecting = resurrecting
            self.dormant = dormant
        }
    }

    public struct Path: Hashable, Sendable {
        public var steps: [String]
        public var count: Double

        public init(steps: [String], count: Double) {
            self.steps = steps
            self.count = count
        }
    }

    /// How `tile` draws this result, amounts in `currency` (the PostHog project's base currency). Work it out once
    /// when the result lands, not while drawing.
    public func shape(for tile: InsightTile, currency: String? = nil) -> Shape {
        switch tile.kind {
        case .trends: trendsShape(tile, currency: currency)
        case .stickiness: stickinessShape(tile)
        case .lifecycle: lifecycleShape(tile)
        case .funnel: funnelShape(tile)
        case .retention: retentionShape(tile)
        case .paths: pathsShape()
        case .table: tableShape(tile, currency: currency)
        case .text, .unsupported: .empty
        }
    }

    /// Every single number the result shows, to find the dashboard chart that says the same as a Snuffle number.
    public func numbers(for tile: InsightTile) -> [NamedNumber] {
        switch shape(for: tile) {
        case .numbers(let numbers, _): numbers
        default: []
        }
    }

    // MARK: Trends

    private func trendsShape(_ tile: InsightTile, currency: String?) -> Shape {
        let current = series.filter { !$0.isPrevious }
        guard !current.isEmpty else { return .empty }
        let filter = tile.query?["trendsFilter"]
        let format = tile.valueFormat(currency: currency)
        let before = Dictionary(series.filter(\.isPrevious).map { ($0.key, $0) }) { first, _ in first }
        func previous(of item: Series) -> Series? { before[item.key] }
        let display = tile.display ?? "ActionsLineGraph"
        switch display {
        case "BoldNumber":
            return .numbers(current.map { NamedNumber(name: $0.label, value: $0.number, previous: previous(of: $0)?.number) }, format)
        case "Metric":
            // A number for the range, worked out from the series the way the chart sums it up.
            let summary = filter?["metricSummary"]?.string
            return .numbers(current.map { NamedNumber(name: $0.label, value: Self.summary($0, summary), previous: previous(of: $0).map { Self.summary($0, summary) }) }, format)
        case "ActionsPie":
            return .split(current.map { NamedNumber(name: $0.label, value: $0.number) }.sorted { $0.value > $1.value }, format)
        case "ActionsBarValue", "ActionsTable":
            return .ranking(current.map { NamedNumber(name: $0.label, value: $0.number) }.sorted { $0.value > $1.value }, format)
        case "WorldMap":
            return .ranking(current.map { NamedNumber(name: Format.place($0.label) ?? $0.label, value: $0.number) }.sorted { $0.value > $1.value }, format)
        default:
            let labels = current[0].labels
            guard !labels.isEmpty else { return .numbers(current.map { NamedNumber(name: $0.label, value: $0.number) }, format) }
            let style: Chart.Style = switch display {
            case "ActionsBar", "ActionsStackedBar", "CalendarHeatmap": .stackedBars
            case "ActionsUnstackedBar": .groupedBars
            case "ActionsAreaGraph": .areas
            default: .lines
            }
            return .chart(Self.chart(
                style: style, axis: .dates(interval: tile.query?["interval"]?.string ?? "day"), labels: labels,
                series: current.map { NamedSeries(name: $0.label, values: $0.values) },
                previous: style == .lines ? current.map { previous(of: $0)?.values } : [],
                percentStack: filter?["showPercentStackView"] == .bool(true), format: format
            ))
        }
    }

    /// A series as one number: its total, or the average of its periods.
    static func summary(_ series: Series, _ kind: String?) -> Double {
        guard kind == "average", !series.values.isEmpty else { return series.number }
        return series.values.reduce(0, +) / Double(series.values.count)
    }

    private func stickinessShape(_ tile: InsightTile) -> Shape {
        let current = series.filter { !$0.isPrevious }
        guard let labels = current.first?.labels, !labels.isEmpty else { return .empty }
        return .chart(Self.chart(
            style: .groupedBars, axis: .counts(interval: tile.query?["interval"]?.string ?? "day"), labels: labels,
            series: current.map { NamedSeries(name: $0.label, values: $0.values) }
        ))
    }

    private func lifecycleShape(_ tile: InsightTile) -> Shape {
        let current = series.filter { !$0.isPrevious }
        guard let labels = current.first?.labels, !labels.isEmpty else { return .empty }
        func values(_ status: String) -> [Double] {
            let found = current.first { $0.status == status }?.values ?? []
            return labels.indices.map { found.indices.contains($0) ? found[$0] : 0 }
        }
        return .lifecycle(Lifecycle(
            interval: tile.query?["interval"]?.string ?? "day", labels: labels,
            new: values("new"), returning: values("returning"), resurrecting: values("resurrecting"), dormant: values("dormant")
        ))
    }

    /// At most six series: stacks fold the rest into one so totals stay right; other charts leave them out.
    /// `previous` is each series' period before, in the same order (empty when the chart does not compare).
    static func chart(
        style: Chart.Style, axis: Chart.Axis, labels: [String], series: [NamedSeries], previous: [[Double]?] = [],
        percentStack: Bool = false, format: ValueFormat = .number
    ) -> Chart {
        let limit = 6
        let stacks = style == .stackedBars || style == .areas
        let other = breakdownName(otherBreakdown)
        var kept = Array(series.indices)
        var folded: [Int] = []
        var hidden = 0
        if series.count > limit {
            // PostHog's own "other" goes in with the rest, so a stack has one.
            let ranked = series.indices.filter { !(stacks && series[$0].name == other) }
                .sorted { series[$0].values.reduce(0, +) > series[$1].values.reduce(0, +) }
            let keep = Set(ranked.prefix(stacks ? limit - 1 : limit))
            kept = series.indices.filter(keep.contains)
            let rest = series.indices.filter { !keep.contains($0) }
            if stacks { folded = rest } else { hidden = rest.count }
        }
        var shown = kept.map { (series: series[$0], previous: previous.indices.contains($0) ? previous[$0] : nil) }
        if !folded.isEmpty {
            let values = labels.indices.map { index in folded.reduce(0) { $0 + (series[$1].values.indices.contains(index) ? series[$1].values[index] : 0) } }
            shown.append((NamedSeries(name: other, values: values), nil))
        }
        // The chart and its legend tell series by name: names alike (the same event twice) are numbered until unique.
        var used: Set<String> = []
        for index in shown.indices {
            let name = shown[index].series.name
            var unique = name
            var count = 2
            while used.contains(unique) {
                unique = "\(name) (\(count))"
                count += 1
            }
            used.insert(unique)
            shown[index].series.name = unique
        }
        return Chart(
            style: style, axis: axis, labels: labels, series: shown.map(\.series),
            previous: shown.compactMap { item in item.previous.map { NamedSeries(name: item.series.name, values: $0) } },
            percentStack: percentStack && stacks, hidden: hidden, format: format
        )
    }

    // MARK: Funnels

    private func funnelShape(_ tile: InsightTile) -> Shape {
        switch tile.display {
        case "trends":
            let current = series.filter { !$0.isPrevious }
            guard let labels = current.first?.labels, !labels.isEmpty else { return .empty }
            return .chart(Self.chart(
                style: .lines, axis: .dates(interval: tile.query?["interval"]?.string ?? "day"), labels: labels,
                series: current.map { NamedSeries(name: $0.label, values: $0.values) }, format: .percent
            ))
        case "time_to_convert":
            guard let bins = series.first, !bins.labels.isEmpty else { return .empty }
            return .chart(Self.chart(style: .groupedBars, axis: .durations, labels: bins.labels, series: [NamedSeries(name: bins.label, values: bins.values)]))
        default:
            let lists = funnels.filter { !$0.isEmpty }
            guard let first = lists.first else { return .empty }
            let steps = first.indices.map { index in
                Funnel.Step(
                    name: first[index].name,
                    count: lists.reduce(0) { $0 + ($1.indices.contains(index) ? $1[index].count : 0) },
                    medianSeconds: lists.count == 1 ? first[index].medianSeconds : nil
                )
            }
            let breakdowns = lists.count > 1
                ? lists.map { Funnel.Breakdown(name: $0.first?.breakdown ?? "", entered: $0.first?.count ?? 0, converted: $0.last?.count ?? 0) }.sorted { $0.entered > $1.entered }
                : []
            return .funnel(Funnel(steps: steps, breakdowns: breakdowns))
        }
    }

    // MARK: Retention

    private func retentionShape(_ tile: InsightTile) -> Shape {
        guard !cohorts.isEmpty else { return .empty }
        let filter = tile.query?["retentionFilter"]
        let period = filter?["period"]?.string ?? "Day"
        let simple = filter?["meanRetentionCalculation"]?.string == "simple"
        var groups: [(name: String?, cohorts: [Cohort])] = []
        for cohort in cohorts {
            if let index = groups.firstIndex(where: { $0.name == cohort.breakdown }) {
                groups[index].cohorts.append(cohort)
            } else {
                groups.append((cohort.breakdown, [cohort]))
            }
        }
        let cells = groups.map { Self.retentionCells($0.cohorts, period: period, at: fetchedAt) }
        let periods = cohorts.map(\.counts.count).max() ?? 0
        let rows: [Retention.Row] = groups.count > 1
            ? zip(groups, cells).map { group, cells in
                let size = cells.reduce(0) { $0 + $1.size }
                return Retention.Row(label: group.name ?? "", size: size, rates: Self.mean(cells, periods: periods, simple: simple))
            }
            : zip(groups[0].cohorts, cells[0]).map { cohort, cell in
                Retention.Row(date: cohort.date, size: cell.size, rates: cell.counts.map { count in count.flatMap { cell.size > 0 ? $0 / cell.size : nil } }, partial: cell.partial)
            }
        return .retention(Retention(period: period, rows: rows, mean: Self.mean(cells.flatMap { $0 }, periods: periods, simple: simple)))
    }

    /// A cohort's counts with the periods still to come left out (nil), and the period under way marked, so it stays
    /// out of the mean. Cohorts are consecutive periods; the newest one has only its first.
    struct RetentionCell {
        var size: Double
        var counts: [Double?]
        /// The period under way, still filling up.
        var partial: Int?
    }

    static func retentionCells(_ cohorts: [Cohort], period: String, at now: Date) -> [RetentionCell] {
        let unit: Calendar.Component = switch period {
        case "Hour": .hour
        case "Week": .weekOfYear
        case "Month": .month
        default: .day
        }
        // A range ending now has its newest cohort's period still under way; one that ended in the past has none.
        // Periods are counted on the project's clock (calendar months), then compared with now.
        let current = if let last = cohorts.last, let start = last.date, let end = utc.date(byAdding: unit, value: 1, to: start) {
            end.addingTimeInterval(-last.utcOffset) > now
        } else {
            true
        }
        return cohorts.enumerated().map { row, cohort in
            let reached = cohorts.count - 1 - row
            let counts = cohort.counts.enumerated().map { index, count -> Double? in index > reached && count == 0 ? nil : count }
            return RetentionCell(size: cohort.counts.first ?? 0, counts: counts, partial: current && reached > 0 ? reached : nil)
        }
    }

    /// Per period, the share of people back: weighted by cohort size (PostHog's default) or the plain average of each
    /// cohort's share. Periods under way are left out.
    static func mean(_ cells: [RetentionCell], periods: Int, simple: Bool) -> [Double?] {
        (0..<periods).map { index in
            let counted = cells.filter { $0.size > 0 && $0.partial != index && $0.counts.indices.contains(index) && $0.counts[index] != nil }
            guard !counted.isEmpty else { return nil }
            if simple {
                return counted.reduce(0) { $0 + ($1.counts[index] ?? 0) / $1.size } / Double(counted.count)
            }
            return counted.reduce(0) { $0 + ($1.counts[index] ?? 0) } / counted.reduce(0) { $0 + $1.size }
        }
    }

    // MARK: Paths

    /// PostHog gives how many people went from each step to the next, not whole paths. Paths are found by following
    /// the busiest way on from each start and taking its people off every step it used, until no one is left: every
    /// step's people end up on exactly one path.
    private func pathsShape() -> Shape {
        struct Node: Hashable { var step: Int; var name: String }
        struct Edge: Hashable { var from: Node; var to: Node }
        func node(_ text: String) -> Node {
            let parts = text.split(separator: "_", maxSplits: 1)
            if parts.count == 2, let step = Int(parts[0]) { return Node(step: step, name: String(parts[1])) }
            return Node(step: 0, name: text)
        }
        var remaining: [Edge: Double] = [:]
        var outgoing: [Node: [Edge]] = [:]
        for link in links where link.value > 0 {
            let edge = Edge(from: node(link.source), to: node(link.target))
            if remaining[edge] == nil { outgoing[edge.from, default: []].append(edge) }
            remaining[edge, default: 0] += link.value
        }
        guard let firstStep = remaining.keys.map(\.from.step).min() else { return .empty }
        let starts = remaining.keys.filter { $0.from.step == firstStep }
        func busiest(_ edges: [Edge]) -> Edge? {
            edges.filter { remaining[$0, default: 0] > 0 }.max { (remaining[$0]!, $1.to.name) < (remaining[$1]!, $0.to.name) }
        }
        var found: [[String]: Double] = [:]
        var order: [[String]] = []
        // Each round empties at least one step, so there are no more rounds than steps.
        for _ in 0..<remaining.count {
            guard let start = busiest(starts) else { break }
            var chain = [start]
            var flow = remaining[start]!
            while chain.count < 20, let next = busiest(outgoing[chain.last!.to] ?? []) {
                flow = min(flow, remaining[next]!)
                chain.append(next)
            }
            for edge in chain { remaining[edge]! -= flow }
            let steps = [start.from.name] + chain.map(\.to.name)
            if found[steps] == nil { order.append(steps) }
            found[steps, default: 0] += flow
        }
        // Most people first; ties keep the order they were found in, busiest first.
        let paths = order.enumerated().map { (index: $0, path: Path(steps: $1, count: found[$1]!)) }
            .sorted { ($1.path.count, $0.index) < ($0.path.count, $1.index) }
            .map(\.path)
        return paths.isEmpty ? .empty : .paths(Array(paths.prefix(5)))
    }

    // MARK: HogQL

    private func tableShape(_ tile: InsightTile, currency: String?) -> Shape {
        guard !rows.isEmpty, !columns.isEmpty else { return .empty }
        let numeric = columns.indices.filter { index in rows.allSatisfy { index < $0.count && ($0[index].double != nil || $0[index] == .null) } && rows.contains { index < $0.count && $0[index].double != nil } }
        let axes = yAxes(tile, currency: currency)
        let format = tile.valueFormat(currency: currency)
        switch tile.display {
        case "BoldNumber", "Metric":
            guard let column = axes.first?.column ?? numeric.first else { break }
            let values = rows.compactMap { column < $0.count ? $0[column].double : nil }
            guard let first = values.first else { break }
            let summary = tile.chartSettings?["metric"]?["summary"]?.string
            let value = tile.display == "BoldNumber" ? first : summary == "average" ? values.reduce(0, +) / Double(values.count) : values.reduce(0, +)
            return .numbers([NamedNumber(name: axes.first?.label ?? columns[column], value: value)], format)
        case "ActionsPie":
            guard let value = numeric.first, let name = columns.indices.first(where: { !numeric.contains($0) }) else { break }
            return .split(rows.map { row in
                NamedNumber(name: name < row.count ? row[name].string ?? "–" : "–", value: value < row.count ? row[value].double ?? 0 : 0)
            }.sorted { $0.value > $1.value }, format)
        case "ActionsBar", "ActionsLineGraph", "ActionsStackedBar", "ActionsAreaGraph":
            if let shape = hogQLChart(tile, numeric: numeric, axes: axes) { return shape }
        default:
            break
        }
        if rows.count == 1, numeric.count == columns.count {
            return .numbers(numeric.map { NamedNumber(name: columns[$0], value: rows[0][$0].double ?? 0) }, format)
        }
        if let retention = hogQLRetention() { return .retention(retention) }
        let shown = Array(columns.prefix(6))
        return .table(columns: shown, rows: rows.prefix(50).map { row in shown.indices.map { index in index < row.count ? Self.text(row[index]) : "" } })
    }

    /// The columns a HogQL chart plots, with their labels and number formats.
    private func yAxes(_ tile: InsightTile, currency: String?) -> [(column: Int, label: String, format: ValueFormat)] {
        guard case .array(let axes)? = tile.chartSettings?["yAxis"] else { return [] }
        return axes.compactMap { axis in
            guard let name = axis["column"]?.string, let column = columns.firstIndex(of: name) else { return nil }
            return (column, axis["settings"]?["display"]?["label"]?.string ?? name, ValueFormat(column: axis["settings"], currency: currency))
        }
    }

    private func hogQLChart(_ tile: InsightTile, numeric: [Int], axes: [(column: Int, label: String, format: ValueFormat)]) -> Shape? {
        let settings = tile.chartSettings
        let x = settings?["xAxis"]?["column"]?.string.flatMap(columns.firstIndex(of:)) ?? columns.indices.first { !numeric.contains($0) } ?? 0
        let split = settings?["seriesBreakdownColumn"]?.string.flatMap(columns.firstIndex(of:)).flatMap { $0 == x ? nil : $0 }
        let chosen = axes.filter { $0.column != x && $0.column != split }
        let plotted = chosen.isEmpty ? numeric.filter { $0 != x && $0 != split }.map { (column: $0, label: columns[$0], format: ValueFormat.number) } : chosen
        guard let firstY = plotted.first else { return nil }

        // One point per x value, in the order the rows bring them; rows sharing one add up.
        var labels: [String] = []
        var position: [String: Int] = [:]
        let points = rows.map { row in
            let label = x < row.count ? (row[x].string ?? "–") : "–"
            if let index = position[label] { return index }
            position[label] = labels.count
            labels.append(label)
            return labels.count - 1
        }
        func value(_ row: [JSONValue], _ column: Int) -> Double { column < row.count ? row[column].double ?? 0 : 0 }
        let series: [NamedSeries]
        if let split {
            // One pass: each row adds to its split value's series, which appear in the order the rows bring them.
            var names: [String] = []
            var sums: [String: [Double]] = [:]
            for (row, point) in zip(rows, points) {
                let name = Self.breakdownName(split < row.count ? row[split].string ?? Self.nullBreakdown : Self.nullBreakdown)
                if sums[name] == nil {
                    names.append(name)
                    sums[name] = [Double](repeating: 0, count: labels.count)
                }
                sums[name]![point] += value(row, firstY.column)
            }
            series = names.map { NamedSeries(name: $0, values: sums[$0]!) }
        } else {
            series = plotted.map { axis in
                var values = [Double](repeating: 0, count: labels.count)
                for (row, point) in zip(rows, points) { values[point] += value(row, axis.column) }
                return NamedSeries(name: axis.label, values: values)
            }
        }
        let interval = Self.dateInterval(labels)
        let style: Chart.Style = switch tile.display {
        case "ActionsStackedBar": .stackedBars
        case "ActionsLineGraph": .lines
        case "ActionsAreaGraph": .areas
        default: .groupedBars
        }
        // Bars by category with one series read best as rows on a phone.
        if interval == nil, series.count == 1, style == .groupedBars || style == .stackedBars {
            return .ranking(zip(labels, series[0].values).map { NamedNumber(name: $0, value: $1) }, firstY.format)
        }
        return .chart(Self.chart(
            style: style, axis: interval.map { .dates(interval: $0) } ?? .categories, labels: labels, series: series,
            percentStack: settings?["stackBars100"] == .bool(true), format: firstY.format
        ))
    }

    /// A cohort table written in HogQL, drawn as PostHog's own retention: a date column for the cohort, optionally its
    /// size, and a share per period in columns named like `D1`, `day_2`, `W3` or `month_4` (consecutive, from 0 or 1).
    /// Shares are fractions or percentages. When the newest cohort has nothing back yet, its period is the one under
    /// way, so every older cohort's cell for that same period is still filling up and stays out of the mean.
    func hogQLRetention() -> Retention? {
        guard !rows.isEmpty else { return nil }
        // The period columns, by unit.
        var found: [String: [(column: Int, period: Int)]] = [:]
        for (index, name) in columns.enumerated() {
            if let (unit, period) = Self.retentionColumn(name) { found[unit, default: []].append((index, period)) }
        }
        guard let (unit, periodColumns) = found.max(by: { $0.value.count < $1.value.count }), periodColumns.count >= 2 else { return nil }
        let sorted = periodColumns.sorted { $0.period < $1.period }
        let first = sorted[0].period
        guard first <= 1, zip(sorted, sorted.dropFirst()).allSatisfy({ $1.period == $0.period + 1 }) else { return nil }
        let taken = Set(sorted.map(\.column))
        func cell(_ row: [JSONValue], _ column: Int) -> JSONValue { column < row.count ? row[column] : .null }
        // Every share is a number or empty, and at least one is there.
        guard rows.allSatisfy({ row in sorted.allSatisfy { cell(row, $0.column).double != nil || cell(row, $0.column) == .null } }),
              rows.contains(where: { row in sorted.contains { cell(row, $0.column).double != nil } }) else { return nil }
        // The cohort: the first column whose every value is a date.
        guard let dateColumn = columns.indices.first(where: { index in
            !taken.contains(index) && rows.allSatisfy { cell($0, index).string.flatMap(Self.day) != nil }
        }) else { return nil }
        // The cohort's size: a column of counts, preferring one named for people.
        let counts = columns.indices.filter { index in
            index != dateColumn && !taken.contains(index) && rows.allSatisfy { cell($0, index).double != nil || cell($0, index) == .null }
        }
        let sizeWords = ["user", "people", "person", "size", "count", "total", "cohort", "new"]
        let sizeColumn = counts.first { index in sizeWords.contains { columns[index].lowercased().contains($0) } } ?? counts.first
        let values = rows.flatMap { row in sorted.compactMap { cell(row, $0.column).double } }
        let scale = values.contains { $0 > 1 } ? 0.01 : 1
        let periods = sorted.last!.period + 1

        struct Read { var date: Date; var size: Double; var rates: [Double?] }
        let read = rows.map { row -> Read in
            var rates = [Double?](repeating: nil, count: periods)
            rates[0] = 1
            for item in sorted { rates[item.period] = cell(row, item.column).double.map { $0 * scale } }
            if first == 0, rates[0] == nil { rates[0] = 1 }
            return Read(date: Self.day(cell(row, dateColumn).string ?? "")!, size: sizeColumn.flatMap { cell(row, $0).double } ?? 0, rates: rates)
        }.sorted { $0.date < $1.date }

        let component: Calendar.Component = unit == "week" ? .weekOfYear : unit == "month" ? .month : .day
        let newest = read.last!
        let underWay = !newest.rates.dropFirst().contains { $0 != nil }
        let drawn = read.map { item -> Retention.Row in
            var partial: Int?
            if underWay {
                partial = (1..<periods).first { period in
                    Self.utc.date(byAdding: component, value: period, to: item.date) == newest.date && item.rates[period] != nil
                }
            }
            return Retention.Row(date: item.date, size: item.size, rates: item.rates, partial: partial)
        }
        let weighted = sizeColumn != nil && drawn.contains { $0.size > 0 }
        let mean: [Double?] = (0..<periods).map { period in
            if period == 0 { return 1 }
            let counted = drawn.filter { $0.partial != period && $0.rates[period] != nil && (!weighted || $0.size > 0) }
            guard !counted.isEmpty else { return nil }
            if weighted {
                return counted.reduce(0) { $0 + ($1.rates[period] ?? 0) * $1.size } / counted.reduce(0) { $0 + $1.size }
            }
            return counted.reduce(0) { $0 + ($1.rates[period] ?? 0) } / Double(counted.count)
        }
        let period = switch unit {
        case "week": "Week"
        case "month": "Month"
        default: "Day"
        }
        return Retention(period: period, rows: drawn, mean: mean)
    }

    /// `D1`, `d_1`, `day1`, `Day 1`, `W2`, `week_2`, `M3`, `month_3`, also after a prefix (`retention_d7`): the unit
    /// (`day`, `week`, `month`) and the period.
    static func retentionColumn(_ name: String) -> (String, Int)? {
        let lowered = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard let match = lowered.wholeMatch(of: /(?:.*[_ ])?(d|day|w|wk|week|m|mo|month)[_ ]?(\d{1,3})/), let period = Int(match.2) else { return nil }
        let unit = switch match.1 {
        case "w", "wk", "week": "week"
        case "m", "mo", "month": "month"
        default: "day"
        }
        return (unit, period)
    }

    /// The period of labels that are all dates ("2026-11-26", "2026-11-26 13:00:00"), from how far apart they are;
    /// nil when they are not dates.
    static func dateInterval(_ labels: [String]) -> String? {
        let dates = labels.compactMap(day)
        guard !labels.isEmpty, dates.count == labels.count else { return nil }
        if labels.contains(where: { $0.count > 10 && !$0.dropFirst(11).hasPrefix("00:00") }) { return "hour" }
        let gaps = zip(dates, dates.dropFirst()).map { abs($1.timeIntervalSince($0)) / 86_400 }.sorted()
        guard !gaps.isEmpty else { return "day" }
        let typical = gaps[gaps.count / 2]
        return typical >= 28 ? "month" : typical >= 7 ? "week" : "day"
    }

    /// Gregorian in UTC: PostHog's labels carry the project's clock, read as UTC.
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// "2026-11-26" or "2026-11-26 13:00:00" (also with a "T", and any zone after it) as that wall time in UTC.
    public static func day(_ label: String) -> Date? {
        guard label.count >= 10 else { return nil }
        let parts = label.prefix(10).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var components = DateComponents(year: year, month: month, day: day)
        if label.count >= 16 {
            let time = label.dropFirst(11).split(separator: ":")
            if time.count >= 2, let hour = Int(time[0]), let minute = Int(time[1]) {
                components.hour = hour
                components.minute = minute
            }
        }
        return utc.date(from: components)
    }

    static func text(_ value: JSONValue) -> String {
        switch value {
        case .null: "–"
        case .number(let number): Format.decimal(number)
        case .bool(let flag): flag ? "true" : "false"
        case .string(let text): text
        case .array, .object: "…"
        }
    }
}
