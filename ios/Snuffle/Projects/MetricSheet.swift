import SnuffleKit
import SwiftUI

/// What one number is and how it is counted: in a sentence, then 问问讲讲 (问问 explains it, once per counting) and 让问问改
/// (问问 changes the counting, with the person's go-ahead). The parts, the check against the dashboard, the HogQL and
/// the counting editor wait under 细节 for whoever wants them. Opened by tapping a number on a project's board.
struct MetricSheet: View {
    var project: Project
    var metric: Metric
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var numbers: [DashboardNumber]?
    @State private var showingSQL = false
    @State private var showingDetail = false
    @State private var editingCounting = false
    @State private var copiedSQL = false

    private var snapshot: ProjectSnapshot? { model.snapshot(project.id) }
    private var settings: MetricSettings { project.metrics }
    private var isPeople: Bool { metric.isScoped || metric == .newUsers || metric == .newWeek }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: project.name).font(.system(size: 13)).foregroundStyle(Palette.ink2)
                        Text(verbatim: metric.title(in: project)).font(Typeface.title(26)).foregroundStyle(Palette.ink)
                    }
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                }
                number
                card(String(localized: "一句话")) {
                    Text(verbatim: sentence)
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                askButtons
                if isPeople && project.posthog != nil {
                    check
                    detail
                }
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $editingCounting) { CountingEditor(project: project) }
        .task(id: project.metrics) {
            guard isPeople, project.metrics.dashboard != nil else { return }
            numbers = await model.dashboardNumbers(for: project)
        }
    }

    // MARK: 问问

    /// The number as it is now, to take to 问问.
    private var attachment: AskAttachment? {
        guard let snapshot, !model.isLocked(project) else { return nil }
        return .cardNumber(metric, label: metric.title(in: project), text: metric.text(snapshot[metric], currency: project.revenueCurrency), project: project, snapshot: snapshot)
    }

    /// 让问问改 is for the counting Snuffle keeps for PostHog's people; the demo changes nothing.
    private var changeable: Bool { metric.followsCounting && project.posthog != nil && !model.settings.demoMode }

    @ViewBuilder
    private var askButtons: some View {
        if let attachment {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                    ask.explain(attachment, counting: project.metrics.inEffect)
                } label: {
                    HStack(spacing: 7) {
                        AskIcon(size: 18)
                        Text("问问讲讲")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("metricSheetExplain")
                if changeable {
                    Button {
                        dismiss()
                        ask.attach(attachment, suggestions: AskWays.counting, from: .metricSheet)
                    } label: {
                        Label("让问问改", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: false))
                    .accessibilityIdentifier("metricSheetChange")
                }
            }
        }
    }

    /// How it is counted part by part, the check against the dashboard, the HogQL and the counting editor, folded.
    private var detail: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                model.feedback.select()
                withAnimation(.snappy) { showingDetail.toggle() }
            } label: {
                HStack {
                    Text("细节").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                    Text(verbatim: detailLine).font(.system(size: 13)).foregroundStyle(Palette.ink2).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.metaIcon)
                        .foregroundStyle(Palette.ink2)
                        .rotationEffect(.degrees(showingDetail ? 180 : 0))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(TactilePressStyle(scale: 0.98))
            .accessibilityIdentifier("metricSheetDetail")
            if showingDetail {
                rules
                sql
                if !model.settings.demoMode {
                    Button("口径编辑器") { editingCounting = true }
                        .buttonStyle(PrimaryButtonStyle(filled: false))
                        .accessibilityIdentifier("metricSheetCounting")
                }
            }
        }
    }

    /// What 细节 holds, in a line beside it.
    private var detailLine: String {
        [String(localized: "怎么算"), settings.dashboard == nil ? nil : String(localized: "对看板"), "HogQL", model.settings.demoMode ? nil : String(localized: "编辑器")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Pieces

    private var number: some View {
        let reference = metric.reference(in: snapshot)
        let text = metric.text(snapshot?[metric], currency: project.revenueCurrency)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Odometer(text: text, size: NumberSize.fit(text, base: 64))
            if let reference {
                VStack(alignment: .leading, spacing: 2) {
                    Text(reference.text).font(.system(size: 15, weight: .bold)).foregroundStyle(reference.tone.color)
                    if metric.reference == .previousPeriod, let before = snapshot?.previous[metric] {
                        Text(metric.isChart ? "上一期是 \(metric.format(before))" : "上一个 7 天是 \(Format.number(Int(before)))")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink2)
                    }
                }
            }
        }
    }

    /// The explanation, then the window it covers on a line of its own.
    private var sentence: String {
        [metric.explanation(in: project), window, thresholdNote].compactMap { $0 }.joined(separator: "\n")
    }

    /// What Google Play does about an Android vital past its threshold.
    private var thresholdNote: String? {
        metric.threshold.map { String(localized: "超过 \(Format.rate($0)) 时，Google Play 可能减少推荐，并在商店页提醒用户") }
    }

    /// The days the number covers, in the project's zone: "11/20 到 11/26，今天还没过完，按 UTC 分天".
    private var window: String? {
        let clock = ProjectClock(now: .now, timeZoneIdentifier: project.posthog?.timeZone)
        let zone = clock.timeZone
        let today = Format.day(clock.todayStart, in: zone)
        let days: Int? = switch metric {
        case .activeToday, .newUsers, .pageviews: 1
        case .activeWeek, .newWeek: 7
        case .activeMonth: 30
        default: nil
        }
        guard let days else { return nil }
        var parts = [days == 1
            ? String(localized: "\(today) 零点到现在")
            : String(localized: "\(Format.day(clock.historyStart(days: days), in: zone)) 到 \(today)，今天还没过完")]
        if let label = project.dayZoneLabel { parts.append(String(localized: "按 \(label) 分天")) }
        return parts.joined(separator: " · ")
    }

    /// The users' surfaces, when some surfaces are not users': "网页、浏览器插件和 iOS App".
    private var usersLine: String? {
        guard project.posthog != nil, let surfaces = project.metrics.surfaces, surfaces.contains(where: { !$0.counted }) else { return nil }
        return surfaces.counted.map(\.title).formatted(.list(type: .and))
    }

    private var rules: some View {
        card(String(localized: "怎么算")) {
            VStack(alignment: .leading, spacing: 0) {
                rule(String(localized: "数什么"), value: countedEvent, mono: true)
                RowDivider()
                HStack(alignment: .top, spacing: 12) {
                    Text("只算").font(.system(size: 13)).foregroundStyle(Palette.ink2).frame(width: 60, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        let surfaces = metric.isScoped ? usersLine : nil
                        if settings.conditions.isEmpty && surfaces == nil {
                            Text("这个项目的全部事件").font(.system(size: 14)).foregroundStyle(Palette.ink)
                        }
                        ForEach(settings.conditions, id: \.self) { condition in
                            Text(verbatim: condition)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Palette.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 6))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let surfaces {
                            Text("来自\(surfaces)").font(.system(size: 13)).foregroundStyle(Palette.ink)
                        }
                    }
                }
                .padding(.vertical, 10)
                RowDivider()
                rule(String(localized: "一个是"), value: settings.unit == .install ? String(localized: "一次安装（distinct_id）") : String(localized: "一个人（PostHog 的人）"))
                if metric == .totalUsers {
                    RowDivider()
                    rule(String(localized: "从哪天起"), value: settings.since.map { Format.day($0, in: project.zone) } ?? String(localized: "全部历史"))
                }
            }
        }
    }

    /// The event the number counts: new users' own event, the activity event, or any.
    private var countedEvent: String {
        if metric == .newUsers || metric == .newWeek, case .event(let name) = settings.newUsers { return name }
        return settings.activityEvent ?? String(localized: "任何事件")
    }

    private func rule(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: label).font(.system(size: 13)).foregroundStyle(Palette.ink2).frame(width: 60, alignment: .leading)
            Text(verbatim: value)
                .font(mono ? .system(size: 14, weight: .semibold, design: .monospaced) : .system(size: 14))
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var check: some View {
        if let dashboard = settings.dashboard {
            let match = DashboardNumber.match(snapshot?[metric], in: numbers ?? [])
            HStack(alignment: .top, spacing: 12) {
                if numbers == nil {
                    ProgressView().controlSize(.small)
                    Text("正在和看板「\(dashboard.name)」对数…").font(.system(size: 14)).foregroundStyle(Palette.ink2)
                } else if let match {
                    Image(systemName: match.exact ? "checkmark.circle.fill" : "equal.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.up)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(match.exact ? "和你的看板一致 · \(Format.number(Int(match.number.value)))" : "和你的看板差不多 · 看板是 \(Format.number(Int(match.number.value)))")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.ink)
                        Text("对照的是「\(match.number.chart)」。两边隔几秒读，正在涨的数可能差一两个。")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Image(systemName: "questionmark.circle").font(.system(size: 22)).foregroundStyle(Palette.ink2)
                    Text("看板「\(dashboard.name)」里没有单独显示这个数，没法直接对照。条件是照着看板读的。")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(match != nil ? Palette.upSoft : Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else if changeable, let attachment {
            Button {
                dismiss()
                ask.ask(String(localized: "和 PostHog 看板对上"), about: attachment, from: .metricSheet)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2").font(.rowIcon).foregroundStyle(Palette.ink)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("想和 PostHog 看板对上？").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                        Text("问问会找到对应的看板，照它的条件算，改之前给你看前后的数。").font(.system(size: 13)).foregroundStyle(Palette.ink2)
                    }
                    Spacer()
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                }
                .padding(16)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var sql: some View {
        DisclosureGroup(isExpanded: $showingSQL) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: hogql)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    UIPasteboard.general.string = hogql
                    model.feedback.success()
                    copiedSQL = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedSQL = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedSQL ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace))
                        Text("拷贝")
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .frame(minHeight: 44)
                }
                .buttonStyle(TactilePressStyle(scale: 0.94))
            }
            .padding(.top, 8)
        } label: {
            Text("看 HogQL").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
        }
        .tint(Palette.ink)
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// The query Snuffle runs for this number, as it runs it now.
    private var hogql: String {
        let clock = ProjectClock(now: .now, timeZoneIdentifier: project.posthog?.timeZone)
        let scope = PeopleScope(settings)
        switch metric {
        case .activeWeek: return PostHogQueries.peopleDays(scope, clock: clock)
        case .activeMonth: return PostHogQueries.month(scope, clock: clock)
        case .totalUsers: return PostHogQueries.tally(before: clock.todayStart, scope) + "\n\n" + PostHogQueries.firstSeen(scope, clock: clock)
        case .newUsers, .newWeek:
            if settings.newUsers == .firstSeen { return PostHogQueries.firstSeen(scope, clock: clock) }
            return PostHogQueries.counts(settings: settings, events: [], week: metric == .newWeek, clock: clock)?.sql ?? ""
        default: return PostHogQueries.peopleToday(scope, clock: clock)
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
