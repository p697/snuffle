import SnuffleKit
import SwiftUI

/// One surface of a project being edited (an "端"): its name and picture, what it is to the numbers (用户, 单独看 or
/// 不看) with how the people numbers change as that changes, how its events are picked, and merging it into another
/// or deleting one added by a condition. Changes go straight into `project`; the page that opened it saves them.
struct SurfaceSheet: View {
    @Binding var project: Project
    let id: String
    /// The people numbers under `project`'s counting as known now; a missing one is being read by the page below.
    var values: [Metric: Double]
    /// Whether the page below is reading the missing ones; one it could not read shows as "–".
    var reading = false
    /// Called with each surface whose role changed, so the card shows its row before its numbers are read.
    var changed: (String) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    /// The numbers and the users' surfaces when the sheet opened, to show what a change of role does.
    @State private var before: [Metric: Double] = [:]
    @State private var users: Set<String>?
    /// The chart the surface's row followed when the sheet opened, so it stays a choice after going back.
    @State private var linkedChart: Int?
    /// Today's people, read when the last snapshot has no row for the surface (one nobody watched yet).
    @State private var today: Int?
    @State private var lastUser = false
    /// The name as typed: it starts from the one shown, and an empty one falls back to the detected name.
    @State private var name = ""

    /// The numbers a change of role moves.
    static let impact: [Metric] = [.totalUsers, .activeToday, .newWeek]

    private var surfaces: [ProjectSurface] { project.metrics.surfaces ?? [] }
    private var surface: ProjectSurface? { surfaces[id: id] }
    private var numbers: SurfaceNumbers? { model.snapshot(project.id)?.surfaces.first { $0.id == id && $0.system.isEmpty } }
    private var countedIds: Set<String> { Set(surfaces.counted.map(\.id)) }
    private var moved: Bool { users.map { $0 != countedIds } ?? false }

    var body: some View {
        ScrollView {
            if let surface {
                content(surface).padding(16)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard users == nil else { return }
            users = countedIds
            before = values
            linkedChart = surface?.chart
            name = surface?.title ?? ""
        }
        .onChange(of: name) {
            guard users != nil, name != surface?.title else { return }
            edit { $0.name = name.isEmpty ? nil : name }
        }
        .task { await readToday() }
    }

    private func content(_ surface: ProjectSurface) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(surface)
            VStack(alignment: .leading, spacing: 8) {
                ChoiceBar<SurfaceRole>(
                    options: [(value: .user, label: "用户"), (value: .alone, label: "单独看"), (value: .hidden, label: "不看")],
                    selection: Binding(get: { surface.role }, set: { setRole($0) })
                )
                .accessibilityIdentifier("surfaceRole")
                if lastUser {
                    Text("至少要有一端算用户。")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 6)
                }
            }
            if project.posthog != nil { impact }
            recognition(surface)
            actions(surface)
        }
    }

    // MARK: Parts

    private func header(_ surface: ProjectSurface) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(SurfaceIcon.choices, id: \.self) { icon in
                        Button { edit { $0.icon = icon == $0.rule.icon ? nil : icon } } label: {
                            Label(icon.label, systemImage: icon.symbol)
                        }
                    }
                } label: {
                    Image(systemName: surface.shownIcon.symbol)
                        .font(.navIcon)
                        .foregroundStyle(Palette.ink)
                        .frame(width: 44, height: 44)
                        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .accessibilityLabel(Text("图标"))
                TextField(text: $name, prompt: Text(verbatim: surface.rule.title)) { Text("名字") }
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .submitLabel(.done)
                    .accessibilityIdentifier("surfaceName")
                Button("完成") { dismiss() }
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .background(Palette.ink, in: Capsule())
                    .accessibilityIdentifier("surfaceDone")
            }
            HStack(alignment: .bottom, spacing: 18) {
                figure(String(localized: "今天"), numbers?.daily.last ?? today)
                if let week = numbers?.week { figure(String(localized: "7 日"), week) }
                Spacer(minLength: 8)
                if let days = numbers?.days, !days.isEmpty {
                    DayBars(values: days, hot: false)
                        .frame(width: 118, height: 36)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func figure(_ label: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: label).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            Text(verbatim: value.map(Format.number) ?? "–").font(Typeface.number(26)).foregroundStyle(Palette.ink)
        }
        .accessibilityElement(children: .combine)
    }

    /// The people numbers now, and while the users' surfaces differ from when the sheet opened, what they were.
    private var impact: some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.impact.enumerated()), id: \.offset) { index, metric in
                if index > 0 { RowDivider() }
                HStack(spacing: 8) {
                    Text(verbatim: metric.title(in: project)).font(.system(size: 14)).foregroundStyle(Palette.ink2)
                    Spacer(minLength: 8)
                    if moved, let was = before[metric], was != values[metric] {
                        Text(verbatim: metric.text(was))
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .strikethrough()
                            .foregroundStyle(Palette.ink2)
                        Image(systemName: "arrow.right").font(.metaIcon).foregroundStyle(Palette.ink2)
                    }
                    if values[metric] == nil && reading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(verbatim: metric.text(values[metric])).font(Typeface.number(20)).foregroundStyle(Palette.ink)
                    }
                }
                .frame(minHeight: 40)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(moved ? accent.opacity(0.22) : Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(.snappy, value: moved)
    }

    /// How the surface's events are picked, or the dashboard chart its card row follows.
    @ViewBuilder
    private func recognition(_ surface: ProjectSurface) -> some View {
        let linked = linkedChart.flatMap { chart in project.cardCharts.first { $0.id == chart } }
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "怎么认出来"))
            if let linked {
                method(String(localized: "自动认出"), detail: surface.rule.summary, mono: true, days: numbers?.days, chosen: surface.chart == nil) {
                    edit { $0.chart = nil }
                }
                .accessibilityIdentifier("surfaceAuto")
                method(String(localized: "照看板"), detail: "\(DashboardShelf.name(linked.dashboard.name, in: project.name)) › \(linked.name)", mono: false, days: numbers?.board, chosen: surface.chart != nil) {
                    edit {
                        $0.chart = linked.id
                        $0.splitBySystem = false
                    }
                }
                .accessibilityIdentifier("surfaceBoard")
            } else {
                method(nil, detail: surface.rule.summary, mono: true, days: nil, chosen: false, action: nil)
            }
            if case .web(let hosts, let visitors?) = surface.rule, surface.shown, surface.chart == nil,
               surfaces.contains(where: { $0.shown && $0.chart == nil && $0.rule == .web(hosts: hosts, visitors: !visitors) }) {
                Text("同一个人先匿名浏览，随后被网站识别（例如登录后），两行都会计入。")
                    .font(.footnote)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if surface.chart == nil, surface.rule.spansSystems {
                CardGroup {
                    Toggle("按系统拆开", isOn: Binding(get: { surface.splitBySystem }, set: { on in edit { $0.splitBySystem = on } }))
                        .toggleStyle(InkToggleStyle())
                        .frame(minHeight: 52)
                        .accessibilityIdentifier("splitBySystem")
                }
            }
        }
    }

    @ViewBuilder
    private func actions(_ surface: ProjectSurface) -> some View {
        let others = surfaces.filter { $0.id != id }
        let isCondition: Bool = if case .condition = surface.rule { true } else { false }
        if !others.isEmpty || isCondition {
            CardGroup {
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { other in
                            Button(other.title) {
                                update { $0 = $0.merging(id, into: other.id) }
                                changed(other.id)
                                dismiss()
                            }
                        }
                    } label: {
                        action(String(localized: "合并到另一端"), systemImage: "arrow.triangle.merge")
                    }
                    .accessibilityIdentifier("mergeSurface")
                }
                if isCondition {
                    if !others.isEmpty { RowDivider() }
                    let only = surface.counted && surfaces.counted.count == 1
                    Button {
                        update { $0.removeAll { $0.id == id } }
                        dismiss()
                    } label: {
                        action(String(localized: "删掉这一端"), systemImage: "trash", tone: Palette.bad)
                    }
                    .buttonStyle(.plain)
                    .disabled(only)
                    .opacity(only ? 0.35 : 1)
                }
            }
        }
    }

    /// One way the surface's row is counted, with its last 14 days; without a title, the only way.
    @ViewBuilder
    private func method(_ title: String?, detail: String, mono: Bool, days: [Int]?, chosen: Bool, action: (() -> Void)?) -> some View {
        let card = VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.controlIcon)
                        .foregroundStyle(chosen ? Palette.ink : Palette.faint)
                    Text(verbatim: title).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
                }
            }
            Text(verbatim: detail)
                .font(mono ? .system(size: 13, weight: .medium, design: .monospaced) : .system(size: 13))
                .foregroundStyle(title == nil ? Palette.ink : Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            if let days, !days.isEmpty {
                DayBars(values: days, hot: chosen)
                    .frame(height: 30)
                    .opacity(chosen ? 1 : 0.5)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            if chosen { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2) }
        }
        if let action {
            Button(action: action) { card.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
        } else {
            card
        }
    }

    private func action(_ title: String, systemImage: String, tone: Color = Palette.ink) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tone)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
    }

    // MARK: Changes

    /// A new role; the last users' surface keeps its own.
    private func setRole(_ role: SurfaceRole) {
        guard let surface, role != surface.role else { return }
        if surface.counted, surfaces.counted.count == 1 {
            lastUser = true
            return
        }
        lastUser = false
        withAnimation(.snappy) { edit { $0.role = role } }
        changed(id)
    }

    private func edit(_ change: (inout ProjectSurface) -> Void) {
        update { list in
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            change(&list[index])
        }
    }

    /// Changes the surfaces by hand (`MetricSettings.edited`).
    private func update(_ change: (inout [ProjectSurface]) -> Void) {
        var list = surfaces
        change(&list)
        project.metrics = project.metrics.edited { $0.surfaces = list }
    }

    private func readToday() async {
        guard numbers == nil, project.posthog != nil else { return }
        today = try? await model.provider.surfaces(for: project, detecting: false).today[id]
    }
}

/// A surface's picture, name and how its events are picked.
struct SurfaceLabel: View {
    var surface: ProjectSurface
    var muted = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: surface.shownIcon.symbol)
                .font(.rowIcon)
                .foregroundStyle(muted ? Palette.ink2 : Palette.ink)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: surface.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(muted ? Palette.ink2 : Palette.ink)
                    .lineLimit(1)
                Text(verbatim: surface.rule.summary)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension SurfaceIcon {
    /// What VoiceOver says for a picture in the picker.
    var label: String {
        switch self {
        case .web: String(localized: "网页")
        case .browserExtension: String(localized: "浏览器插件")
        case .phone: String(localized: "手机")
        case .tablet: String(localized: "平板")
        case .desktop: String(localized: "桌面")
        case .server: String(localized: "服务端")
        case .test: String(localized: "测试环境")
        case .other: String(localized: "其他")
        }
    }
}

@available(iOS 27, *)
extension ReorderDifference where CollectionID == ReorderableSingleCollectionIdentifier {
    /// Moves the dragged items to where they were dropped.
    func apply<C>(to collection: inout C) where C: RangeReplaceableCollection, C.Element: Identifiable, C.Element.ID == ItemID {
        let moving = Set(sources)
        guard !moving.isEmpty else { return }
        var moved: [C.Element] = []
        collection.removeAll { element in
            guard moving.contains(element.id) else { return false }
            moved.append(element)
            return true
        }
        switch destination.position {
        case .before(let id):
            let index = collection.firstIndex { $0.id == id } ?? collection.endIndex
            collection.insert(contentsOf: moved, at: index)
        case .end:
            collection.append(contentsOf: moved)
        }
    }
}
