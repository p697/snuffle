import SnuffleKit
import SwiftUI

/// "编辑卡片": the card itself, where tapping a number opens it (name, people, swap, remove), tapping a surface row
/// opens that surface (name, role, what it does to the numbers), an empty place opens the library and holding a number
/// drags it onto another. Its counting ("口径"), the layout and the rows per surface sit beneath. Nothing is kept until
/// 完成.
struct CardEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptive) private var adaptive
    private let original: Project
    /// The whole project: the counting, its surfaces and a source connected from the library change more than the card.
    @State private var draft: Project
    @State private var editing: CardEditing
    @State private var everywhere = false
    @State private var foldedIDs: [String]?
    @State private var applyFolded = false
    @State private var source: Analytics.CountingSource = .manual
    /// Numbers read here that the cache does not have under the counting being chosen, so the card shows them at once.
    @State private var measured = MeasuredNumbers()
    @State private var measuring = false

    private struct OpenedSurface: Identifiable { var id: String }

    init(project: Project) {
        original = project
        _foldedIDs = State(initialValue: project.foldedMetricIDs)
        _draft = State(initialValue: project)
        _editing = State(initialValue: CardEditing(layout: project.card.visible(in: project)))
    }

    /// The project as the card shows it now.
    private var shown: Project {
        var shown = draft
        shown.card = editing.layout
        shown.foldedMetricIDs = foldedIDs
        return shown
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                ProjectCard(project: shown, preview: preview, editing: editing)
                    .shadow(color: Palette.shadow.opacity(0.1), radius: 17, y: 12)
                if draft.posthog != nil && editing.layout.trend {
                    FoldedRowEditor(project: shown, snapshot: preview, multiple: model.projects.filter { $0.posthog != nil }.count > 1,
                                    ids: $foldedIDs, everywhere: $applyFolded)
                }
                if draft.posthog != nil { countingRow }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(String(localized: "版式"))
                    ChoiceBar(options: [(1, "一个大数"), (2, "两个大数")], selection: bigCount)
                }
                if draft.posthog != nil { rowsGroup }
                if model.workspace.projects.count > 1 {
                    CardGroup {
                        Toggle("所有项目用此展开布局", isOn: $everywhere)
                            .toggleStyle(InkToggleStyle())
                            .padding(.vertical, 6)
                        RowDivider()
                        Text("所有项目用同一套数；哪个项目没连对应的数据源，就跳过那个数。按事件算的数只留在这个项目。")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 12)
                    }
                }
                Button("恢复默认") {
                    editing.reset(to: CardLayout.standard(for: draft).visible(in: draft))
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(16)
            .readableWidth(640, active: adaptive.isRegularWidth)
        }
        .background(Palette.paper.ignoresSafeArea())
        .disableVerticalToolbarIfAvailable()
        .task(id: MeasureKey(counting: draft.metrics.inEffect, metrics: wanted)) { await measure() }
        .sheet(item: $editing.picking) { slot in
            CardMetricPicker(project: $draft, measured: $measured, slot: slot, layout: editing.layout) { pick in
                editing.place(pick, at: slot, in: &draft)
            }
        }
        .sheet(item: $editing.number) { slot in
            NumberSheet(project: $draft, measured: $measured, source: $source, editing: editing, slot: slot, snapshot: preview, reading: measuring, changed: touch)
        }
        .sheet(item: Binding(get: { editing.surface.map(OpenedSurface.init) }, set: { editing.surface = $0?.id })) { surface in
            SurfaceSheet(project: $draft, id: surface.id, values: preview.values, reading: measuring, changed: touch)
        }
        .sheet(isPresented: $editing.counting) {
            CountingSheet(project: $draft, source: $source, changed: touch, numbers: preview.values, reading: measuring)
        }
        // A tick each time the dragged number comes over a new place it can go.
        .sensoryFeedback(trigger: editing.drag?.over) { _, over in
            model.settings.haptics && over != nil && over != editing.drag?.from ? .selection : nil
        }
        .sensoryFeedback(trigger: editing.drops) { _, _ in
            model.settings.haptics ? .impact(weight: .medium) : nil
        }
    }

    private var preview: ProjectSnapshot {
        var snapshot = model.snapshot(draft.id) ?? ProjectSnapshot(projectId: draft.id, fetchedAt: .now, dayStart: .now)
        let same = snapshot.countedAs == draft.metrics.inEffect
        snapshot.values = snapshot.values(countedAs: draft.metrics).merging(measured.values(countedAs: draft.metrics)) { $1 }
        // Yesterday's numbers under another counting are no reference for today's under this one.
        if !same { snapshot.previous = snapshot.previous.filter { !$0.key.followsCounting } }
        snapshot.failures = []
        return snapshot
    }

    private func touch(_ id: String) {
        editing.touched.insert(id)
    }

    private var header: some View {
        HStack {
            RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
            Spacer()
            VStack(spacing: 0) {
                Text("编辑卡片")
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                Text(verbatim: draft.name)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            }
            .lineLimit(1)
            Spacer()
            Button("完成", action: save)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(Palette.ink, in: Capsule())
                .accessibilityIdentifier("saveCard")
        }
    }

    /// "口径" with who counts as a user, a tap from the counting page.
    private var countingRow: some View {
        CardGroup {
            Button { editing.counting = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "function")
                        .font(.rowIcon)
                        .foregroundStyle(Palette.ink)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("口径").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                        Text(verbatim: draft.countingLine)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                }
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("counting")
        }
    }

    /// The traffic curve module, and a row per surface with what each shows when the curve is off.
    private var rowsGroup: some View {
        CardGroup {
            Toggle(isOn: Binding(get: { editing.layout.trend }, set: { on in withAnimation(.snappy) { editing.layout.trend = on } })) {
                Text("流量曲线").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
            }
            .toggleStyle(InkToggleStyle())
            .frame(minHeight: 52)
            RowDivider()
            Toggle(isOn: Binding(get: { editing.layout.split }, set: { on in withAnimation(.snappy) { editing.layout.split = on } })) {
                Text("每端一行").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
            }
            .toggleStyle(InkToggleStyle())
            .frame(minHeight: 52)
            .accessibilityIdentifier("splitRows")
            if editing.layout.split, !editing.layout.trend, (draft.metrics.surfaces?.shown.count ?? 0) >= 2 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("每端显示").font(.system(size: 13)).foregroundStyle(Palette.ink2)
                    ChoiceBar<Metric>(
                        options: [(value: .activeToday, label: "今日活跃"), (value: .activeWeek, label: "7 日活跃"), (value: .activeMonth, label: "30 日活跃")],
                        selection: Binding(get: { editing.layout.perSurface }, set: { metric in withAnimation(.snappy) { editing.layout.perSurface = metric } })
                    )
                }
                .padding(.bottom, 10)
            }
        }
    }

    private var bigCount: Binding<Int> {
        Binding {
            editing.layout.big.count
        } set: { count in
            // A second big number: one from the card's rows first, then a common one.
            editing.setBigCount(count, candidates: (editing.layout.small + [.activeToday, .activeWeek, .revenueMonth, .mrr, .reviewsToAnswer, .rating, .newUsers]).filter { $0.isAvailable(in: draft) })
        }
    }

    // MARK: Numbers

    private struct MeasureKey: Hashable {
        var counting: MetricSettings
        var metrics: Set<Metric>
    }

    /// The card's numbers, the people online beside its name, and the people numbers a surface's sheet shows changing.
    private var wanted: Set<Metric> {
        let people = draft.posthog != nil ? SurfaceSheet.impact + [.online] : []
        return Set((shown.cardNumbers + people).filter { $0.isAvailable(in: draft) })
    }

    /// Reads, after a pause, what neither the cache nor an earlier read has under the counting being chosen.
    private func measure() async {
        let settings = draft.metrics
        let known = preview.values
        let missing = wanted.filter { known[$0] == nil }
        measuring = !missing.isEmpty
        guard measuring else { return }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let values = try? await model.provider.measure(draft, metrics: missing, previous: model.snapshot(draft.id))
        guard !Task.isCancelled else { return }
        measuring = false
        if let values { measured.add(values, countedAs: settings) }
    }

    private func save() {
        var edited = draft
        edited.card = editing.layout
        model.saveEdits(edited, from: original, source: source, everywhere: everywhere, dragged: editing.drops > 0, measured: measured.values(countedAs: draft.metrics))
        if applyFolded || foldedIDs != original.foldedMetricIDs {
            // Applying an untouched automatic row copies the visible choices, not each target's defaults.
            let chosen = applyFolded && foldedIDs == nil && original.foldedMetricIDs == nil
                ? shown.foldedMetrics.map(\.id) : foldedIDs
            model.saveFoldedRow(chosen, for: draft.id, everywhere: applyFolded)
        }
        dismiss()
    }
}
