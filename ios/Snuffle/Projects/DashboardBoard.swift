import SnuffleKit
import SwiftUI

/// A PostHog dashboard on its project's page, in the dashboard's own order: drawn chart by chart (图表), or one row per
/// chart with its latest number (速览), which large dashboards open in. Text cards become headings; runs of single
/// numbers sit three to a row. A chart runs only once it comes into view (`DashboardRun.need`).
struct DashboardBoard: View {
    var project: Project
    var run: DashboardRun
    @Binding var skim: Bool
    @Environment(AppModel.self) private var model
    @State private var opened: InsightTile?

    /// Dashboards with more charts than this open in 速览.
    static let skimFrom = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardStatus(run: run, skim: $skim)
            if run.detail == nil {
                if let error = run.loadError {
                    ErrorText(text: error)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            } else if run.chartCount == 0 {
                Text("这个看板还没有图")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if skim {
                skimList
            } else {
                chartList
            }
        }
        .sheet(item: $opened) { tile in
            TileSheet(project: project, tile: tile, name: run.name(of: tile), run: run)
        }
    }

    // MARK: 图表

    /// The tiles with runs of single numbers grouped three to a row and text cards as headings.
    private enum Item: Identifiable {
        case tile(InsightTile)
        case numbers([InsightTile])
        case heading(Int, String)

        var id: Int {
            switch self {
            case .tile(let tile): tile.id
            case .numbers(let tiles): tiles[0].id
            case .heading(let id, _): id
            }
        }
    }

    private var items: [Item] {
        var items: [Item] = []
        var numbers: [InsightTile] = []
        func flush() {
            for start in stride(from: 0, to: numbers.count, by: 3) { items.append(.numbers(Array(numbers[start..<min(start + 3, numbers.count)]))) }
            numbers = []
        }
        for tile in run.tiles {
            if tile.display == "BoldNumber", tile.canDraw {
                numbers.append(tile)
                continue
            }
            flush()
            if tile.kind != .text {
                items.append(.tile(tile))
            } else if let heading = Self.heading(tile.text) {
                items.append(.heading(tile.id, heading))
            }
        }
        flush()
        return items
    }

    private var chartList: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                switch item {
                case .heading(_, let text):
                    BoardHeading(text: text).padding(.leading, 4)
                case .numbers(let tiles):
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(tiles) { tile in
                            NumberCell(name: run.name(of: tile), shape: run.shapes[tile.id], state: run.state(of: tile)) { opened = tile }
                                .task(id: run.generation) { await run.need(tile, project: project, provider: model.provider) }
                        }
                        // Keep each number a third wide in a short last row.
                        ForEach(tiles.count..<3, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                    }
                case .tile(let tile):
                    chart(tile)
                }
            }
        }
    }

    private func chart(_ tile: InsightTile) -> some View {
        // The task belongs to the row. Changing its contents must not cancel the request that changed them.
        VStack {
            let state = run.state(of: tile)
            switch state {
            case .ready, .failed:
                InsightCard(project: project, tile: tile, shape: run.shapes[tile.id], failure: run.failures[tile.id], name: run.name(of: tile))
            case .computing, .waiting:
                PendingCard(name: run.name(of: tile), computing: state == .computing)
            }
        }
        .task(id: run.generation) { await run.need(tile, project: project, provider: model.provider) }
    }

    // MARK: 速览

    private var skimList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(run.tiles) { tile in
                if tile.kind == .text {
                    if let heading = DashboardBoard.heading(tile.text) {
                        BoardHeading(text: heading).padding(.bottom, 4)
                    }
                } else {
                    Button { opened = tile } label: {
                        GlanceRow(name: run.name(of: tile), glance: run.shapes[tile.id]?.glance(zone: project.zone), state: run.state(of: tile), canDraw: tile.canDraw)
                    }
                    .buttonStyle(.plain)
                    .task(id: run.generation) { await run.need(tile, project: project, provider: model.provider) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// A text card's first line without its Markdown marks, as a heading; nil for an empty card.
    static func heading(_ text: String?) -> String? {
        guard let line = text?.split(whereSeparator: \.isNewline).first else { return nil }
        let plain = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*_> ").union(.whitespaces))
        return plain.isEmpty ? nil : plain
    }
}

/// Observe the running count here so starting a query does not regroup the dashboard's tiles.
private struct DashboardStatus: View {
    var run: DashboardRun
    @Binding var skim: Bool

    /// "20 张 · 在算 3".
    private var statusText: String {
        guard run.detail != nil else { return " " }
        let charts = String(localized: "\(run.chartCount) 张")
        return run.running.isEmpty ? charts : charts + " · " + String(localized: "在算 \(run.running.count)")
    }

    var body: some View {
        HStack(spacing: 8) {
            if !run.running.isEmpty { PulseDot() }
            Text(verbatim: statusText)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            Picker("看法", selection: $skim) {
                Text("速览").tag(true)
                Text("图表").tag(false)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .accessibilityIdentifier("boardView")
        }
        .padding(.leading, 4)
        .animation(.default, value: run.running.count)
    }
}

/// A text card's first line between the charts.
private struct BoardHeading: View {
    var text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Palette.ink2)
            .padding(.top, 14)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A chart in 速览: its name, its latest number and what that is set against, the last periods as small bars or the
/// parts of the whole.
private struct GlanceRow: View {
    var name: String
    var glance: Glance?
    var state: DashboardRun.TileState
    var canDraw: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(state == .waiting && glance == nil ? Palette.mute : Palette.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let spark = glance?.spark, spark.count > 1, glance?.parts.isEmpty ?? true {
                        Spark(values: spark).frame(width: 120, height: 18)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }
            if let glance, !glance.parts.isEmpty {
                PartsBar(parts: glance.parts, format: glance.format)
            }
        }
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trailing: some View {
        if let value = glance?.value {
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: value).font(Typeface.number(28)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                if let note = glance?.note {
                    Text(verbatim: note).font(.system(size: 11)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        } else if let note = glance?.note {
            Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
        } else if case .failed = state {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.bad).accessibilityLabel(Text("没读到"))
        } else if !canDraw {
            Image(systemName: "safari").foregroundStyle(Palette.mute).accessibilityLabel(Text("在 PostHog 里看"))
        } else if state == .computing {
            RoundedRectangle(cornerRadius: 6).fill(Palette.line).frame(width: 64, height: 24).modifier(Pulse()).accessibilityLabel(Text("正在算"))
        } else {
            Capsule().fill(Palette.line).frame(width: 28, height: 4).accessibilityLabel(Text("等着算"))
        }
    }
}

/// The last periods as small bars, the latest dark.
private struct Spark: View {
    var values: [Double]

    var body: some View {
        let top = max(values.map(abs).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(values.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index == values.count - 1 ? Palette.ink : Palette.faint)
                    .frame(maxWidth: .infinity)
                    .frame(height: max(2, 18 * abs(values[index]) / top))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Parts of a whole as one bar with each part's name and value under it.
private struct PartsBar: View {
    var parts: [InsightResult.NamedNumber]
    var format: ValueFormat

    var body: some View {
        let shown = Array(parts.prefix(5))
        let colors = SeriesStyle.colors(shown.map(\.name))
        let total = max(shown.reduce(0) { $0 + $1.value }, 1)
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { proxy in
                let room = proxy.size.width - CGFloat(shown.count - 1) * 2
                HStack(spacing: 2) {
                    ForEach(shown.indices, id: \.self) { index in
                        let width: CGFloat = room * CGFloat(shown[index].value / total)
                        Rectangle().fill(colors[index]).frame(width: max(3, width))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            FlowLayout(spacing: 12, lineSpacing: 4) {
                ForEach(shown.indices, id: \.self) { index in
                    HStack(spacing: 4) {
                        Circle().fill(colors[index]).frame(width: 7, height: 7)
                        Text(verbatim: shown[index].name).foregroundStyle(Palette.ink2)
                        Text(verbatim: format.text(shown[index].value)).fontWeight(.semibold).foregroundStyle(Palette.ink)
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }
}

/// A single number on the dashboard, a third of a row wide.
private struct NumberCell: View {
    var name: String
    var shape: InsightResult.Shape?
    var state: DashboardRun.TileState
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: name)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(2)
                    .frame(minHeight: 32, alignment: .topLeading)
                if case .numbers(let numbers, let format)? = shape, let first = numbers.first {
                    Text(verbatim: format.text(first.value, compact: true))
                        .font(Typeface.number(32))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else if case .failed = state {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.bad)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(Palette.line).frame(width: 48, height: 28).modifier(Pulse(on: state == .computing))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// A chart still to come: its name, and grey bars that breathe while it is computed.
struct PendingCard: View {
    var name: String
    var computing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(verbatim: name).font(.system(size: 15, weight: .bold)).foregroundStyle(computing ? Palette.ink : Palette.ink2)
                Spacer(minLength: 8)
                // Reserve both labels' widths so a long chart title wraps identically when its turn starts.
                ZStack(alignment: .trailing) {
                    Text("正在算…").foregroundStyle(Palette.ink2).opacity(computing ? 1 : 0)
                    Text("等着算").foregroundStyle(Palette.mute).opacity(computing ? 0 : 1)
                }
                .font(.system(size: 12))
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach([1.0, 0.82, 0.64, 0.4], id: \.self) { width in
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4).fill(Palette.line).frame(width: proxy.size.width * width)
                    }
                    .frame(height: 14)
                }
            }
            .modifier(Pulse(on: computing))
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A chart opened from 速览 or a number: drawn in full.
private struct TileSheet: View {
    var project: Project
    var tile: InsightTile
    var name: String
    var run: DashboardRun
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                InsightCard(project: project, tile: tile, shape: run.shapes[tile.id], failure: run.failures[tile.id], name: name)
                    .padding(16)
            }
            .background(Palette.paper)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task(id: run.generation) { await run.need(tile, project: project, provider: model.provider) }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A small dot that breathes while charts are computed.
private struct PulseDot: View {
    var body: some View {
        Circle().fill(Palette.ink).frame(width: 8, height: 8).modifier(Pulse()).accessibilityHidden(true)
    }
}

/// Fades in and out while something is being worked on; still with Reduce Motion.
private struct Pulse: ViewModifier {
    var on = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if on && !reduceMotion {
            content.phaseAnimator([false, true]) { view, dim in
                view.opacity(dim ? 0.45 : 1)
            } animation: { _ in .easeInOut(duration: 0.6) }
        } else {
            content
        }
    }
}

/// Lays its children out in lines, starting a new line when the next one does not fit.
private struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lines(subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
        var lines: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if let last = lines.last, last.width + spacing + size.width <= width {
                lines[lines.count - 1].indices.append(index)
                lines[lines.count - 1].width += spacing + size.width
                lines[lines.count - 1].height = max(last.height, size.height)
            } else {
                lines.append(([index], size.width, size.height))
            }
        }
        return lines
    }
}
