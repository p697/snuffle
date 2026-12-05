import SnuffleKit
import SwiftUI

/// 问问's allowance in words: shares of it, never credits (`server/PROTOCOL.md`, "Quota").
enum AskQuota {
    /// Under this a share is nothing worth showing.
    static let sliver = 0.005

    /// "76%" to the whole percent, or "不到 1%" for a sliver above nothing.
    static func share(_ value: Double) -> String {
        if value > 0, value < sliver { return String(localized: "不到 \(Format.percent(0.01))", comment: "Less than 1% of Ask's allowance.") }
        return Format.percent(max(0, (value * 100).rounded()) / 100)
    }

    /// "12月28日 09:00 恢复": when the allowance comes back.
    static func reset(_ date: Date) -> String {
        String(localized: "\(Format.weekday(date)) 恢复", comment: "When Ask's allowance comes back: a day or weekday and a time.")
    }

    /// "10" in "×10": Pro's allowance against the free one.
    static func multiple(_ value: Double) -> String { Format.decimal(value) }

    static func readError(_ failure: AskFailure) -> String {
        failure.code == "plan" ? String(localized: "暂时无法确认订阅额度，请稍后重试") : String(localized: "连不上 snuffle.ai，检查网络后再试")
    }

    static func plan(_ plan: AskAccount.Plan) -> String {
        switch plan {
        case .free: String(localized: "免费版")
        case .trial: String(localized: "试用")
        case .pro: "Pro"
        case .lifetime: String(localized: "买断")
        }
    }
}

extension AskAccount {
    /// Credits as a share of this plan's allowance.
    func share(_ credits: Int) -> Double { Double(credits) / Double(max(1, self.credits.allowance)) }
    var left: Double { share(credits.left) }
    var today: Double { share(credits.today) }
    /// Packs and grants held, and what one pack adds: "+50%" of the allowance (more than the whole of a free one).
    var bonus: Double { share(credits.bonus) }
    var pack: Double { share(credits.pack) }

    /// Packs go on once the allowance is used up.
    var onBonus: Bool { credits.left <= 0 && bonus >= AskQuota.sliver }
    var gaugeColor: Color {
        switch state {
        case .ok: Palette.ink
        case .low: Palette.warn
        case .out: Palette.bad
        }
    }

    /// The gauge: the allowance left, or the packs once it is used up.
    var gauge: Double { min(1, onBonus ? bonus : left) }
    /// The gauge's figure: "76%", or the packs ("+50%") once the allowance is used up.
    var gaugeText: String { onBonus ? "+" + AskQuota.share(bonus) : AskQuota.share(left) }
}

/// Entry to Ask settings. Before account data is available the neutral icon still opens the local preferences.
struct AskQuotaButton: View {
    @Environment(AskStore.self) private var ask
    var compact: Bool
    var open: () -> Void

    var body: some View {
        let provider = ask.ownModel?.model.provider
        let account = ask.consented ? ask.balance : nil
        Button(action: open) {
            if let provider, !compact {
                Label(provider.name, systemImage: "key")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .glassBackground(in: Capsule())
            } else if let account, provider == nil, !compact {
                AskQuotaBadge(account: account)
            } else {
                Group {
                    if provider != nil {
                        Image(systemName: "key").font(.navIcon)
                    } else if let account {
                        AskGauge(account: account)
                    } else {
                        Image(systemName: "slider.horizontal.3").font(.navIcon)
                    }
                }
                .frame(width: 44, height: 44)
                .glassBackground(in: Circle())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.ink)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel(Text("问问设置"))
        .accessibilityValue(provider.map { String(localized: "用自己的模型：\($0.name)") }
            ?? account.map { String(localized: "额度还剩 \($0.gaugeText)") } ?? "")
        .accessibilityIdentifier("askQuota")
    }
}

/// The allowance in a header button: a ring around the bolt, both in the gauge's colour.
struct AskGauge: View {
    var account: AskAccount

    var body: some View {
        ZStack {
            Circle().stroke(Palette.track, lineWidth: 2.4)
            Circle().trim(from: 0, to: account.gauge)
                .stroke(account.gaugeColor, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            RoundBolt()
                .stroke(account.gaugeColor, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                .frame(width: 13, height: 13)
        }
        .frame(width: 24, height: 24)
        .animation(.snappy, value: account.gauge)
    }
}

/// The bolt, a thin fuel gauge and its figure.
struct AskQuotaBadge: View {
    var account: AskAccount

    var body: some View {
        HStack(spacing: 8) {
            RoundBolt()
                .stroke(account.gaugeColor, style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                .frame(width: 16, height: 16)
            AskLevelBar(account: account, height: 6).frame(width: 40)
            Text(verbatim: account.gaugeText)
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText(value: account.gauge))
        }
        .animation(.snappy, value: account.gauge)
        .padding(.horizontal, 14)
        .frame(height: 44)
        .glassBackground(in: Capsule())
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("额度还剩 \(account.gaugeText)", comment: "The share of Ask's allowance left."))
    }
}

struct AskLevelBar: View {
    var account: AskAccount
    var height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(account.gaugeColor).frame(width: max(account.gauge > 0 ? height : 0, geometry.size.width * account.gauge))
            }
        }
        .frame(height: height)
        .animation(.snappy, value: account.gauge)
    }
}

/// Along the top of the input: the allowance running low (once a cycle, closable) or out, and what brings it back.
/// Nothing while there is enough, or while the person asks with their own model.
struct AskQuotaNotice: View {
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @State private var quota = false

    var body: some View {
        Group {
            if let account = ask.balance, ask.isOut {
                out(account)
            } else if let account = ask.balance, ask.showsLow {
                low(account)
            }
        }
        .transition(.opacity)
        .sheet(isPresented: $quota) { AskQuotaSheet() }
    }

    private func low(_ account: AskAccount) -> some View {
        HStack(spacing: 8) {
            title(Text("额度还剩 \(account.gaugeText)", comment: "The share of Ask's allowance left."), color: Palette.warn, account: account)
            Spacer(minLength: 4)
            action(account, filled: false)
            Button { withAnimation(.snappy) { ask.closeLow() } } label: {
                Image(systemName: "xmark")
                    .font(.metaIcon)
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 32, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("关闭"))
            .accessibilityIdentifier("askLowClose")
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .accessibilityIdentifier("askLow")
    }

    private func out(_ account: AskAccount) -> some View {
        let buttons = HStack(spacing: 8) {
            if account.isFree {
                button(String(localized: "开通 Pro"), filled: true) { sheets.openPaywall(.ask) }
                    .accessibilityIdentifier("askOutPro")
            }
            button(String(localized: "加油包"), filled: !account.isFree) { quota = true }
                .accessibilityIdentifier("askOutPack")
        }
        let name = title(Text("额度用完了"), color: Palette.bad, account: account)
        // One line when it fits; the buttons under the words in longer languages.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name
                Spacer(minLength: 4)
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                name
                buttons
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .accessibilityIdentifier("askOut")
    }

    /// What is left, over when it comes back.
    private func title(_ text: Text, color: Color, account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            text.font(.system(size: 14, weight: .heavy)).foregroundStyle(color)
            Text(verbatim: AskQuota.reset(account.resetsAt)).font(.system(size: 12)).foregroundStyle(Palette.ink2)
        }
        .fixedSize()
    }

    /// Pro for the free plan, a pack for the paid ones.
    private func action(_ account: AskAccount, filled: Bool) -> some View {
        account.isFree
            ? button(String(localized: "看看 Pro"), filled: filled) { sheets.openPaywall(.ask) }
            : button(String(localized: "加油包"), filled: filled) { quota = true }
    }

    private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 14, weight: .heavy))
            .foregroundStyle(filled ? Palette.paper : Palette.ink)
            .lineLimit(1)
            .padding(.horizontal, 13)
            .frame(minHeight: 32)
            .background(filled ? Palette.ink : Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? .clear : Palette.line))
            .buttonStyle(.plain)
    }
}

/// The allowance: what is left, what went today, when it comes back, the packs held; and Pro or a pack for more.
struct AskQuotaSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var buying = false
    @State private var message: String?
    @State private var paywall = false
    /// The sheet is as tall as what it shows.
    @State private var height: CGFloat = 420

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("额度").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                if let account = ask.balance {
                    Text(verbatim: AskQuota.plan(account.plan)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                    .accessibilityIdentifier("askQuotaDetailsClose")
            }
            if let account = ask.balance {
                CardGroup {
                    gauge(account).padding(.vertical, 14)
                    RowDivider()
                    row(String(localized: "今天用了"), AskQuota.share(account.today))
                    RowDivider()
                    row(String(localized: "恢复"), Format.weekday(account.resetsAt))
                    if account.bonus >= AskQuota.sliver {
                        RowDivider()
                        row(String(localized: "加油包"), String(localized: "\("+" + AskQuota.share(account.bonus)) · 不过期", comment: "Packs held, as a share of the allowance; they never expire."))
                    }
                }
                if account.isFree {
                    Button(String(localized: "开通 Pro · 额度是现在的 \(AskQuota.multiple(account.proMultiple)) 倍")) { paywall = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("askQuotaPro")
                }
            } else if let failure = ask.accountFailure {
                Text(AskQuota.readError(failure)).font(.system(size: 15)).foregroundStyle(Palette.ink2)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Button {
                Task { await buy() }
            } label: {
                HStack {
                    if buying { ProgressView().tint(Palette.ink) }
                    Text(packTitle)
                }
            }
            .buttonStyle(PrimaryButtonStyle(filled: ask.balance?.isFree == false))
            .disabled(buying || !canBuy)
            .accessibilityIdentifier("askBuyPack")
            if let note = message ?? testPacksGone {
                Text(note).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity)
            }
            Text("出错不扣额度，停下只扣已经用掉的。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.height(height)])
        .task { await ask.refreshAccount(force: true) }
        .sheet(isPresented: $paywall) { PaywallView(reason: .ask) }
    }

    private func gauge(_ account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // The same figure as the badge and the bar: the allowance left, or the packs once it is used up.
                Text(verbatim: account.gaugeText)
                    .font(Typeface.number(52))
                    .foregroundStyle(Palette.ink)
                    .contentTransition(.numericText(value: account.gauge))
                Text(account.onBonus ? String(localized: "加油包") : String(localized: "还剩")).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
            .animation(.snappy, value: account.gauge)
            .accessibilityElement(children: .combine)
            AskLevelBar(account: account, height: 10)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
            Spacer()
            Text(verbatim: value).font(.system(size: 15)).monospacedDigit().foregroundStyle(Palette.ink2)
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    /// While packs are not on sale, a test build takes a free one instead (`AskStore.offersTestPacks`).
    private func buy() async {
        buying = true
        defer { buying = false }
        if ask.offersTestPacks {
            message = await ask.takeTestPack() ? String(localized: "已加上") : String(localized: "没买成，稍后再试")
            return
        }
        message = switch await ask.buyPack() {
        case .purchased: String(localized: "已加上")
        case .pending: String(localized: "等待批准，批准后自动加上")
        case .cancelled: nil
        case .failed: String(localized: "没买成，稍后再试")
        }
    }

    private var canBuy: Bool {
        ask.offersTestPacks ? (ask.balance?.testPacks?.left ?? 0) > 0 : model.pro.product(ProStore.askPack) != nil
    }

    private var testPacksGone: String? {
        ask.offersTestPacks && ask.balance?.testPacks?.left == 0 ? String(localized: "这个月的测试加油包领完了") : nil
    }

    /// "买加油包 · +50% · $0.99": what a pack adds to this plan's allowance, and its price.
    private var packTitle: String {
        guard let adds = ask.balance.map({ "+" + AskQuota.share($0.pack) }) else { return String(localized: "买加油包") }
        if ask.offersTestPacks { return String(localized: "领测试加油包 · \(adds)") }
        guard let price = model.pro.product(ProStore.askPack)?.displayPrice else { return String(localized: "买加油包 · \(adds)") }
        return String(localized: "买加油包 · \(adds) · \(price)", comment: "Buy a pack: what it adds to the allowance, and its price.")
    }
}
