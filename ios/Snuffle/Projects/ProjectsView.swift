import SnuffleKit
import SwiftUI

/// 设置 › 项目: the person's projects in one card, in the order the home screen shows them, with 待你处理 in its place;
/// drag to reorder. 待你处理 is hidden from 总览 and shown again here.
struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @State private var adding = false
    @State private var editingToDos = false
    @State private var dragging: HomeCard?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                BackButton()
                header
                projects
                footnote
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $adding) { AddProjectFlow(target: .newProject) }
        .sheet(isPresented: $editingToDos) { ToDoEditor(layout: model.toDoLayout) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("项目").font(Typeface.title(34)).foregroundStyle(Palette.ink)
            if model.marksDemo {
                Text("示例").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
            Spacer()
            if !model.settings.demoMode {
                Button {
                    if model.canAddProject {
                        adding = true
                        Analytics.addProjectOpened(.projects)
                    } else {
                        sheets.openPaywall(.projects)
                    }
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Palette.paper)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Palette.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addProject")
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var projects: some View {
        if model.projects.isEmpty {
            Text("还没有项目。点右上角的添加，连上 PostHog 或商店后台就能开始刷新。")
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink2)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        } else {
            // 待你处理 is listed once something connected can give the person something to do.
            let cards = model.homeCards(toDos: !model.allToDos.isEmpty)
            let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id, $0) })
            let reorders = !model.settings.demoMode
            CardGroup {
                ForEach(Array(cards.enumerated()), id: \.element) { index, card in
                    if index > 0 { RowDivider() }
                    Group {
                        switch card {
                        case .toDos:
                            ToDosRow(edit: { editingToDos = true })
                        case .project(let id):
                            if let project = projects[id] {
                                NavigationLink(value: SettingsRoute.project(project.id)) {
                                    ProjectRow(project: project)
                                        .refreshLift(model.stage(project.id), cornerRadius: 16, bleed: 10)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("projectRow-\(project.name)")
                            }
                        }
                    }
                    .dragReorder(card, dragging: $dragging, enabled: reorders) { dragged, target in
                        model.moveOnHome(dragged, to: target, toDos: true)
                    }
                    .accessibilityAction(named: Text("往前移")) { model.moveOnHome(card, by: -1, toDos: true) }
                    .accessibilityAction(named: Text("往后移")) { model.moveOnHome(card, by: 1, toDos: true) }
                }
            }
        }
    }

    @ViewBuilder
    private var footnote: some View {
        let lines = [
            model.homeCards(toDos: !model.allToDos.isEmpty).count > 1 && !model.settings.demoMode ? String(localized: "长按拖动可以调整顺序。") : nil,
            !model.pro.isPro && !model.settings.demoMode ? String(localized: "免费版可以添加两个项目，Pro 不限数量。") : nil,
            model.marksDemo ? String(localized: "示例数据，退出示例后显示你自己的项目。") : nil
        ].compactMap { $0 }
        if !lines.isEmpty {
            Text(lines.joined(separator: " "))
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .padding(.horizontal, 4)
        }
    }
}

private struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    var project: Project

    var body: some View {
        HStack(spacing: 14) {
            ProjectBadge(project: project, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text(detail)
                    .font(.system(size: 13, weight: loading ? .bold : needsSignIn ? .semibold : .regular))
                    .foregroundStyle(loading ? Palette.ink : needsSignIn ? Palette.warn : Palette.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if model.isLocked(project) {
                Image(systemName: "lock.fill").foregroundStyle(Palette.ink2)
            }
            Image(systemName: "chevron.forward").font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.faint)
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }

    /// The failure to name: a sign-in first; sources the person muted are not named.
    private var failure: SourceFailure? {
        let failures = model.snapshot(project.id)?.failures.filter { !model.settings.mutedSources.contains($0.connector) } ?? []
        return failures.first { $0.kind?.needsSignIn == true } ?? failures.first
    }

    private var needsSignIn: Bool { failure?.kind?.needsSignIn == true }

    /// Plain grey sources, or the source that failed; coloured only when it needs signing in to again.
    private var loading: Bool { model.stage(project.id) == .loading }

    private var detail: String {
        if loading { return String(localized: "正在刷新…") }
        if let failure {
            let name = failure.connector.displayName
            return needsSignIn ? String(localized: "\(name) 要重新登录") : String(localized: "\(name) 没连上")
        }
        let sources = project.connectors.map(\.displayName).joined(separator: " · ")
        return project.includeInRefresh ? sources : sources + " · " + String(localized: "不参与一键刷新")
    }
}

/// 待你处理 among the projects: opens its editor; the eye takes it off 总览 or puts it back. Demo mode's is fixed.
private struct ToDosRow: View {
    @Environment(AppModel.self) private var model
    var edit: () -> Void

    var body: some View {
        let hidden = model.toDoLayout.hidden
        if model.settings.demoMode {
            label(hidden: false)
        } else {
            HStack(spacing: 4) {
                Button(action: edit) {
                    label(hidden: hidden)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toDosRow")
                Button {
                    model.updateToDos { $0.hidden.toggle() }
                    Analytics.toDosShown(hidden, from: .settings)
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(hidden ? Palette.mute : Palette.ink2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hidden ? Text("在总览上显示") : Text("从总览隐藏"))
                .accessibilityIdentifier("toDosShown")
            }
        }
    }

    private func label(hidden: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "checklist")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Palette.paper)
                .frame(width: 44, height: 44)
                .background(Palette.ink, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .opacity(hidden ? 0.35 : 1)
                .accessibilityHidden(true)
            Text("待你处理")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(hidden ? Palette.mute : Palette.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }
}
