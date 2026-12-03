import SnuffleKit
import StoreKit
import SwiftUI

/// A cited number's 口径: where it came from and what was run to get it.
struct AskCardSheet: View {
    var card: AskCard
    var number: Int
    var step: AskStep?
    var links: [AskLink]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(verbatim: "[\(number)]").font(.system(size: 13, weight: .heavy)).foregroundStyle(Palette.mute)
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(card.label).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink2)
                    Text(card.text(card.value)).font(Typeface.number(56)).foregroundStyle(Palette.ink)
                    if let previous = card.previous {
                        Text(verbatim: [card.previousLabel, card.text(previous)].compactMap { $0 }.joined(separator: " "))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                    }
                    if let note = card.note {
                        Text(note).font(.system(size: 14)).foregroundStyle(Palette.ink2)
                    }
                }
                .padding(.horizontal, 4)
                SectionLabel(String(localized: "口径"))
                CardGroup {
                    HStack(spacing: 12) {
                        if let platform = card.platform {
                            PlatformLogo(platform: platform, size: 32)
                        } else {
                            Image(systemName: card.source == "web" ? "globe" : "clock.arrow.circlepath")
                                .font(.system(size: 14, weight: .bold))
                                .frame(width: 32, height: 32)
                                .background(Palette.pill, in: Circle())
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                            if let step {
                                Text([step.title, step.detail].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Palette.ink2)
                            }
                        }
                    }
                    .padding(.vertical, 10)
                    if let query = step?.query {
                        RowDivider()
                        Text(query)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Palette.ink)
                            .textSelection(.enabled)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if card.source == "web" {
                    ForEach(links, id: \.url) { link in
                        if let url = URL(string: link.url), url.scheme == "https" {
                            OutLink(title: link.title.ifEmpty(url.host() ?? link.url), url: url)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }

    private var source: String {
        if let platform = card.platform { return platform.displayName }
        switch card.source {
        case "web": return String(localized: "网上的公开资料")
        default: return String(localized: "上次刷新的数字")
        }
    }
}

/// What is left to ask with, and buying more.
struct AskQuotaSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var buying = false
    @State private var message: String?
    @State private var paywall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("问问次数").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                Spacer()
                RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
            }
            if let account = ask.account {
                CardGroup {
                    plan(account).padding(.vertical, 12)
                    if account.packs.left > 0 {
                        RowDivider()
                        HStack {
                            Text("加油包").font(.system(size: 15, weight: .semibold))
                            Spacer()
                            Text("还剩 \(account.packs.left) 次").font(.system(size: 15)).foregroundStyle(Palette.ink2)
                        }
                        .frame(minHeight: 48)
                    }
                }
                if account.plan == .free {
                    Button(String(localized: "开通 Pro · 每月 \(AskStore.monthlyQuestions) 次")) { paywall = true }
                        .buttonStyle(PrimaryButtonStyle())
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
            .buttonStyle(PrimaryButtonStyle(filled: ask.account?.plan != .free))
            .disabled(buying || !canBuy)
            .accessibilityIdentifier("askBuyPack")
            if let note = message ?? testPacksGone {
                Text(note).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity)
            }
            Text("停下、出错或没答完的问题不扣次数。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium])
        .task { await ask.refreshAccount(force: true) }
        .sheet(isPresented: $paywall) { PaywallView(reason: .ask) }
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

    private var packTitle: String {
        if ask.offersTestPacks { return String(localized: "买加油包 · \(AskStore.packQuestions) 次 · 测试免费") }
        let price = model.pro.product(ProStore.askPack)?.displayPrice
        return price.map { String(localized: "买加油包 · \(AskStore.packQuestions) 次 · \($0)") } ?? String(localized: "买加油包 · \(AskStore.packQuestions) 次")
    }

    @ViewBuilder
    private func plan(_ account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(planTitle(account)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                // The trial's count stays when packs were added on top of it.
                if account.plan == .free {
                    Text("还剩 \(account.trialLeft) 次").font(.system(size: 15)).foregroundStyle(Palette.ink2)
                } else if account.allowance != nil {
                    Text(Format.percent(account.level)).font(.system(size: 15)).foregroundStyle(Palette.ink2)
                }
            }
            if account.onTrial {
                AskQuotaBadge(account: account).fixedSize()
            } else if account.allowance != nil {
                AskLevelBar(account: account)
            }
            if account.plan != .free, let date = account.allowance?.resetsAt {
                Text("\(date.formatted(.dateTime.month().day())) 恢复", comment: "When a subscriber's monthly questions come back.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            }
        }
    }

    private func planTitle(_ account: AskAccount) -> String {
        switch account.plan {
        case .free: String(localized: "试问")
        case .subscription: String(localized: "Pro 每月 \(AskStore.monthlyQuestions) 次")
        case .lifetime: String(localized: "买断每月 \(AskStore.monthlyQuestions) 次")
        }
    }
}

/// Reporting one answer: a note of their own, and what goes with it.
struct AskReportSheet: View {
    var turnId: UUID
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var sending = false
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("反馈这条回答").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                Spacer()
                RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
            }
            TextField(String(localized: "哪里不对？"), text: $note, axis: .vertical)
                .lineLimit(3...6)
                .focused($focused)
                .font(.system(size: 16))
                .padding(14)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Label("会发送这次的问题、读到的数据和回答，保存 30 天", systemImage: "lock")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
            if failed {
                Text("没发出去，稍后再试").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.warn)
            }
            Button {
                sending = true
                Task {
                    if await ask.report(turnId, note: note) {
                        dismiss()
                    } else {
                        failed = true
                    }
                    sending = false
                }
            } label: {
                Text("发送").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(filled: true))
            .disabled(sending)
            .accessibilityIdentifier("askReportSend")
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium])
        .onAppear { focused = true }
    }
}
