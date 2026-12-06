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

    /// The card's last 14 days of active people, and each surface's when the card has a row per surface; nil before
    /// a refresh read them.
    @MainActor
    static func activeDays(_ project: Project, snapshot: ProjectSnapshot) -> AskAttachment? {
        let daily = snapshot.dailyActive
        guard daily.count >= 3 else { return nil }
        let zone = project.zone
        let today = ProjectClock(now: snapshot.fetchedAt, timeZoneIdentifier: project.posthog?.timeZone).todayStart
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let days = daily.indices.map { index in
            day(calendar.date(byAdding: .day, value: index - (daily.count - 1), to: today) ?? today, in: zone)
        }
        var extra: [String: JSONValue] = [:]
        let rows = project.surfaceRows(in: snapshot)
        if !rows.isEmpty {
            let read = snapshot.surfaces.filter { $0.system.isEmpty }
            extra["bySurface"] = .object(Dictionary(rows.compactMap { surface in
                read.first { $0.id == surface.id }.map { (surface.title, JSONValue.array($0.daily.map { .number(Double($0)) })) }
            }, uniquingKeysWith: { first, _ in first }))
            extra["note"] = "A person can use several surfaces, so the surfaces' days do not add up to the total."
        }
        return .pageDays(
            id: "home-active-\(AskContext.id(project))", title: String(localized: "近 14 天活跃"),
            about: "People active each of the last 14 days on the project's Overview card (active_today day by day), counted the project's way (call counting for how).",
            days: days, parts: [("active", daily.map(Double.init))], extra: extra, project: project.id, readAt: snapshot.fetchedAt
        )
    }

    /// The line under its title: the value a number had, the dashboard a chart is on, or that an answer drew it.
    var subtitle: String {
        switch kind {
        case .cardNumber: number?.text ?? ""
        case .dashboardChart: dashboard?.name ?? String(localized: "PostHog 图表")
        case .answerChart: String(localized: "回答里的图")
        case .screenChart: String(localized: "Snuffle 里的图")
        case .record: record?.kind == .review ? String(localized: "评论") : String(localized: "订单")
        }
    }
}

/// Days or steps as a row of thin bars, the highest in the accent: how a chart is told apart in a chip or in the
/// question it went with.
struct AskSparkBars: View {
    var values: [Double]
    var height: CGFloat
    /// Bars of this width; nil spreads them across the width given.
    var barWidth: CGFloat?
    @Environment(\.accent) private var accent

    var body: some View {
        let shown = values.map { max(0, $0) }
        let top = shown.max() ?? 0
        let peak = shown.indices.max { shown[$0] < shown[$1] }
        HStack(alignment: .bottom, spacing: barWidth == nil ? 3 : 1.5) {
            ForEach(shown.indices, id: \.self) { index in
                UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5, style: .continuous)
                    .fill(index == peak ? accent : Palette.ink.opacity(0.26))
                    .frame(width: barWidth, height: max(2, top > 0 ? height * shown[index] / top : 2))
                    .frame(maxWidth: barWidth == nil ? .infinity : nil)
            }
        }
        .frame(height: height, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// What an attachment is recognised by in a list or a chip: a chart's bars, a number's or a record's glyph.
struct AskAttachmentGlyph: View {
    var attachment: AskAttachment

    var body: some View {
        let spark = attachment.spark
        Group {
            if attachment.kind != .cardNumber, attachment.kind != .record, spark.count > 1 {
                AskSparkBars(values: Array(spark.suffix(12)), height: 16, barWidth: 2.5)
            } else {
                Image(systemName: glyph).font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink2)
            }
        }
        .frame(minWidth: 18, minHeight: 18)
        .accessibilityHidden(true)
    }

    private var glyph: String {
        switch attachment.record?.kind {
        case .review: "star.fill"
        case .order: "bag"
        case nil: attachment.kind == .cardNumber ? "number" : "chart.bar"
        }
    }
}

/// An attachment as a line in the @ list: its glyph, its title and the line under it.
struct AskAttachmentLabel: View {
    var attachment: AskAttachment

    var body: some View {
        HStack(spacing: 10) {
            AskAttachmentGlyph(attachment: attachment).frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: attachment.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(verbatim: attachment.subtitle)
                    .font(attachment.kind == .cardNumber ? Typeface.number(15) : .system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
        }
    }
}

/// What the next question carries, in the input: a chip each, a number with its value and a chart with its bars, each
/// with a way to take it off.
struct AskAttachmentChips: View {
    var attachments: [AskAttachment]
    var remove: (String) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(attachments) { item in
                    HStack(spacing: 7) {
                        if item.kind == .cardNumber, let project = model.projects.first(where: { $0.id == item.projectId }) {
                            ProjectBadge(project: project, size: 16)
                        } else {
                            AskAttachmentGlyph(attachment: item)
                        }
                        Text(verbatim: item.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if let number = item.number {
                            Text(verbatim: number.text).font(Typeface.number(20)).foregroundStyle(Palette.ink).lineLimit(1).fixedSize()
                        }
                        Button { remove(item.id) } label: {
                            Image(systemName: "xmark").font(.metaIcon).foregroundStyle(Palette.mute)
                                .frame(width: 28, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("移除"))
                    }
                    .frame(maxWidth: 230, alignment: .leading)
                    .padding(.leading, 9)
                    .frame(minHeight: 40)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: Corner.inset, style: .continuous))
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

/// What a sent question carried, inside its bubble above the words: a card each, a number at its size with how it
/// moved, a chart with its bars, a review with its stars and words. A chart opens to what it showed then.
struct AskAttachedCard: View {
    var attachment: AskAttachment
    @Environment(AppModel.self) private var model
    @State private var opened: AskAttachment?

    var body: some View {
        Button { if attachment.chart != nil { opened = attachment } } label: {
            VStack(alignment: .leading, spacing: 6) {
                kicker
                content
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("askAttached-\(attachment.id)")
        .sheet(item: $opened) { AskAttachmentSheet(attachment: $0) }
    }

    private var project: Project? { model.projects.first { $0.id == attachment.projectId } }

    @ViewBuilder
    private var kicker: some View {
        if attachment.record?.kind == .review {
            HStack(spacing: 6) {
                Stars(rating: Int(attachment.values?["stars"]?.double ?? 0))
                Spacer(minLength: 6)
                Text(verbatim: [store, day].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
        } else {
            switch attachment.kind {
            case .cardNumber, .record:
                SourceLine(title: [project?.name, attachment.title].compactMap { $0 }.joined(separator: " · "), project: project)
            case .dashboardChart:
                SourceLine(title: attachment.title, caption: attachment.dashboard?.name, platform: .posthog)
            case .answerChart, .screenChart:
                SourceLine(title: attachment.title, project: project)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let number = attachment.number {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: number.text).font(Typeface.number(30)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                if let reference = Metric(id: number.metric)?.reference(now: number.value, before: number.previous, compact: true) {
                    Text(reference.text).font(.system(size: 12, weight: .heavy)).foregroundStyle(reference.tone.color).lineLimit(1)
                }
            }
        } else if attachment.record?.kind == .review, let text = attachment.values?["text"]?.string, !text.isEmpty {
            Text(verbatim: text).font(.system(size: 14)).foregroundStyle(Palette.ink).lineLimit(3)
        } else if attachment.record?.kind == .order, let amount = attachment.values?["amount"]?.double {
            let currency = attachment.values?["currency"]?.string
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: currency.map { Format.money(amount, currency: $0) } ?? Format.money(amount))
                    .font(Typeface.number(30)).foregroundStyle(amount < 0 ? Palette.bad : Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                if let product = attachment.values?["product"]?.string {
                    Text(verbatim: product).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
            }
        } else if attachment.spark.count > 1 {
            AskSparkBars(values: Array(attachment.spark.suffix(30)), height: 40)
        }
    }

    /// The store a review is from.
    private var store: String? { attachment.values?["store"]?.string.flatMap(ConnectorID.init(rawValue:))?.displayName }

    /// The day it was written, as the app writes days.
    private var day: String? {
        guard let text = attachment.values?["date"]?.string, let date = try? Date(text + "T12:00:00Z", strategy: .iso8601) else { return nil }
        return Format.date(date)
    }

    private struct Stars: View {
        var rating: Int

        var body: some View {
            HStack(spacing: 1.5) {
                ForEach(1...5, id: \.self) { star in
                    Image(systemName: "star.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(star <= rating ? Palette.ink : Palette.faint)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(rating) 星"))
        }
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
                .font(.rowIcon)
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
                AskAttachmentLabel(attachment: item)
                Spacer(minLength: 8)
                if attached { Image(systemName: "checkmark").font(.metaIcon).foregroundStyle(Palette.ink) }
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
