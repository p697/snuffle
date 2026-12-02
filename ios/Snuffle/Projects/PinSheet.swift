import SnuffleKit
import SwiftUI

/// "放到总览": a dashboard chart onto its project's card, shown on the card as it will look. One of its numbers as a
/// small number, named and picked by the person, or, for a count by day, as the days of one of the card's surface
/// rows (`ProjectSurface.chart`).
struct PinSheet: View {
    let project: Project
    let tile: InsightTile
    /// What the chart can give, latest first (`InsightResult.Shape.choices`).
    let choices: [ChartChoice]
    /// The chart as a surface's days (`InsightResult.Shape.surfaceDays`); nil when it is not a count by day.
    let days: [Int]?
    private let suggested: String
    @State private var name: String
    @State private var pick: ChartNumber.Pick
    @State private var place: Place = .number
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Place: Hashable {
        case number
        case surface(String)
    }

    init(project: Project, tile: InsightTile, name: String, choices: [ChartChoice], days: [Int]?) {
        self.project = project
        self.tile = tile
        self.choices = choices
        self.days = days
        suggested = name
        _name = State(initialValue: name)
        _pick = State(initialValue: choices.first?.pick ?? .latest)
    }

    private var current: Project { model.workspace.projects.first { $0.id == project.id } ?? project }
    private var choice: ChartChoice? { choices.first { $0.pick == pick } ?? choices.first }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The card's surface rows the chart can stand for.
    private var rows: [ProjectSurface] { days == nil ? [] : current.surfaceRows(in: model.snapshot(current.id)) }

    private var number: ChartNumber? {
        guard let choice else { return nil }
        let dashboard = DashboardShelf.name(tile.dashboard.name, in: current.name)
        return ChartNumber(tile: tile.id, pick: choice.pick, name: trimmed.isEmpty ? suggested : trimmed, format: choice.format, source: "\(dashboard) › \(tile.name)")
    }

    /// The project with the chart on its card; nil when the card has no room for another number.
    private var placed: Project? {
        var preview = current
        switch place {
        case .number:
            guard let number, let card = model.layout(current).pinning(number) else { return nil }
            preview.card = card
        case .surface(let id):
            guard let index = preview.metrics.surfaces?.firstIndex(where: { $0.id == id }) else { return nil }
            preview.metrics.surfaces?[index].chart = tile.id
            preview.metrics.surfaces?[index].splitBySystem = false
        }
        if !preview.cardCharts.contains(where: { $0.id == tile.id }) { preview.cardCharts.append(tile) }
        return preview
    }

    private var snapshot: ProjectSnapshot {
        var snapshot = model.snapshot(current.id) ?? ProjectSnapshot(projectId: current.id, fetchedAt: .now, dayStart: .now)
        snapshot.values = snapshot.values(countedAs: current.metrics)
        switch place {
        case .number:
            if let number, let choice {
                snapshot.values[.chart(number)] = choice.reading.value
                snapshot.previous[.chart(number)] = choice.reading.before
            }
        case .surface(let id):
            if let index = snapshot.surfaces.firstIndex(where: { $0.id == id && $0.system.isEmpty }) { snapshot.surfaces[index].board = days }
        }
        snapshot.failures = []
        return snapshot
    }

    private var placeLabel: String {
        switch place {
        case .number: String(localized: "小数字")
        case .surface(let id): String(localized: "\(rows.first { $0.id == id }?.title ?? "") 这一端")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
                    Spacer()
                    Text("放到总览").font(.system(size: 17, weight: .heavy)).foregroundStyle(Palette.ink)
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                ProjectCard(project: placed ?? current, preview: snapshot)
                    .allowsHitTesting(false)
                    .shadow(color: Palette.shadow.opacity(0.1), radius: 17, y: 12)
                if place == .number {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(String(localized: "名字"))
                        CardGroup {
                            TextField(text: $name, prompt: Text(verbatim: suggested)) { Text("名字") }
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                                .submitLabel(.done)
                                .frame(minHeight: 48)
                                .accessibilityIdentifier("pinName")
                        }
                    }
                    if choices.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(String(localized: "取哪个数"))
                            CardGroup {
                                ForEach(choices, id: \.pick) { item in
                                    if item.pick != choices.first?.pick { RowDivider() }
                                    choiceRow(item)
                                }
                            }
                        }
                    }
                }
                CardGroup {
                    placeRow
                    RowDivider()
                    info("arrow.clockwise", current.cardCharts.contains { $0.id == tile.id } ? String(localized: "刷新时重算") : String(localized: "刷新时重算 · 1 条查询"))
                }
                Button("放到总览", action: save)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(placed == nil)
                    .accessibilityIdentifier("pinChart")
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .onAppear { if choices.isEmpty, let first = rows.first { place = .surface(first.id) } }
    }

    /// Where the chart goes; a choice when the card has surface rows it can stand for.
    @ViewBuilder
    private var placeRow: some View {
        let text = placed == nil ? String(localized: "卡片放满了，先在卡片里拿掉一个数") : String(localized: "放在 \(current.name) · \(placeLabel)")
        if rows.isEmpty {
            info("rectangle.grid.1x2", text)
        } else {
            Menu {
                Picker(selection: $place) {
                    if !choices.isEmpty { Text("小数字").tag(Place.number) }
                    ForEach(rows) { surface in
                        Text("\(surface.title) 这一端").tag(Place.surface(surface.id))
                    }
                } label: {
                    EmptyView()
                }
            } label: {
                HStack(spacing: 0) {
                    info("rectangle.grid.1x2", text)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pinPlace")
        }
    }

    private func choiceRow(_ item: ChartChoice) -> some View {
        let chosen = item.pick == choice?.pick
        return Button {
            pick = item.pick
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(chosen ? Palette.ink : Palette.line)
                Text(verbatim: item.label).font(.system(size: 15, weight: chosen ? .bold : .regular)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                Text(verbatim: item.format.text(item.reading.value))
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(chosen ? Palette.ink : Palette.ink2)
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("pick-\(item.pick.rawValue)")
    }

    private func info(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Palette.ink2).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: text).font(.system(size: 14)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
    }

    private func save() {
        switch place {
        case .number:
            guard let number, let choice, model.pinNumber(number, chart: tile, reading: choice.reading, on: current) else { return }
            Analytics.chartPinned(.number, kind: tile.kind, pick: number.pick, renamed: number.name != suggested)
        case .surface(let id):
            guard let days else { return }
            model.followChart(tile, days: days, surface: id, on: current)
            Analytics.chartPinned(.surface, kind: tile.kind, pick: nil, renamed: false)
        }
        dismiss()
    }
}
