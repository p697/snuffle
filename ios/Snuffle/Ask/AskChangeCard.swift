import SnuffleKit
import SwiftUI

/// Something 问问 changed, or asks to change, in the person's PostHog, counting or app (`AskChange`): what it is, each
/// field from what it was to what it becomes, then the go-ahead while it waits, or what was done with a way to look at
/// it and to take it back. A project's card it rearranged shows as it now is.
struct AskChangeCard: View {
    var change: AskChange
    var turnId: UUID
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets: RootSheets?
    @Environment(\.openURL) private var openURL
    @State private var board: Board?

    private struct Board: Identifiable {
        var ref: DashboardRef
        var id: Int { ref.id }
    }

    /// Taken back here or in 改动记录, which keeps the app's changes and the counting's.
    private var state: AskChange.Status {
        change.status == .applied && model.change(change.id)?.isUndone == true ? .undone : change.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RowIcon(symbol: icon, tint: change.verb == .delete ? Palette.bad : Palette.ink)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status).font(.system(size: 12, weight: .bold)).foregroundStyle(statusColor)
                    Text(verbatim: change.summary.isEmpty ? change.name : change.summary)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(state == .undone || state == .declined ? Palette.mute : Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if change.status == .applying || ask.undoing.contains(change.id) { ProgressView().controlSize(.small) }
            }
            if !change.lines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in row(line) }
                }
                .padding(.leading, 38)
            }
            if let numbers = change.numbers, !numbers.isEmpty, [.pending, .applying, .applied].contains(state) {
                moved(numbers).padding(.leading, 38)
            }
            if change.object == .card, state == .applied, let project = model.projects.first(where: { $0.id == change.projectId }) {
                ProjectCard(project: project, preview: model.snapshot(project.id) ?? ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("askChangeCard")
            }
            if let error = change.error, state == .failed || state == .applied {
                Text(verbatim: error).font(.system(size: 12)).foregroundStyle(Palette.bad).padding(.leading, 38).lineLimit(4)
            }
            actions.padding(.leading, 38)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(state == .pending ? Palette.ink.opacity(0.35) : Palette.line))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askChange")
        .sheet(item: $board) { board in AskBoardSheet(projectId: change.projectId, ref: board.ref) }
    }

    private func row(_ line: AskChange.Line) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: line.label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink2)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let before = line.before {
                    Text(verbatim: before)
                        .foregroundStyle(Palette.mute)
                        .strikethrough(line.after != nil || change.verb == .delete, color: Palette.mute)
                    if line.after != nil { Image(systemName: "arrow.right").font(.metaIcon).foregroundStyle(Palette.mute) }
                }
                if let after = line.after { Text(verbatim: after).foregroundStyle(Palette.ink) }
            }
            .font(.system(size: 13))
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// What a counting change does to the project's main numbers: each now, and after it.
    private func moved(_ numbers: [AskChange.Line]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state == .applied ? "数字变成了" : "改了以后").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink2)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .leading), GridItem(.flexible(), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(Array(numbers.enumerated()), id: \.offset) { _, line in
                    let same = line.before == line.after
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.label).font(.system(size: 11)).foregroundStyle(Palette.ink2).lineLimit(1)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if same {
                                Text(verbatim: line.after ?? "").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.mute)
                                Text("不变").font(.system(size: 11)).foregroundStyle(Palette.mute)
                            } else {
                                Text(verbatim: line.before ?? "").font(.system(size: 13)).foregroundStyle(Palette.mute)
                                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.mute)
                                Text(verbatim: line.after ?? "").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("askChangeNumbers")
    }

    @ViewBuilder
    private var actions: some View {
        switch state {
        case .pending:
            HStack(spacing: 8) {
                Button(change.verb == .delete ? String(localized: "删除") : String(localized: "改")) {
                    withAnimation(.snappy) { ask.approve(change, in: turnId) }
                }
                .buttonStyle(PillButtonStyle(filled: true, destructive: change.verb == .delete))
                .accessibilityIdentifier("askChangeApprove")
                Button("不改") { withAnimation(.snappy) { ask.decline(change, in: turnId) } }
                    .buttonStyle(PillButtonStyle(filled: false))
                    .accessibilityIdentifier("askChangeDecline")
            }
        case .applied:
            HStack(spacing: 8) {
                if let ref = change.dashboardRef, change.verb != .delete {
                    Button("看看板") { board = Board(ref: ref) }.buttonStyle(PillButtonStyle(filled: false))
                } else if let url = change.url {
                    Button("在 PostHog 打开") { openURL(url) }.buttonStyle(PillButtonStyle(filled: false))
                }
                if change.undo != nil {
                    Button("撤销") { withAnimation(.snappy) { ask.undo(change, in: turnId) } }
                        .buttonStyle(PillButtonStyle(filled: false))
                        .disabled(ask.undoing.contains(change.id))
                        .accessibilityIdentifier("askChangeUndo")
                }
            }
        case .failed where change.needsSignIn == true:
            if let sheets, let project = model.projects.first(where: { $0.id == change.projectId }) {
                Button("重新登录") { sheets.openSignIn(to: .posthog, of: project) }.buttonStyle(PillButtonStyle(filled: true))
            }
        default:
            EmptyView()
        }
    }

    private var icon: String {
        if let part = change.object.appPart { return AppEditText.symbol(part) }
        switch change.object {
        case .chart: return "chart.xyaxis.line"
        case .dashboard: return "square.grid.2x2"
        case .annotation: return "flag"
        default: return "gearshape"
        }
    }

    private var status: String {
        switch state {
        case .pending: String(localized: "等你点头")
        case .applying: String(localized: "正在改…")
        case .applied:
            switch change.verb {
            case .create: String(localized: "建好了")
            case .update: String(localized: "改好了")
            case .delete: String(localized: "删掉了")
            }
        case .declined: String(localized: "没改")
        case .failed: String(localized: "没改成")
        case .undone: String(localized: "已撤销")
        }
    }

    private var statusColor: Color {
        switch state {
        case .failed: Palette.bad
        case .pending: Palette.ink
        default: Palette.ink2
        }
    }
}

/// A dashboard 问问 made or changed, drawn as its project's page draws it, without leaving the conversation.
private struct AskBoardSheet: View {
    var projectId: UUID?
    var ref: DashboardRef
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var skim = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if let project = model.projects.first(where: { $0.id == projectId }) {
                    let run = model.dashboardRun(for: project, ref)
                    DashboardBoard(project: project, run: run, skim: $skim)
                        .padding(16)
                        .task { await run.reload(project, provider: model.provider) }
                }
            }
            .background(Palette.paper)
            .navigationTitle(Text(verbatim: ref.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("关闭", systemImage: "xmark") { dismiss() } }
            }
        }
    }
}

/// A PostHog chart 问问 drew under an answer (`chart`, `insight`, `sql`), as the dashboards draw it: its menu puts its
/// number on the overview or opens it in PostHog when it is a saved chart.
struct AskInsightView: View {
    var visual: AskVisual
    var title: String
    var projectId: UUID?
    /// The chart as its answer drew it, for the next follow-up to carry.
    var attachment: AskAttachment?
    @Environment(AppModel.self) private var model
    @State private var shape: InsightResult.Shape?

    var body: some View {
        if let tile = visual.insight, let result = visual.result, let project = model.projects.first(where: { $0.id == projectId }) {
            InsightCard(project: project, tile: tile, shape: shape, failure: nil, name: title, result: result, fromAnswer: attachment)
                .task(id: visual) {
                    let currency = project.posthog?.baseCurrency
                    shape = await Task.detached(priority: .userInitiated) { result.shape(for: tile, currency: currency) }.value
                }
        }
    }
}
