import Charts
import SnuffleKit
import SwiftUI

// How each kind of PostHog dashboard tile draws on a phone: ink on paper, one big number where the chart has one,
// and as few words as the numbers allow.

/// Writes a chart's x-axis labels: dates as the person writes them, periods as counts, seconds as durations.
enum AxisText {
    /// Short, for under the axis.
    static func short(_ label: String, _ axis: InsightResult.Chart.Axis) -> String {
        switch axis {
        case .dates(let interval):
            return InsightResult.day(label).map { Format.period($0, interval: interval) } ?? label
        case .counts:
            return label
        case .durations:
            return Double(label).map(Format.duration) ?? label
        case .categories:
            return label.count > 14 ? String(label.prefix(13)) + "…" : label
        }
    }

    /// Long, for the readout above the chart.
    static func long(_ label: String, _ axis: InsightResult.Chart.Axis) -> String {
        switch axis {
        case .dates(let interval):
            return InsightResult.day(label).map { Format.period($0, interval: interval, long: true) } ?? label
        case .counts(let interval):
            return Int(label).map { periods($0, interval) } ?? label
        case .durations:
            return short(label, axis)
        case .categories:
            return label
        }
    }

    /// "3 天", "2 周": how many periods.
    static func periods(_ count: Int, _ interval: String) -> String {
        switch interval.lowercased() {
        case "hour": String(localized: "\(count) 小时")
        case "week": String(localized: "\(count) 周")
        case "month": String(localized: "\(count) 个月")
        default: String(localized: "\(count) 天")
        }
    }

    /// "第 1 天", "第 2 周": a period after the first, for retention.
    static func period(_ index: Int, _ period: String) -> String {
        switch period.lowercased() {
        case "hour": String(localized: "第 \(index) 小时")
        case "week": String(localized: "第 \(index) 周")
        case "month": String(localized: "第 \(index) 个月")
        default: String(localized: "第 \(index) 天")
        }
    }

}

// MARK: Single numbers, parts and rankings

struct NumbersView: View {
    var numbers: [InsightResult.NamedNumber]
    var format: ValueFormat

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 12) {
            ForEach(Array(numbers.enumerated()), id: \.offset) { _, number in
                let text = format.text(number.value)
                VStack(alignment: .leading, spacing: 2) {
                    if numbers.count > 1 {
                        Text(verbatim: number.name).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                    Text(verbatim: text)
                        .font(Typeface.number(NumberSize.fit(text, base: numbers.count > 1 ? 28 : 40)))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if let previous = number.previous, let change = Metric.change(number.value, from: previous) {
                        Text(change.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(change.tone.color)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Parts of a whole: one bar split by colour, and a row per part.
struct SplitView: View {
    var parts: [InsightResult.NamedNumber]
    var format: ValueFormat

    var body: some View {
        let shown = Array(parts.prefix(6))
        let colors = SeriesStyle.colors(shown.map(\.name))
        let total = parts.map(\.value).reduce(0, +)
        let share = { (value: Double) in total > 0 ? value / total : 0 }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { index, part in
                        Capsule().fill(colors[index])
                            .frame(width: max(3, (geometry.size.width - CGFloat(shown.count - 1) * 2) * share(part.value)))
                    }
                }
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            ForEach(Array(shown.enumerated()), id: \.offset) { index, part in
                HStack(spacing: 6) {
                    Circle().fill(colors[index]).frame(width: 8, height: 8)
                    Text(verbatim: PlatformStyle.name(part.name)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    Spacer()
                    Text(verbatim: format.text(part.value)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(Format.percent(share(part.value))).font(.system(size: 12)).foregroundStyle(Palette.ink2).frame(minWidth: 44, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Values largest first (or in the order the query sorts them), each with a bar against the largest.
struct RankingView: View {
    var items: [InsightResult.NamedNumber]
    var format: ValueFormat
    static let shown = 8

    var body: some View {
        // Against the largest as it is: rates like 0.2 and 0.1 fill the whole bar and half of it.
        let top = items.map { abs($0.value) }.max() ?? 0
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(items.prefix(Self.shown).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: PlatformStyle.name(item.name)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: format.text(item.value)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    }
                    ShareBar(share: top > 0 ? abs(item.value) / top : 0)
                }
                .accessibilityElement(children: .combine)
            }
            if items.count > Self.shown {
                Text("还有 \(items.count - Self.shown) 项").font(.system(size: 12)).foregroundStyle(Palette.ink2)
            }
        }
    }
}

/// A thin bar filled to a share.
struct ShareBar: View {
    var share: Double
    var height: CGFloat = 6
    var color: Color = Palette.ink

    var body: some View {
        Capsule().fill(Palette.pill)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(color).frame(width: max(height, geometry.size.width * min(1, max(0, share))))
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: Charts along an axis

/// Bars, lines or areas, with a readout of the point touched (the latest until then) and a legend that shrinks to fit.
struct SeriesChartView: View {
    var chart: InsightResult.Chart
    var title: String
    // Worked out once per chart rather than on every frame of a drag.
    private let names: [String]
    private let colors: [Color]
    private let plotted: [[Double]]
    private let labelWidth: CGFloat
    @State private var selected: String?
    @State private var plotWidth: CGFloat = 300

    init(chart: InsightResult.Chart, title: String) {
        self.chart = chart
        self.title = title
        names = chart.series.map(\.name)
        colors = SeriesStyle.colors(names)
        plotted = chart.plotted
        // The longest axis label's width in the axis font.
        let longest = chart.labels.map { AxisText.short($0, chart.axis) }.max { $0.count < $1.count } ?? ""
        labelWidth = ceil((longest as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption2)]).width)
    }

    private var stacks: Bool { chart.style == .stackedBars || chart.style == .areas }

    var body: some View {
        let index = selected.flatMap { chart.labels.firstIndex(of: $0) } ?? chart.labels.count - 1
        VStack(alignment: .leading, spacing: 10) {
            if index >= 0 { readout(at: index) }
            plot
                .frame(height: 150)
                .accessibilityLabel(Text(verbatim: title))
        }
    }

    private func value(_ series: InsightResult.NamedSeries, _ index: Int) -> Double { series.values[safe: index] ?? 0 }

    @ViewBuilder
    private func readout(at index: Int) -> some View {
        let label = chart.labels[index]
        let headline: Double? = stacks ? chart.series.reduce(0) { $0 + value($1, index) } : chart.series.count == 1 ? value(chart.series[0], index) : nil
        let previous = chart.previous.first.map { value($0, index) }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let headline {
                Text(verbatim: chart.format.text(headline)).font(Typeface.number(30)).foregroundStyle(Palette.ink).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: AxisText.long(label, chart.axis)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                    if chart.series.count == 1, let previous, let change = Metric.change(value(chart.series[0], index), from: previous) {
                        Text(change.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(change.tone.color)
                    }
                }
                if chart.series.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        legend(index, compact: false, named: true)
                        legend(index, compact: true, named: true)
                        legend(index, compact: true, named: false)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: chart.series.map { PlatformStyle.name($0.name) + " " + chart.format.text(value($0, index)) }.joined(separator: ", ")))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func legend(_ index: Int, compact: Bool, named: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(chart.series.enumerated()), id: \.offset) { offset, series in
                HStack(spacing: 4) {
                    Circle().fill(colors[offset]).frame(width: 7, height: 7)
                    Text(verbatim: (named ? PlatformStyle.name(series.name) + " " : "") + chart.format.text(value(series, index), compact: compact))
                }
            }
            if chart.hidden > 0 {
                Text(verbatim: "+\(chart.hidden)")
            }
        }
    }

    private var plot: some View {
        let placed = StackedChart.axisLabels(chart.labels, plotWidth: plotWidth, labelWidth: labelWidth)
        return Chart {
            ForEach(Array(chart.series.enumerated()), id: \.offset) { offset, series in
                ForEach(Array(chart.labels.enumerated()), id: \.offset) { index, label in
                    mark(series, label: label, value: plotted[offset][index])
                }
            }
            ForEach(Array(chart.previous.enumerated()), id: \.offset) { _, series in
                ForEach(Array(chart.labels.enumerated()), id: \.offset) { index, label in
                    LineMark(x: .value("横轴", label), y: .value("数", value(series, index)), series: .value("部分", series.name + " ←"))
                        .foregroundStyle((names.firstIndex(of: series.name).map { colors[$0] } ?? Palette.ink).opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        .interpolationMethod(.monotone)
                }
            }
            if let selected {
                RuleMark(x: .value("横轴", selected)).foregroundStyle(Palette.faint).lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartForegroundStyleScale(domain: names, range: colors)
        .chartLegend(.hidden)
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: chart.labels) { value in
                if let label = value.as(String.self), let anchor = placed[label] {
                    AxisValueLabel(anchor: anchor) { Text(verbatim: AxisText.short(label, chart.axis)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Palette.line)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(verbatim: chart.percentStack ? Format.percent(number) : chart.format.text(number, compact: true))
                    }
                }
            }
        }
        .chartPlotStyle { plot in
            plot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
        }
    }

    /// `value` as plotted: a 100% stack's are shares already (`Chart.plotted`).
    @ChartContentBuilder
    private func mark(_ series: InsightResult.NamedSeries, label: String, value: Double) -> some ChartContent {
        let faded = selected != nil && selected != label
        switch chart.style {
        case .stackedBars:
            BarMark(x: .value("横轴", label), y: .value("数", value), stacking: .standard)
                .foregroundStyle(by: .value("部分", series.name))
                .opacity(faded ? 0.45 : 1)
        case .groupedBars:
            BarMark(x: .value("横轴", label), y: .value("数", value))
                .foregroundStyle(by: .value("部分", series.name))
                .position(by: .value("部分", series.name))
                .opacity(faded ? 0.45 : 1)
        case .lines:
            LineMark(x: .value("横轴", label), y: .value("数", value), series: .value("部分", series.name))
                .foregroundStyle(by: .value("部分", series.name))
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.monotone)
        case .areas:
            AreaMark(x: .value("横轴", label), y: .value("数", value), stacking: .standard)
                .foregroundStyle(by: .value("部分", series.name))
                .interpolationMethod(.monotone)
        }
    }
}

// MARK: Funnels

/// Steps as bars against the first, with how many reached each and the share of everyone who started.
struct FunnelView: View {
    var funnel: InsightResult.Funnel
    static let breakdowns = 4

    var body: some View {
        let first = max(1, funnel.steps.first?.count ?? 1)
        VStack(alignment: .leading, spacing: 12) {
            if let conversion = funnel.conversion {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Format.percent(conversion)).font(Typeface.number(36)).foregroundStyle(Palette.ink)
                    Text("走完全程").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2)
                }
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(funnel.steps.enumerated()), id: \.offset) { index, step in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "\(index + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.ink2).frame(width: 12, alignment: .leading)
                            Text(verbatim: step.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                            if let median = step.medianSeconds, index > 0 {
                                Label {
                                    Text(verbatim: Format.duration(median))
                                } icon: {
                                    Image(systemName: "clock")
                                }
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.ink2)
                                .lineLimit(1)
                                .accessibilityLabel(Text("中位用时 \(Format.duration(median))"))
                            }
                            Spacer(minLength: 6)
                            Text(verbatim: Format.number(Int(step.count.rounded()))).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                            Text(Format.percent(step.count / first)).font(.system(size: 12)).foregroundStyle(Palette.ink2).frame(minWidth: 40, alignment: .trailing)
                        }
                        ShareBar(share: step.count / first, height: 8)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !funnel.breakdowns.isEmpty {
                Divider().overlay(Palette.line)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(funnel.breakdowns.prefix(Self.breakdowns).enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Text(verbatim: PlatformStyle.name(item.name)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: Format.number(Int(item.entered.rounded()))).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                            Text(verbatim: item.conversion.map(Format.percent) ?? "–").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if funnel.breakdowns.count > Self.breakdowns {
                        Text("还有 \(funnel.breakdowns.count - Self.breakdowns) 项").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                    }
                }
            }
        }
    }
}

// MARK: Retention

/// Cohorts down the side, periods along the top, each cell shaded by the share who came back; the mean row on top. A
/// period under way is outlined, not filled: its share is still growing.
struct RetentionView: View {
    var retention: InsightResult.Retention
    /// The newest cohorts; older ones are in PostHog.
    static let rows = 10
    static let label: CGFloat = 52
    static let size: CGFloat = 40
    static let cell: CGFloat = 30

    private var periods: Int { max(retention.mean.count, retention.rows.map(\.rates.count).max() ?? 0) }
    /// The largest share after the first period: the darkest cell.
    private var top: Double {
        max(0.01, (retention.rows.flatMap { $0.rates.dropFirst().compactMap { $0 } } + retention.mean.dropFirst().compactMap { $0 }).max() ?? 0.01)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let next = retention.mean[safe: 1] ?? nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Format.percent(next)).font(Typeface.number(36)).foregroundStyle(Palette.ink)
                    Text(verbatim: AxisText.period(1, retention.period)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2)
                }
                .accessibilityElement(children: .combine)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 3) {
                        Color.clear.frame(width: Self.label, height: 1)
                        Image(systemName: "person.2").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink2)
                            .frame(width: Self.size, alignment: .trailing)
                        ForEach(1..<max(2, periods), id: \.self) { period in
                            Text(verbatim: "\(period)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink2)
                                .frame(width: Self.cell)
                        }
                    }
                    .accessibilityHidden(true)
                    row(label: String(localized: "平均"), size: retention.rows.reduce(0) { $0 + $1.size }, rates: retention.mean, partial: nil, bold: true)
                    ForEach(Array(retention.rows.suffix(Self.rows).enumerated()), id: \.offset) { _, item in
                        row(label: label(item), size: item.size, rates: item.rates, partial: item.partial, bold: false)
                    }
                }
            }
        }
    }

    private func label(_ row: InsightResult.Retention.Row) -> String {
        if !row.label.isEmpty { return PlatformStyle.name(row.label) }
        guard let date = row.date else { return "–" }
        return Format.period(date, interval: retention.period.lowercased() == "week" ? "day" : retention.period)
    }

    private func row(label: String, size: Double, rates: [Double?], partial: Int?, bold: Bool) -> some View {
        HStack(spacing: 3) {
            Text(verbatim: label).font(.system(size: 11, weight: bold ? .bold : .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                .frame(width: Self.label, alignment: .leading)
            // Some locales (German) never shorten thousands, so the count shrinks to fit.
            Text(verbatim: Format.compact(Int(size.rounded()))).font(.system(size: 11, weight: bold ? .bold : .regular)).foregroundStyle(Palette.ink2)
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: Self.size, alignment: .trailing)
            ForEach(1..<max(2, periods), id: \.self) { period in
                cell(rates[safe: period] ?? nil, partial: period == partial, bold: bold)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ([label, Format.number(Int(size.rounded()))] + (1..<max(2, periods)).compactMap { period in
            (rates[safe: period] ?? nil).map {
                AxisText.period(period, retention.period) + " " + Format.percent($0) + (period == partial ? " " + String(localized: "（还没过完）") : "")
            }
        }).joined(separator: ", ")))
    }

    @ViewBuilder
    private func cell(_ rate: Double?, partial: Bool, bold: Bool) -> some View {
        if let rate, partial {
            Text(verbatim: Format.decimal(rate * 100, digits: 0))
                .font(.system(size: 10, weight: bold ? .bold : .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(width: Self.cell, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.ink2.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
        } else if let rate {
            let strength = 0.06 + 0.74 * min(1, rate / top)
            Text(verbatim: Format.decimal(rate * 100, digits: 0))
                .font(.system(size: 10, weight: bold ? .bold : .semibold))
                // Where each text colour keeps 4.5:1 against the shade.
                .foregroundStyle(strength >= 0.56 ? Palette.card : Palette.ink)
                .frame(width: Self.cell, height: 22)
                .background(Palette.ink.opacity(strength), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        } else {
            Color.clear.frame(width: Self.cell, height: 22)
        }
    }
}

// MARK: Lifecycle

/// New, returning and resurrecting people stacked above zero, dormant ones below.
struct LifecycleView: View {
    var lifecycle: InsightResult.Lifecycle
    var title: String
    @State private var selected: String?
    @State private var plotWidth: CGFloat = 300

    private struct Part: Identifiable {
        var id: String
        var name: String
        var color: Color
        var values: [Double]
    }

    private var parts: [Part] {
        [
            Part(id: "new", name: String(localized: "新增"), color: Palette.up, values: lifecycle.new),
            Part(id: "returning", name: String(localized: "持续活跃"), color: Palette.ink, values: lifecycle.returning),
            Part(id: "resurrecting", name: String(localized: "回流"), color: Palette.warn, values: lifecycle.resurrecting),
            Part(id: "dormant", name: String(localized: "流失"), color: Palette.badLine, values: lifecycle.dormant)
        ]
    }

    var body: some View {
        let index = selected.flatMap { lifecycle.labels.firstIndex(of: $0) } ?? lifecycle.labels.count - 1
        let axis = InsightResult.Chart.Axis.dates(interval: lifecycle.interval)
        let placed = StackedChart.axisLabels(lifecycle.labels, plotWidth: plotWidth, labelWidth: 34)
        VStack(alignment: .leading, spacing: 10) {
            if index >= 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: AxisText.long(lifecycle.labels[index], axis)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                        ForEach(parts) { part in
                            HStack(spacing: 5) {
                                Circle().fill(part.color).frame(width: 7, height: 7)
                                Text(verbatim: part.name).foregroundStyle(Palette.ink2)
                                Text(verbatim: Format.number(Int(abs(part.values[safe: index] ?? 0).rounded()))).fontWeight(.semibold).foregroundStyle(Palette.ink)
                            }
                            .font(.system(size: 12))
                            .lineLimit(1)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Chart {
                ForEach(parts) { part in
                    ForEach(Array(lifecycle.labels.enumerated()), id: \.offset) { offset, label in
                        BarMark(x: .value("横轴", label), y: .value("数", part.values[safe: offset] ?? 0))
                            .foregroundStyle(by: .value("部分", part.name))
                            .opacity(selected == nil || selected == label ? 1 : 0.45)
                    }
                }
                RuleMark(y: .value("数", 0)).foregroundStyle(Palette.ink2).lineStyle(StrokeStyle(lineWidth: 1))
            }
            .chartForegroundStyleScale(domain: parts.map(\.name), range: parts.map(\.color))
            .chartLegend(.hidden)
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: lifecycle.labels) { value in
                    if let label = value.as(String.self), let anchor = placed[label] {
                        AxisValueLabel(anchor: anchor) { Text(verbatim: AxisText.short(label, axis)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Palette.line)
                    AxisValueLabel {
                        if let number = value.as(Double.self) { Text(verbatim: Format.compact(Int(number.rounded()))) }
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
            }
            .frame(height: 160)
            .accessibilityLabel(Text(verbatim: title))
        }
    }
}

// MARK: Paths

/// The paths most people took, one row each.
struct PathsView: View {
    var paths: [InsightResult.Path]

    var body: some View {
        let top = max(1, paths.map(\.count).max() ?? 1)
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: path.steps.joined(separator: " → "))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(verbatim: Format.number(Int(path.count.rounded()))).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
                    }
                    ShareBar(share: path.count / top, height: 4)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: Tables and text

struct TableView: View {
    var columns: [String]
    var rows: [[String]]
    static let shown = 10

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    ForEach(columns, id: \.self) { column in
                        Text(verbatim: column).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink2)
                    }
                }
                Divider()
                ForEach(Array(rows.prefix(Self.shown).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(verbatim: cell).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(1)
                        }
                    }
                }
            }
        }
        if rows.count > Self.shown {
            Text("还有 \(rows.count - Self.shown) 行，在 PostHog 里看全部").font(.system(size: 12)).foregroundStyle(Palette.ink2)
        }
    }
}

/// A dashboard's text card: its first heading as a section title, the rest as a short note.
struct DashboardTextView: View {
    var text: String

    var body: some View {
        let parsed = Self.split(text)
        VStack(alignment: .leading, spacing: 4) {
            if let heading = parsed.heading {
                Text(Self.markdown(heading)).font(Typeface.title(20)).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            if !parsed.body.isEmpty {
                Text(Self.markdown(parsed.body)).font(.system(size: 13)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The first line when it is a Markdown heading (or bold on its own), and what follows.
    static func split(_ text: String) -> (heading: String?, body: String) {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        guard let first = lines.first else { return (nil, "") }
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if first.hasPrefix("#") {
            return (first.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), rest)
        }
        if first.hasPrefix("**"), first.hasSuffix("**"), first.count > 4 {
            return (String(first.dropFirst(2).dropLast(2)), rest)
        }
        return (nil, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
