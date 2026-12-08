import SnuffleKit
import SwiftUI

/// Something 问问 changed, or asks to change, in the person's PostHog, counting or app (`AskChange`). While it waits on
/// the person it is the one raised card: what it changes, each rule from what it was to what it becomes, what the
/// numbers become, and the two choices (the cat's line says it waits, so the card does not). Once done it settles into
/// a receipt with a way to take it back; turned down, taken back or stopped short, a strip.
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
        Group {
            switch state {
            case .pending, .applying: decision
            case .applied: receipt
            case .undone: strip(.undone, String(localized: "已撤销"))
            case .declined: strip(.declined, String(localized: "没改"))
            case .failed: failed
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askChange")
        .sheet(item: $board) { board in AskBoardSheet(projectId: change.projectId, ref: board.ref) }
    }

    private var project: Project? { model.projects.first { $0.id == change.projectId } }

    private var title: String { change.summary.isEmpty ? change.name : change.summary }

    private var isPostHog: Bool { [.chart, .dashboard, .annotation, .projectSettings].contains(change.object) }

    /// Whose and what, over the card's title: "Quiet Atlas · 口径", "PostHog · 看板".
    private var kicker: String {
        let noun: String? = switch change.object {
        case .counting: String(localized: "口径")
        case .dashboard: String(localized: "看板")
        case .chart: String(localized: "图表")
        case .projectSettings: String(localized: "项目设置")
        case .appearance: String(localized: "外观")
        case .home: String(localized: "总览")
        case .annotation, .card, .project: nil
        }
        return [project?.name ?? (isPostHog ? ConnectorID.posthog.displayName : nil), noun].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Waiting on the person

    private var decision: some View {
        let applying = change.status == .applying
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    SourceLine(title: kicker, platform: isPostHog ? .posthog : nil, project: isPostHog ? nil : project)
                    Spacer(minLength: 8)
                    StateGlyph(kind: applying ? .running : .waiting, size: 16)
                }
                Text(verbatim: title)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !change.lines.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in tags(line) }
                }
            }
            if let numbers = change.numbers, !numbers.isEmpty { moved(numbers) }
            if let error = change.error {
                Text(verbatim: error).font(.system(size: 12)).foregroundStyle(Palette.bad).lineLimit(4)
            }
            HStack(spacing: 8) {
                Button("不改") { withAnimation(.snappy) { ask.decline(change, in: turnId) } }
                    .buttonStyle(WideButtonStyle(role: .secondary))
                    .accessibilityIdentifier("askChangeDecline")
                Button(change.verb == .delete ? String(localized: "删除") : String(localized: "改")) {
                    withAnimation(.snappy) { ask.approve(change, in: turnId) }
                }
                .buttonStyle(WideButtonStyle(role: change.verb == .delete ? .destructive : .primary))
                .accessibilityIdentifier("askChangeApprove")
            }
            .disabled(applying)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(raised: true)
    }

    /// A rule from what it was to what it becomes, as two tags: the old one struck through, the new one in ink.
    private func tags(_ line: AskChange.Line) -> some View {
        let label = Text(verbatim: line.label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2)
        let struck = change.verb == .delete || line.after != nil
        let pair = FlowLayout(spacing: 6, lineSpacing: 6) {
            if let before = line.before { tag(before, new: false, struck: struck) }
            if line.before != nil, line.after != nil {
                Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.mute)
            }
            if let after = line.after { tag(after, new: true, struck: false) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label.lineLimit(1)
                Spacer(minLength: 8)
                pair.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                label
                pair
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func tag(_ text: String, new: Bool, struck: Bool) -> some View {
        Text(verbatim: text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(new ? Palette.paper : Palette.mute)
            .strikethrough(struck, color: Palette.mute)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 26)
            .background(new ? Palette.ink : Palette.pill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    /// What a counting change does to the project's main numbers: each as it becomes, and what it was.
    private func moved(_ numbers: [AskChange.Line]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .leading), GridItem(.flexible(), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 14) {
            ForEach(Array(numbers.enumerated()), id: \.offset) { _, line in
                let same = line.before == line.after
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: line.label).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                    Text(verbatim: line.after ?? "")
                        .font(Typeface.number(28))
                        .foregroundStyle(same ? Palette.mute : Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(same ? String(localized: "不变") : String(localized: "原来 \(line.before ?? "")", comment: "Under a number a change would move: what it is now."))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { RowDivider() }
        .accessibilityIdentifier("askChangeNumbers")
    }

    // MARK: Done

    private var undoing: Bool { ask.undoing.contains(change.id) }

    /// The app's own change, field by field, drawn as each looks.
    private var appEdit: AppEdit? {
        if case .app(let edit)? = change.undo, edit.part != .counting { return edit }
        return nil
    }

    private var done: String {
        switch change.verb {
        case .create: String(localized: "建好了")
        case .update: String(localized: "改好了")
        case .delete: String(localized: "删掉了")
        }
    }

    private var receipt: some View {
        let card = change.object == .card ? project : nil
        let numbers = change.numbers ?? []
        let opens = change.verb != .delete && (change.dashboardRef != nil || change.url != nil)
        let details = appEdit != nil || card != nil || !numbers.isEmpty || opens || change.error != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                StateGlyph(kind: undoing ? .running : .done)
                Text(done).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).fixedSize()
                Text(verbatim: title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if change.undo != nil {
                    Button("撤销") { withAnimation(.snappy) { ask.undo(change, in: turnId) } }
                        .buttonStyle(TextButtonStyle())
                        .disabled(undoing)
                        .accessibilityIdentifier("askChangeUndo")
                }
            }
            .frame(minHeight: 44)
            if details {
                VStack(alignment: .leading, spacing: 8) {
                    if let edit = appEdit {
                        let now = model.arrangement()
                        ForEach(Array(zip(edit.fields, AppEditText.lines(edit, in: now)).enumerated()), id: \.offset) { _, pair in
                            AppFieldRow(part: edit.part, field: pair.0, line: pair.1, state: now) { EmptyView() }
                        }
                    }
                    if !numbers.isEmpty { settled(numbers) }
                    if let card {
                        ProjectCard(project: card, preview: model.snapshot(card.id) ?? ProjectSnapshot(projectId: card.id, fetchedAt: .now, dayStart: .now))
                            .allowsHitTesting(false)
                            .padding(.leading, -30)
                            .accessibilityIdentifier("askChangeCard")
                    }
                    if opens {
                        Button {
                            if let ref = change.dashboardRef { board = Board(ref: ref) } else if let url = change.url { openURL(url) }
                        } label: {
                            HStack(spacing: 3) {
                                change.dashboardRef != nil ? Text("看看板") : Text("在 PostHog 打开")
                                Image(systemName: "chevron.forward").font(.system(size: 11, weight: .bold))
                            }
                        }
                        .buttonStyle(TextButtonStyle())
                        .padding(.leading, -6)
                    }
                    if let error = change.error {
                        Text(verbatim: error).font(.system(size: 12)).foregroundStyle(Palette.bad).lineLimit(4)
                    }
                }
                .padding(.leading, 30)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .padding(.bottom, details ? 10 : 0)
        .frame(maxWidth: .infinity, minHeight: Corner.stripHeight, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: details ? Corner.card : Corner.strip, style: .continuous))
    }

    /// The numbers a counting change moved, as they now are.
    private func settled(_ numbers: [AskChange.Line]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(numbers.prefix(4).enumerated()), id: \.offset) { _, line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: line.after ?? "").font(Typeface.number(22)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                    Text(verbatim: line.label).font(.system(size: 11)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("askChangeNumbers")
    }

    // MARK: Taken back, turned down or stopped short

    private func strip(_ kind: StateGlyph.Kind, _ status: String) -> some View {
        HStack(spacing: 10) {
            StateGlyph(kind: kind)
            Text(status).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.mute).fixedSize()
            Text(verbatim: title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.mute).lineLimit(2)
        }
        .stripSurface()
    }

    @ViewBuilder
    private var failed: some View {
        if change.needsSignIn == true, let sheets, let project {
            HStack(spacing: 10) {
                StateGlyph(kind: .attention)
                Text(String(localized: "\(ConnectorID.posthog.displayName) 要重新登录"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("登录") { sheets.openSignIn(to: .posthog, of: project) }
                    .buttonStyle(SmallButtonStyle())
            }
            .stripSurface()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    StateGlyph(kind: .attention)
                    Text("没改成").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.warn).fixedSize()
                    Text(verbatim: title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                }
                .frame(minHeight: 44)
                if let error = change.error {
                    Text(verbatim: error).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(4).padding(.leading, 30)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .padding(.bottom, change.error == nil ? 0 : 10)
            .frame(maxWidth: .infinity, minHeight: Corner.stripHeight, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Corner.strip, style: .continuous))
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
    @Environment(\.stillFigures) private var still
    @State private var shape: InsightResult.Shape?

    var body: some View {
        if let tile = visual.insight, let result = visual.result, let project = model.projects.first(where: { $0.id == projectId }) {
            // A picture is drawn at once, before any task could run: its shape is worked out in place.
            let drawn: InsightResult.Shape? = still ? result.shape(for: tile, currency: project.posthog?.baseCurrency) : shape
            InsightCard(project: project, tile: tile, shape: drawn, failure: nil, name: title, result: result, fromAnswer: attachment)
                .task(id: visual) {
                    let currency = project.posthog?.baseCurrency
                    shape = await Task.detached(priority: .userInitiated) { result.shape(for: tile, currency: currency) }.value
                }
        }
    }
}
