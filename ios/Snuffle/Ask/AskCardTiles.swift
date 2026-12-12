import SnuffleKit
import SwiftUI

/// The tiles of cited numbers that follow the paragraph citing them (`AskInsert.cards`), or the answer's text when it
/// cites none: one tile the width of the answer, more two to a row, each pair the same height. A tile whose card is
/// not there yet (the answer still streams) holds its place.
struct AskCardRow: View {
    var numbers: [Int]
    /// The card a number cites; nil while the answer streams.
    var card: (Int) -> AskCard?
    /// The days behind a card (`AskVisual.days(behind:)`), drawn small under its number.
    var days: (AskCard) -> [Double]? = { _ in nil }
    /// Opens where a number came from; nil in a still picture.
    var open: ((Int) -> Void)?
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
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
    private func tile(_ number: Int) -> some View {
        let shown = card(number)
        Group {
            if let shown, let open {
                Button {
                    model?.feedback.tap()
                    open(number)
                } label: { AskCardTile(card: shown, number: number, days: days(shown)) }
                    .buttonStyle(CardPressStyle())
                    .accessibilityIdentifier("askCard-\(number)")
            } else if let shown {
                AskCardTile(card: shown, number: number, days: days(shown))
            } else {
                AskCardTile.Placeholder(number: number)
            }
        }
        .animation(.easeOut(duration: 0.25), value: shown == nil)
    }
}

/// A cited number: its mark as the answer cites it, what it is, its value, how it moved against what it is set
/// against, and the days behind it when it has them. Only the change is coloured.
struct AskCardTile: View {
    var card: AskCard
    var number: Int
    var days: [Double]?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Mark(number: number)
                Text(card.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(2)
                Spacer(minLength: 0)
                if let platform = card.platform { PlatformLogo(platform: platform, size: 14) }
            }
            Text(card.text(card.value))
                .font(Typeface.number(30))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            // What it is set against, on its own line so half a screen's width still shows it whole.
            if card.change != nil || card.previous != nil {
                HStack(spacing: 5) {
                    if let change = card.change {
                        Text(verbatim: (change > 0 ? "▲ " : "▼ ") + Format.percent(abs(change)))
                            .font(.system(size: 12, weight: .heavy))
                            .foregroundStyle(change < 0 ? Palette.bad : Palette.up)
                            .fixedSize()
                    }
                    if let previous = card.previous {
                        Text(verbatim: [card.comparisonLabel, card.text(previous)].compactMap { $0 }.joined(separator: " "))
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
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

    /// The citation mark, as the text shows it after the number.
    private struct Mark: View {
        var number: Int

        var body: some View {
            Text(verbatim: "\(number)")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Palette.ink)
                .frame(width: 16, height: 16)
                .background(Palette.pill, in: Circle())
                .accessibilityHidden(true)
        }
    }

    /// A tile's place while the answer that cites it is still written: the same size, so nothing moves when it comes.
    struct Placeholder: View {
        var number: Int
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var dim = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Mark(number: number)
                    bar(width: 64, height: 9)
                }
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
