import SnuffleKit
import SwiftUI

/// An answer chooses a verified projection. The original step remains the source of the attachment,
/// including when the second panel is expanded or the selection changes.
struct AskExplorationView: View {
    let exploration: AskExploration
    let step: AskStep
    var companion: AskStep?
    var detailSource: AskStep?
    var attachments: [AskAttachment] = []
    var snapshot: AskChartSelection?
    var onSelection: ((AskChartSelection) -> Void)?
    @Environment(\.stillFigures) private var still
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trackedExpansion = false
    @State private var trackedDay = false
    @State private var trackedComparison = false

    private var display: AskChartSelection {
        var state = snapshot ?? AskChartSelection()
        state.callId = exploration.callId
        state.companionCallId = exploration.companionCallId
        state.detailCallId = exploration.detail?.callId
        return state
    }

    private var alternative: AskRevenueComparison? {
        guard exploration.detail == nil, companion == nil else { return nil }
        return step.visual?.comparison(for: exploration.panel)
    }

    var body: some View {
        let comparison = alternative
        let switched = display.otherBaseline ? comparison?.panel : nil
        VStack(alignment: .leading, spacing: 12) {
            section(switched ?? exploration.panel, primary: true, comparison: comparison)
            if let detail = exploration.detail {
                if !still {
                    Button {
                        var next = display
                        next.expanded.toggle()
                        if !next.expanded {
                            next.detailDate = nil
                            next.detailRow = nil
                        }
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            onSelection?(next)
                        }
                        if next.expanded, !trackedExpansion {
                            trackedExpansion = true
                            Analytics.askEvidence(.expandDetail)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(verbatim: detail.question)
                                .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .rotationEffect(.degrees(display.expanded ? 180 : 0))
                        }
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .background(display.expanded ? Palette.track : Palette.card, in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(display.expanded ? Text("收起") : Text("展开"))
                    .accessibilityIdentifier("askPanelDetail")
                } else if display.expanded {
                    Text(verbatim: detail.question).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2)
                }
                if display.expanded {
                    Text(verbatim: detail.answer)
                        .font(.body).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("askPanelDetailText")
                    if let panel = detail.panel {
                        section(panel, primary: false)
                    } else if let detailSource, detailSource.id != step.id {
                        sourceHeader(detailSource)
                    }
                }
            }
        }
    }

    private var title: String {
        if let title = exploration.panel.title, !title.isEmpty { return title }
        guard let companion, companion.title != step.title else { return step.title }
        // "留存 · iOS" beside "留存 · Android" is 留存: the legend names the sides.
        let parts = [step.title, companion.title].map { $0.components(separatedBy: " · ") }
        let shared = parts[0].filter(parts[1].contains)
        return shared.isEmpty ? [step.title, companion.title].joined(separator: " · ") : shared.joined(separator: " · ")
    }

    private func sourceHeader(_ source: AskStep, title: String? = nil) -> some View {
        AskChartHeading(title: title ?? source.title, source: source.source, attachments: [], sources: [source])
    }

    /// The answer above always describes the original read. Change the table and the
    /// attachment together, with a single local way back. A shared snapshot has no buttons.
    private func changeBaseline(_ comparison: AskRevenueComparison) -> some View {
        let button = display.otherBaseline ? String(localized: "恢复原比较")
            : comparison.sameWeekday ? String(localized: "和上周同一天比") : String(localized: "和前一天比")
        return Button {
            var next = display
            next.otherBaseline.toggle()
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                onSelection?(next)
            }
            if next.otherBaseline && !trackedComparison {
                trackedComparison = true
                Analytics.askEvidence(.changeBaseline)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: display.otherBaseline ? "arrow.uturn.backward" : "arrow.left.arrow.right")
                    .font(.footnote.weight(.semibold)).accessibilityHidden(true)
                Text(verbatim: button)
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(display.otherBaseline ? "askRestoreBaseline" : "askOtherBaseline")
    }

    private func section(_ panel: AskExploration.Panel, primary: Bool, comparison: AskRevenueComparison? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if primary {
                AskChartHeading(title: display.otherBaseline && comparison != nil ? String(localized: "收入") : title,
                                source: step.source, attachments: attachments, sources: [step, companion].compactMap { $0 },
                                selection: display, panel: exploration.panel)
            } else if let detailSource, detailSource.id != step.id {
                sourceHeader(detailSource, title: panel.title)
            } else if let title = panel.title {
                Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
            }
            switch panel.style {
            case .days, .rates:
                AskDayPanel(panel: panel, index: primary ? display.row : display.detailRow) { index, switched in
                    var next = display
                    if primary {
                        next.row = index
                        let label = panel.rows[safe: index]?.label
                        // Weeks of cohorts are no condition a follow-up can carry.
                        if panel.style == .rates { next.day = panel.period == "Day" ? label.flatMap { Int($0) } : nil } else { next.date = label }
                    } else {
                        next.detailRow = index
                        next.detailDate = panel.rows[safe: index]?.label
                    }
                    onSelection?(next)
                    if switched && !trackedDay {
                        trackedDay = true
                        Analytics.askEvidence(.selectDay)
                    }
                }
            case .change:
                if let comparison, display.otherBaseline {
                    let total = AskExploration.Row(label: String(localized: "合计"), values: [comparison.baseline, comparison.amount])
                    AskChangePanel(panel: .init(style: .change, labels: panel.labels, rows: [total] + panel.rows,
                                                money: true, currency: comparison.currency))
                } else {
                    AskChangePanel(panel: panel)
                }
            case .split, .versus:
                if panel.style == .versus { AskVersusPanel(panel: panel) } else { AskPartsPanel(panel: panel) }
                if panel.partialLast {
                    Text(verbatim: String(localized: "今天") + " " + String(localized: "（还没过完）"))
                        .font(.footnote).foregroundStyle(Palette.ink2)
                }
            case .stages: AskStagesPanel(panel: panel)
            }
            if let comparison, !still {
                Divider()
                changeBaseline(comparison)
            } else if let caption = panel.caption, !caption.isEmpty {
                Text(verbatim: caption)
                    .font(.footnote).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .overlay {
            if still { RoundedRectangle(cornerRadius: Corner.card, style: .continuous).strokeBorder(Palette.line) }
        }
    }
}

/// The two sides of a comparison: the first in ink, the second in the accent.
private struct AskSide: View {
    let name: String
    let index: Int
    @Environment(\.accent) private var accent

    static func tint(_ index: Int, accent: Color) -> Color { index == 0 ? Palette.ink : accent }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(Self.tint(index, accent: accent)).frame(width: 9, height: 9)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
            Text(verbatim: name).font(.footnote).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Days, or for retention the days or weeks after joining, with one or two bars each.
/// A tap changes the readout. Buttons leave vertical scrolling and the back swipe to the transcript.
private struct AskDayPanel: View {
    let panel: AskExploration.Panel
    let index: Int?
    let choose: (_ row: Int, _ switched: Bool) -> Void
    @Environment(\.accent) private var accent
    private var focus: Int {
        if let index, panel.rows.indices.contains(index) { return index }
        return max(0, panel.rows.count - (panel.partialLast ? 2 : 1))
    }

    var body: some View {
        if panel.rows.indices.contains(focus) {
            let top = panel.rows.flatMap(\.values).max() ?? 0
            let shown = panel.rows[focus]
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if panel.style == .rates {
                        VStack(alignment: .leading, spacing: 5) {
                            date(shown)
                            ForEach(shown.values.indices, id: \.self) { rate($0, of: shown) }
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                date(shown)
                                Spacer(minLength: 0)
                                legend(shown)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                date(shown)
                                legend(shown)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment where focus < panel.rows.count - 1: choose(focus + 1, true)
                    case .decrement where focus > 0: choose(focus - 1, true)
                    default: break
                    }
                }
                .accessibilityIdentifier("askDayReading")
                HStack(alignment: .top, spacing: 0) {
                    ForEach(panel.rows.indices, id: \.self) { i in
                        let row = panel.rows[i]
                        let active = i == focus
                        Button {
                            // The latest whole day is visible before anyone chooses it. A tap
                            // makes that day explicit for a follow-up too.
                            if index != i { choose(i, !active) }
                        } label: {
                            VStack(spacing: 5) {
                                GeometryReader { proxy in
                                    bars(row.values, size: proxy.size, top: top, active: active)
                                }
                                .frame(height: 82)
                                let last = i == panel.rows.count - 1
                                let label = panel.rows.count <= 8 || i == 0 || last || (i % 2 == 0 && i < panel.rows.count - 2)
                                Text(verbatim: label ? shortDay(row) : " ")
                                    .font(.caption.monospacedDigit().weight(active ? .bold : .regular))
                                    .foregroundStyle(active ? Palette.ink : Palette.ink2)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            }
                            .padding(.vertical, 7)
                            .frame(minWidth: 0, maxWidth: .infinity)
                            .background(active ? Palette.pill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: fullDay(row)))
                        .accessibilityValue(Text(verbatim: spoken(row)))
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("askDayColumn-\(i)")
                    }
                }
            }
        }
    }

    private func fullDay(_ row: AskExploration.Row) -> String {
        if let period = panel.period, let index = Int(row.label) { return AxisText.period(index, period) }
        let label = row.day.map { Format.day($0, in: .gmt) } ?? row.label
        return panel.partialLast && row == panel.rows.last ? label + " " + String(localized: "（还没过完）") : label
    }

    private func shortDay(_ row: AskExploration.Row) -> String {
        if panel.style == .rates {
            // Named whole while they fit, as a single platform's retention is.
            return panel.rows.count <= 5 ? fullDay(row) : Int(row.label).map { Format.number($0) } ?? ""
        }
        guard let date = row.day else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return Format.number(calendar.component(.day, from: date))
    }

    private func date(_ row: AskExploration.Row) -> some View {
        Text(verbatim: fullDay(row))
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
    }

    private func spoken(_ row: AskExploration.Row) -> String {
        zip(panel.labels, row.values).enumerated().map { index, side in
            side.0 + " " + panel.text(side.1) + (row.people?[safe: index].map { ", " + Self.counted($0) } ?? "")
        }
        .joined(separator: ", ")
    }

    private static func counted(_ people: AskVisual.RetentionDay) -> String {
        [String(localized: "回访") + " " + Format.number(people.returned),
         String(localized: "已满 \(Format.number(people.day)) 天") + " " + Format.number(people.eligible)].joined(separator: ", ")
    }

    /// One side's share, with who came back of those the day is over for.
    private func rate(_ index: Int, of row: AskExploration.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            AskSide(name: panel.labels[safe: index] ?? "", index: index)
            Spacer(minLength: 0)
            if let people = row.people?[safe: index] {
                Text(verbatim: Format.number(people.returned) + " / " + Format.number(people.eligible))
                    .font(.footnote.monospacedDigit()).foregroundStyle(Palette.ink2)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityLabel(Text(verbatim: Self.counted(people)))
            }
            Text(verbatim: panel.text(row.values[index]))
                .font(.headline.monospacedDigit()).foregroundStyle(Palette.ink)
                .fixedSize()
        }
    }

    @ViewBuilder private func legend(_ row: AskExploration.Row) -> some View {
        ForEach(row.values.indices, id: \.self) { i in
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(tint(i, active: true)).frame(width: 9, height: 9)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                Text(verbatim: panel.labels[safe: i] ?? "").font(.footnote).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: panel.text(row.values[i])).font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
            }
        }
    }

    private func tint(_ column: Int, active: Bool) -> Color {
        if panel.labels.count == 1 { return active ? accent : Palette.ink.opacity(0.5) }
        return AskSide.tint(column, accent: accent)
    }

    private func bars(_ values: [Double], size: CGSize, top: Double, active: Bool) -> some View {
        let width = max(1, min(13, (size.width - 5) / CGFloat(max(values.count, 1))))
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(values.indices, id: \.self) { column in
                let fraction = top > 0 ? max(0, values[column] / top) : 0
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(tint(column, active: active))
                    .frame(width: width, height: size.height * fraction)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// Compare like periods side by side. The last column is a signed difference, never a percentage.
private struct AskChangePanel: View {
    let panel: AskExploration.Panel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                list
            } else {
                ViewThatFits(in: .horizontal) {
                    grid
                    list
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askChangePanel")
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(panel.rows.indices, id: \.self) { i in
                if i > 0 { Divider() }
                let item = panel.rows[i]
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        label(item.label)
                        Spacer()
                        delta(item)
                    }
                    ForEach(item.values.indices, id: \.self) { j in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            heading(panel.labels[safe: j] ?? "")
                            Spacer()
                            value(item.values[j], bold: j == 1)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var grid: some View {
        Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 9) {
            GridRow {
                Color.clear.frame(width: 1, height: 1).gridColumnAlignment(.leading)
                periodHeading(panel.labels.first ?? "")
                periodHeading(panel.labels[safe: 1] ?? "")
                heading(String(localized: "变化"))
            }
            .accessibilityHidden(true)
            ForEach(panel.rows.indices, id: \.self) { i in
                if i > 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                let item = panel.rows[i]
                // GridRow forwards label modifiers to each cell. Give one cell the complete
                // description, including the periods, so a row is read only once.
                GridRow {
                    label(item.label).frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(Text(verbatim: spoken(item)))
                    if let before = item.values.first { value(before, bold: false).accessibilityHidden(true) }
                    if let now = item.values[safe: 1] { value(now, bold: true).accessibilityHidden(true) }
                    delta(item).accessibilityHidden(true)
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Keep the exact two dates in each header. A single-line date range would turn
    /// the whole table into one repeated pair of labels for every row.
    private func periodHeading(_ name: String) -> some View {
        let dates = name.components(separatedBy: "–")
        let range = dates.count == 2 && dates.allSatisfy { $0.contains(where: \.isNumber) }
        return heading(range ? dates.joined(separator: "–\n") : name)
    }

    private func heading(_ name: String) -> some View {
        Text(verbatim: name)
            .font(.caption.weight(.medium)).foregroundStyle(Palette.ink2)
            .multilineTextAlignment(.trailing)
    }

    private func value(_ value: Double, bold: Bool) -> some View {
        Text(verbatim: panel.text(value))
            .font(.subheadline.monospacedDigit().weight(bold ? .bold : .regular))
            .foregroundStyle(bold ? Palette.ink : Palette.ink2)
            .fixedSize()
    }

    private func signed(_ value: Double) -> String {
        if value == 0 { return panel.text(value) }
        if panel.money, let currency = panel.currency { return Format.delta(money: value, currency: currency) }
        if let count = Int(exactly: value) { return Format.delta(users: count) }
        return (value > 0 ? "+" : "") + panel.text(value)
    }

    @ViewBuilder private func delta(_ row: AskExploration.Row) -> some View {
        if let amount = row.delta {
            Text(verbatim: signed(amount))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(amount > 0 ? Palette.up : amount < 0 ? Palette.bad : Palette.ink2)
                .fixedSize()
        }
    }

    private func spoken(_ row: AskExploration.Row) -> String {
        var lines = [row.label] + zip(panel.labels, row.values).map { $0 + " " + panel.text($1) }
        if let delta = row.delta { lines.append(String(localized: "变化") + " " + signed(delta)) }
        return lines.joined(separator: ", ")
    }
}

/// Parts can overlap. Scale bars to the largest magnitude without adding the categories together.
private struct AskPartsPanel: View {
    let panel: AskExploration.Panel

    var body: some View {
        let top = panel.rows.compactMap { $0.values.first }.max() ?? 0
        VStack(alignment: .leading, spacing: 12) {
            ForEach(panel.rows.indices, id: \.self) { i in
                let item = panel.rows[i]
                if let amount = item.values.first {
                    VStack(alignment: .leading, spacing: 5) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                label(item.label)
                                Spacer(minLength: 0)
                                number(amount)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                label(item.label)
                                number(amount)
                            }
                        }
                        ShareBar(share: top > 0 ? amount / top : 0, height: 7, minimumWidth: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askPartsPanel")
    }

    private func label(_ label: String) -> some View {
        Text(verbatim: label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ amount: Double) -> some View {
        Text(verbatim: panel.text(amount)).font(.subheadline.monospacedDigit().weight(.bold))
            .foregroundStyle(Palette.ink).fixedSize()
    }
}

/// The same names on two sides, each pair of bars on the scale of the largest.
private struct AskVersusPanel: View {
    let panel: AskExploration.Panel
    @Environment(\.accent) private var accent

    var body: some View {
        let top = panel.rows.flatMap(\.values).max() ?? 0
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ForEach(panel.labels.indices, id: \.self) { AskSide(name: panel.labels[$0], index: $0) }
            }
            .accessibilityHidden(true)
            ForEach(panel.rows.indices, id: \.self) { i in
                let item = panel.rows[i]
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(item.values.indices, id: \.self) { side in
                        HStack(spacing: 10) {
                            ShareBar(share: top > 0 ? item.values[side] / top : 0, height: 7,
                                     color: AskSide.tint(side, accent: accent), minimumWidth: 0)
                            // As wide as the longest number, so every bar is drawn on the same scale.
                            Text(verbatim: panel.text(top)).hidden()
                                .overlay(alignment: .trailing) {
                                    Text(verbatim: panel.text(item.values[side])).foregroundStyle(Palette.ink).fixedSize()
                                }
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .fixedSize()
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: ([item.label] + zip(panel.labels, item.values).map { $0 + " " + panel.text($1) })
                        .joined(separator: ", ")))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askVersusPanel")
    }
}

/// The denominator for every rate is the preceding step. Highlight the largest absolute loss.
private struct AskStagesPanel: View {
    let panel: AskExploration.Panel
    @Environment(\.accent) private var accent
    @Environment(\.dynamicTypeSize) private var typeSize

    private func loss(at index: Int) -> Double? {
        guard index > 0, let before = panel.rows[index - 1].values.first,
              let after = panel.rows[index].values.first, before > 0 else { return nil }
        return before - after
    }

    var body: some View {
        let largest = panel.partialLast ? 0 : panel.rows.indices.compactMap(loss(at:)).max() ?? 0
        VStack(alignment: .leading, spacing: 12) {
            if panel.rows.count <= 3 && !typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        ForEach(panel.rows.indices, id: \.self) { index in
                            if index > 0 {
                                Image(systemName: "chevron.forward").font(.caption.bold())
                                    .foregroundStyle(Palette.ink2).accessibilityHidden(true)
                            }
                            stage(index, largest: largest, vertical: false)
                        }
                    }
                    list(largest: largest)
                }
            } else {
                list(largest: largest)
            }
            if panel.partialLast {
                Text("部分用户仍在观察期。")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if largest > 0, let i = panel.rows.indices.first(where: { loss(at: $0) == largest }), i > 0 {
                Divider()
                HStack(spacing: 6) {
                    Text(verbatim: panel.rows[i - 1].label)
                    Image(systemName: "chevron.forward").font(.caption2.weight(.bold))
                    Text(verbatim: panel.rows[i].label)
                    Spacer(minLength: 4)
                    Text(verbatim: String(localized: "流失") + " " + panel.text(largest)).fontWeight(.semibold)
                }
                .font(.footnote).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askStagesPanel")
    }

    private func list(largest: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(panel.rows.indices, id: \.self) { index in
                if index > 0 { Divider() }
                stage(index, largest: largest, vertical: true)
            }
        }
    }

    @ViewBuilder private func stage(_ i: Int, largest: Double, vertical: Bool) -> some View {
        let item = panel.rows[i]
        if let value = item.values.first {
            let drop = loss(at: i)
            let highlighted = largest > 0 && drop == largest
            let layout = vertical ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
                : AnyLayout(VStackLayout(alignment: .center, spacing: 7))
            layout {
                Text(verbatim: item.label)
                    .font(.footnote.weight(.semibold)).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(vertical ? .leading : .center)
                if vertical { Spacer(minLength: 0) }
                Text(verbatim: panel.text(value))
                    .font(Typeface.number(vertical ? 24 : 29))
                    .foregroundStyle(Palette.ink).fixedSize()
                if let prior = panel.rows[safe: i - 1], let before = prior.values.first, before > 0 {
                    let spoken = [String(localized: "较上一步"), prior.label, panel.text(before), Format.percent(value / before)]
                    Text(verbatim: Format.percent(value / before))
                        .accessibilityLabel(Text(verbatim: spoken.joined(separator: ", ")))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(highlighted ? Palette.onAccent : Palette.ink2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(highlighted ? accent : Palette.pill, in: Capsule())
                        .fixedSize()
                } else if i == 0 {
                    // Reserve the same space without implying the first step has a predecessor.
                    Text(verbatim: Format.percent(1)).font(.footnote.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .hidden().accessibilityHidden(true)
                } else if !vertical {
                    Text(verbatim: "–").font(.footnote).foregroundStyle(Palette.mute)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        }
    }
}
