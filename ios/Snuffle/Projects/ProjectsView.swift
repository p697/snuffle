import SnuffleKit
import SwiftUI
import UniformTypeIdentifiers

/// 设置 › 项目: the person's projects in one card, in the order the home screen shows them; drag to reorder.
struct ProjectsView: View {
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @State private var adding = false
    @State private var dragging: UUID?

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
            CardGroup {
                ForEach(Array(model.projects.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { RowDivider() }
                    NavigationLink(value: SettingsRoute.project(project.id)) {
                        ProjectRow(project: project)
                            .refreshLift(model.stage(project.id), cornerRadius: 16, bleed: 10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("projectRow-\(project.name)")
                    .opacity(dragging == project.id ? 0.4 : 1)
                    .modifier(Reorderable(project: project, dragging: $dragging, enabled: !model.settings.demoMode))
                }
            }
        }
    }

    @ViewBuilder
    private var footnote: some View {
        let lines = [
            model.projects.count > 1 && !model.settings.demoMode ? String(localized: "长按拖动可以调整顺序。") : nil,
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

/// Long press and drag a row onto another to move it there.
private struct Reorderable: ViewModifier {
    @Environment(AppModel.self) private var model
    var project: Project
    @Binding var dragging: UUID?
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag {
                    dragging = project.id
                    return NSItemProvider(object: project.id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: Drop(target: project.id, dragging: $dragging, model: model))
        } else {
            content
        }
    }

    private struct Drop: DropDelegate {
        var target: UUID
        @Binding var dragging: UUID?
        var model: AppModel

        func dropEntered(info: DropInfo) {
            guard let dragging, dragging != target,
                  let from = model.workspace.projects.firstIndex(where: { $0.id == dragging }),
                  let to = model.workspace.projects.firstIndex(where: { $0.id == target }) else { return }
            withAnimation(.snappy) {
                model.moveProjects(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
            }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            dragging = nil
            return true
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
