import SnuffleKit
import SwiftUI

/// A visible chart already carries the result. Keep its checked citations in the sentence,
/// with a small comparison only if the previous value would otherwise be lost.
struct AskCitations {
    var inline = Set<Int>()
    var comparisons = Set<Int>()
    var needsTiles = false

    init(_ answer: AskAnswer?, assistive: Bool = false) {
        needsTiles = assistive
        guard let answer, !assistive else { return }
        needsTiles = !answer.charts.isEmpty || answer.needsNumberTiles
        guard !answer.charts.isEmpty else {
            if !needsTiles, !answer.cards.isEmpty { inline.insert(1) }
            return
        }
        let shown = answer.inlineComparisons
        for (index, card) in answer.cards.prefix(6).enumerated() where card.field != nil {
            if card.previous == nil || shown.contains(index + 1) {
                inline.insert(index + 1)
            } else if card.previousField != nil {
                comparisons.insert(index + 1)
            }
        }
    }
}

extension AskCard {
    var sourceTitle: String {
        if let platform { return platform.displayName }
        return source == "web" ? String(localized: "网上的公开资料") : String(localized: "上次刷新的数字")
    }

    var priorTitle: String {
        if let comparisonLabel, !comparisonLabel.isEmpty { return comparisonLabel }
        return String(localized: "上期")
    }

    var comparisonChange: Metric.ReferenceText? { change.map(Metric.formattedChange) }
}

struct AskNumberChange: View {
    let change: Metric.ReferenceText

    var body: some View {
        Text(verbatim: change.text)
            .font(.system(size: 12, weight: .heavy))
            .foregroundStyle(change.tone.color)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }
}

/// A small reference under the figure when the model left a verified value out of its
/// sentence, or under the sentence when only the comparison is missing.
private struct AskBriefNumber: View {
    let card: AskCard
    let priorOnly: Bool
    let interactive: Bool

    var body: some View {
        let label = priorOnly ? [card.label, card.priorTitle].joined(separator: " · ") : card.label
        let value = priorOnly ? card.previous ?? card.value : card.value
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: label).foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: card.text(value))
                    .fontWeight(.semibold).monospacedDigit().foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                if interactive {
                    Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.mute)
                }
            }
            if !priorOnly, let previous = card.previous {
                Text(verbatim: [card.priorTitle, card.text(previous)].joined(separator: " · "))
                    .font(.caption).foregroundStyle(Palette.ink2)
            }
        }
        .font(.footnote)
        .frame(minHeight: interactive ? 44 : nil, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The tiles of cited numbers that follow the paragraph citing them (`AskInsert.cards`), or the answer's text when it
/// cites none: one tile the width of the answer, more two to a row, each pair the same height. A tile whose card is
/// not there yet (the answer still streams) holds its place.
struct AskCardRow: View {
    var numbers: [Int]
    var comparisons: Set<Int> = []
    var compact = false
    /// The card a number cites; nil while the answer streams.
    var card: (Int) -> AskCard?
    /// The days behind a card (`AskVisual.days(behind:)`), drawn small under its number.
    var days: (AskCard) -> [Double]? = { _ in nil }
    /// Opens where a number came from; nil in a still picture.
    var open: ((Int) -> Void)?
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let brief = numbers.filter { comparisons.contains($0) || (compact && card($0)?.field != nil) }
        let full = numbers.filter { !brief.contains($0) }
        VStack(alignment: .leading, spacing: 4) {
            if !brief.isEmpty {
                FlowLayout(spacing: 14, lineSpacing: open == nil ? 6 : 0) {
                    ForEach(brief, id: \.self) { tile($0, brief: true) }
                }
            }
            if !full.isEmpty { grid(full) }
        }
    }

    @ViewBuilder private func grid(_ numbers: [Int]) -> some View {
        if numbers.count == 1, let number = numbers.first {
            tile(number)
        } else {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: numbers.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(numbers[start..<min(start + 2, numbers.count)], id: \.self) { tile($0) }
                        if start + 1 == numbers.count { Color.clear.gridCellUnsizedAxes(.vertical) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ number: Int, brief: Bool = false) -> some View {
        let shown = card(number)
        Group {
            if let shown, let open {
                Button {
                    model?.feedback.tap()
                    open(number)
                } label: { content(shown, number: number, brief: brief) }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("askCard-\(number)")
            } else if let shown {
                content(shown, number: number, brief: brief)
            } else {
                AskCardTile.Placeholder()
            }
        }
        .animation(.easeOut(duration: 0.25), value: shown == nil)
    }

    @ViewBuilder private func content(_ shown: AskCard, number: Int, brief: Bool) -> some View {
        if brief {
            AskBriefNumber(card: shown, priorOnly: comparisons.contains(number), interactive: open != nil)
        } else {
            AskCardTile(card: shown, days: days(shown))
        }
    }
}

/// A cited number: what it is, its value, how it moved against what it is set
/// against, and the days behind it when it has them. Only the change is coloured.
struct AskCardTile: View {
    var card: AskCard
    var days: [Double]?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(card.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(2)
                Spacer(minLength: 0)
                if let platform = card.platform { PlatformLogo(platform: platform, size: 14) }
            }
            Text(card.text(card.value))
                .font(Typeface.number(30))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let previous = card.previous {
                let value = card.text(previous)
                let title = card.priorTitle
                // Move the comparison below the change before splitting a long date range from its amount.
                FlowLayout(spacing: 5, lineSpacing: 3) {
                    if let change = card.comparisonChange { AskNumberChange(change: change) }
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: [title, value].joined(separator: " · ")).fixedSize()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: value).lineLimit(1).minimumScaleFactor(0.65)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.mute)
                    .multilineTextAlignment(.leading)
                }
            }
            if let days { Spark(values: days).frame(height: 22).accessibilityHidden(true) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
        .accessibilityElement(children: .combine)
    }

    /// A tile's place while the answer that cites it is still written: the same size, so nothing moves when it comes.
    struct Placeholder: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var dim = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                bar(width: 64, height: 9)
                bar(width: 88, height: 22)
                bar(width: 56, height: 9)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
            .cardSurface()
            .opacity(dim ? 0.55 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityHidden(true)
        }

        private func bar(width: CGFloat, height: CGFloat) -> some View {
            RoundedRectangle(cornerRadius: height / 2, style: .continuous).fill(Palette.pill).frame(width: width, height: height)
        }
    }

    /// The days behind the number, oldest first, as one thin line ending in a dot.
    private struct Spark: View {
        var values: [Double]

        var body: some View {
            Canvas { context, size in
                guard values.count >= 2, let low = values.min(), let high = values.max() else { return }
                let span = high - low
                // Room for the dot at the end.
                let step = (size.width - 3) / CGFloat(values.count - 1)
                let points = values.enumerated().map { index, value in
                    CGPoint(x: CGFloat(index) * step, y: span == 0 ? size.height / 2 : 2 + (size.height - 4) * CGFloat((high - value) / span))
                }
                var line = Path()
                line.addLines(points)
                context.stroke(line, with: .color(Palette.ink2.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                if let last = points.last {
                    context.fill(Path(ellipseIn: CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)), with: .color(Palette.ink))
                }
            }
        }
    }
}
