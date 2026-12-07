import SnuffleKit
import SwiftUI

/// "项目设置": rename, re-picture, recolour, its sources (添加, kept to this project), how revenue and people are
/// counted, or delete a project. Its card and its dashboard charts are changed from the project page's menu.
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Project
    @State private var confirmDelete = false
    @State private var managingSources = false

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
                    .padding(.top, 12)
                Text("只删除 Snuffle 里的这个项目，各平台的数据不受影响，登录过的账号会保留。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(16)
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
        .sheet(isPresented: $managingSources, onDismiss: takeSources) {
            AddProjectFlow(model: model, target: .project(draft.id), locked: true)
        }
    }

    /// The connected sources' logos, opening 添加 for this project.
    private var sources: some View {
        Button {
            managingSources = true
            Analytics.addProjectOpened(.project)
        } label: {
            HStack(spacing: 8) {
                ForEach(draft.connectors) { PlatformLogo(platform: $0, size: 30) }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 60)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("数据来源"))
        .accessibilityValue(Text(verbatim: ListFormatter.localizedString(byJoining: draft.connectors.map(\.displayName))))
        .accessibilityIdentifier("projectSources")
    }

    /// What connecting or letting go changes; the counting chosen here stays unless PostHog itself changed.
    private func takeSources() {
        guard let saved = model.workspace.projects.first(where: { $0.id == draft.id }) else { return dismiss() }
        if saved.posthog != draft.posthog { draft.metrics = saved.metrics }
        if saved.stripe != draft.stripe || saved.revenueCat != draft.revenueCat { draft.metrics.revenue = saved.metrics.revenue }
        draft.links = saved.links
        draft.card = saved.card
        draft.cardCharts = saved.cardCharts
        draft.boards = saved.boards
        draft.dashboardChecked = saved.dashboardChecked
        draft.storesLeftOut = saved.storesLeftOut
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
                .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? 0.35 : 1)
        }
    }

    private var identity: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                ProjectIconPicker(project: $draft)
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
        rest.includeInRefresh = original.includeInRefresh
        rest.metrics = original.metrics
        let source: Analytics.CountingSource = draft.metrics.dashboard != nil ? .dashboard : draft.metrics.isStandardPeople ? .standard : .manual
        model.saveEdits(draft, from: original, source: source, sourcesChanged: rest != original)
        dismiss()
    }
}
