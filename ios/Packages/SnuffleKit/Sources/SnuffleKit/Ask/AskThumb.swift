import Foundation

/// An attachment drawn small, the same in the picker, in the input and in the question it went with: its one number,
/// what that number is, and the chart's shape. Worked out from what the chart already holds, never read again.
public struct AskThumb: Hashable, Sendable {
    public enum Figure: Hashable, Sendable {
        /// Periods oldest first; the last is the number's.
        case bars([Double])
        case line([Double])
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
        case table(columns: Int)
        /// How many gave one to five stars.
        case stars([Int])
    }

    public var value: String?
    public var note: String?
    public var figure: Figure?

    /// Periods a figure shows.
    public static let periods = 14
    /// Cohorts and periods a retention figure shows.
    public static let cohorts = 4, cohortPeriods = 5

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
                let periods = Array(chart.totals.suffix(Self.periods))
                figure = periods.count < 2 ? nil : chart.style == .lines || chart.style == .areas ? .line(periods) : .bars(periods)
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
            figure = rows.count == 1 && columns.count == 1 ? nil : .table(columns: columns.count)
        case .paths:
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
        let rows = retention.rows.filter { $0.label.isEmpty }.suffix(cohorts).map { Array($0.rates.prefix(cohortPeriods)) }
        return rows.isEmpty ? nil : .retention(rows)
    }
}

extension AskAttachment {
    /// How it is drawn small; nil when it has nothing to draw (a dashboard chart attached before its result landed, an
    /// order or a review, which are drawn from their own values).
    public func thumb(zone: TimeZone, now: Date = Date()) -> AskThumb? {
        if let number { return AskThumb(value: number.text) }
        return chart.flatMap { AskThumb($0, zone: zone, now: now) }
    }
}
