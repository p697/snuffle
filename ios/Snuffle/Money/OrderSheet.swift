import SnuffleKit
import SwiftUI

/// An order opened from the 收入 tab: what is known of it, and who paid it, looked for when the sheet opens
/// (`AppModel.payers`): a RevenueCat order's possible payers, or the PostHog person whose event it is, with what they
/// did in the last year (`AppModel.payerActivity`), read beside it as it can take seconds. Permission errors link to
/// RevenueCat's key settings.
struct OrderSheet: View {
    var project: Project
    var order: Order
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var state: LookupState = .looking
    @State private var activity: PayerActivityState = .looking
    @State private var attempt = 0
    /// The share panel, over this sheet rather than from the root, which cannot present while this is up.
    @State private var sharing: ShareRequest?

    private enum LookupState: Equatable {
        case looking
        case done(Payer.Lookup?)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if platform == .stripe, let charge = order.stripeChargeId, let dashboard = project.stripeDashboard {
                        OutLink(title: String(localized: "打开 Stripe"), url: dashboard.appendingPathComponent("payments").appendingPathComponent(charge))
                    } else {
                        payer
                    }
                }
                .padding(16)
            }
            .background(Palette.paper)
            .safeAreaInset(edge: .bottom) {
                if platform != .stripe {
                    AskSheetButton(title: "问问这单", identifier: "askOrder") {
                        let item = order.attachment(in: project)
                        dismiss()
                        ask.attach(item, suggestions: AskWays.order, from: .orderSheet)
                    }
                }
            }
            .toolbar {
                if !order.isRefund {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("分享", systemImage: "square.and.arrow.up") { sharing = ShareRequest(moment: .order(order), entry: .order) }
                            .accessibilityIdentifier("shareOrder")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("关闭", systemImage: "xmark") { dismiss() } }
            }
            .sheet(item: $sharing) { request in ShareSheet(request: request) }
            .task(id: attempt) { await look() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: The order

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Group {
                    if let flag = order.country.flatMap(MoneyText.flag) {
                        Text(verbatim: flag).font(.system(size: 22))
                    } else {
                        Image(systemName: "globe").font(.system(size: 18, weight: .semibold)).foregroundStyle(Palette.ink2)
                    }
                }
                .frame(width: 42, height: 42)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: MoneyText.title(of: order))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.ink)
                    if let tag = MoneyText.tag(of: order) {
                        Text(verbatim: tag.text)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(tag.tone.ink)
                    }
                }
                Spacer()
            }
            Text(verbatim: Format.money(order.amount, currency: project.revenueCurrency))
                .font(Typeface.number(44))
                .foregroundStyle(order.isRefund ? Palette.bad : Palette.ink)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(verbatim: details)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "12/02 · Google Play · 到手 $1.67 · Pocket Ferry": the time, or the day when only it is known.
    private var details: String {
        var parts = [order.dayOnly == true ? Format.day(order.date, in: TimeZone(identifier: "UTC")!) + " (UTC)" : Format.moment(order.date)]
        if let meta = MoneyText.meta(of: order, currency: project.revenueCurrency, clock: false) { parts.append(meta) }
        if model.moneyProjects.count > 1 { parts.append(project.name) }
        return parts.joined(separator: " · ")
    }

    // MARK: Who paid

    @ViewBuilder
    private var payer: some View {
        switch state {
        case .looking:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在找付款人")
            }
            .font(.system(size: 14))
            .foregroundStyle(Palette.ink2)
            .frame(maxWidth: .infinity, minHeight: 64)
        case .done(.person(let person)):
            Text("付款人").font(.headline).accessibilityAddTraits(.isHeader)
            PayerCard(payer: person, currency: project.revenueCurrency, activity: activity)
        case .done(.found(let payers)):
            Text("可能的付款人").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(payers) { PayerCard(payer: $0) }
        case .done(.notAllowed):
            notice(
                icon: "person.crop.circle.badge.questionmark",
                text: Text("请为 RevenueCat 密钥开启受众和客户信息的只读权限。")
            ) {
                HStack(spacing: 8) {
                    OutLink(title: String(localized: "打开 RevenueCat"), url: keysPage)
                    retry
                }
            }
        case .done(.tooMany):
            notice(icon: "person.3", text: Text("候选客户范围过大，无法确定付款人。")) { EmptyView() }
        case .done(.notFound):
            notice(icon: "questionmark.circle", text: Text("没对上付款人。")) { EmptyView() }
        case .done(nil):
            if order.count != nil, order.country == nil {
                notice(icon: "square.stack", text: Text("这天的订单拆不开，找不到付款人。")) { EmptyView() }
            }
        case .failed(let message):
            notice(icon: "exclamationmark.triangle", text: Text(verbatim: message)) { retry }
        }
    }

    private var retry: some View {
        Button("重试") { attempt += 1 }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(Palette.pill, in: Capsule())
            .accessibilityIdentifier("orderRetry")
    }

    /// The project's API keys in RevenueCat ("proj1a2b3c" is at /projects/1a2b3c).
    private var keysPage: URL {
        guard let id = project.revenueCat?.projectId else { return URL(string: "https://app.revenuecat.com")! }
        let path = id.hasPrefix("proj") ? String(id.dropFirst(4)) : id
        return URL(string: "https://app.revenuecat.com/projects/\(path)/api-keys") ?? URL(string: "https://app.revenuecat.com")!
    }

    private func notice<Actions: View>(icon: String, text: Text, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(Palette.ink2)
                text
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 15))
            actions()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func look() async {
        let again = attempt > 0
        guard order.count == nil || order.country != nil else {
            state = .done(nil)
            if !again { Analytics.orderOpened(platform, payer: .none) }
            return
        }
        state = .looking
        activity = .looking
        // Read beside the payer and shown once it comes: it scans a year of events.
        async let reading = model.payerActivity(of: order, in: project)
        do {
            let lookup = try await model.payers(of: order, in: project)
            state = .done(lookup)
            if !again { Analytics.orderOpened(platform, payer: Self.outcome(lookup)) }
            if case .person = lookup {
                do { activity = .done(try await reading) } catch is CancellationError {} catch { activity = .failed }
            }
        } catch is CancellationError {
            return
        } catch {
            state = .failed(describe(error))
            if !again { Analytics.orderOpened(platform, payer: .failed) }
        }
    }

    private var platform: ConnectorID { project.revenueConnector ?? .posthog }

    private static func outcome(_ lookup: Payer.Lookup?) -> Analytics.PayerOutcome {
        switch lookup {
        case .person: .person
        case .found: .possibleMatch
        case .notAllowed: .notAllowed
        case .tooMany: .tooMany
        case .notFound: .notFound
        case nil: .none
        }
    }
}

/// What reading a PostHog payer's year (`PayerActivity`) has come to.
enum PayerActivityState: Equatable {
    case looking
    /// Nil: no event in the year.
    case done(PayerActivity?)
    case failed
}

/// The customer who paid an order: who they are, when they came, what they paid in all and payment by payment; for a
/// PostHog person (`activity` set) also how much they use the product and what for.
private struct PayerCard: View {
    var payer: Payer
    /// RevenueCat's amounts are in US dollars; PostHog's in the project's revenue currency.
    var currency = "USD"
    /// Nil for a RevenueCat customer.
    var activity: PayerActivityState?
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                if activity == nil {
                    GridRow {
                        fact("首次打开", Format.moment(payer.firstSeen), note: lead)
                        fact("最近打开", payer.lastSeen.map { Format.ago($0) } ?? "–", note: payer.country.flatMap(Format.place))
                    }
                    GridRow {
                        fact("累计付款", Format.money(payer.paid), note: sales)
                        fact("本单实付", local ?? Format.money(payer.order.amount), note: payer.order.expires.map { String(localized: "有效至 \(Format.moment($0))") })
                    }
                } else {
                    GridRow {
                        fact("首次使用", Format.date(payer.firstSeen), note: lead)
                        fact("最近使用", year?.lastSeen.map { Format.ago($0) } ?? "–", note: place)
                            .redacted(reason: loading ? .placeholder : [])
                    }
                    if loading || year != nil {
                        GridRow {
                            fact("活跃天数", String(localized: "\(year?.activeDays ?? 120) 天", comment: "Days with use, in the last year."),
                                 note: String(localized: "近 30 天 \(year?.recentDays ?? 12) 天", comment: "Days with use in the last 30 days."))
                            fact("近一年事件", Format.number(year?.events ?? 1200),
                                 note: String(localized: "\(year?.sessions ?? 120) 次会话", comment: "Number of sessions (visits), under the year's events."))
                        }
                        .redacted(reason: loading ? .placeholder : [])
                        .accessibilityHidden(loading)
                    }
                    if payer.complete {
                        GridRow {
                            fact("累计付款", Format.money(payer.paid, currency: currency), note: sales)
                            fact("本单", payer.ordinal.map { String(localized: "第 \($0) 次购买", comment: "The order is the customer's Nth purchase.") } ?? "–", note: payer.order.product)
                        }
                    }
                }
            }
            if let year {
                if !year.surfaces.isEmpty { bars("用过的端", rows: uses(year.surfaces), identifier: "payerSurfaces") }
                if !year.top.isEmpty { bars("常用功能", rows: features(year.top), identifier: "payerFeatures") }
            } else if loading {
                bars("常用功能", rows: features((1...3).map { PayerActivity.Tally(name: "feature_name", count: 40 / $0) }), identifier: "")
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
            payments
            Text(verbatim: payer.id)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.mute)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .animation(.smooth(duration: 0.3), value: activity)
    }

    // MARK: Who

    /// The name, or else the email, then what else says who they are: the email under a name, and where they use
    /// the product (RevenueCat's platform, or PostHog's surfaces and where they first came from).
    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(Palette.faint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: payer.name ?? payer.email ?? platform ?? (activity == nil ? payer.id : String(localized: "匿名用户")))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if payer.name != nil, let email = payer.email {
                    Text(verbatim: email)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let origin {
                    Text(verbatim: origin).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if let renewing = payer.renewing {
                Text(renewing ? "会续费" : "已关续费")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(renewing ? Palette.up : Palette.warn)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(renewing ? Palette.upSoft : Palette.pill, in: Capsule())
            }
        }
    }

    private var platform: String? { MoneyText.platform(payer.platform, version: payer.appVersion) }

    /// RevenueCat's "iOS · 2.4.1" under a name or email, or where a PostHog person first came from: "来自 google.com".
    private var origin: String? {
        guard activity != nil else { return payer.name != nil || payer.email != nil ? platform : nil }
        guard let source = payer.source else { return nil }
        return source == "$direct" ? String(localized: "直接访问") : String(localized: "来自 \(source)", comment: "Where the customer first came from: a website or a campaign.")
    }

    /// "Los Angeles · 美国", or the country alone.
    private var place: String? {
        let parts = [payer.city, payer.country.flatMap(Format.place)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: What they did

    private var year: PayerActivity? {
        if case .done(let activity?) = activity { return activity }
        return nil
    }

    private var loading: Bool { activity == .looking }

    /// A row of `bars`: an optional picture, a name, a bar from 0 to 1 and its value.
    private struct Bar: Identifiable {
        var icon: String?
        var name: String
        var fraction: Double
        var value: String
        var id: String { name }
    }

    /// The surfaces the person used, each with its share of their events: one bar, all of it, for one surface only.
    private func uses(_ uses: [PayerActivity.Use]) -> [Bar] {
        let total = Double(max(1, uses.reduce(0) { $0 + $1.count }))
        return uses.map { use in
            let share = Double(use.count) / total
            return Bar(icon: use.icon.symbol, name: use.title, fraction: share, value: share < 0.001 ? "<" + Format.percent(0.001) : Format.percent(share))
        }
    }

    /// The person's most sent events, each against the first.
    private func features(_ top: [PayerActivity.Tally]) -> [Bar] {
        let most = Double(max(1, top.map(\.count).max() ?? 1))
        return top.map { Bar(name: $0.name, fraction: Double($0.count) / most, value: Format.number($0.count)) }
    }

    private func bars(_ title: LocalizedStringKey, rows: [Bar], identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.mute)
            ForEach(rows) { row in
                HStack(spacing: 10) {
                    if let icon = row.icon {
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: row.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Capsule()
                        .fill(accent)
                        .frame(width: max(4, 72 * row.fraction), height: 6)
                        .frame(width: 72, alignment: .leading)
                        .accessibilityHidden(true)
                    Text(verbatim: row.value)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.ink2)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Payments

    private var payments: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(payer.payments) { payment in
                let current = payment.id == payer.order.id
                HStack {
                    Text(verbatim: label(payment))
                        .font(.system(size: 14, weight: current ? .bold : .regular))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(verbatim: Format.moment(payment.date))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                    Spacer()
                    Text(verbatim: Format.money(payment.amount, currency: currency))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(payment.amount < 0 ? Palette.bad : Palette.ink)
                }
                .padding(.vertical, 9)
                .padding(.horizontal, 8)
                .background(current ? accent.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, -8)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// RevenueCat's kind of payment; PostHog's product, which is all its event says.
    private func label(_ payment: Payer.Payment) -> String {
        activity != nil && payment.kind == .purchase ? payment.product ?? MoneyText.payment(.purchase) : MoneyText.payment(payment.kind)
    }

    private var sales: String {
        String(localized: "\(payer.payments.filter { $0.amount > 0 }.count) 笔", comment: "Number of sales, after the revenue amount.")
    }

    /// "付款前 3 天": how long the customer had the app before paying for the first time, in one unit.
    private var lead: String? {
        guard let first = payer.payments.last(where: { $0.amount > 0 }) else { return nil }
        let seconds = first.date.timeIntervalSince(payer.firstSeen)
        guard seconds >= 60 else { return nil }
        let unit: Double = seconds >= 86_400 ? 86_400 : seconds >= 3600 ? 3600 : 60
        return String(localized: "付款前 \(Format.duration((seconds / unit).rounded() * unit))")
    }

    /// What the customer paid in their own money, when it is not dollars.
    private var local: String? {
        guard let amount = payer.order.local, let currency = payer.order.currency, currency.uppercased() != "USD" else { return nil }
        return Format.money(amount, currency: currency)
    }

    private func fact(_ title: LocalizedStringKey, _ value: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.mute)
            Text(verbatim: value).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.7)
            if let note {
                Text(verbatim: note).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
