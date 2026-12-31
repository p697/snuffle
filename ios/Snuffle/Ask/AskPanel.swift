import SnuffleKit
import SwiftUI

extension View {
    /// 问问's one sheet, from its quota button, the low or out notice and 设置.
    func askPanel(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) { AskPanel() }
    }
}

/// 问问's sheet: the allowance and what brings more, the model and the notes. It is as tall as that summary; dragged
/// up, or with 记得的事 tapped, it takes the screen and the notes open in place. The model page pushes inside it.
struct AskPanel: View {
    private enum Page: Hashable { case model }

    @State private var path: [Page] = []
    /// The summary's height, which the short detent follows.
    @State private var fit: CGFloat = 480
    @State private var detent = PresentationDetent.height(480)
    /// Where it stood before the model page took the screen, to go back to.
    @State private var beforePush: PresentationDetent?

    var body: some View {
        NavigationStack(path: $path) {
            AskPanelPage(expanded: detent == .large, fit: $fit) {
                withAnimation(.snappy) { detent = detent == .large ? .height(fit) : .large }
            } openModel: {
                path.append(.model)
            }
            .navigationDestination(for: Page.self) { _ in AskModelView() }
        }
        .presentationDetents([.height(fit), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onChange(of: fit) { if detent != .large { detent = .height(fit) } }
        .onChange(of: path.isEmpty) { _, root in
            if root {
                detent = beforePush ?? .height(fit)
                beforePush = nil
            } else {
                beforePush = detent
                detent = .large
            }
        }
    }
}

private struct AskPanelPage: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    var expanded: Bool
    @Binding var fit: CGFloat
    var toggleMemory: () -> Void
    var openModel: () -> Void
    @State private var retrying = false
    @State private var confirmingRevocation = false
    @State private var buying = false
    @State private var message: String?
    @State private var paywall = false

    var body: some View {
        ScrollViewReader { reader in panel(reader) }
    }

    private var showsAllowance: Bool { model.settings.demoMode || ask.consented }

    private func panel(_ reader: ScrollViewProxy) -> some View {
        let provider = ask.ownModel?.model.provider
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                summary(provider)
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fit = $0 }
                if expanded {
                    MemoryEditor(reader: reader)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .sheetPage()
        .alert("停止向 AI 分享数据？", isPresented: $confirmingRevocation) {
            Button("取消", role: .cancel) {}
            Button("停止共享", role: .destructive) { ask.revokeConsent() }
                .accessibilityIdentifier("askConfirmRevoke")
        } message: {
            Text("正在进行的提问会停止。再次允许前，定时提问也不会发送。已有对话和记忆会保留。")
        }
        .sheet(isPresented: $paywall) { PaywallView(reason: .ask) }
        .task(id: model.pro.isPro) {
            guard showsAllowance, provider == nil else { return }
            if model.pro.product(ProStore.askPack) == nil { await model.pro.loadProducts() }
            await ask.refreshAccount(force: ask.balance == nil, fromPanel: true)
        }
    }

    private func summary(_ provider: AskOwnModel.Provider?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("问问").font(Typeface.title(28)).foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                if let account = showsAllowance ? ask.balance : nil {
                    Text(verbatim: AskQuota.plan(account.plan))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Palette.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Palette.line))
                }
                Spacer()
                RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                    .accessibilityIdentifier("askSettingsClose")
            }
            if let provider {
                own(provider)
            } else {
                if model.settings.demoMode {
                    Text("示例分析免费，自由提问使用本期额度。购买会计入你的真实账户。")
                        .font(.system(size: 14)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                allowance
                if showsAllowance, let account = ask.balance { actions(account) }
            }
            rows(provider)
        }
    }

    // MARK: Allowance

    private var allowance: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !showsAllowance {
                Text("启用问问后可查看额度。").font(.system(size: 15)).foregroundStyle(Palette.ink2)
            } else if let account = ask.balance {
                gauge(account)
            } else if let failure = ask.accountFailure {
                Text(AskQuota.readError(failure)).font(.system(size: 15)).foregroundStyle(Palette.ink2)
                Button("重试") {
                    retrying = true
                    Task {
                        await ask.refreshAccount(force: true, fromPanel: true)
                        retrying = false
                    }
                }
                .buttonStyle(.bordered)
                .tint(Palette.ink)
                .disabled(retrying)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 110)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func gauge(_ account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: account.gaugeText)
                    .font(Typeface.number(60))
                    .foregroundStyle(account.gaugeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText(value: account.available))
                Text(account.credits.bonus > 0 ? String(localized: "合计可用") : String(localized: "还剩"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
            }
            .animation(.snappy, value: account.available)
            .accessibilityElement(children: .combine)
            AskLevelBar(account: account, height: 10)
            if account.credits.bonus > 0 {
                HStack(alignment: .top, spacing: 14) {
                    metric(String(localized: "本期剩余"), AskQuota.share(account.left))
                    metric(String(localized: "加油包（不过期）"), AskQuota.share(account.bonus))
                }
            }
            HStack(alignment: .top, spacing: 14) {
                metric(String(localized: "今天用了"), AskQuota.share(account.today))
                metric(String(localized: "恢复"), Format.weekday(account.resetsAt))
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.ink2)
            Text(verbatim: value).font(.system(size: 15, weight: .bold)).monospacedDigit().foregroundStyle(Palette.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Pro first for the free plan; a pack for every plan, the free one included.
    private func actions(_ account: AskAccount) -> some View {
        VStack(spacing: 10) {
            if account.isFree {
                Button(String(localized: "开通 Pro · 额度是现在的 \(AskQuota.multiple(account.proMultiple)) 倍")) { paywall = true }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("askQuotaPro")
            }
            Button {
                Task { await buy() }
            } label: {
                HStack {
                    if buying { ProgressView().tint(account.isFree ? Palette.ink : Palette.paper) }
                    Text(packTitle(account))
                }
            }
            .buttonStyle(PrimaryButtonStyle(filled: !account.isFree))
            .disabled(buying || !canBuy)
            .accessibilityIdentifier("askBuyPack")
            if let note = message ?? testPacksGone {
                Text(note).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2)
            }
        }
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
        case .credited: String(localized: "已加上")
        case .processing: String(localized: "已购买，额度正在到账，请勿重复购买。")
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

    /// "买加油包 · +50% · $1.99": what a pack adds to this plan's allowance, and its price.
    private func packTitle(_ account: AskAccount) -> String {
        let adds = "+" + AskQuota.share(account.pack)
        if ask.offersTestPacks { return String(localized: "领测试加油包 · \(adds)") }
        guard let price = model.pro.product(ProStore.askPack)?.displayPrice else { return String(localized: "买加油包 · \(adds)") }
        return String(localized: "买加油包 · \(adds) · \(price)", comment: "Buy a pack: what it adds to the allowance, and its price.")
    }

    // MARK: Own model

    /// Asking with a key of their own counts nothing, so there is no allowance to show or buy.
    private func own(_ provider: AskOwnModel.Provider) -> some View {
        HStack(spacing: 14) {
            AskProviderMark(provider: provider, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: provider.name).font(Typeface.title(24)).foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("用自己的 Key，不扣额度").font(.system(size: 13)).foregroundStyle(Palette.ink2)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Model and notes

    private func rows(_ provider: AskOwnModel.Provider?) -> some View {
        CardGroup {
            Button(action: openModel) {
                row(String(localized: "模型"), value: provider?.name ?? String(localized: "官方"), chevron: "chevron.forward") {
                    AskProviderMark(provider: provider)
                }
            }
            .accessibilityIdentifier("settingsAskModel")
            RowDivider()
            Button(action: toggleMemory) {
                row(String(localized: "记得的事"), value: Format.number(ask.memory.notes.count), chevron: "chevron.up", flipped: expanded) {
                    RowIcon(symbol: "brain")
                }
            }
            .accessibilityIdentifier("settingsAskMemory")
            .accessibilityAddTraits(expanded ? .isSelected : [])
            if ask.hasSharingConsent {
                RowDivider()
                Button { confirmingRevocation = true } label: {
                    HStack(spacing: 10) {
                        RowIcon(symbol: "hand.raised").accessibilityHidden(true)
                        Text("停止向 AI 分享数据").font(.system(size: 16, weight: .semibold))
                        Spacer()
                    }
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("askRevokeConsent")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.ink)
    }

    private func row(_ title: String, value: String, chevron: String, flipped: Bool = false, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 10) {
            icon().accessibilityHidden(true)
            Text(title).font(.system(size: 16, weight: .semibold))
            Spacer(minLength: 4)
            Text(verbatim: value).font(.system(size: 15)).foregroundStyle(Palette.ink2).lineLimit(1)
            Image(systemName: chevron)
                .font(.metaIcon)
                .foregroundStyle(Palette.mute)
                .rotationEffect(.degrees(flipped ? 180 : 0))
                .accessibilityHidden(true)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

/// The mark follows the provider that actually answers. An incomplete own-key configuration still uses official.
struct AskProviderMark: View {
    var provider: AskOwnModel.Provider?
    var size: CGFloat = 34

    private var markSize: CGFloat { provider == nil ? size : size * 0.62 }

    var body: some View {
        Group {
            if let provider {
                if provider == .custom {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: size * 0.44, weight: .semibold))
                } else {
                    Image("model-" + provider.rawValue)
                        .renderingMode(.template).resizable().scaledToFit()
                }
            } else {
                Image("logo-snuffle").resizable()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.29))
            }
        }
        .foregroundStyle(Palette.ink)
        .frame(width: markSize, height: markSize)
        .frame(width: size, height: size)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: size * 0.29))
        .accessibilityHidden(true)
    }
}
