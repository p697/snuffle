import Charts
import SnuffleKit
import SwiftUI

/// Local view state for a snapshot of a shared answer. It never changes the result or a stored step.
struct AskChartSelection: Hashable {
    var day: Int?
    var expanded = false
    var otherBaseline = false
    var callId: String?
    var companionCallId: String?
    var row: Int?
    var date: String?
    var detailCallId: String?
    var detailRow: Int?
    var detailDate: String?

    /// A highlight shown by default has no selection. Re-selecting an already attached chart updates only
    /// its condition. This comparison runs during gestures and needs just the four composer entries.
    func matches(_ chart: AskAttachment, in attached: [AskAttachment], panel: AskExploration.Panel? = nil) -> Bool {
        guard let current = attached.first(where: { $0.id == chart.id }) else { return false }
        if otherBaseline {
            guard let other = current.selectedRevenue else { return false }
            return other == chart.chart?.alternateRevenue
        }
        if let date {
            guard current.selection?["date"]?.text == date else { return false }
            let names = current.selection?["series"]?.items?.compactMap { $0["name"]?.text }
            return names == (companionCallId == nil ? panel?.labels : nil)
        }
        if let day { return current.selection?["retentionDay"]?.int == day }
        return current.selection == chart.selection
    }

    /// Only an explicit choice goes with the question. Both charts must contain the chosen day.
    func applying(to charts: [AskAttachment], panel: AskExploration.Panel? = nil) -> [AskAttachment] {
        if otherBaseline, charts.count == 1, let panel {
            return [charts[0].focusedOnOtherBaseline(for: panel)]
        }
        if let date {
            let picked = charts.map { $0.focused(onDate: date, panel: charts.count == 1 ? panel : nil) }
            return picked.allSatisfy { $0.selection != nil } ? picked : charts
        }
        if let day, charts.count == 1 {
            return [charts[0].focused(onRetentionDay: day)]
        }
        return charts
    }
}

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
    var evidence: AskStep?
    var snapshot: AskChartSelection?
    var onSelection: ((AskChartSelection) -> Void)?
    /// Only a standalone attachment preview has no answer to hold its selection.
    @State private var localChoice = AskChartSelection()
    private var choice: AskChartSelection { snapshot ?? localChoice }
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stillFigures) private var still
    /// The bars grow in once the chart is on screen; in a picture they are grown from the start.
    @State private var growing = false
    private var grown: Bool { growing || still }

    private func heading(_ selection: AskChartSelection) -> AskChartHeading {
        AskChartHeading(title: title, source: source, attachments: [attachment].compactMap { $0 },
                        sources: [evidence].compactMap { $0 }, selection: selection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Ratings name their stores themselves, and are the stores' own, not the reviews the step read.
            if visual.kind != .ratings && visual.kind != .trend { heading(choice) }
            switch visual.kind {
            case .trend:
                AskTrend(visual: visual, title: title, grown: grown, snapshot: snapshot?.date, onSelection: { date in
                    onSelection?(.init(callId: evidence?.id, date: date))
                }) { date in
                    heading(.init(callId: evidence?.id, date: date))
                }
            case .bars: bars
            case .funnel: if let funnel = visual.funnel { FunnelView(funnel: funnel) }
            case .retention:
                if let retention = visual.retention {
                    if let days = visual.retentionDays, !days.isEmpty {
                        AskRetentionDays(retention: retention, days: days, still: still, selection: choice) { change in
                            var next = change
                            next.callId = evidence?.id
                            if let onSelection { onSelection(next) } else { localChoice = next }
                        }
                    } else {
                        RetentionView(retention: retention)
                    }
                }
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
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.86)) { growing = true }
        }
    }

    // MARK: Bars

    private var bars: some View {
        let top = visual.points.map(\.value).max() ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(visual.points.enumerated()), id: \.offset) { index, point in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: name(point.label))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let change = change(point) {
                            Text(verbatim: (change > 0 ? "▲ " : "▼ ") + Format.percent(abs(change)))
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundStyle(change < 0 ? Palette.bad : Palette.up)
                                .fixedSize()
                        }
                        Text(verbatim: visual.text(point.value))
                            .font(Typeface.number(18))
                            .foregroundStyle(Palette.ink)
                            .fixedSize()
                    }
                    ShareBar(share: grown && top > 0 ? point.value / top : 0, height: 6, color: index == 0 ? accent : Palette.ink.opacity(0.7), minimumWidth: 0)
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

/// Select a day already read by the phone. The rate and both counts always change together.
private struct AskRetentionDays: View {
    let retention: InsightResult.Retention
    let days: [AskVisual.RetentionDay]
    let still: Bool
    let selection: AskChartSelection
    let onSelection: (AskChartSelection) -> Void
    @Environment(\.accent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var trackedSelection = false
    @State private var trackedExpansion = false

    var body: some View {
        if let selected = days.first(where: { $0.day == selection.day }) ?? days.last {
            VStack(alignment: .leading, spacing: 12) {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: AxisText.period(selected.day, "Day"))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2)
                        Text(verbatim: selected.text)
                            .font(Typeface.number(36)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(Palette.ink)
                    }
                    VStack(spacing: 5) {
                        count(String(localized: "回访"), selected.returned)
                        count(String(localized: "已满 \(Format.number(selected.day)) 天"), selected.eligible)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("askRetentionReading")
                let ceiling = days.map(\.rate).max() ?? 1
                if typeSize.isAccessibilitySize {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 102))], spacing: 6) {
                        columns(selected.day, ceiling: ceiling)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 4) { columns(selected.day, ceiling: ceiling) }
                }
                if still, selection.expanded {
                    cohorts
                } else if !still, retention.rows.count > 1 {
                    // Keep the accessible grid a sibling of its toggle. A DisclosureGroup folds
                    // its content into one button in the transcript's selectable text container.
                    Button {
                        onSelection(.init(day: selection.day, expanded: !selection.expanded))
                        if !selection.expanded && !trackedExpansion {
                            trackedExpansion = true
                            Analytics.askEvidence(.expandCohorts)
                        }
                    } label: {
                        HStack {
                            Text("按周查看")
                            Spacer()
                            Image(systemName: selection.expanded ? "chevron.down" : "chevron.forward")
                                .font(.footnote.weight(.semibold))
                        }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(selection.expanded ? Text("收起") : Text("展开"))
                    .accessibilityIdentifier("askRetentionWeeks")
                    if selection.expanded { cohorts }
                }
            }
        }
    }

    private var cohorts: some View {
        let periods = retention.mean.indices.dropFirst().filter { retention.mean[$0] != nil }
        return RetentionView(retention: retention, gridPeriods: periods)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("askRetentionCohorts")
    }

    private func count(_ label: String, _ value: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: label).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(verbatim: Format.number(value)).monospacedDigit().bold().foregroundStyle(Palette.ink)
                .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
        }
        .font(.footnote)
    }

    private func columns(_ selected: Int, ceiling: Double) -> some View {
        ForEach(days) { day in
            let active = day.day == selected
            Button {
                guard selection.day != day.day else { return }
                onSelection(.init(day: day.day, expanded: selection.expanded))
                if !active && !trackedSelection {
                    trackedSelection = true
                    Analytics.askEvidence(.selectDay)
                }
            } label: {
                VStack(spacing: 6) {
                    Text(verbatim: day.text)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(active ? Palette.ink : Palette.ink2)
                        .lineLimit(1).minimumScaleFactor(0.72)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(active ? accent : Palette.ink.opacity(0.28))
                        .frame(width: 17, height: ceiling > 0 ? 58 * day.rate / ceiling : 0)
                        .frame(height: 58, alignment: .bottom)
                    Text(verbatim: AxisText.period(day.day, "Day"))
                        .font(.caption.weight(active ? .bold : .regular))
                        .foregroundStyle(active ? Palette.ink : Palette.ink2)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(active ? Palette.pill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: AxisText.period(day.day, "Day")))
            .accessibilityValue(Text(verbatim: [day.text,
                String(localized: "回访") + " " + Format.number(day.returned),
                String(localized: "已满 \(Format.number(day.day)) 天") + " " + Format.number(day.eligible)
            ].joined(separator: ", ")))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("askRetentionDay-\(day.day)")
        }
    }
}

/// Keep the peak and latest values above the plot so adjacent bars and long amounts never collide.
private struct AskTrend: View {
    let visual: AskVisual
    let title: String
    let grown: Bool
    let snapshot: String?
    let onSelection: (String?) -> Void
    let heading: (String?) -> AskChartHeading
    @Environment(\.accent) private var accent
    @State private var selected: String?
    @State private var trackedSelection = false

    // Format once for both the marks' VoiceOver values and the readout, outside the drag updates.
    private let readings: [String: (day: String, value: String)]
    private let peak: AskVisual.Point?
    private let range: ClosedRange<Double>

    init(visual: AskVisual, title: String, grown: Bool, snapshot: String?,
         onSelection: @escaping (String?) -> Void, heading: @escaping (String?) -> AskChartHeading) {
        self.visual = visual
        self.title = title
        self.grown = grown
        self.snapshot = snapshot
        self.onSelection = onSelection
        self.heading = heading
        let points = visual.points
        readings = points.reduce(into: [:]) { result, point in
            let day = visual.partialLast && point == points.last
                ? String(localized: "今天") : AxisText.short(point.label, .dates(interval: "day"))
            result[point.label] = (day, visual.text(point.value))
        }
        peak = points.dropLast(visual.partialLast ? 1 : 0).max { $0.value < $1.value }
        let values = points.map(\.value)
        let low = min(0, values.min() ?? 0)
        let high = max(0, values.max() ?? 0)
        range = low...(high > low ? high : 1)
    }

    var body: some View {
        let points = visual.points
        if let last = points.last {
            let peak = peak ?? last
            let focus = (snapshot ?? selected).flatMap { key in points.first { $0.label == key } }
            let shown = focus ?? peak
            heading(focus?.label)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                reading(shown, primary: true)
                Spacer(minLength: 0)
                if focus == nil && peak != last { reading(last, primary: false) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("askTrendReading")

            CategoryChart(labels: points.map(\.label), selected: $selected, caption: day) {
                ForEach(points, id: \.label) { point in
                    BarMark(x: .value("日", point.label), y: .value("数", grown ? point.value : 0), width: .ratio(0.72))
                        .cornerRadius(3)
                        .foregroundStyle(point == shown ? accent : Palette.ink.opacity(visual.partialLast && point == last ? 0.12 : 0.24))
                        .accessibilityLabel(Text(verbatim: day(point.label)))
                        .accessibilityValue(Text(verbatim: readings[point.label]?.value ?? ""))
                }
            }
            .chartYAxis(.hidden)
            .chartYScale(domain: range)
            .frame(height: 104)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityIdentifier("askTrendPlot")
            .onChange(of: selected) { _, date in
                onSelection(date)
                if date != nil && !trackedSelection {
                    trackedSelection = true
                    Analytics.askEvidence(.selectDay)
                }
            }
        }
    }

    private func reading(_ point: AskVisual.Point, primary: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if primary {
                Circle().fill(accent).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            Text(verbatim: day(point.label)).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            Text(verbatim: readings[point.label]?.value ?? "")
                .font(primary ? Typeface.number(30) : .system(size: 13, weight: .bold))
                .foregroundStyle(Palette.ink)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private func day(_ label: String) -> String { readings[label]?.day ?? label }
}
