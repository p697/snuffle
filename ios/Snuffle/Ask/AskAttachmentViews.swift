import SnuffleKit
import SwiftUI

// What a question carries (`AskAttachment`): picked with the input's @, from a chart's menu, the @ on an answer's
// chart or a card's 问问这个数; shown in the input until it is sent, then above the question, where it opens to what
// went with it.

extension AskAttachment {
    /// The numbers on `project`'s card as its last refresh read them, ready to attach.
    @MainActor
    static func cardNumbers(_ project: Project, model: AppModel) -> [AskAttachment] {
        guard !model.isLocked(project), let snapshot = model.snapshot(project.id) else { return [] }
        return project.card.visible(in: project).metrics.compactMap { metric in
            cardNumber(metric, label: metric.title(in: project), text: metric.text(snapshot[metric]), project: project, snapshot: snapshot)
        }
    }

    /// The line under its title: the value a number had, the dashboard a chart is on, or that an answer drew it.
    var subtitle: String {
        switch kind {
        case .cardNumber: number?.text ?? ""
        case .dashboardChart: dashboard?.name ?? String(localized: "PostHog 图表")
        case .answerChart: String(localized: "回答里的图")
        }
    }
}

/// The tiny line or bars an attachment is recognised by, in a rounded square; a glyph when it has none.
struct AskAttachmentGlyph: View {
    var attachment: AskAttachment
    var size: CGFloat = 32

    var body: some View {
        let spark = attachment.spark
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Palette.card)
            if attachment.kind == .cardNumber {
                Image(systemName: "number").font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(Palette.ink)
            } else if spark.count > 1 {
                Spark(values: spark)
                    .stroke(Palette.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .padding(size * 0.2)
            } else {
                Image(systemName: "chart.xyaxis.line").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(Palette.ink)
            }
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Palette.line))
        .accessibilityHidden(true)
    }

    /// The values as a line across the square, lowest at the bottom.
    private nonisolated struct Spark: Shape {
        var values: [Double]

        func path(in rect: CGRect) -> Path {
            let low = values.min() ?? 0, high = values.max() ?? 1
            let span = high > low ? high - low : 1
            var path = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: rect.minX + rect.width * CGFloat(index) / CGFloat(max(values.count - 1, 1)),
                    y: rect.maxY - rect.height * CGFloat((value - low) / span)
                )
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            return path
        }
    }
}

/// An attachment as a line: its glyph, its title and the line under it.
struct AskAttachmentLabel: View {
    var attachment: AskAttachment
    var project: Project?

    var body: some View {
        HStack(spacing: 9) {
            AskAttachmentGlyph(attachment: attachment)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: attachment.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let project { ProjectBadge(project: project, size: 12) }
                    Text(verbatim: attachment.subtitle).lineLimit(1)
                }
                .font(.system(size: 11, weight: attachment.kind == .cardNumber ? .semibold : .regular))
                .foregroundStyle(Palette.ink2)
            }
        }
    }
}

/// What the next question carries, in the input: a row of chips, each with a way to take it off.
struct AskAttachmentChips: View {
    var attachments: [AskAttachment]
    var remove: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(attachments) { item in
                    HStack(spacing: 0) {
                        AskAttachmentLabel(attachment: item, project: model.projects.first { $0.id == item.projectId })
                            .frame(maxWidth: 200, alignment: .leading)
                        Button { remove(item.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.mute)
                                .frame(width: 30, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("移除"))
                    }
                    .padding(.leading, 6)
                    .padding(.vertical, 6)
                    .background(Palette.track, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("askAttachment-\(item.id)")
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 8)
        .animation(.snappy(duration: 0.25), value: attachments)
    }
}

/// What a sent question carried, above it: a card each, right-aligned like the question; a chart opens to what it
/// showed then.
struct AskAttachedStack: View {
    var attachments: [AskAttachment]
    @Environment(AppModel.self) private var model
    @State private var opened: AskAttachment?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(attachments) { item in
                Button { if item.chart != nil { opened = item } } label: {
                    AskAttachmentLabel(attachment: item, project: model.projects.first { $0.id == item.projectId })
                        .padding(.leading, 6)
                        .padding(.trailing, 12)
                        .padding(.vertical, 6)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: 280, alignment: .trailing)
                .accessibilityIdentifier("askAttached-\(item.id)")
            }
        }
        .sheet(item: $opened) { AskAttachmentSheet(attachment: $0) }
    }
}

/// An attached chart as it was when the question went: drawn from what was attached, not read again.
private struct AskAttachmentSheet: View {
    var attachment: AskAttachment
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let chart = attachment.chart {
                        if chart.kind == .insight {
                            AskInsightView(visual: chart, title: attachment.title, projectId: attachment.projectId)
                        } else {
                            AskChartView(visual: chart, title: attachment.title, source: nil)
                        }
                    }
                    Text("提问时的样子，\(Format.moment(attachment.readAt))")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.mute)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Palette.paper)
            .navigationTitle(attachment.subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The @ on a chart under an answer: attaches it to the next follow-up, and shows a tick while it is attached.
struct AskAttachButton: View {
    var attached: Bool
    var action: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        Button(action: action) {
            Image(systemName: attached ? "checkmark" : "at")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(attached ? Palette.onAccent : Palette.ink2)
                .frame(width: 26, height: 26)
                .background(attached ? accent : .clear, in: Circle())
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(attached)
        .animation(.spring(duration: 0.25, bounce: 0.4), value: attached)
        .accessibilityLabel(attached ? Text("已附上") : Text("追问这张图"))
        .accessibilityIdentifier("askAttachChart")
    }
}

// MARK: The @ list

/// What can go with the next question, behind the input's @: the charts this conversation's answers drew, and per
/// project in scope the numbers on its card and the charts on its dashboards. Picking one attaches it and closes.
struct AskAttachPicker: View {
    /// The projects the question can read.
    var projects: [Project]
    var conversation: AskConversation?
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !answerCharts.isEmpty {
                    Section("这次对话里的图") {
                        ForEach(answerCharts) { item in AskAttachRow(item: item) { pick(item) } }
                    }
                }
                if projects.count == 1, let project = projects.first {
                    AskAttachProjectSections(project: project, pick: pick)
                } else {
                    Section("项目") {
                        ForEach(projects) { project in
                            NavigationLink(value: project.id) {
                                Label { Text(verbatim: project.name) } icon: { ProjectBadge(project: project, size: 24) }
                            }
                            .accessibilityIdentifier("askAttachProject-\(project.name)")
                        }
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let project = projects.first(where: { $0.id == id }) {
                    List { AskAttachProjectSections(project: project, pick: pick) }
                        .navigationTitle(Text(verbatim: project.name))
                }
            }
            .navigationDestination(for: AskAttachBoard.self) { board in
                AskAttachBoardList(board: board, pick: pick)
            }
            .navigationTitle("附上")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// The charts drawn under this conversation's answers, newest first.
    private var answerCharts: [AskAttachment] {
        (conversation?.turns ?? []).reversed().flatMap { turn -> [AskAttachment] in
            let shown = turn.answer?.charts ?? []
            return shown.compactMap { id in
                guard let step = turn.steps.first(where: { $0.id == id }), let visual = step.visual, let project = step.projectId else { return nil }
                return .answerChart(step: step.id, title: step.title, visual: visual, query: step.query, project: project, at: turn.askedAt)
            }
        }
    }

    private func pick(_ item: AskAttachment) {
        ask.attachHere(item, from: .picker)
        dismiss()
    }
}

/// A dashboard to pick a chart from.
struct AskAttachBoard: Hashable {
    var project: UUID
    var ref: DashboardRef
}

/// One thing to attach: ticked and off once attached, off when the question carries all it can.
private struct AskAttachRow: View {
    var item: AskAttachment
    var pick: () -> Void
    @Environment(AskStore.self) private var ask

    var body: some View {
        let attached = ask.attached.contains { $0.id == item.id }
        Button(action: pick) {
            HStack {
                AskAttachmentLabel(attachment: item, project: nil)
                Spacer(minLength: 8)
                if attached { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(attached || ask.attached.count >= AskAttachment.limit)
        .accessibilityIdentifier("askAttachRow-\(item.id)")
    }
}

/// A project's card numbers and its dashboards.
private struct AskAttachProjectSections: View {
    var project: Project
    var pick: (AskAttachment) -> Void
    @Environment(AppModel.self) private var model
    @State private var listed: [DashboardRef]?

    var body: some View {
        let numbers = AskAttachment.cardNumbers(project, model: model)
        if !numbers.isEmpty {
            Section("卡片上的数") {
                ForEach(numbers) { item in AskAttachRow(item: item) { pick(item) } }
            }
        }
        if project.posthog != nil {
            Section("看板") {
                let boards = model.shelf(for: project) ?? listed ?? []
                if boards.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(boards, id: \.id) { ref in
                    NavigationLink(value: AskAttachBoard(project: project.id, ref: ref)) {
                        Label(ref.name, systemImage: "square.grid.2x2")
                    }
                }
            }
            .task {
                // The shelf needs the list until any dashboard was starred.
                guard model.shelf(for: project) == nil else { return }
                listed = (try? await model.listDashboards(project))?.map(\.ref) ?? []
            }
        }
    }
}

/// A dashboard's charts, from what PostHog last computed for them: a chart with no result yet goes with its ids, and
/// the model reads it.
private struct AskAttachBoardList: View {
    var board: AskAttachBoard
    var pick: (AskAttachment) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let project = model.projects.first { $0.id == board.project }
        let run = project.map { model.dashboardRun(for: $0, board.ref) }
        List {
            if let run, let project {
                if run.detail == nil {
                    if let error = run.loadError { ErrorText(text: error) } else { ProgressView().frame(maxWidth: .infinity) }
                }
                ForEach(run.tiles.filter { $0.kind != .text }) { tile in
                    let item = AskAttachment.dashboardChart(tile, name: run.name(of: tile), result: run.results[tile.id], project: project.id)
                    AskAttachRow(item: item) { pick(item) }
                }
            }
        }
        .navigationTitle(Text(verbatim: board.ref.name))
        .task {
            guard let project, let run, run.detail == nil else { return }
            await run.load(project, provider: model.provider)
        }
    }
}
