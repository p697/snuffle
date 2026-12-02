import Foundation

/// A number a project's card takes from one of its PostHog dashboard charts (`Metric.chart`): the latest period's,
/// the one before, or the whole span added up. The chart is kept in `Project.cardCharts` and run on every refresh.
public struct ChartNumber: Codable, Hashable, Sendable {
    public enum Pick: String, Codable, Sendable, CaseIterable {
        case latest, previous, total
    }

    /// The chart's `InsightTile.id`.
    public var tile: Int
    public var pick: Pick
    /// What the card calls it.
    public var name: String
    public var format: ValueFormat
    /// Where it comes from, for its definition: "Mobile › 每日新增".
    public var source: String

    public init(tile: Int, pick: Pick, name: String, format: ValueFormat, source: String) {
        self.tile = tile
        self.pick = pick
        self.name = name
        self.format = format
        self.source = source
    }
}

extension ChartNumber {
    /// The chart numbers among `metrics`.
    static func among(_ metrics: Set<Metric>) -> [ChartNumber] {
        metrics.compactMap { if case .chart(let number) = $0 { number } else { nil } }
    }

    /// Each number as its chart's result (`shapes`, by chart id) gives it, and what it is set against; a number whose
    /// chart was not read is left out.
    static func readings(_ numbers: [ChartNumber], shapes: [Int: InsightResult.Shape]) -> (values: [Metric: Double], previous: [Metric: Double]) {
        var values: [Metric: Double] = [:]
        var previous: [Metric: Double] = [:]
        for number in numbers {
            guard let reading = shapes[number.tile]?.reading(number.pick) else { continue }
            values[.chart(number)] = reading.value
            previous[.chart(number)] = reading.before
        }
        return (values, previous)
    }
}

/// One number a chart gives, and the one it is set against.
public struct ChartReading: Hashable, Sendable {
    public var value: Double
    public var before: Double?

    public init(value: Double, before: Double? = nil) {
        self.value = value
        self.before = before
    }
}

/// A number a card can take from a chart: which, what it is ("今天", "30 天合计"), and how it reads now.
public struct ChartChoice: Hashable, Sendable {
    public var pick: ChartNumber.Pick
    public var label: String
    public var reading: ChartReading
    public var format: ValueFormat
}

extension InsightResult.Shape {
    /// The numbers a card can take from this chart, latest first; none for a chart without one number to show.
    /// `zone` is the project's, which the chart's dates are counted in. A chart of people
    /// (`InsightTile.countsPeople`) has no sum: someone there on two days is one person, not two.
    public func choices(zone: TimeZone, now: Date = Date(), people: Bool = false) -> [ChartChoice] {
        guard let format = numberFormat else { return [] }
        return ChartNumber.Pick.allCases.filter { $0 != .total || !people }.compactMap { pick in
            reading(pick).map { ChartChoice(pick: pick, label: label(pick, zone: zone, now: now), reading: $0, format: format) }
        }
    }

    /// The number `pick` takes from this chart; nil when the chart has no such number.
    public func reading(_ pick: ChartNumber.Pick) -> ChartReading? {
        switch self {
        case .numbers(let numbers, _):
            guard pick == .latest, let first = numbers.first else { return nil }
            return ChartReading(value: first.value, before: first.previous)
        case .split(let parts, _):
            guard pick == .latest, !parts.isEmpty else { return nil }
            return ChartReading(value: parts.reduce(0) { $0 + $1.value })
        case .chart(let chart):
            guard case .dates = chart.axis, !chart.percentStack else { return nil }
            return Self.reading(pick, of: chart.totals, addsUp: chart.format.addsUp)
        case .lifecycle(let lifecycle):
            let active = lifecycle.labels.indices.map { lifecycle.new[$0] + lifecycle.returning[$0] + lifecycle.resurrecting[$0] }
            return Self.reading(pick, of: active, addsUp: false)
        case .funnel(let funnel):
            guard pick == .latest, let conversion = funnel.conversion else { return nil }
            return ChartReading(value: conversion)
        case .retention(let retention):
            guard pick == .latest, retention.mean.count > 1, let rate = retention.mean[1] else { return nil }
            return ChartReading(value: rate)
        case .ranking, .table, .paths, .empty:
            return nil
        }
    }

    /// How the chart's single numbers are written; nil for a chart that has none.
    var numberFormat: ValueFormat? {
        switch self {
        case .numbers(_, let format), .split(_, let format): format
        case .chart(let chart): chart.format
        case .lifecycle: .number
        case .funnel, .retention: .fraction
        case .ranking, .table, .paths, .empty: nil
        }
    }

    /// A period's number, set against the period before; the whole span when it adds up.
    private static func reading(_ pick: ChartNumber.Pick, of values: [Double], addsUp: Bool) -> ChartReading? {
        let count = values.count
        switch pick {
        case .latest:
            guard count > 0 else { return nil }
            return ChartReading(value: values[count - 1], before: count > 1 ? values[count - 2] : nil)
        case .previous:
            guard count > 1 else { return nil }
            return ChartReading(value: values[count - 2], before: count > 2 ? values[count - 3] : nil)
        case .total:
            guard addsUp, count > 1 else { return nil }
            return ChartReading(value: values.reduce(0, +))
        }
    }

    /// What `pick` is in this chart: its period ("今天", "上周"), the span ("30 天合计"), or what the one number is;
    /// after the series it is taken from when several are side by side ("iOS · 今天").
    private func label(_ pick: ChartNumber.Pick, zone: TimeZone, now: Date) -> String {
        guard case .chart(let chart) = self, let lead = chart.leadSeries else { return period(pick, zone: zone, now: now) }
        return [lead, period(pick, zone: zone, now: now)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func period(_ pick: ChartNumber.Pick, zone: TimeZone, now: Date) -> String {
        let dates: (labels: [String], interval: String)? = switch self {
        case .chart(let chart): if case .dates(let interval) = chart.axis { (chart.labels, interval) } else { nil }
        case .lifecycle(let lifecycle): (lifecycle.labels, lifecycle.interval)
        default: nil
        }
        guard let dates else { return glance(zone: zone, now: now).note ?? "" }
        let count = dates.labels.count
        switch pick {
        case .latest: return Self.period(dates.labels.last, interval: dates.interval, zone: zone, now: now) ?? ""
        case .previous: return Self.period(count > 1 ? dates.labels[count - 2] : nil, interval: dates.interval, zone: zone, now: now) ?? ""
        case .total: return Self.span(count, interval: dates.interval)
        }
    }

    /// The chart as a surface's days (`SurfaceNumbers.board`): one count a day, the last 14 with today last; nil
    /// for a chart that is not that, or whose series are side by side.
    public func surfaceDays(zone: TimeZone, now: Date = Date()) -> [Int]? {
        guard case .chart(let chart) = self, case .dates(let interval) = chart.axis, interval == "day", !chart.percentStack, chart.leadSeries == nil,
              chart.format.unit == .number, let last = chart.labels.last, Self.daysAgo(last, zone: zone, now: now) == 0 else { return nil }
        return chart.totals.suffix(Self.sparkLength).map { Int($0.rounded()) }
    }

    /// "30 天合计": a span of periods added up.
    static func span(_ count: Int, interval: String) -> String {
        switch interval {
        case "hour": String(localized: "\(count) 小时合计", bundle: .module)
        case "week": String(localized: "\(count) 周合计", bundle: .module)
        case "month": String(localized: "\(count) 个月合计", bundle: .module)
        default: String(localized: "\(count) 天合计", bundle: .module)
        }
    }
}

extension InsightTile {
    /// Whether the chart counts people (unique users, weekly or monthly active, unique sessions or groups) rather
    /// than events.
    public var countsPeople: Bool {
        guard kind == .trends, let query else { return false }
        let people: Set = ["dau", "weekly_active", "monthly_active", "unique_group", "unique_session"]
        return DashboardReading.seriesEvents(query).contains { people.contains($0.math ?? "") }
    }
}

extension CardLayout {
    /// `number` on the card: in place of the same number of the same chart (renamed), else in the first free place;
    /// nil when the card has no room.
    public func pinning(_ number: ChartNumber) -> CardLayout? {
        let same = slots.first { slot in
            if case .chart(let other) = self[slot] { other.tile == number.tile && other.pick == number.pick } else { false }
        }
        guard let slot = same ?? openings.first else { return nil }
        return placing(.chart(number), at: slot)
    }
}

extension Project {
    /// Drops the charts no number on the card and no surface is taken from any more.
    public mutating func keepCardChartsInUse() {
        let numbers = card.metrics.compactMap { metric -> Int? in
            if case .chart(let number) = metric { number.tile } else { nil }
        }
        let used = Set(numbers + (metrics.surfaces ?? []).compactMap(\.chart))
        cardCharts.removeAll { !used.contains($0.id) }
    }
}
