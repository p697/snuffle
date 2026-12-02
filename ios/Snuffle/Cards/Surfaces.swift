import SnuffleKit
import SwiftUI

extension Project {
    /// The surfaces the people numbers count, when some are left out: "网页、浏览器插件和 iOS App". Nil when every
    /// surface counts or none were found yet.
    var countedSurfacesLine: String? {
        guard posthog != nil, let surfaces = metrics.surfaces, surfaces.contains(where: { !$0.counted }) else { return nil }
        return surfaces.counted.map(\.title).formatted(.list(type: .and))
    }
}

/// 分端: the surfaces a project's PostHog events come from. The counted ones in the card's order, each with today's
/// people and everyone on them counted once; one of the person's own by a condition; the ones left out, each a
/// switch; and what each row on the card shows. Changes apply on 完成.
struct SurfacesSheet: View {
    let project: Project
    /// What each row on the card shows; nil where only the counting is edited (the counting editor).
    let perSurface: Metric?
    let done: ([ProjectSurface], Metric) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var surfaces: [ProjectSurface]
    @State private var shows: Metric
    @State private var today: [String: Int] = [:]
    @State private var countedToday: Int?
    /// The surfaces `today` and `countedToday` were read for.
    @State private var measured: [MeasureKey]?
    @State private var detected = false
    @State private var measuring = false
    @State private var failed = false
    @State private var path: [String] = []
    @State private var addingCondition = false
    @State private var added: String?

    init(project: Project, perSurface: Metric?, done: @escaping ([ProjectSurface], Metric) -> Void) {
        self.project = project
        self.perSurface = perSurface
        self.done = done
        _surfaces = State(initialValue: project.metrics.surfaces ?? [])
        _shows = State(initialValue: perSurface ?? .activeToday)
    }

    /// What decides each surface's people and the counted total: not names or pictures.
    private struct MeasureKey: Hashable {
        var id: String
        var rule: SurfaceRule
        var counted: Bool
    }

    private var key: [MeasureKey] { surfaces.map { MeasureKey(id: $0.id, rule: $0.rule, counted: $0.counted) } }
    private var counted: [ProjectSurface] { surfaces.filter(\.counted) }
    private var left: [ProjectSurface] { surfaces.filter { !$0.counted } }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
                        Spacer()
                        Button("完成") { finish() }
                            .font(.system(size: 15, weight: .heavy))
                            .foregroundStyle(Palette.paper)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 44)
                            .background(Palette.ink, in: Capsule())
                            .accessibilityIdentifier("surfacesDone")
                    }
                    PageTitle(title: String(localized: "分端"), subtitle: project.name)
                    shownSection
                    dedupe
                    if !left.isEmpty { leftSection }
                    if perSurface != nil, counted.count >= 3 {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(String(localized: "每端显示"))
                            ChoiceBar<Metric>(
                                options: [(value: .activeToday, label: "今日活跃"), (value: .activeWeek, label: "7 日活跃"), (value: .activeMonth, label: "30 日活跃")],
                                selection: $shows
                            )
                        }
                    }
                }
                .padding(16)
            }
            .sheetPage()
            .navigationDestination(for: String.self) { id in
                SurfaceEditor(project: project, surfaces: $surfaces, id: id, today: measured == nil ? nil : today[id])
            }
        }
        .task(id: key) { await read() }
        .sheet(isPresented: $addingCondition, onDismiss: openAdded) {
            ConditionSheet(project: project, subtitle: String(localized: "符合这条的事件单独算一端，先于自动认出的规则。")) { condition in
                let surface = ProjectSurface(id: "c:" + UUID().uuidString.prefix(8).lowercased(), rule: .condition(condition))
                let after = surfaces.lastIndex(where: \.counted).map { $0 + 1 } ?? 0
                surfaces.insert(surface, at: after)
                added = surface.id
            }
        }
    }

    // MARK: Sections

    private var shownSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(String(localized: "总览里显示"))
                Text("今天")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 6)
            }
            CardGroup {
                countedRows
                if !counted.isEmpty { RowDivider() }
                Button { addingCondition = true } label: {
                    Label("按条件加一端", systemImage: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addSurface")
            }
            if failed {
                Text("没读到今天各端的人数，改动照样有效。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 6)
            }
        }
    }

    /// Held and dragged to change the card's order, where the system can (iOS 27).
    @ViewBuilder
    private var countedRows: some View {
        if #available(iOS 27, *) {
            VStack(spacing: 0) {
                ForEach(counted) { surface in
                    row(surface, first: surface.id == counted.first?.id, handle: counted.count > 1)
                }
                .reorderable()
            }
            .reorderContainer(for: ProjectSurface.self) { difference in
                var order = counted
                difference.apply(to: &order)
                surfaces = order + left
            }
        } else {
            VStack(spacing: 0) {
                ForEach(counted) { surface in
                    row(surface, first: surface.id == counted.first?.id, handle: false)
                }
            }
        }
    }

    private func row(_ surface: ProjectSurface, first: Bool, handle: Bool) -> some View {
        NavigationLink(value: surface.id) {
            HStack(spacing: 12) {
                if handle {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                        .accessibilityHidden(true)
                }
                SurfaceLabel(surface: surface)
                count(surface.id)
                Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.faint)
            }
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { if !first { RowDivider() } }
        .accessibilityIdentifier("surface-\(surface.id)")
        .accessibilityAction(named: Text("往前移")) { move(surface.id, by: -1) }
        .accessibilityAction(named: Text("往后移")) { move(surface.id, by: 1) }
    }

    /// "全端去重": everyone on the counted surfaces today, each once, beside the surfaces added up.
    private var dedupe: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("全端去重").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                if measured != nil, counted.count > 1 {
                    Text("各端相加 \(Format.number(counted.reduce(0) { $0 + (today[$1.id] ?? 0) }))")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                }
            }
            Spacer(minLength: 8)
            if measuring && countedToday == nil {
                ProgressView().controlSize(.small)
            } else {
                Text(verbatim: countedToday.map(Format.number) ?? "–")
                    .font(Typeface.number(30))
                    .foregroundStyle(Palette.ink)
                    .opacity(measuring ? 0.4 : 1)
                    .contentTransition(.numericText())
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var leftSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "没算进来"))
            CardGroup {
                ForEach(Array(left.enumerated()), id: \.element.id) { index, surface in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        NavigationLink(value: surface.id) {
                            HStack(spacing: 12) {
                                SurfaceLabel(surface: surface, muted: true)
                                count(surface.id)
                            }
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Toggle(isOn: Binding(get: { false }, set: { if $0 { setCounted(surface.id, true) } })) { EmptyView() }
                            .toggleStyle(InkToggleStyle())
                            .fixedSize()
                            .accessibilityLabel(Text("把 \(surface.title) 算进来"))
                    }
                    .accessibilityIdentifier("surface-\(surface.id)")
                }
            }
        }
    }

    private func count(_ id: String) -> some View {
        Text(verbatim: measured == nil ? "–" : Format.number(today[id] ?? 0))
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .monospacedDigit()
            .opacity(measuring ? 0.4 : 1)
    }

    // MARK: Changes

    private func setCounted(_ id: String, _ on: Bool) {
        guard let index = surfaces.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.snappy) {
            var surface = surfaces.remove(at: index)
            surface.counted = on
            // Into the counted ones at the end, out of them at the top of the rest: the card's order stays put.
            let at = surfaces.lastIndex(where: \.counted).map { $0 + 1 } ?? 0
            surfaces.insert(surface, at: at)
        }
    }

    private func move(_ id: String, by offset: Int) {
        var order = counted
        guard let index = order.firstIndex(where: { $0.id == id }), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        surfaces = order + left
    }

    private func openAdded() {
        guard let added else { return }
        self.added = nil
        path.append(added)
    }

    private func finish() {
        let cleaned = surfaces.map { surface in
            var surface = surface
            let name = surface.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            surface.name = name?.isEmpty == false && name != surface.rule.title ? name : nil
            return surface
        }
        if cleaned != (project.metrics.surfaces ?? []) || shows != (perSurface ?? shows) { done(cleaned, shows) }
        dismiss()
    }

    /// Finds the project's surfaces (and any new ones) the first time, then reads today's people again, after a pause,
    /// whenever what decides them changes.
    private func read() async {
        guard key != measured else { return }
        if detected {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
        }
        var draft = project
        draft.metrics.surfaces = surfaces.isEmpty ? nil : surfaces
        measuring = true
        defer { measuring = false }
        do {
            let reading = try await model.provider.surfaces(for: draft, detecting: !detected)
            guard !Task.isCancelled else { return }
            if !detected {
                // Surfaces seen since they were found join the list where detection put them.
                surfaces = SurfaceDetection.updating(surfaces, with: reading.surfaces)
                detected = true
            }
            withAnimation(.snappy) {
                today = reading.today
                countedToday = reading.countedToday
            }
            measured = key
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            detected = true
            failed = true
        }
    }
}

/// A surface's picture, name and how its events are picked.
private struct SurfaceLabel: View {
    var surface: ProjectSurface
    var muted = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: surface.shownIcon.symbol)
                .font(.system(size: 17, weight: .medium))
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

/// One surface: its name and picture, how its events are picked or the dashboard chart its card row follows,
/// whether an app's people show by system, and merging it into another, leaving it out of the overview or, for one
/// added by a condition, deleting it.
private struct SurfaceEditor: View {
    /// As saved: the chart a surface followed when the page opened stays a choice after going back to Snuffle's own.
    let project: Project
    @Binding var surfaces: [ProjectSurface]
    let id: String
    var today: Int?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent

    /// The chart the surface's card row followed (`ProjectSurface.chart`), and what it is.
    private var linked: InsightTile? {
        guard let chart = project.metrics.surfaces?.first(where: { $0.id == id })?.chart else { return nil }
        return project.cardCharts.first { $0.id == chart }
    }

    /// The surface's row as last read: Snuffle's own days, and its chart's.
    private var numbers: SurfaceNumbers? {
        model.snapshot(project.id)?.surfaces.first { $0.id == id && $0.system.isEmpty }
    }

    var body: some View {
        ScrollView {
            if let surface = surfaces[id: id] {
                content(surface)
                    .padding(16)
            }
        }
        .sheetPage()
    }

    private func content(_ surface: ProjectSurface) -> some View {
        let others = surfaces.filter { $0.id != id }
        let lastCounted = surface.counted && surfaces.counted.count == 1
        return VStack(alignment: .leading, spacing: 16) {
            HStack { BackButton(); Spacer() }
            PageTitle(title: surface.title)
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Text("名字").font(.system(size: 15)).foregroundStyle(Palette.ink2)
                    TextField(text: Binding(get: { surface.name ?? "" }, set: { text in edit { $0.name = text.isEmpty ? nil : text } }),
                              prompt: Text(verbatim: surface.rule.title)) { Text("名字") }
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                        .accessibilityIdentifier("surfaceName")
                }
                RowDivider()
                HStack(spacing: 6) {
                    ForEach(SurfaceIcon.choices, id: \.self) { icon in
                        let chosen = surface.shownIcon == icon
                        Button { edit { $0.icon = icon == $0.rule.icon ? nil : icon } } label: {
                            Image(systemName: icon.symbol)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(chosen ? Palette.onAccent : Palette.ink)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(chosen ? accent : Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: icon.label))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
            .padding(18)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(String(localized: "怎么算"))
                if let linked {
                    method(String(localized: "自动认出"), detail: surface.rule.summary, mono: true, today: today ?? numbers?.daily.last, days: numbers?.daily, chosen: surface.chart == nil) {
                        edit { $0.chart = nil }
                    }
                    .accessibilityIdentifier("surfaceAuto")
                    method(String(localized: "照看板"), detail: "\(DashboardShelf.name(linked.dashboard.name, in: project.name)) › \(linked.name)", mono: false, today: numbers?.board?.last, days: numbers?.board, chosen: surface.chart != nil) {
                        edit {
                            $0.chart = linked.id
                            $0.splitBySystem = false
                        }
                    }
                    .accessibilityIdentifier("surfaceBoard")
                } else {
                    method(nil, detail: surface.rule.summary, mono: true, today: today, days: nil, chosen: false, action: nil)
                    if project.surfaceRows(in: model.snapshot(project.id)).contains(where: { $0.id == id }) {
                        Text("想照看板算：在看板图的 ⋯ 里选「放到总览」")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                            .padding(.horizontal, 6)
                    }
                }
            }

            if surface.chart != nil {
                Label("全端去重仍按自动规则算", systemImage: "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 6)
            } else if surface.rule.spansSystems {
                CardGroup {
                    Toggle("按系统拆开", isOn: Binding(get: { surface.splitBySystem }, set: { on in edit { $0.splitBySystem = on } }))
                        .toggleStyle(InkToggleStyle())
                        .frame(minHeight: 52)
                        .accessibilityIdentifier("splitBySystem")
                }
            }

            CardGroup {
                if !others.isEmpty {
                    Menu {
                        ForEach(others) { other in
                            Button(other.title) {
                                surfaces = surfaces.merging(id, into: other.id)
                                dismiss()
                            }
                        }
                    } label: {
                        action(String(localized: "合并到另一端"), systemImage: "arrow.triangle.merge")
                    }
                    .accessibilityIdentifier("mergeSurface")
                    RowDivider()
                }
                Button {
                    edit { $0.counted.toggle() }
                    dismiss()
                } label: {
                    action(surface.counted ? String(localized: "不算进来") : String(localized: "算进来"), systemImage: surface.counted ? "eye.slash" : "eye")
                }
                .buttonStyle(.plain)
                .disabled(lastCounted)
                .opacity(lastCounted ? 0.35 : 1)
                .accessibilityIdentifier("countSurface")
                if case .condition = surface.rule {
                    RowDivider()
                    Button {
                        surfaces.removeAll { $0.id == id }
                        dismiss()
                    } label: {
                        action(String(localized: "删掉这一端"), systemImage: "trash", tone: Palette.bad)
                    }
                    .buttonStyle(.plain)
                    .disabled(lastCounted)
                    .opacity(lastCounted ? 0.35 : 1)
                }
            }
            if lastCounted {
                Text("至少要算一端。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 6)
            }
        }
    }

    /// One way the surface's row is counted, with today's number and its last 14 days; without a title, the only way.
    @ViewBuilder
    private func method(_ title: String?, detail: String, mono: Bool, today: Int?, days: [Int]?, chosen: Bool, action: (() -> Void)?) -> some View {
        let card = VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if let title {
                        HStack(spacing: 10) {
                            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(chosen ? Palette.ink : Palette.faint)
                            Text(verbatim: title).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
                        }
                    }
                    Text(verbatim: detail)
                        .font(mono ? .system(size: 13, weight: .medium, design: .monospaced) : .system(size: 13))
                        .foregroundStyle(title == nil ? Palette.ink : Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let today {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(verbatim: Format.number(today)).font(Typeface.number(24)).foregroundStyle(Palette.ink)
                        Text("今天").font(.system(size: 11)).foregroundStyle(Palette.ink2)
                    }
                }
            }
            if let days, !days.isEmpty {
                DayBars(values: days, hot: chosen)
                    .frame(height: 30)
                    .opacity(chosen ? 1 : 0.5)
                    .accessibilityHidden(true)
            }
        }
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

    private func edit(_ change: (inout ProjectSurface) -> Void) {
        guard let index = surfaces.firstIndex(where: { $0.id == id }) else { return }
        change(&surfaces[index])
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
