import SnuffleKit
import SwiftUI

/// 收入: the money of the chosen days (today, 7 or 30, or a day picked on the chart) across the projects that take
/// revenue, the orders behind it, where it came from and RevenueCat's subscriptions. The totals come with the refresh;
/// the rest (`RevenueDetail`) is read while the tab is in front. A refresh is revealed here too: the total rolls with
/// its "+$", each project's row lifts as it lands, and the orders it brought are marked.
struct MoneyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageShown) private var shown
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive
    @AppStorage(RevenuePeriod.storageKey) private var period: RevenuePeriod = .month
    /// A day picked on the chart (0 is today): it stands in for the period until cleared.
    @State private var day: Int?
    /// Live preview day while dragging horizontally across the bars; commits to `day` on release.
    @State private var scrubDay: Int?
    /// The project picked above the card; nil is every project.
    @State private var picked: UUID?
    @State private var split: RevenueDetail.Split = .country
    @State private var allOrders = false
    @State private var opened: MoneyPage.OrderGroup.Row?
    /// The project picked on the empty state when the workspace holds more than one.
    @State private var emptyTarget: UUID?
    @State private var connecting: DirectConnectRequest?
    @State private var editingRevenue: Project?

    /// Orders listed before "再看 N 笔".
    private static let ordersShown = 8

    /// Reloads revenue details whenever the tab comes forward, a refresh finishes, or a project enables/changes a
    /// revenue source right from this tab.
    private struct RevenueLoadKey: Equatable {
        struct Source: Equatable {
            var detail: RevenueDetailSource
            var fetchedAt: Date?
        }

        var lastRefresh: Date?
        var sources: [Source]
    }

    private var revenueLoadKey: RevenueLoadKey {
        RevenueLoadKey(
            lastRefresh: model.lastRefresh,
            sources: model.moneyProjects.map {
                RevenueLoadKey.Source(detail: RevenueDetailSource($0), fetchedAt: model.snapshot($0.id)?.fetchedAt)
            }
        )
    }

    var body: some View {
        let page = MoneyPage(model: model, period: period, day: day, picked: picked)
        let target = EmptyTabTarget.resolve(picked: emptyTarget, recent: model.recentProjectId, in: model.projects)
        NavigationStack {
            Group {
                if adaptive.usesDualPane, !page.earning.isEmpty {
                    HStack(spacing: 0) {
                        ScrollView {
                            VStack(spacing: 12) {
                                ScreenTitle(title: String(localized: "收入")) {
                                    if !page.capable.isEmpty { RevenueSourcePill(project: page.sourceProject) }
                                }
                                if page.earning.count > 1 {
                                    ProjectPicker(projects: page.earning, picked: page.scope, identifier: "moneyScope", includesAll: page.canCombine) { id in
                                        picked = id
                                        scrubDay = nil
                                        allOrders = false
                                    }
                                }
                                hero(page)
                                breakdown(page)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, adaptive.paneTopPadding)
                            .padding(.bottom, 24)
                        }
                        .scrollIndicators(.hidden)
                        .modifier(YieldNudgeOnScroll())
                        .pullToRefresh { model.pull() }
                        .frame(width: adaptive.leadingPaneWidth)

                        PaneDivider()

                        ScrollView {
                            VStack(spacing: 12) {
                                if !page.byMonth { orders(page) }
                                subscriptions(page)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, adaptive.paneTopPadding)
                            .padding(.bottom, 24)
                        }
                        .scrollIndicators(.hidden)
                        .modifier(YieldNudgeOnScroll())
                        .pullToRefresh { model.pull() }
                        .frame(maxWidth: .infinity)
                    }
                    .background(Palette.paper)
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ScreenTitle(title: String(localized: "收入")) {
                                if !page.earning.isEmpty, !page.capable.isEmpty { RevenueSourcePill(project: page.sourceProject) }
                            }
                            if page.earning.count > 1 {
                                ProjectPicker(projects: page.earning, picked: page.scope, identifier: "moneyScope", includesAll: page.canCombine) { id in
                                    picked = id
                                    scrubDay = nil
                                    allOrders = false
                                }
                            }
                            if page.earning.isEmpty {
                                MoneyEmptyView(
                                    projects: model.projects,
                                    target: target,
                                    pick: { emptyTarget = $0 },
                                    enable: enableRevenue,
                                    connect: connectRevenue
                                )
                                .readableWidth(560, active: adaptive.isRegularWidth)
                            } else {
                                hero(page)
                                if !page.byMonth { orders(page) }
                                breakdown(page)
                                subscriptions(page)
                            }
                            if page.earning.isEmpty {
                                subscriptions(page)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, adaptive.paneTopPadding)
                        .padding(.bottom, 24)
                    }
                    .scrollIndicators(.hidden)
                    .modifier(YieldNudgeOnScroll())
                    .clearsTabBar()
                    .background(Palette.paper)
                    .pullToRefresh { model.pull() }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            // The detail costs several reads per project: only while the tab is in front, and again after a refresh or source change.
            .task(id: shown ? revenueLoadKey : nil) {
                guard shown else { return }
                await model.readRevenueDetails()
            }
            // Months cost four chart reads per project: only once 12 个月 or 全部 is shown.
            .task(id: shown && period.byMonth ? revenueLoadKey : nil) {
                guard shown, period.byMonth else { return }
                await model.readRevenueMonths()
            }
            .onChange(of: shown) { _, visible in
                if !visible { scrubDay = nil }
            }
            .sheet(item: $opened) { row in OrderSheet(project: row.project, order: row.order) }
            .sheet(item: $connecting) { request in DirectConnectModal(request: request) }
            .sheet(item: $editingRevenue) { project in
                NavigationStack { RevenueSourceSheet(project: project) }
            }
        }
    }

    /// One-tap switch for an already-connected source (PostHog detected/default purchase event, or RevenueCat/Stripe
    /// whose counting was turned off): saves immediately and loads the tab's live data without a sheet.
    private func enableRevenue(in project: Project, to source: MetricSettings.Revenue) {
        guard !model.settings.demoMode else { return }
        var edited = project
        edited.metrics.revenue = source
        edited.revenueChecked = true
        withAnimation(.snappy) {
            model.saveEdits(edited, from: project, source: .manual)
        }
        Task { await model.readRevenueDetails() }
    }

    private func connectRevenue(_ platform: ConnectorID, to project: Project?) {
        guard !model.settings.demoMode else { return }
        Analytics.addProjectOpened(.money)
        connecting = DirectConnectRequest(project: project, platform: platform, enablePostHogRevenue: platform == .posthog)
    }

    // MARK: The card

    private func hero(_ page: MoneyPage) -> some View {
        let currency = page.currency ?? "USD"
        let scrubbing = scrubDay != nil
        let preview = scrubDay.map { page.daySummary($0) }
        let restingText = period.revenue.text(page.total, currency: currency)
        let restingFitted = NumberSize.fit(restingText, base: 64)
        let restingSize = page.rise == nil ? restingFitted : min(restingFitted, 52)
        let displayText = preview.map { period.revenue.text($0.revenue, currency: currency) } ?? restingText
        let displaySize = scrubbing ? min(NumberSize.fit(displayText, base: 64), restingSize) : restingSize
        return VStack(alignment: .leading, spacing: 14) {
            ChoiceBar(options: RevenuePeriod.allCases.map { (Optional($0), $0.label) }, selection: Binding {
                day == nil ? period : nil
            } set: { choice in
                guard let choice else { return }
                period = choice
                day = nil
                scrubDay = nil
                allOrders = false
            })
            .accessibilityIdentifier("revenuePeriod")
            if let day {
                dayChip(page.label(scrubDay ?? day))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 6) {
                total(page, text: displayText, size: displaySize, lockedHeight: scrubbing ? restingSize : nil, animated: !scrubbing)
                summary(page)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(scrubbing ? 0 : 1)
                    .overlay(alignment: .topLeading) {
                        if let scrubDay, let preview {
                            scrubSummary(label: page.label(scrubDay), sum: preview, currency: currency, showsDate: day == nil)
                        }
                    }
            }
            .marksSeen(.money(page.scope), marked: page.marked != nil)
            // Months have no order list to say they are loading or failed: say it here.
            if page.byMonth, !page.complete {
                Group {
                    if let failure = page.failure {
                        Text(verbatim: failure).foregroundStyle(Palette.bad)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("moneyMonthsState")
            }
            RevenueBars(
                days: page.bars, currency: currency, label: page.label,
                range: scrubDay.map { $0..<($0 + 1) } ?? page.range,
                picked: scrubDay ?? day,
                scrubbing: scrubbing,
                hot: !scrubbing && page.rise != nil && page.range.contains(0),
                canScrub: page.complete,
                pick: { picked in
                    withAnimation(.snappy(duration: 0.22)) {
                        scrubDay = nil
                        day = picked == day ? nil : picked
                        allOrders = false
                    }
                },
                onScrub: scrub,
                onScrubEnd: endScrub
            )
            if page.shown.count > 1 {
                RowDivider()
                projectRows(page)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contextMenu {
            if page.complete {
                AskThisButton(title: "问问这张图", item: { page.attachment(period: period, picked: day) }, suggestions: {
                    [String(localized: "收入为什么变了？"), String(localized: "钱主要从哪来？"), String(localized: "和上个月比怎么样？")]
                })
            }
        }
    }

    private func scrub(_ index: Int) {
        guard scrubDay != index else { return }
        scrubDay = index
        model.feedback.select()
    }

    private func endScrub(commit: Bool) {
        guard let landed = scrubDay else { return }
        if commit, landed != day {
            withAnimation(.snappy(duration: 0.22)) {
                day = landed
                scrubDay = nil
                allOrders = false
            }
        } else {
            scrubDay = nil
        }
    }

    private func dayChip(_ label: String) -> some View {
        Button {
            model.feedback.select()
            withAnimation(.snappy(duration: 0.22)) {
                self.day = nil
                self.scrubDay = nil
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: label)
                Image(systemName: "xmark").font(.metaIcon)
            }
            .font(.system(size: 13, weight: .heavy))
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(accent, in: Capsule())
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .padding(.vertical, -5)
        }
        .buttonStyle(TactilePressStyle(scale: 0.94))
        .accessibilityHint(Text("取消选中这一天"))
        .accessibilityIdentifier("moneyDayChip")
    }

    private func total(_ page: MoneyPage, text: String, size: CGFloat, lockedHeight: CGFloat?, animated: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Odometer(text: text, size: size, animated: animated)
            DeltaChip(text: page.rise.map { period.revenue.delta($0, currency: page.currency ?? "USD") }, visible: page.rise != nil, size: 15)
                .opacity(lockedHeight == nil ? 1 : 0)
        }
        .frame(height: lockedHeight, alignment: .leading)
    }

    /// Live single-line readout shown in place of the period summary while scrubbing, keeping the chart fixed under the finger.
    private func scrubSummary(label: String, sum: RevenueDetail.Day, currency: String, showsDate: Bool) -> some View {
        HStack(spacing: 6) {
            if showsDate {
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(accent, in: Capsule())
                    .fixedSize()
            }
            summaryText(orders: sum.orders, refunds: sum.refunds, proceeds: sum.proceeds, before: nil, currency: currency)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// "6 笔 · 退款 1 笔 · 到手 $62.66 · 前 7 天 $6.27 ▲": each part only when it is known.
    private func summary(_ page: MoneyPage) -> Text {
        summaryText(
            orders: page.orders,
            refunds: page.sum.refunds,
            proceeds: page.complete ? page.sum.proceeds : nil,
            before: page.before,
            currency: page.currency ?? "USD"
        )
    }

    private func summaryText(
        orders count: Int?,
        refunds: Int,
        proceeds: Double?,
        before: (amount: Double, up: Bool?)?,
        currency: String
    ) -> Text {
        var parts: [Text] = []
        if let count, count > 0 { parts.append(Text("\(count) 笔", comment: "Number of sales, after the revenue amount.")) }
        if refunds > 0 { parts.append(Text("退款 \(refunds) 笔")) }
        if count == 0, refunds == 0 { parts.append(Text("没有订单")) }
        if let proceeds, (count ?? 0) > 0 || refunds > 0 {
            parts.append(Text("到手 \(Format.money(proceeds, currency: currency))"))
        }
        if let before {
            let label = period.before(Format.money(before.amount, currency: currency))
            if let up = before.up {
                parts.append(label + Text(verbatim: up ? " ▲" : " ▼").fontWeight(.heavy).foregroundStyle(up ? Palette.up : Palette.bad))
            } else {
                parts.append(label)
            }
        }
        guard let first = parts.first else { return Text(verbatim: "") }
        return parts.dropFirst().reduce(first) { $0 + Text(verbatim: " · ") + $1 }
    }

    /// Each project's share of the days, lifting as its refresh lands; a tap narrows the page to it.
    private func projectRows(_ page: MoneyPage) -> some View {
        let values = page.shown.map { ($0, page.revenue(of: $0)) }
        let peak = max(0.01, values.map { $0.1 ?? 0 }.max() ?? 0)
        return VStack(spacing: 4) {
            ForEach(values, id: \.0.id) { project, revenue in
                let rise = day == nil && !page.byMonth && !model.markFade.isFaded(.money(project.id)) ? model.marks[project.id]?[period.revenue] : nil
                Button {
                    model.feedback.select()
                    withAnimation(.snappy(duration: 0.25)) {
                        picked = project.id
                        allOrders = false
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            ProjectBadge(project: project, size: 22)
                            Text(verbatim: project.name).font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                            source(of: project, page: page).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 4)
                            DeltaChip(text: rise.map { period.revenue.delta($0, currency: project.revenueCurrency) }, visible: rise != nil, size: 13)
                            Odometer(text: period.revenue.text(revenue, currency: project.revenueCurrency), size: 20)
                        }
                        GeometryReader { proxy in
                            Capsule().fill(Palette.pill)
                                .overlay(alignment: .leading) {
                                    // A refund can leave the days below nothing.
                                    Capsule().fill(project.tint.color).frame(width: max(6, proxy.size.width * max(0, revenue ?? 0) / peak))
                                }
                        }
                        .frame(height: 6)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.98))
                .contextMenu {
                    AskThisButton(title: "问问这个数", item: {
                        model.snapshot(project.id).flatMap { snapshot in
                            .cardNumber(period.revenue, label: period.revenue.title(in: project), text: period.revenue.text(snapshot[period.revenue], currency: project.revenueCurrency), project: project, snapshot: snapshot)
                        }
                    }, suggestions: { [String(localized: "收入为什么变了？"), String(localized: "钱主要从哪来？"), String(localized: "按天看看走势")] })
                }
                .refreshLift(model.stage(project.id), cornerRadius: 14, bleed: 8)
                .marksSeen(.money(project.id), marked: rise != nil)
            }
        }
    }

    /// "3 笔", or which other project reads the same source, so the total counts it twice.
    private func source(of project: Project, page: MoneyPage) -> Text {
        let platform: ConnectorID = project.revenueConnector ?? .posthog
        if let other = model.workspace.project(sharing: platform, with: project) {
            return Text("\(other.name) 也连着它").fontWeight(.semibold).foregroundStyle(Palette.warn)
        }
        guard let count = page.orders(of: project) else { return Text(verbatim: "") }
        return Text("\(count) 笔", comment: "Number of sales, after the revenue amount.").foregroundStyle(Palette.mute)
    }

    // MARK: Orders

    private func orders(_ page: MoneyPage) -> some View {
        let groups = page.orderGroups
        let listed = groups.reduce(0) { $0 + $1.orders.count }
        return VStack(alignment: .leading, spacing: 10) {
            MoneyHeading(title: String(localized: "订单")) {
                if let count = page.orders, count > 0 {
                    Text("\(count) 笔", comment: "Number of sales, after the revenue amount.")
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                if listed == 0 {
                    ordersPlaceholder(page)
                }
                ForEach(MoneyPage.prefix(groups, allOrders ? listed : Self.ordersShown), id: \.day) { group in
                    HStack {
                        Text(verbatim: MoneyText.day(group.day))
                        Spacer()
                        Text(verbatim: Format.money(group.total, currency: page.currency ?? "USD"))
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.mute)
                    .padding(.top, 12)
                    .padding(.bottom, 2)
                    .accessibilityElement(children: .combine)
                    ForEach(group.orders) { row in
                        Button {
                            model.feedback.tap()
                            opened = row
                        } label: {
                            MoneyOrderRow(
                                order: row.order, currency: row.project.revenueCurrency,
                                project: page.shown.count > 1 ? row.project : nil,
                                fresh: model.newOrders.contains(row.order.id) && !model.markFade.isFaded(.order(row.order.id))
                            )
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.98))
                        .contextMenu {
                            if row.project.revenueConnector != .stripe {
                                AskThisButton(title: "问问这单", entry: .record, item: { row.order.attachment(in: row.project) }, suggestions: { AskWays.order })
                            }
                        }
                        .marksSeen(.order(row.order.id), marked: model.newOrders.contains(row.order.id))
                        .accessibilityIdentifier("order")
                    }
                }
                if listed > Self.ordersShown {
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.24)) { allOrders.toggle() }
                    } label: {
                        Group {
                            if allOrders { Text("收起") } else { Text("再看 \(listed - Self.ordersShown) 笔") }
                        }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.98))
                    .padding(.top, 4)
                    .accessibilityIdentifier("moreOrders")
                }
            }
            .padding(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    /// What stands in for the list: why it could not be read, a spinner while it is, or that there were none.
    private func ordersPlaceholder(_ page: MoneyPage) -> some View {
        Group {
            if let failure = page.failure {
                Text(verbatim: failure).foregroundStyle(Palette.bad)
            } else if !page.complete {
                ProgressView().frame(maxWidth: .infinity)
            } else if day != nil {
                Text("这一天没有订单").foregroundStyle(Palette.ink2)
            } else if page.shown.count == 1,
                      let project = page.shown.first,
                      case .posthogEvent(let event, _) = project.metrics.revenue,
                      !model.settings.demoMode {
                VStack(alignment: .leading, spacing: 10) {
                    Text("没有订单").foregroundStyle(Palette.ink2)
                    Button { editingRevenue = project } label: {
                        HStack(spacing: 4) {
                            Text("按 \(event) 统计 · 修改收入口径")
                            Image(systemName: "chevron.forward").font(.metaIcon)
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Palette.pill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("moneyEditCounting")
                }
            } else {
                Text("没有订单").foregroundStyle(Palette.ink2)
            }
        }
        .font(.system(size: 14))
        .padding(.vertical, 16)
    }

    private func hasBreakdown(_ page: MoneyPage) -> Bool {
        page.complete && (page.orders ?? 0) >= 2 && !page.splits.isEmpty
    }

    private func hasSubscriptions(_ page: MoneyPage) -> Bool {
        !page.subscribed.isEmpty || model.moneyProjects.contains {
            (page.scope == nil || $0.id == page.scope) && page.details[$0.id]?.stripeSubscriptions != nil
        }
    }

    // MARK: Where the money came from

    @ViewBuilder
    private func breakdown(_ page: MoneyPage) -> some View {
        let ways = page.splits
        if page.complete, (page.orders ?? 0) >= 2, !ways.isEmpty {
            let way = ways.contains(split) ? split : ways[0]
            let parts = page.parts(by: way)
            VStack(alignment: .leading, spacing: 10) {
                MoneyHeading(title: String(localized: "钱从哪来")) { EmptyView() }
                Breakdown(ways: ways, way: Binding { way } set: { split = $0 }, parts: parts, currency: page.currency ?? "USD") { part in
                    page.attachment(by: way, parts: parts, period: period, picked: day)
                }
                .contextMenu {
                    AskThisButton(title: "问问这张图", item: {
                        page.attachment(by: way, parts: parts, period: period, picked: day)
                    }, suggestions: {
                        [String(localized: "哪部分涨得最多？"), String(localized: "和前一段时间比有什么变化？")]
                    })
                }
            }
        }
    }

    // MARK: Subscriptions

    @ViewBuilder
    private func subscriptions(_ page: MoneyPage) -> some View {
        ForEach(model.moneyProjects.filter { page.scope == nil || $0.id == page.scope }) { project in
            if let counts = page.details[project.id]?.stripeSubscriptions {
                VStack(alignment: .leading, spacing: 10) {
                    MoneyHeading(title: String(localized: "订阅")) {
                        Text(verbatim: [project.name, "Stripe"].joined(separator: " · "))
                    }
                    LabeledContent(String(localized: "有效订阅数"), value: StripeSubscriptions.text(counts.active))
                    LabeledContent(String(localized: "试用中"), value: StripeSubscriptions.text(counts.trialing))
                    if let dashboard = project.stripeDashboard {
                        OutLink(title: "MRR · Stripe Billing", url: dashboard.appendingPathComponent("billing"))
                    }
                }
                .padding(16)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .contextMenu {
                    AskThisButton(title: "问问这张图", item: { counts.attachment(of: project) },
                                  suggestions: { [String(localized: "试用转化怎么样？")] })
                }
            }
        }
        let subscribed = page.subscribed
        if !subscribed.isEmpty {
            // Named by project only when the page shows more than one.
            let named = page.scope == nil && model.moneyProjects.count > 1
            VStack(alignment: .leading, spacing: 10) {
                MoneyHeading(title: String(localized: "订阅")) {
                    Text(verbatim: "RevenueCat")
                }
                ForEach(subscribed, id: \.0.id) { project, subscriptions in
                    // Subscriptions move by the day: months show the last 30.
                    let range = page.byMonth ? 0..<RevenueDetail.span : page.range
                    let label = page.byMonth ? RevenuePeriod.month.rangeLabel : day.map { MoneyText.day($0) } ?? period.rangeLabel
                    SubscriptionCard(
                        project: named ? project : nil,
                        subscriptions: subscriptions,
                        range: range,
                        rangeLabel: label
                    )
                    .contextMenu {
                        AskThisButton(title: "问问这张图", item: { subscriptions.attachment(of: project, range: range, label: label) }, suggestions: {
                            [String(localized: "为什么有人退订？"), String(localized: "MRR 最近怎么变的？"), String(localized: "试用转化怎么样？")]
                        })
                    }
                }
            }
        }
    }
}

/// The page's numbers for the projects and days chosen, worked out once per update.
@MainActor
struct MoneyPage {
    /// Projects that take revenue; `shown` is them all, or the one picked (`scope`).
    let earning: [Project]
    /// Projects whose revenue can be counted at all (`AppModel.revenueCapable`).
    let capable: [Project]
    let scope: UUID?
    let shown: [Project]
    let canCombine: Bool
    /// The chart's columns (0 is today, or this month for `byMonth`) the page adds up.
    let range: Range<Int>
    let period: RevenuePeriod
    /// A column picked on the chart: a day, or a month for `byMonth`.
    let day: Int?
    /// Columns are months (`RevenueMonths`), not days.
    let byMonth: Bool
    let details: [UUID: RevenueDetail]
    let months: [UUID: RevenueMonths]
    /// Every project shown has its detail (its months for `byMonth`).
    let complete: Bool
    /// The columns in `range`, every project shown added up.
    let sum: RevenueDetail.Day
    /// Columns the chart draws: 30 days, or the months back to the first sale (at least a year, at most five).
    let columns: Int
    private let model: AppModel

    /// Months the chart draws at most: thinner bars stop reading as bars.
    static let monthColumns = 60

    init(model: AppModel, period: RevenuePeriod, day: Int?, picked: UUID?) {
        self.model = model
        self.period = period
        self.day = day
        byMonth = period.byMonth
        earning = model.moneyProjects.filter { $0.metrics.revenue != .none }
        capable = model.revenueCapable
        canCombine = Set(earning.map(\.revenueCurrency)).count <= 1
        let scope = earning.contains { $0.id == picked } ? picked : canCombine ? nil : earning.first?.id
        self.scope = scope
        shown = earning.filter { scope == nil || $0.id == scope }
        details = model.revenueDetails
        months = model.revenueMonths
        let byMonth = byMonth, months = months
        let reach = shown.compactMap { months[$0.id]?.months.count }.max() ?? 0
        columns = byMonth ? min(Self.monthColumns, max(RevenueMonths.year, reach)) : RevenueDetail.span
        range = day.map { $0..<($0 + 1) } ?? (period == .all ? 0..<max(reach, 1) : 0..<period.columns)
        complete = shown.allSatisfy { byMonth ? months[$0.id] != nil : model.revenueDetails[$0.id] != nil }
        var sum = RevenueDetail.Day(proceeds: 0)
        for project in shown {
            if byMonth {
                if let months = months[project.id] { sum.add(months.total(range)) }
            } else if let detail = model.revenueDetails[project.id] {
                sum.add(detail.total(range))
            }
        }
        self.sum = sum
    }

    /// A project's columns, newest first: its days, or its months for `byMonth`.
    func columns(of project: Project) -> [RevenueDetail.Day]? {
        byMonth ? months[project.id]?.months : details[project.id]?.days
    }

    /// A project's columns in `range` added up.
    func total(of project: Project, in range: Range<Int>) -> RevenueDetail.Day? {
        byMonth ? months[project.id]?.total(range) : details[project.id]?.total(range)
    }

    /// "今天", "11/26"; "本月", "2026年11月" for months.
    func label(_ index: Int) -> String {
        guard byMonth else { return MoneyText.day(index) }
        let found = shown.lazy.compactMap { months[$0.id] }.first
        return MoneyText.month(index, zone: found?.timeZone ?? .gmt)
    }

    /// The project 收入从哪来 opens on: the one shown alone, or the only one that can count revenue; nil lists them.
    var sourceProject: Project? {
        if capable.count == 1 { return capable[0] }
        return scope.flatMap { id in capable.first { $0.id == id } }
    }

    /// Lightweight single-day total for live scrubbing without recomputing orders or splits.
    func daySummary(_ index: Int) -> RevenueDetail.Day {
        let single = index..<(index + 1)
        var total = RevenueDetail.Day(proceeds: 0)
        for project in shown {
            if let part = self.total(of: project, in: single) { total.add(part) }
        }
        return total
    }

    /// The days' money: the refresh's own total for a period of days, the columns' for months or a picked day.
    var total: Double? {
        if day != nil || byMonth { return complete ? sum.revenue : nil }
        let values = shown.compactMap { model.snapshot($0.id)?[period.revenue] }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    func revenue(of project: Project) -> Double? {
        day == nil && !byMonth ? model.snapshot(project.id)?[period.revenue] : total(of: project, in: range)?.revenue
    }

    /// What this refresh added to the period's money, until its mark fades.
    var rise: Double? {
        guard day == nil, !model.markFade.isFaded(.money(scope)) else { return nil }
        return marked
    }

    /// What this refresh added to the period's money, faded or not. Months are read apart from refreshes: none.
    var marked: Double? {
        guard !byMonth else { return nil }
        if let scope { return model.marks[scope]?[period.revenue] }
        return model.refreshMark?[period.revenue]
    }

    /// Orders in the days: the refresh's count for a period of days, the columns' for months or a picked day.
    var orders: Int? {
        if day == nil, let metric = period.orders {
            let counts = shown.compactMap { model.snapshot($0.id)?[metric] }
            if !counts.isEmpty, counts.count == shown.count { return Int(counts.reduce(0, +)) }
        }
        return complete ? sum.orders : nil
    }

    func orders(of project: Project) -> Int? {
        if day == nil, let metric = period.orders { return model.snapshot(project.id)?[metric].map { Int($0) } }
        return total(of: project, in: range)?.orders
    }

    /// The days before, and whether these went up from them (nil: no change, or today set against yesterday). The
    /// 12 months before only when there was money before them; nothing comes before everything.
    var before: (amount: Double, up: Bool?)? {
        guard day == nil, let total else { return nil }
        switch period {
        case .today:
            guard complete else { return nil }
            return (shown.reduce(0) { $0 + (details[$1.id]?.total(1..<2).revenue ?? 0) }, nil)
        case .week, .month:
            let values = shown.compactMap { model.snapshot($0.id)?.previous[period.revenue] }
            guard !values.isEmpty, values.count == shown.count else { return nil }
            let amount = values.reduce(0, +)
            return (amount, abs(total - amount) < 0.005 ? nil : total > amount)
        case .year:
            guard complete, shown.contains(where: { months[$0.id]?.yearBefore != nil }) else { return nil }
            let amount = shown.reduce(0) { $0 + (months[$1.id]?.yearBefore ?? 0) }
            return (amount, abs(total - amount) < 0.005 ? nil : total > amount)
        case .all:
            return nil
        }
    }

    /// Why a project's detail (or months) could not be read.
    var failure: String? {
        shown.lazy.compactMap { byMonth ? model.revenueMonthsFailures[$0.id] : model.revenueDetailFailures[$0.id] }.first
    }

    /// The chart's columns, today (or this month) first: each project's money with its colour (ink when only one is
    /// shown).
    var bars: [[RevenueBars.Part]] {
        (0..<columns).map { index in
            shown.compactMap { project in
                guard let columns = columns(of: project), columns.indices.contains(index) else { return nil }
                return RevenueBars.Part(color: shown.count > 1 ? project.tint.color : Palette.ink, value: columns[index].revenue)
            }
        }
    }

    /// The days' orders, newest day first: timed ones newest first, then those known only by their day, largest first.
    /// Orders are told apart by day only: none for months.
    var orderGroups: [OrderGroup] {
        guard !byMonth else { return [] }
        return range.compactMap { index -> OrderGroup? in
            var rows: [OrderGroup.Row] = []
            var total = 0.0
            for project in shown {
                guard let days = details[project.id]?.days, days.indices.contains(index) else { continue }
                rows += days[index].sales.map { OrderGroup.Row(project: project, order: $0) }
                total += days[index].revenue
            }
            guard !rows.isEmpty else { return nil }
            rows.sort { a, b in
                switch (a.order.dayOnly == true, b.order.dayOnly == true) {
                case (false, false): a.order.date > b.order.date
                case (false, true): true
                case (true, false): false
                case (true, true): a.order.amount > b.order.amount
                }
            }
            return OrderGroup(day: index, total: total, orders: rows)
        }
    }

    struct OrderGroup {
        struct Row: Identifiable {
            var project: Project
            var order: Order
            /// Two projects on one RevenueCat project can list the same order.
            var id: String { "\(project.id):\(order.id)" }
        }

        var day: Int
        var total: Double
        var orders: [Row]
    }

    /// The groups cut to their first `limit` orders.
    static func prefix(_ groups: [OrderGroup], _ limit: Int) -> [OrderGroup] {
        var left = limit
        return groups.compactMap { group in
            guard left > 0 else { return nil }
            var cut = group
            cut.orders = Array(group.orders.prefix(left))
            left -= cut.orders.count
            return cut
        }
    }

    /// The ways the days' money can be split: those every project with money in the days knows, so a split never
    /// covers part of the total (PostHog knows no store or kind of sale).
    var splits: [RevenueDetail.Split] {
        let totals = shown.compactMap { total(of: $0, in: range) }.filter { $0.orders > 0 || abs($0.revenue) > 0.004 }
        return RevenueDetail.Split.allCases.filter { way in
            !totals.isEmpty && totals.allSatisfy { !($0.split[way] ?? [:]).isEmpty }
        }
    }

    /// The days' money split `way`, largest first; past six parts, all but the first five as one. Kinds fold into new
    /// money and renewals.
    func parts(by way: RevenueDetail.Split) -> [Breakdown.Part] {
        var slices = sum.split[way] ?? [:]
        if way == .kind {
            slices = slices.reduce(into: [:]) { folded, part in
                let key = part.key == Order.Kind.renewal.rawValue ? Order.Kind.renewal.rawValue : Order.Kind.new.rawValue
                let slice = folded[key] ?? RevenueDetail.Slice(revenue: 0, orders: 0)
                folded[key] = RevenueDetail.Slice(revenue: slice.revenue + part.value.revenue, orders: slice.orders + part.value.orders)
            }
        }
        let sorted = slices.sorted { $0.value.revenue > $1.value.revenue || ($0.value.revenue == $1.value.revenue && $0.key < $1.key) }
        func part(_ key: String, _ slice: RevenueDetail.Slice) -> Breakdown.Part {
            Breakdown.Part(id: key, icon: way == .country ? MoneyText.flag(key) : nil, label: MoneyText.part(key, of: way), orders: slice.orders, revenue: slice.revenue)
        }
        guard sorted.count > 6 else { return sorted.map { part($0.key, $0.value) } }
        let rest = sorted.dropFirst(5)
        return sorted.prefix(5).map { part($0.key, $0.value) } + [Breakdown.Part(
            id: Breakdown.rest, icon: nil, label: MoneyText.rest(rest.count, of: way),
            orders: rest.reduce(0) { $0 + $1.value.orders }, revenue: rest.reduce(0) { $0 + $1.value.revenue }
        )]
    }

    /// RevenueCat's subscriptions of the projects in scope that have them.
    var subscribed: [(Project, RevenueDetail.Subscriptions)] {
        model.moneyProjects.compactMap { project in
            guard scope == nil || project.id == scope, let subscriptions = details[project.id]?.subscriptions else { return nil }
            return (project, subscriptions)
        }
    }
}

/// The days the 收入 tab adds up, counting today: a few days, or 12 months and everything, counted by the month.
enum RevenuePeriod: String, CaseIterable {
    case today, week, month, year, all

    /// The choice is kept on the phone, in the standard defaults.
    static let storageKey = "revenuePeriod"

    /// Counted by the month (`RevenueMonths`) rather than by the day.
    var byMonth: Bool { self == .year || self == .all }

    /// The chart's columns it adds up: days, or months for `byMonth` (everything has as many as there are).
    var columns: Int {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        case .year, .all: RevenueMonths.year
        }
    }

    var revenue: Metric {
        switch self {
        case .today: .revenue
        case .week: .revenueWeek
        case .month: .revenueMonth
        case .year: .revenueYear
        case .all: .revenueTotal
        }
    }

    /// The refresh's count of orders; months add theirs up instead.
    var orders: Metric? {
        switch self {
        case .today: .orders
        case .week: .ordersWeek
        case .month: .ordersMonth
        case .year, .all: nil
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .today: "今天"
        case .week: "7 天"
        case .month: "30 天"
        case .year: "12 个月"
        case .all: "全部"
        }
    }

    /// "近 7 天": the days, in a sentence.
    var rangeLabel: String {
        switch self {
        case .today: String(localized: "今天")
        case .week: String(localized: "近 7 天")
        case .month: String(localized: "近 30 天")
        case .year: String(localized: "近 12 个月")
        case .all: String(localized: "有收入以来")
        }
    }

    /// "前 7 天 $6.27": the same number of days before, or yesterday against today.
    func before(_ money: String) -> Text {
        switch self {
        case .today: Text("昨天 \(money)")
        case .week: Text("前 7 天 \(money)")
        case .month, .all: Text("前 30 天 \(money)")
        case .year: Text("前 12 个月 \(money)")
        }
    }
}

/// Empty-tab onboarding for 收入: a compact sample preview above direct-connect rows ordered PostHog → RevenueCat →
/// Stripe. Already-connected sources switch on in one tap without a sheet, preferring any detected PostHog revenue
/// event when available.
private struct MoneyEmptyView: View {
    var projects: [Project]
    var target: Project?
    var pick: (UUID) -> Void
    var enable: (Project, MetricSettings.Revenue) -> Void
    var connect: (ConnectorID, Project?) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @State private var detectedEvent: RevenueEvent?

    private static let sampleBars: [CGFloat] = [12, 8, 18, 7, 23, 15, 28, 11, 19, 25, 16, 30, 21, 36]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            VStack(alignment: .leading, spacing: 8) {
                EmptyTabTargetRow(
                    projects: projects,
                    selected: target,
                    emptyLabel: String(localized: "连上你的收入来源"),
                    identifier: "moneyEmptyTarget",
                    pick: pick
                )
                CardGroup {
                    posthogRow
                    RowDivider()
                    revenueCatRow
                    RowDivider()
                    stripeRow
                }
            }
        }
        .task(id: target?.id) {
            detectedEvent = nil
            guard let target, target.posthog != nil else { return }
            detectedEvent = (try? await model.revenueEvents(for: target)).flatMap(RevenueEvent.best)
        }
    }

    private var preview: some View {
        EmptyTabPreviewCard(
            title: "每天进账多少，一刷新就看到",
            accessibilitySummary: "示例：收入总额、每日柱状图与订单明细预览"
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: Format.money(1280))
                        .font(Typeface.number(32))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(verbatim: Format.delta(money: 89))
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent, in: Capsule())
                        .fixedSize()
                    Spacer(minLength: 4)
                    (Text("\(14) 笔", comment: "Number of sales, after the revenue amount.")
                        + Text(verbatim: " · ")
                        + Text("前 7 天")
                        + Text(verbatim: " ▲").fontWeight(.heavy).foregroundStyle(Palette.up))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(Self.sampleBars.enumerated()), id: \.offset) { index, height in
                        let isToday = index == Self.sampleBars.count - 1
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(isToday ? accent : Palette.ink)
                            .opacity(index < 7 ? 0.22 : 1)
                            .frame(maxWidth: .infinity)
                            .frame(height: height)
                    }
                }
                .frame(height: 36, alignment: .bottom)
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) { Palette.line.frame(height: 1) }
                HStack(spacing: 8) {
                    Text(verbatim: "🇺🇸")
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("年付 Pro")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text("新购")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.up)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Palette.upSoft, in: Capsule())
                        .fixedSize()
                    Spacer(minLength: 4)
                    Text(verbatim: Format.money(49))
                        .font(Typeface.number(17))
                        .foregroundStyle(Palette.ink)
                        .fixedSize()
                }
            }
            .padding(12)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var posthogRow: some View {
        let linked = target?.posthog != nil
        return EmptyConnectRow(
            platform: .posthog,
            title: String(localized: "PostHog 付费事件"),
            tag: linked ? "已连接" : nil,
            subtitle: linked ? "一点直接按 purchase 事件算收入" : "连上 PostHog 后按付费事件统计",
            actionLabel: linked ? "开启" : "连接",
            primary: linked,
            identifier: "moneyEmpty-posthog"
        ) {
            if let target, linked {
                enable(target, detectedEvent?.revenue ?? .posthogEvent(event: "purchase", valueProperty: "value"))
            } else {
                connect(.posthog, target)
            }
        }
    }

    private var revenueCatRow: some View {
        let linked = target?.revenueCat != nil
        return EmptyConnectRow(
            platform: .revenueCat,
            title: ConnectorID.revenueCat.displayName,
            tag: linked ? "已连接" : nil,
            subtitle: linked ? "已连 RevenueCat，一点开启统计" : "App 内购、订单明细与 MRR",
            actionLabel: linked ? "开启" : "连接",
            primary: linked,
            identifier: "moneyEmpty-revenueCat"
        ) {
            if let target, linked {
                enable(target, .revenueCat)
            } else {
                connect(.revenueCat, target)
            }
        }
    }

    private var stripeRow: some View {
        let linked = target?.stripe != nil
        return EmptyConnectRow(
            platform: .stripe,
            title: ConnectorID.stripe.displayName,
            tag: linked ? "已连接" : "一键登录",
            subtitle: linked ? "已连 Stripe，一点开启统计" : "账户收入、订单与订阅数",
            actionLabel: linked ? "开启" : "连接",
            primary: linked,
            identifier: "moneyEmpty-stripe"
        ) {
            if let target, linked {
                enable(target, .stripe)
            } else {
                connect(.stripe, target)
            }
        }
    }
}
