import SnuffleKit
import SwiftUI

// An attachment drawn small (`AskThumb`), the same in the picker, in the input and in the question it went with: its
// one number in the condensed face, and the chart's own shape in ink on the card: the latest period, the first rank,
// the strongest cohort dark, the rest faint.

/// A thumb's shape, filling the size it is given.
struct AskThumbFigure: View {
    var figure: AskThumb.Figure

    var body: some View {
        Canvas { context, size in
            Self.draw(figure, in: &context, size: size)
        }
        .accessibilityHidden(true)
    }

    private static let ink = Palette.ink
    private static let faint = Palette.faint

    private static func draw(_ figure: AskThumb.Figure, in context: inout GraphicsContext, size: CGSize) {
        let width = size.width, height = size.height
        switch figure {
        case .bars(let values):
            columns(values, in: &context, size: size) { index, _ in index == values.count - 1 ? ink : faint }
        case .funnel(let values):
            columns(values, in: &context, size: size, gap: 0.08) { index, _ in ink.opacity(max(0.3, 1 - Double(index) * 0.32)) }
        case .line(let values):
            guard values.count > 1 else { return }
            let low = values.min() ?? 0, high = values.max() ?? 0
            let span = high > low ? high - low : 1
            let points = values.indices.map { index in
                CGPoint(x: width * CGFloat(index) / CGFloat(values.count - 1),
                        y: height - 2 - (height - 4) * CGFloat((values[index] - low) / span))
            }
            var line = Path()
            line.addLines(points)
            var area = line
            area.addLine(to: CGPoint(x: width, y: height))
            area.addLine(to: CGPoint(x: 0, y: height))
            area.closeSubpath()
            context.fill(area, with: .color(ink.opacity(0.08)))
            context.stroke(line, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        case .lines(let series):
            let compact = height < 22
            let shown = Array(series.prefix(compact ? 3 : AskThumb.seriesLimit))
            let allValues = shown.flatMap(\.values)
            guard !allValues.isEmpty else { return }
            let low = allValues.min() ?? 0, high = allValues.max() ?? 0
            let span = high > low ? high - low : 1
            let colors = SeriesStyle.colors(shown.map(\.name))
            // Draw secondary series first so the lead series stays crisp on top.
            for index in shown.indices.reversed() {
                let values = shown[index].values
                guard values.count > 1 else { continue }
                let points = values.indices.map { point in
                    CGPoint(
                        x: width * CGFloat(point) / CGFloat(values.count - 1),
                        y: height - 2 - (height - 4) * CGFloat((values[point] - low) / span)
                    )
                }
                var line = Path()
                line.addLines(points)
                let lineWidth: CGFloat = compact ? (index == 0 ? 1.4 : 1.1) : (index == 0 ? 2 : 1.4)
                context.stroke(
                    line,
                    with: .color(colors[index].opacity(index == 0 ? 1 : 0.85)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                )
            }
        case .split(let parts):
            let total = max(parts.reduce(0) { $0 + $1.value }, 1)
            let colors = SeriesStyle.colors(parts.map(\.name))
            let bar = min(10, height)
            let room = width - CGFloat(max(parts.count - 1, 0)) * 2
            var x: CGFloat = 0
            context.drawLayer { layer in
                layer.clip(to: Path(roundedRect: CGRect(x: 0, y: (height - bar) / 2, width: width, height: bar), cornerRadius: bar / 2))
                for (index, part) in parts.enumerated() {
                    let part = max(3, room * CGFloat(part.value / total))
                    layer.fill(Path(CGRect(x: x, y: (height - bar) / 2, width: part, height: bar)), with: .color(colors[index]))
                    x += part + 2
                }
            }
        case .ranking(let values):
            let top = max(values.first ?? 0, 1)
            let bar = min(6, (height - 8) / 3)
            let step = (height - bar * 3) / 2
            for (index, value) in values.prefix(3).enumerated() {
                let rect = CGRect(x: 0, y: CGFloat(index) * (bar + step), width: max(bar, width * CGFloat(value / top)), height: bar)
                context.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .color(index == 0 ? ink : faint))
            }
        case .retention(let rows):
            let periods = rows.map(\.count).max() ?? 0
            guard periods > 0, !rows.isEmpty else { return }
            let gap: CGFloat = 2
            let cell = CGSize(width: (width - gap * CGFloat(periods - 1)) / CGFloat(periods),
                              height: (height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count))
            for (row, rates) in rows.enumerated() {
                for (period, rate) in rates.enumerated() {
                    guard let rate else { continue }
                    let rect = CGRect(x: CGFloat(period) * (cell.width + gap), y: CGFloat(row) * (cell.height + gap), width: cell.width, height: cell.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(ink.opacity(period == 0 ? 1 : max(0.12, min(1, rate * 1.6)))))
                }
            }
        case .lifecycle(let up, let down):
            let count = up.map(\.count).max() ?? 0
            guard count > 0 else { return }
            let totals = (0..<count).map { index in up.reduce(0) { $0 + ($1.indices.contains(index) ? $1[index] : 0) } }
            let lows = down.map { abs($0) }
            let top = max(totals.max() ?? 0, 1), bottom = lows.max() ?? 0
            let base = height * CGFloat(top / (top + bottom))
            let colors = [Palette.up, ink, Palette.warn]
            let slot = width / CGFloat(count)
            for index in 0..<count {
                var y = base
                for (part, values) in up.enumerated() {
                    let value = values.indices.contains(index) ? values[index] : 0
                    let tall = base * CGFloat(value / top)
                    y -= tall
                    context.fill(Path(CGRect(x: CGFloat(index) * slot, y: y, width: slot * 0.7, height: tall)), with: .color(colors[part]))
                }
                if lows.indices.contains(index), bottom > 0 {
                    let deep = (height - base) * CGFloat(lows[index] / bottom)
                    context.fill(Path(CGRect(x: CGFloat(index) * slot, y: base, width: slot * 0.7, height: deep)), with: .color(Palette.badLine))
                }
            }
        case .paths:
            let mid = height / 2
            func flow(_ from: CGPoint, _ to: CGPoint, _ weight: CGFloat, _ opacity: Double) {
                var path = Path()
                path.move(to: from)
                path.addCurve(to: to, control1: CGPoint(x: (from.x + to.x) / 2, y: from.y), control2: CGPoint(x: (from.x + to.x) / 2, y: to.y))
                context.stroke(path, with: .color(ink.opacity(opacity)), lineWidth: weight)
            }
            flow(CGPoint(x: 6, y: mid), CGPoint(x: width * 0.55, y: height * 0.2), max(3, height * 0.22), 0.7)
            flow(CGPoint(x: 6, y: mid), CGPoint(x: width * 0.55, y: height * 0.82), max(2, height * 0.1), 0.3)
            flow(CGPoint(x: width * 0.55, y: height * 0.2), CGPoint(x: width - 4, y: mid), max(2, height * 0.14), 0.5)
            for (x, y, tall) in [(0.0, mid, height * 0.6), (width * 0.55 - 2, height * 0.2, height * 0.38), (width * 0.55 - 2, height * 0.82, height * 0.3), (width - 6, mid, height * 0.32)] {
                context.fill(Path(roundedRect: CGRect(x: x, y: y - tall / 2, width: 6, height: tall), cornerRadius: 2), with: .color(ink))
            }
        case .table(let columns, _):
            let shown = max(1, min(columns, 3))
            let bar = min(5, (height - 10) / 3)
            let step = (height - bar * 3) / 2
            for row in 0..<3 {
                var x: CGFloat = 0
                let room = width - CGFloat(shown - 1) * 6
                for column in 0..<shown {
                    let part = room * (column == 0 && shown > 1 ? 0.5 : 1 / CGFloat(shown == 1 ? 1 : (shown - 1) * 2))
                    context.fill(Path(roundedRect: CGRect(x: x, y: CGFloat(row) * (bar + step), width: part, height: bar), cornerRadius: bar / 2),
                                 with: .color(row == 0 ? ink : faint))
                    x += part + 6
                }
            }
        case .stars(let counts):
            // Five stars on top.
            let rows = Array(counts.prefix(5).reversed())
            let top = max(rows.max() ?? 0, 1)
            let bar = min(4, (height - 8) / 5)
            let step = (height - bar * 5) / 4
            for (index, count) in rows.enumerated() {
                let rect = CGRect(x: 0, y: CGFloat(index) * (bar + step), width: max(bar, width * CGFloat(Double(count) / Double(top))), height: bar)
                context.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .color(index == 0 ? ink : faint))
            }
        }
    }

    /// Bars from the bottom, as tall as their value against the largest.
    private static func columns(_ values: [Double], in context: inout GraphicsContext, size: CGSize, gap: CGFloat = 0.3, color: (Int, Double) -> Color) {
        guard !values.isEmpty else { return }
        let top = max(values.map(abs).max() ?? 0, 1)
        let count = CGFloat(values.count)
        let bar = size.width / (count + gap * (count - 1))
        for (index, value) in values.enumerated() {
            let tall = max(2, size.height * CGFloat(abs(value) / top))
            let rect = CGRect(x: CGFloat(index) * bar * (1 + gap), y: size.height - tall, width: bar, height: tall)
            context.fill(Path(roundedRect: rect, cornerRadius: min(1.5, bar / 2)), with: .color(color(index, value)))
        }
    }
}

/// Compact live rows of a table, for the picker tile and sent attachment card.
struct AskThumbTablePreview: View {
    var rows: [AskThumb.TableRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    Rectangle().fill(Palette.line).frame(height: 0.5)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: row.label)
                        .font(.system(size: 10.5, weight: index == 0 ? .semibold : .regular))
                        .foregroundStyle(index == 0 ? Palette.ink : Palette.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let value = row.value {
                        Spacer(minLength: 4)
                        Text(verbatim: value)
                            .font(.system(size: 10.5, weight: index == 0 ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(index == 0 ? Palette.ink : Palette.ink2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(row.numeric ? 1 : 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityHidden(true)
    }
}

/// What a tile can show while its chart is still to come, or cannot be drawn.
enum AskTileStatus: Equatable {
    case ready
    /// Not yet in view, so not yet asked for.
    case waiting
    case computing
    case failed
    /// A chart this app cannot draw (paths without a result, a kind it does not know): attached by its ids.
    case outside
}

/// One thing to attach in the picker: its number and what it is, the chart's shape, and its name; a ring to pick it,
/// and once picked an ink edge and its place among what goes with the question.
struct AskPickTile: View {
    var title: String
    var thumb: AskThumb?
    var status: AskTileStatus = .ready
    /// A card's number: its label above the number, and how it moved beside it.
    var reference: (text: String, color: Color)?
    var number = false
    /// A third of a row wide: a dashboard's single numbers.
    var compact = false
    /// Its place among what is picked, from 1.
    var order: Int?
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            if number {
                Text(verbatim: title).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1).padding(.trailing, 24)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: thumb?.value ?? "–").font(Typeface.number(30)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                    if let reference {
                        Text(verbatim: reference.text).font(.system(size: 11, weight: .heavy)).foregroundStyle(reference.color).lineLimit(1)
                    }
                }
            } else {
                head
                    .frame(minHeight: compact ? 26 : (thumb?.value == nil && status == .ready ? 22 : 26), alignment: .leading)
                    .padding(.top, compact ? 18 : 0)
                    .padding(.trailing, compact ? 0 : 26)
                if !compact, let figure = thumb?.figure, status == .ready {
                    if case .table(_, let rows) = figure, !rows.isEmpty {
                        AskThumbTablePreview(rows: rows)
                    } else {
                        AskThumbFigure(figure: figure).frame(height: 30)
                    }
                } else if !compact, status == .computing {
                    RoundedRectangle(cornerRadius: 6).fill(Palette.track).frame(height: 30).modifier(Pulse())
                }
                Spacer(minLength: 0)
                Text(verbatim: title)
                    .font(.system(size: compact ? 11 : 13, weight: .semibold))
                    .foregroundStyle(status == .ready ? Palette.ink : Palette.mute)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, minHeight: number ? 84 : compact ? 96 : 132, maxHeight: .infinity, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.card)
            if order != nil { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2) }
        }
        .overlay(alignment: .topTrailing) { ring.padding(compact ? 7 : 9) }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var head: some View {
        switch status {
        case .ready:
            if let value = thumb?.value {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: value)
                        .font(Typeface.number(thumb?.figure == nil && !compact ? 34 : 26))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    // Only what the number is ("今天"); the comparison after it waits for the chart opened large.
                    if let note = thumb?.note?.components(separatedBy: " · ").first, !compact {
                        Text(verbatim: note).font(.system(size: 11)).foregroundStyle(Palette.mute).lineLimit(1)
                    }
                }
            } else if let note = thumb?.note?.components(separatedBy: " · ").first, !compact {
                Text(verbatim: note)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            } else if thumb?.figure != nil {
                // Keep the header slot non-empty so the figure never climbs behind the top-trailing selection ring.
                Color.clear.frame(height: 1)
            } else if thumb != nil {
                Text(verbatim: "–").font(Typeface.number(26)).foregroundStyle(Palette.mute)
            } else {
                Image(systemName: "chart.xyaxis.line").font(.metaIcon).foregroundStyle(Palette.mute)
            }
        case .waiting:
            Capsule().fill(Palette.line).frame(width: 28, height: 4)
        case .computing:
            RoundedRectangle(cornerRadius: 6).fill(Palette.track).frame(width: 56, height: 24).modifier(Pulse())
        case .failed:
            Image(systemName: "exclamationmark.circle").font(.rowIcon).foregroundStyle(Palette.bad).accessibilityLabel(Text("没读到"))
        case .outside:
            Image(systemName: "safari").font(.rowIcon).foregroundStyle(Palette.mute).accessibilityLabel(Text("在 PostHog 里看"))
        }
    }

    @ViewBuilder
    private var ring: some View {
        let size: CGFloat = compact ? 20 : 22
        if let order {
            Text(verbatim: Format.number(order))
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(Palette.onAccent)
                .frame(width: size, height: size)
                .background(accent, in: Circle())
        } else {
            Circle().strokeBorder(Palette.faint, lineWidth: 1.5).frame(width: size, height: size)
        }
    }
}

/// The small picture of an attachment beside its name in the input: its shape, a number's or a record's glyph.
struct AskThumbMark: View {
    var attachment: AskAttachment
    var thumb: AskThumb?

    var body: some View {
        Group {
            if let figure = thumb?.figure {
                AskThumbFigure(figure: figure).frame(width: 24, height: 16)
            } else {
                Image(systemName: glyph).font(.metaIcon).foregroundStyle(Palette.ink2)
            }
        }
        .frame(minWidth: 24, minHeight: 18)
        .accessibilityHidden(true)
    }

    private var glyph: String {
        switch attachment.record?.kind {
        case .review: "star.fill"
        case .order: "bag"
        case nil: attachment.kind == .cardNumber ? "number" : "chart.bar"
        }
    }
}

extension AskAttachment {
    /// Its thumb, its dates counted in its project's zone.
    @MainActor
    func thumb(in model: AppModel) -> AskThumb? {
        thumb(zone: model.projects.first { $0.id == projectId }?.zone ?? .current)
    }
}
