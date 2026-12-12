import Foundation

/// An attachment drawn small, the same in the picker, in the input and in the question it went with: its one number,
/// what that number is, and the chart's shape. Worked out from what the chart already holds, never read again.
public struct AskThumb: Hashable, Sendable {
    /// One preview row of a table, shown small in the picker and attached card.
    public struct TableRow: Hashable, Sendable {
        public var label: String
        public var value: String?
        /// Whether `value` is a number, kept untruncated on the trailing edge.
        public var numeric: Bool

        public init(label: String, value: String? = nil, numeric: Bool = false) {
            self.label = label
            self.value = value
            self.numeric = numeric
        }
    }

    public enum Figure: Hashable, Sendable {
        /// Periods oldest first; the last is the number's.
        case bars([Double])
        case line([Double])
        /// Several series over the same periods, oldest first, drawn in their series colours.
        case lines([InsightResult.NamedSeries])
        /// Parts of a whole, largest first.
        case split([InsightResult.NamedNumber])
        /// The largest values, largest first.
        case ranking([Double])
        /// A funnel's steps, first to last.
        case funnel([Double])
        /// The latest cohorts, oldest first, each the share back in each period, the first being 1.
        case retention([[Double?]])
        /// Per period: new, returning and resurrecting people, and the dormant ones drawn below.
        case lifecycle(up: [[Double]], down: [Double])
        case paths
        /// A table's column count (for tiny marks) and its leading rows (for tiles and attached cards).
        case table(columns: Int, rows: [TableRow])
        /// How many gave one to five stars.
        case stars([Int])
    }

    public var value: String?
    public var note: String?
    public var figure: Figure?

    /// Periods a figure shows.
    public static let periods = 14
    /// Series a multi-line figure shows.
    public static let seriesLimit = 5
    /// Cohorts and periods a retention figure shows.
    public static let cohorts = 4, cohortPeriods = 5
    /// Rows a table figure previews.
    public static let tableRows = 3

    public init(value: String? = nil, note: String? = nil, figure: Figure? = nil) {
        self.value = value
        self.note = note
        self.figure = figure
    }

    /// A dashboard chart as its result draws it (`InsightResult.shape`), its dates counted in `zone`.
    public init(_ shape: InsightResult.Shape, zone: TimeZone, now: Date = Date()) {
        let glance = shape.glance(zone: zone, now: now)
        self.init(value: glance.value, note: glance.note)
        switch shape {
        case .numbers, .empty:
            break
        case .split(let parts, _):
            figure = .split(Array(parts.sorted { $0.value > $1.value }.prefix(5)))
        case .ranking(let items, _):
            figure = .ranking(items.prefix(3).map(\.value))
        case .chart(let chart):
            switch chart.axis {
            case .dates where chart.percentStack:
                let latest = chart.series.map { InsightResult.NamedNumber(name: $0.name, value: $0.values.last ?? 0) }
                figure = .split(Array(latest.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(5)))
            case .dates:
                if chart.style == .lines, chart.series.count > 1 {
                    let shown = chart.series.prefix(Self.seriesLimit).map {
                        InsightResult.NamedSeries(name: $0.name, values: Array($0.values.suffix(Self.periods)))
                    }.filter { $0.values.count >= 2 }
                    figure = shown.isEmpty ? nil : shown.count == 1 ? .line(shown[0].values) : .lines(shown)
                } else {
                    let periods = Array(chart.totals.suffix(Self.periods))
                    figure = periods.count < 2 ? nil : chart.style == .lines || chart.style == .areas ? .line(periods) : .bars(periods)
                }
            case .counts:
                figure = .bars(Array(chart.totals.prefix(Self.periods)))
            case .categories, .durations:
                figure = .ranking(Array(chart.totals.sorted(by: >).prefix(3)))
            }
        case .funnel(let funnel):
            figure = funnel.steps.count > 1 ? .funnel(funnel.steps.map(\.count)) : nil
        case .retention(let retention):
            figure = Self.retention(retention)
        case .lifecycle(let lifecycle):
            let up = [lifecycle.new, lifecycle.returning, lifecycle.resurrecting].map { Array($0.suffix(Self.periods)) }
            figure = .lifecycle(up: up, down: Array(lifecycle.dormant.suffix(Self.periods)))
        case .table(let columns, let rows):
            figure = rows.count == 1 && columns.count == 1 ? nil : .table(columns: columns.count, rows: Self.tablePreview(columns: columns, rows: rows))
        case .paths(let paths):
            if value == nil, let top = paths.first {
                value = Format.decimal(top.count, digits: 0)
                note = top.steps.joined(separator: " → ")
            }
            figure = .paths
        }
    }

    /// A chart an answer or one of Snuffle's pages drew; nil for a PostHog chart with nothing to draw yet.
    public init?(_ visual: AskVisual, zone: TimeZone, now: Date = Date()) {
        // Large numbers shortened, as a chip has room for one short word.
        func text(_ value: Double) -> String {
            visual.money ? Format.compactMoney(value, currency: visual.currency ?? "USD") : Format.decimal(value, digits: 0, compact: abs(value) >= 10_000)
        }
        switch visual.kind {
        case .trend:
            let values = visual.points.map(\.value)
            guard let last = values.last else { return nil }
            self.init(value: text(last), figure: values.count > 1 ? .bars(Array(values.suffix(Self.periods))) : nil)
        case .bars:
            let ranked = visual.points.sorted { $0.value > $1.value }
            guard let first = ranked.first else { return nil }
            self.init(value: text(first.value), note: first.label, figure: .ranking(ranked.prefix(3).map(\.value)))
        case .funnel:
            guard let funnel = visual.funnel else { return nil }
            self.init(.funnel(funnel), zone: zone, now: now)
        case .retention:
            guard let retention = visual.retention else { return nil }
            self.init(.retention(retention), zone: zone, now: now)
        case .ratings:
            guard let rating = visual.ratings?.first else { return nil }
            self.init(value: rating.shown.rating.map(Format.rating), note: rating.platform.displayName, figure: rating.shown.stars.map(Figure.stars))
        case .insight:
            guard let tile = visual.insight, let result = visual.result else { return nil }
            self.init(result.shape(for: tile), zone: zone, now: now)
        }
    }

    private static func retention(_ retention: InsightResult.Retention) -> Figure? {
        let unlabelled = retention.rows.filter { $0.label.isEmpty }
        let source = unlabelled.isEmpty ? Array(retention.rows.prefix(cohorts)) : Array(unlabelled.suffix(cohorts))
        let rows = source.map { Array($0.rates.prefix(cohortPeriods)) }
        return rows.isEmpty ? nil : .retention(rows)
    }

    /// Picks the most informative label and value columns for a compact table preview (up to `tableRows` rows).
    static func tablePreview(columns: [String], rows: [[String]]) -> [TableRow] {
        guard !columns.isEmpty, !rows.isEmpty else { return [] }
        let inspected = Array(rows.prefix(10))
        let numericColumns = columns.indices.filter { index in
            var sawNumeric = false
            for row in inspected {
                guard index < row.count else { continue }
                let cell = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                if cell.isEmpty || cell == "–" || cell == "-" { continue }
                guard looksNumeric(cell) else { return false }
                sawNumeric = true
            }
            return sawNumeric
        }
        let numericSet = Set(numericColumns)
        let textColumns = columns.indices.filter { !numericSet.contains($0) }

        let labelColumn: Int
        let valueColumn: Int?
        let valueIsNumeric: Bool

        if columns.count == 1 {
            labelColumn = 0
            valueColumn = nil
            valueIsNumeric = false
        } else if !textColumns.isEmpty, !numericColumns.isEmpty {
            // Prefer the more distinctive of the first two text columns so a repeated category (e.g. "Features")
            // yields to the specific item beside it (e.g. "/ai-video").
            let candidates = Array(textColumns.prefix(2))
            if candidates.count == 2 {
                let first = distinctCount(column: candidates[0], in: inspected)
                let second = distinctCount(column: candidates[1], in: inspected)
                labelColumn = second > first ? candidates[1] : candidates[0]
            } else {
                labelColumn = candidates[0]
            }
            valueColumn = numericColumns.first { $0 > labelColumn } ?? numericColumns[0]
            valueIsNumeric = true
        } else {
            labelColumn = 0
            valueColumn = 1
            valueIsNumeric = numericSet.contains(1)
        }

        return rows.prefix(tableRows).compactMap { row in
            let rawLabel = labelColumn < row.count ? row[labelColumn].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let rawValue = valueColumn.flatMap { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespacesAndNewlines) : nil }
            let value = rawValue.flatMap { $0.isEmpty ? nil : $0 }
            guard !rawLabel.isEmpty || value != nil else { return nil }
            return TableRow(label: rawLabel.isEmpty ? "–" : rawLabel, value: value, numeric: valueIsNumeric)
        }
    }

    private static func distinctCount(column: Int, in rows: [[String]]) -> Int {
        Set(rows.compactMap { row -> String? in
            guard column < row.count else { return nil }
            let cell = row[column].trimmingCharacters(in: .whitespacesAndNewlines)
            return cell.isEmpty ? nil : cell
        }).count
    }

    /// Whether a formatted table cell looks like a number (including locale separators, signs, currency, `%`, `K/M/B`, `x`),
    /// excluding dates, URLs and version strings like "2.3.1".
    static func looksNumeric(_ raw: String) -> Bool {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != "–", text != "-", InsightResult.day(text) == nil else { return false }
        if text.contains("/") || text.contains(":") { return false }

        let currencies = CharacterSet(charactersIn: "$€£¥₩₹")
        let signs = CharacterSet(charactersIn: "+-−")
        let suffixes = CharacterSet(charactersIn: "%xKkMmBb")

        while let first = text.unicodeScalars.first, signs.contains(first) || currencies.contains(first) || first.properties.isWhitespace {
            text.removeFirst()
        }
        while let last = text.unicodeScalars.last, suffixes.contains(last) || currencies.contains(last) || last.properties.isWhitespace {
            text.removeLast()
        }
        guard !text.isEmpty else { return false }

        var digits = 0
        var dotCount = 0
        var commaCount = 0
        for scalar in text.unicodeScalars {
            if scalar >= "0" && scalar <= "9" {
                digits += 1
            } else if scalar == "." {
                dotCount += 1
            } else if scalar == "," {
                commaCount += 1
            } else if scalar == "'" || scalar.properties.isWhitespace {
                continue
            } else {
                return false
            }
        }
        guard digits > 0 else { return false }
        // Multiple dots or commas are only valid as thousands grouping (groups of 3 digits), rejecting versions like "2.3.1".
        if dotCount > 1 {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            if parts.dropFirst().contains(where: { $0.prefix(while: \.isNumber).count != 3 }) { return false }
        }
        if commaCount > 1 {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            if parts.dropFirst().contains(where: { $0.prefix(while: \.isNumber).count != 3 }) { return false }
        }
        return true
    }
}

extension AskAttachment {
    /// How it is drawn small; nil when it has nothing to draw (a dashboard chart attached before its result landed, an
    /// order or a review, which are drawn from their own values).
    public func thumb(zone: TimeZone, now: Date = Date()) -> AskThumb? {
        if let number { return AskThumb(value: number.text) }
        guard let chart = selectedChart else { return nil }
        let original = AskThumb(chart, zone: zone, now: now)
        if let other = selectedRevenue {
            return AskThumb(value: chart.text(other.amount), note: chart.text(other.baseline), figure: original?.figure)
        }
        guard let selection else { return original }
        if let day = selection["retentionDay"]?.int,
           let reading = chart.retentionDays?.first(where: { $0.day == day }) {
            return AskThumb(value: reading.text, figure: original?.figure)
        }
        if let date = selection["date"]?.text {
            if let series = selection["series"]?.items, !series.isEmpty {
                let currency = selection["currency"]?.text
                let readings = series.prefix(2).compactMap { $0["value"]?.double }.map { value in
                    currency.map { Format.money(value, currency: $0) } ?? Format.decimal(value)
                }
                let names = series.prefix(2).compactMap { $0["name"]?.text }
                return AskThumb(value: readings.joined(separator: " · "), note: names.joined(separator: " · "))
            }
            if let point = chart.points.suffix(AskVisual.maxDays).first(where: { $0.label == date }) {
                return AskThumb(value: chart.text(point.value), figure: original?.figure)
            }
        }
        // There is no meaningful latest-day readout for a comparison or an unrecognized selection.
        return AskThumb(figure: original?.figure)
    }
}
