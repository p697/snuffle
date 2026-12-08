import SnuffleKit
import SwiftUI

/// An order opened from the 收入 tab: what is known of it, and for a RevenueCat order the customer who paid it, looked
/// for when the sheet opens (`AppModel.payers`). A key without RevenueCat's customer permission is shown where to add it.
struct OrderSheet: View {
    var project: Project
    var order: Order
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var state: LookupState = .looking
    @State private var attempt = 0
    @State private var step: Payer.Progress?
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
        if let meta = MoneyText.meta(of: order, currency: project.revenueCurrency) { parts.append(meta) }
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在找付款人")
                    switch step {
                    case .listing(let read):
                        Text("翻过 \(Format.number(read)) 位客户").font(.system(size: 12)).foregroundStyle(Palette.mute)
                    case .checking(let done, let total):
                        Text("核对了 \(Format.number(done)) / \(Format.number(total)) 位").font(.system(size: 12)).foregroundStyle(Palette.mute)
                    case nil:
                        EmptyView()
                    }
                }
                .monospacedDigit()
            }
            .font(.system(size: 14))
            .foregroundStyle(Palette.ink2)
            .frame(maxWidth: .infinity, minHeight: 64)
        case .done(.found(let payers)):
            ForEach(payers) { PayerCard(payer: $0) }
        case .done(.notAllowed):
            notice(
                icon: "person.crop.circle.badge.questionmark",
                text: Text("在 RevenueCat 把这把密钥的 **Customers Configuration** 改成 **Read only**，就能看到是谁付的。")
            ) {
                HStack(spacing: 8) {
                    OutLink(title: String(localized: "打开 RevenueCat"), url: keysPage)
                    retry
                }
            }
        case .done(.tooMany):
            notice(icon: "person.3", text: Text("客户超过 \(Format.number(RevenueCatClient.maxCustomers)) 位，没法从订单找到付款人。")) { EmptyView() }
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
        step = nil
        let (steps, report) = AsyncStream.makeStream(of: Payer.Progress.self, bufferingPolicy: .bufferingNewest(1))
        let watch = Task { for await next in steps { step = next } }
        defer {
            report.finish()
            watch.cancel()
        }
        do {
            let lookup = try await model.payers(of: order, in: project, again: again) { report.yield($0) }
            state = .done(lookup)
            if !again { Analytics.orderOpened(platform, payer: Self.outcome(lookup)) }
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
        case .found: .found
        case .notAllowed: .notAllowed
        case .tooMany: .tooMany
        case .notFound: .notFound
        case nil: .none
        }
    }
}

/// The customer who paid an order: who they are, when they came, what they paid in all and payment by payment.
private struct PayerCard: View {
    var payer: Payer
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Palette.faint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: payer.email ?? payer.name ?? MoneyText.platform(payer.platform, version: payer.appVersion) ?? payer.id)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if payer.email != nil || payer.name != nil, let platform = MoneyText.platform(payer.platform, version: payer.appVersion) {
                        Text(verbatim: platform).font(.system(size: 12)).foregroundStyle(Palette.ink2)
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
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                GridRow {
                    fact("首次打开", Format.moment(payer.firstSeen), note: lead)
                    fact("最近打开", payer.lastSeen.map { Format.ago($0) } ?? "–", note: payer.country.flatMap(Format.place))
                }
                GridRow {
                    fact("累计付款", Format.money(payer.paid), note: String(localized: "\(payer.payments.filter { $0.amount > 0 }.count) 笔", comment: "Number of sales, after the revenue amount."))
                    fact("本单实付", local ?? Format.money(payer.order.amount), note: payer.order.expires.map { String(localized: "有效至 \(Format.moment($0))") })
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(payer.payments) { payment in
                    let current = payment.id == payer.order.id
                    HStack {
                        Text(verbatim: MoneyText.payment(payment.kind))
                            .font(.system(size: 14, weight: current ? .bold : .regular))
                            .foregroundStyle(Palette.ink)
                        Text(verbatim: Format.moment(payment.date))
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.mute)
                        Spacer()
                        Text(verbatim: Format.money(payment.amount))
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
