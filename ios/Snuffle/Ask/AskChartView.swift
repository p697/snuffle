import Charts
import SnuffleKit
import SwiftUI

/// A function result drawn under an answer (`AskVisual`): the days it read as bars, a split ranked against the window
/// before, a funnel or weekly cohorts as a dashboard draws them, or each store's rating as the 商店 tab does. Drawn
/// from what the phone read, so none of its numbers passed through the model.
struct AskChartView: View {
    var visual: AskVisual
    /// The step's title: what was read, in the person's language.
    var title: String
    var source: ConnectorID?
    /// The chart as its answer drew it, which the @ beside the title attaches to the next follow-up.
    var attachment: AskAttachment?
    @Environment(AskStore.self) private var ask
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bars grow in once the chart is on screen.
    @State private var grown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Ratings name their stores themselves, and are the stores' own, not the reviews the step read.
            if visual.kind != .ratings {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if let source { PlatformLogo(platform: source, size: 16) }
                    if let attachment {
                        AskAttachButton(attached: ask.attached.contains { $0.id == attachment.id }) {
                            ask.attachHere(attachment, from: .answer)
                        }
                        .padding(.vertical, -12)
                        .padding(.trailing, -10)
                    }
                }
            }
            switch visual.kind {
            case .trend: trend
            case .bars: bars
            case .funnel: if let funnel = visual.funnel { FunnelView(funnel: funnel) }
            case .retention: if let retention = visual.retention { RetentionView(retention: retention) }
            case .insight:
                // Drawn by `AskInsightView`, as the project's dashboards draw it.
                EmptyView()
            case .ratings:
                HStack(alignment: .top, spacing: 16) {
                    ForEach(visual.ratings ?? []) { rating in
                        RatingSummary(platform: rating.platform, shown: rating.shown, read: true, numberSize: 44)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.86)) { grown = true }
        }
    }

    // MARK: Trend

    /// The highest whole day, marked and labelled: today, not over, never counts as the highest.
    private var peak: Int? {
        let whole = visual.points.indices.filter { !(visual.partialLast && $0 == visual.points.count - 1) }
        return whole.max { visual.points[$0].value < visual.points[$1].value }
    }

    private var trend: some View {
        let points = Array(visual.points.enumerated())
        let last = visual.points.count - 1
        let peak = peak
        // The last day is labelled too, unless it sits so close to the peak that the two labels would run together.
        let lastLabelled = peak.map { $0 == last || Double(last - $0) >= Double(visual.points.count) * 0.12 } ?? true
        // Days as categories, so each bar takes its share of the width.
        return Chart(points, id: \.offset) { index, point in
            BarMark(x: .value("日", point.label), y: .value("数", grown ? point.value : 0), width: .ratio(0.72))
                .cornerRadius(3)
                .foregroundStyle(index == peak ? accent : Palette.ink.opacity(visual.partialLast && index == last ? 0.1 : 0.2))
                .annotation(position: .top, spacing: 4) {
                    if index == peak || (index == last && lastLabelled) {
                        Text(verbatim: visual.text(point.value))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(index == peak ? Palette.ink : Palette.ink2)
                            .fixedSize()
                            .opacity(grown ? 1 : 0)
                    }
                }
        }
        .chartXAxis {
            AxisMarks(values: Array(Set([0, last / 2, last])).sorted().map { visual.points[$0].label }) { value in
                let index = value.as(String.self).flatMap { label in visual.points.firstIndex { $0.label == label } } ?? 0
                AxisValueLabel(anchor: anchor(index, last: last)) {
                    Text(verbatim: day(visual.points[index].label, today: visual.partialLast && index == last))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.ink2)
                }
            }
        }
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...((visual.points.map(\.value).max() ?? 1) * 1.18))
        .frame(height: 128)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: visual.points.map { "\(day($0.label, today: false)) \(visual.text($0.value))" }.joined(separator: ", ")))
    }

    private func anchor(_ index: Int, last: Int) -> UnitPoint {
        index == 0 ? .topLeading : index == last ? .topTrailing : .top
    }

    /// "12/1" for a day written "2026-12-01"; 今天 for today, not over.
    private func day(_ label: String, today: Bool) -> String {
        if today { return String(localized: "今天") }
        return InsightResult.day(label).map { Format.day($0, in: .gmt) } ?? label
    }

    // MARK: Bars

    private var bars: some View {
        let top = visual.points.map(\.value).max() ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(visual.points.enumerated()), id: \.offset) { index, point in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: name(point.label))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let change = change(point) {
                            Text(verbatim: (change > 0 ? "▲ " : "▼ ") + Format.percent(abs(change)))
                                .font(.system(size: 11, weight: .heavy))
                                .foregroundStyle(change < 0 ? Palette.bad : Palette.up)
                                .fixedSize()
                        }
                        Text(verbatim: visual.text(point.value))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .fixedSize()
                    }
                    ShareBar(share: grown && top > 0 ? point.value / top : 0, height: 8, color: index == 0 ? accent : Palette.ink.opacity(0.7))
                        .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.86).delay(Double(index) * 0.05), value: grown)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Against the window before; nil when there was nothing in it.
    private func change(_ point: AskVisual.Point) -> Double? {
        guard let previous = point.previous, previous > 0 else { return nil }
        return (point.value - previous) / previous
    }

    /// A breakdown value as people read it: a part of revenue as the 收入 tab names it.
    private func name(_ label: String) -> String {
        switch visual.split.flatMap(RevenueDetail.Split.init(rawValue:)) {
        case .country?: [MoneyText.flag(label), MoneyText.part(label, of: .country)].compactMap { $0 }.joined(separator: " ")
        case .kind?: MoneyText.kind(label)
        case let split?: MoneyText.part(label, of: split)
        case nil: label == "$direct" ? String(localized: "直接访问") : PlatformStyle.name(label)
        }
    }
}
