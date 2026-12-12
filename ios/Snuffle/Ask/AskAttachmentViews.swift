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
            cardNumber(metric, label: metric.title(in: project), text: metric.text(snapshot[metric], currency: project.revenueCurrency), project: project, snapshot: snapshot)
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

    /// What the person chose, expressed in the same calendar as the chart. The value in the chip must not
    /// silently remain on the latest day after they pick a different one.
    var selectionLabel: String? { selectionText(separator: " · ") }

    /// Only distinguish equal titles from different projects. Reuse the workspace's cached labels,
    /// including the disambiguation for projects that share a name. A draft contains at most four items.
    @MainActor
    func projectLabel(among items: [Self], in ask: AskStore) -> String? {
        guard let projectId, items.contains(where: { $0.title == title && $0.projectId != projectId }) else { return nil }
        return ask.memory.scopes.label(for: projectId)
    }

    fileprivate func selectionText(separator: String) -> String? {
        guard let selection else { return nil }
        if let day = selection["retentionDay"]?.int { return AxisText.period(day, "Day") }
        func short(_ label: String) -> String { AxisText.short(label, .dates(interval: "day")) }
        if let date = selection["date"]?.text { return short(date) }
        func period(_ key: String) -> String? {
            guard let from = selection[key + "From"]?.text, let to = selection[key + "To"]?.text else { return nil }
            return from == to ? short(from) : short(from) + "–" + short(to)
        }
        guard let current = period("current"), let range = period("compared") else { return nil }
        let before = selection["dailyAverage"] == .bool(true)
            ? String(localized: "对比 \(range) 的日均值")
            : String(localized: "对比 \(range)")
        return current + separator + before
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

/// What the next question carries, in the input: a chip each, a number with its value and a chart with its bars, each
/// with a way to take it off.
struct AskAttachmentChips: View {
    var attachments: [AskAttachment]
    var remove: (String) -> Void
    @Environment(AskStore.self) private var ask
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model

    /// A pair of charts can share one date. The input shows one condition for it. Removing it keeps both charts.
    private var selections: [AskAttachment] {
        var picked = Set<JSONValue>()
        return attachments.filter { item in
            guard let selection = item.selectionCondition else { return false }
            return picked.insert(selection).inserted
        }
    }

    /// A direct comparison already names both projects. Spend the space of the two icons on
    /// keeping both values visible, and let unusually large numbers scroll at their natural size.
    private var comparing: Bool {
        attachments.count == 2 && attachments.allSatisfy { $0.kind == .cardNumber }
            && attachments[0].title == attachments[1].title && attachments[0].projectId != attachments[1].projectId
    }

    private func filter(_ item: AskAttachment, label: String) -> some View {
        Button { ask.clearSelection(for: item.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").font(.metaIcon)
                Text(verbatim: label).lineLimit(2).multilineTextAlignment(.leading)
                Image(systemName: "xmark").font(.metaIcon)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: Corner.inset, style: .continuous))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityHint(Text("移除"))
        .accessibilityIdentifier("askRemoveSelection")
    }

    var body: some View {
        let pair = comparing
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(selections) { item in
                    if let label = item.selectionText(separator: "\n") { filter(item, label: label) }
                }
                ForEach(attachments) { item in
                    let thumb = item.thumb(in: model)
                    let projectLabel = item.projectLabel(among: attachments, in: ask)
                    let spoken = projectLabel.map { $0 + " · " + item.title } ?? item.title
                    HStack(spacing: pair ? 3 : 7) {
                        if !pair {
                            if item.kind == .cardNumber, let project = model.projects.first(where: { $0.id == item.projectId }) {
                                ProjectBadge(project: project, size: 16)
                            } else {
                                AskThumbMark(attachment: item, thumb: thumb)
                            }
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            if let projectLabel {
                                Text(verbatim: projectLabel)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Palette.ink2)
                                    .truncationMode(.middle)
                                    .accessibilityIdentifier("askAttachmentProject-\(item.id)")
                            }
                            Text(verbatim: item.title)
                                .font(.system(size: pair ? 12 : 13, weight: .semibold))
                                .foregroundStyle(Palette.ink)
                        }
                        .lineLimit(1)
                        .allowsTightening(pair)
                        .minimumScaleFactor(pair ? 0.8 : 1)
                        .frame(maxWidth: pair ? 74 : nil, alignment: .leading)
                        if let value = thumb?.value {
                            Text(verbatim: value).font(Typeface.number(pair ? 18 : 20)).foregroundStyle(Palette.ink).lineLimit(1)
                                .minimumScaleFactor(0.75).layoutPriority(1).accessibilityIdentifier("askAttachmentValue")
                        }
                        Button { remove(item.id) } label: {
                            Image(systemName: "xmark").font(.metaIcon).foregroundStyle(Palette.mute)
                                .frame(width: 28, height: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(projectLabel == nil ? Text("移除") : Text("移除 \(spoken)"))
                    }
                    .frame(maxWidth: pair ? nil : 230, alignment: .leading)
                    .padding(.leading, pair ? 8 : 9)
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
                SourceLine(title: attachment.title, caption: attachment.selectionLabel, project: project)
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
        } else if let thumb = attachment.thumb(in: model) {
            VStack(alignment: .leading, spacing: 6) {
                if let value = thumb.value {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: value).font(Typeface.number(30)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                        if let note = thumb.note {
                            Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                        }
                    }
                } else if let note = thumb.note {
                    Text(verbatim: note).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2).lineLimit(1)
                }
                if let figure = thumb.figure {
                    if case .table(_, let rows) = figure, !rows.isEmpty {
                        AskThumbTablePreview(rows: rows)
                    } else {
                        AskThumbFigure(figure: figure).frame(height: 34)
                    }
                }
            }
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

/// An attached chart drawn large from what was attached, not read again: in the question it went with, and held down
/// in the picker.
struct AskAttachmentPreview: View {
    var attachment: AskAttachment
    @State private var browsing: AskChartSelection?

    /// A grouped projection can show two columns even when its underlying chart draws the total.
    /// In that case keep the selected row together above the original chart.
    private var chosenSeries: String? {
        guard let label = attachment.selectionLabel, let items = attachment.selection?["series"]?.items else { return nil }
        let currency = attachment.selection?["currency"]?.text
        let readings = items.prefix(2).compactMap { item -> String? in
            guard let name = item["name"]?.text, let number = item["value"]?.double else { return nil }
            let value = currency.map { Format.money(number, currency: $0) } ?? Format.decimal(number)
            return name + " " + value
        }
        return ([label] + readings).joined(separator: " · ")
    }

    var body: some View {
        if let chart = attachment.selectedChart {
            let grouped = chosenSeries
            if let grouped {
                Text(verbatim: grouped).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
            }
            if chart.kind == .insight {
                AskInsightView(visual: chart, title: attachment.title, projectId: attachment.projectId)
            } else {
                let original = AskChartSelection(day: attachment.selection?["retentionDay"]?.int,
                                                 date: grouped == nil ? attachment.selection?["date"]?.text : nil)
                AskChartView(visual: chart, title: attachment.title, source: nil,
                             snapshot: browsing ?? original, onSelection: { browsing = $0 })
            }
        }
    }
}

/// An attached chart as it was when the question went.
private struct AskAttachmentSheet: View {
    var attachment: AskAttachment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.adaptive) private var adaptive
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    AskAttachmentPreview(attachment: attachment)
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
        .presentationDetents(adaptive.isShortHeight || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .disableVerticalToolbarIfAvailable()
    }
}

/// The bubble button on a chart under an answer: attaches it to the next follow-up, and shows a tick while it is
/// attached.
struct AskAttachButton: View {
    var attached: Bool
    var action: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        Button(action: action) {
            Group {
                if attached {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.onAccent)
                } else {
                    AskIcon(size: 16)
                        .foregroundStyle(Palette.ink)
                }
            }
            .frame(width: 30, height: 30)
            .background(attached ? accent : Palette.pill, in: Circle())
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
