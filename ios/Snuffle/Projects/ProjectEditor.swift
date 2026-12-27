import SnuffleKit
import SwiftUI

/// "项目设置": rename, re-picture, recolour, its sources (添加, kept to this project), how revenue and people are
/// counted, or delete a project. Its card and its dashboard charts are changed from the project page's menu.
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Project
    @State private var iconEdited = false
    @State private var confirmDelete = false
    @State private var choosingZone = false
    /// The 添加 step opened from a source tile.
    @State private var opening: Opening?

    private struct Opening: Identifiable {
        let id = UUID()
        var route: ConnectRoute
    }

    init(project: Project) {
        _draft = State(initialValue: project)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                identity
                    .padding(.top, 4)
                SectionLabel(String(localized: "数据来源"))
                    .padding(.top, 8)
                sources
                if draft.posthog != nil || draft.revenueCat != nil || draft.stripe != nil {
                    MetricsCard(project: $draft)
                        .padding(.top, 8)
                }
                Button("删除项目", role: .destructive) { confirmDelete = true }
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Palette.bad)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(Capsule().strokeBorder(Palette.badLine))
                    .buttonStyle(TactilePressStyle(scale: 0.97))
                    .padding(.top, 12)
                Text("只删除 Snuffle 里的这个项目，各平台的数据不受影响，登录过的账号会保留。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .disableVerticalToolbarIfAvailable()
        .sheet(isPresented: $choosingZone) {
            ReportingZonePicker(selection: draft.zoneOverride, inherited: draft.workspaceZone, source: draft.posthog?.timeZone) {
                draft.zoneOverride = $0
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        .confirmationDialog("删除 \(draft.name)？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除项目", role: .destructive) {
                model.delete(project: draft)
                dismiss()
            }
        } message: {
            Text("只删除 Snuffle 里的这个项目，你在各平台的数据不受影响。登录过的账号会保留。")
        }
        // Sources connected or let go there are saved at once: the draft takes them, keeping what was typed here.
        .sheet(item: $opening, onDismiss: takeSources) { opening in
            AddProjectFlow(model: model, target: .project(draft.id), locked: true, opening: opening.route)
        }
        .onChange(of: savedIconVersion) { _, newVersion in
            guard !iconEdited, draft.canAutoAdoptIcon, let newVersion else { return }
            draft.iconVersion = newVersion
        }
    }

    private var savedIconVersion: Int? {
        model.workspace.projects.first { $0.id == draft.id }?.iconVersion
    }

    /// Every source as a tile, as on the project page: a connected one opens it, a missing one connects it.
    private var sources: some View {
        SourceSlots(
            project: draft,
            failed: Set(model.snapshot(draft.id)?.failures.map(\.connector) ?? []),
            open: { open(.source($0)) },
            connect: { open(.connect($0)) }
        )
        .accessibilityIdentifier("projectSources")
    }

    private func open(_ route: ConnectRoute) {
        opening = Opening(route: route)
        Analytics.addProjectOpened(.project)
    }

    /// What connecting or letting go changes; the counting chosen here stays unless PostHog itself changed.
    private func takeSources() {
        guard let saved = model.workspace.projects.first(where: { $0.id == draft.id }) else { return dismiss() }
        draft.takeSources(from: saved)
        if !iconEdited, draft.canAutoAdoptIcon, let version = saved.iconVersion {
            draft.iconVersion = version
        }
    }

    private var header: some View {
        HStack {
            RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
            Spacer()
            Text("项目设置").font(.system(size: 17, weight: .heavy)).foregroundStyle(Palette.ink)
            Spacer()
            Button("保存", action: save)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 18)
                .frame(minHeight: 44)
                .background(Palette.ink, in: Capsule())
                .buttonStyle(TactilePressStyle(scale: 0.95))
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? 0.35 : 1)
        }
    }

    private var identity: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                ProjectIconPicker(project: $draft) { iconEdited = true }
                TextField("项目名称", text: $draft.name)
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(Palette.ink)
            }
            HStack {
                Text("颜色").font(.system(size: 15)).foregroundStyle(Palette.ink2)
                Spacer(minLength: 0)
                TintDots(tint: $draft.tint)
            }
            RowDivider()
            if draft.posthog != nil {
                Button { choosingZone = true } label: {
                    HStack(spacing: 8) {
                        Text("统计时区").font(.body.weight(.medium))
                        Spacer()
                        Text(verbatim: draft.zoneOverride?.title ?? String(localized: "跟随全局设置"))
                            .foregroundStyle(Palette.ink2).multilineTextAlignment(.trailing)
                        Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                    }
                    .foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("projectZone")
                RowDivider()
            }
            Toggle("一键刷新时包含它", isOn: $draft.includeInRefresh)
                .toggleStyle(InkToggleStyle())
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func save() {
        guard let original = model.workspace.projects.first(where: { $0.id == draft.id }) else { return dismiss() }
        // Beyond the name, picture, refreshing and counting (which `saveEdits` reads again itself when it changes
        // the numbers), what changes is a source connected or let go: the numbers are read again.
        var rest = draft
        rest.name = original.name
        rest.tint = original.tint
        rest.iconVersion = original.iconVersion
        rest.iconCustomized = original.iconCustomized
        rest.includeInRefresh = original.includeInRefresh
        rest.metrics = original.metrics
        let source: Analytics.CountingSource = draft.metrics.dashboard != nil ? .dashboard : draft.metrics.isStandardPeople ? .standard : .manual
        model.saveEdits(draft, from: original, source: source, sourcesChanged: rest != original)
        model.feedback.success()
        dismiss()
    }
}
