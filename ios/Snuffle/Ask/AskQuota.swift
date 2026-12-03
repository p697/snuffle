import SnuffleKit
import SwiftUI

/// 问问's week in words: shares of a week, never points (`server/PROTOCOL.md`, "Quota").
enum AskQuota {
    /// Under this a share or a bonus is nothing worth showing.
    static let sliver = 0.005

    /// "76%" to the whole percent, or "不到 1%" for a sliver above nothing.
    static func share(_ value: Double) -> String {
        if value > 0, value < sliver { return String(localized: "不到 \(Format.percent(0.01))", comment: "Less than 1% of the week.") }
        return Format.percent(max(0, (value * 100).rounded()) / 100)
    }

    /// What packs hold or add, in weeks of the plan: "+53%" of a week, or "约 5 周".
    static func weeks(_ weeks: Double) -> String {
        if weeks < 1 { return "+" + share(weeks) }
        return String(localized: "约 \(Int(weeks.rounded())) 周", comment: "About this many weeks of Ask's quota, from packs.")
    }

    /// "周一 09:00 恢复": when the week comes back.
    static func reset(_ date: Date) -> String {
        String(localized: "\(Format.weekday(date)) 恢复", comment: "When Ask's weekly quota comes back: a weekday and a time.")
    }

    /// "10" in "×10": a paid week against a free one.
    static func multiple(_ value: Double) -> String { Format.decimal(value) }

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
    /// Packs go on once the week is used up.
    var onBonus: Bool { week.left <= 0 && bonus.weeks >= AskQuota.sliver }
    /// The gauge: the week left, or the bonus once the week is used up.
    var gauge: Double { onBonus ? min(1, bonus.weeks) : week.left }
    /// The gauge's figure: "76%", or the bonus ("+53%") once the week is used up.
    var gaugeText: String { onBonus ? AskQuota.weeks(bonus.weeks) : AskQuota.share(week.left) }
}

/// What questions count against, at the top of 问问: the week (opening it), or the person's own model, which counts
/// nothing.
struct AskQuotaButton: View {
    @Environment(AskStore.self) private var ask
    @Binding var quota: Bool

    var body: some View {
        if let own = ask.ownModel {
            Label(own.model.provider.name, systemImage: "key.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.line))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("用自己的模型：\(own.model.provider.name)"))
        } else if ask.consented, let account = ask.account {
            Button { quota = true } label: { AskQuotaBadge(account: account) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askQuota")
        }
    }
}

/// A thin fuel gauge and its figure.
struct AskQuotaBadge: View {
    var account: AskAccount

    var body: some View {
        HStack(spacing: 7) {
            AskLevelBar(account: account, height: 6).frame(width: 40)
            Text(verbatim: account.gaugeText)
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText(value: account.gauge))
        }
        .animation(.snappy, value: account.gauge)
        .padding(.horizontal, 12)
        .frame(minHeight: 32)
        .background(Palette.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.line))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("本周额度还剩 \(account.gaugeText)", comment: "The share of Ask's week left."))
    }
}

struct AskLevelBar: View {
    var account: AskAccount
    var height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(color).frame(width: max(account.gauge > 0 ? height : 0, geometry.size.width * account.gauge))
            }
        }
        .frame(height: height)
        .animation(.snappy, value: account.gauge)
    }

    private var color: Color {
        switch account.state {
        case .ok: Palette.ink
        case .low: Palette.warn
        case .out: Palette.bad
        }
    }
}

/// Over the input: the week running low (once a week, closable) or out, and what brings it back. Nothing while there is
/// enough, or while the person asks with their own model.
struct AskQuotaNotice: View {
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @State private var quota = false

    var body: some View {
        Group {
            if let account = ask.account, ask.isOut {
                out(account)
            } else if let account = ask.account, ask.showsLow {
                low(account)
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .animation(.snappy, value: ask.isOut)
        .animation(.snappy, value: ask.showsLow)
        .sheet(isPresented: $quota) { AskQuotaSheet() }
    }

    private func low(_ account: AskAccount) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("本周额度还剩 \(account.gaugeText)", comment: "The share of Ask's week left.")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                Text(verbatim: AskQuota.reset(account.week.resetsAt)).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            }
            Spacer(minLength: 8)
            action(account, filled: false)
            Button { withAnimation(.snappy) { ask.closeLow() } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 32, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("关闭"))
            .accessibilityIdentifier("askLowClose")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityIdentifier("askLow")
    }

    private func out(_ account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("本周额度用完了").font(.system(size: 15, weight: .heavy)).foregroundStyle(Palette.ink)
                Text(verbatim: AskQuota.reset(account.week.resetsAt)).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            }
            HStack(spacing: 8) {
                if account.isFree {
                    button(String(localized: "开通 Pro"), filled: true) { sheets.openPaywall(.ask) }
                        .accessibilityIdentifier("askOutPro")
                }
                button(String(localized: "加油包"), filled: !account.isFree) { quota = true }
                    .accessibilityIdentifier("askOutPack")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.line))
        .accessibilityIdentifier("askOut")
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
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(filled ? Palette.ink : Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? .clear : Palette.line))
            .buttonStyle(.plain)
    }
}

/// The week: what is left, what went today, when it comes back, the packs held; and Pro or a pack for more.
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
                Text("本周额度").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                if let account = ask.account {
                    Text(verbatim: AskQuota.plan(account.plan)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
                }
                Spacer()
                RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
            }
            if let account = ask.account {
                CardGroup {
                    gauge(account).padding(.vertical, 14)
                    RowDivider()
                    row(String(localized: "今天用了"), AskQuota.share(account.week.today))
                    RowDivider()
                    row(String(localized: "恢复"), Format.weekday(account.week.resetsAt))
                    if account.bonus.weeks >= AskQuota.sliver {
                        RowDivider()
                        row(String(localized: "加油包"), String(localized: "\(AskQuota.weeks(account.bonus.weeks)) · 不过期", comment: "Packs held, in weeks of the plan, which never expire."))
                    }
                }
                if account.isFree {
                    Button(String(localized: "开通 Pro · 额度是现在的 \(AskQuota.multiple(account.proMultiple)) 倍")) { paywall = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("askQuotaPro")
                }
            } else if ask.accountFailure != nil {
                Text("连不上 snuffle.ai，检查网络后再试").font(.system(size: 15)).foregroundStyle(Palette.ink2)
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
            .buttonStyle(PrimaryButtonStyle(filled: ask.account?.isFree == false))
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
                Text(verbatim: AskQuota.share(account.week.left))
                    .font(Typeface.number(52))
                    .foregroundStyle(Palette.ink)
                    .contentTransition(.numericText(value: account.week.left))
                Text("还剩").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
            .animation(.snappy, value: account.week.left)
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
        ask.offersTestPacks ? (ask.account?.testPacks?.left ?? 0) > 0 : model.pro.product(ProStore.askPack) != nil
    }

    private var testPacksGone: String? {
        ask.offersTestPacks && ask.account?.testPacks?.left == 0 ? String(localized: "这个月的测试加油包领完了") : nil
    }

    /// "买加油包 · +53% · $0.99": what a pack adds to this plan's week, and its price.
    private var packTitle: String {
        guard let adds = ask.account.map({ AskQuota.weeks($0.pack.weeks) }) else { return String(localized: "买加油包") }
        if ask.offersTestPacks { return String(localized: "领测试加油包 · \(adds)") }
        guard let price = model.pro.product(ProStore.askPack)?.displayPrice else { return String(localized: "买加油包 · \(adds)") }
        return String(localized: "买加油包 · \(adds) · \(price)", comment: "Buy a pack: what it adds to the week, and its price.")
    }
}
