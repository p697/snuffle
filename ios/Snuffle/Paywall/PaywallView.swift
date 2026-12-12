import SnuffleKit
import StoreKit
import SwiftUI

/// Snuffle Pro. Refreshing stays free; Pro adds several times the free 问问 allowance, more scheduled tasks
/// (questions among them), unlimited projects, 30-day history and widgets. A poster of these in giant figures, the one
/// that brought the person here first and inverted, over a panel with the plans.
/// A subscriber sees their plan marked as current, can switch to lifetime and manages the subscription from here.
struct PaywallView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptive) private var adaptive
    /// The cat plays on the panel here, so home shows none while this is up.
    @Environment(CatDirector.self) private var director: CatDirector?
    /// Until the person picks one: yearly, or lifetime for a subscriber.
    @State private var picked: String?
    @State private var manage = false
    /// Set when lifetime was bought over a subscription that still renews: Apple's sheet to cancel it opens, and the
    /// paywall closes after it.
    @State private var closeAfterManage = false
    @State private var buying = false
    @State private var restoring = false
    @State private var message: String?
    @State private var cat = CatState()
    @State private var sheetWidth: CGFloat = 0
    private let focus: ProPerk?
    private let reason: PaywallReason
    private let didUpgrade: (() -> Void)?

    /// Room above the panel for the cat's head once it is out; sized so the compact cat's ears sit cleanly
    /// below the last perk row on short screens such as iPhone Duo's outer display.
    private var catHeadroom: CGFloat { adaptive.isShortHeight ? 66 : 84 }

    init(reason: PaywallReason, didUpgrade: (() -> Void)? = nil) {
        self.reason = reason
        self.didUpgrade = didUpgrade
        focus = ProPerk(reason)
    }

    private var colors: PosterColors { PosterColors(accent: accent, scheme: colorScheme) }
    /// Splits into two columns only when the sheet itself is wide enough (e.g. full-width on Duo inner landscape),
    /// keeping narrower system page sheets in a clean vertical layout.
    private var usesSplitLayout: Bool { adaptive.usesDualPane && (sheetWidth == 0 ? adaptive.contentWidth : sheetWidth) >= 740 }

    var body: some View {
        Group {
            if usesSplitLayout {
                HStack(spacing: max(20, adaptive.paneGap)) {
                    VStack(spacing: 0) {
                        header(showsClose: false)
                        GeometryReader { geometry in
                            poster(height: geometry.size.height)
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            closeButton
                        }
                        .foregroundStyle(colors.ink)
                        .padding(.top, 16)
                        .padding(.trailing, 24)

                        Spacer(minLength: 62)
                        panel(floatingCard: true)
                            .frame(maxWidth: 420)
                        Spacer(minLength: 20)
                    }
                    .padding(.trailing, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    header(showsClose: true)
                    GeometryReader { geometry in
                        poster(height: geometry.size.height)
                    }
                    .padding(.top, adaptive.isShortHeight ? 4 : 8)
                    .padding(.bottom, catHeadroom)
                    panel(floatingCard: false)
                }
            }
        }
        .background(colors.fill.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sheetWidth = $0 }
        .disableVerticalToolbarIfAvailable()
        .presentationDragIndicator(.visible)
        .onAppear {
            Analytics.paywallViewed(reason)
            director?.panelOpened()
        }
        .onDisappear {
            director?.panelClosed()
            if reason == .ask, ask.consented, ask.isOut || ask.balance == nil || ask.accountFailure != nil {
                Task { await ask.refreshAccount(force: true) }
            }
        }
        .manageSubscriptionsSheet(isPresented: $manage)
        .onChange(of: manage) { _, open in
            if !open, closeAfterManage { dismiss() }
        }
        .task {
            if model.pro.products.isEmpty { await model.pro.loadProducts() }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(350))
            cat = CatState(out: true)
        }
    }

    // MARK: Poster

    private func header(showsClose: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(colors.ink)
                .frame(width: 24, height: 24)
                .overlay(RefreshArrow().stroke(colors.fill, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)).frame(width: 14, height: 14))
                .accessibilityHidden(true)
            Text(verbatim: "Snuffle Pro")
                .font(.system(size: 17, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if showsClose { closeButton }
        }
        .foregroundStyle(colors.ink)
        .frame(minHeight: 44)
        .padding(.horizontal, 24)
        .padding(.top, adaptive.isShortHeight && !usesSplitLayout ? 10 : 16)
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.navIcon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.9, dim: 0.7))
        .padding(.trailing, -14)
        .accessibilityLabel("关闭")
        .accessibilityIdentifier("closePaywall")
    }

    /// One ruled row per perk, their figures as large as the height allows.
    private func poster(height: CGFloat) -> some View {
        let perks = ProPerk.ordered(first: focus)
        let perRow = max(24, (height - 2) / CGFloat(perks.count))
        let tight = perRow < 42
        let size = min(96, max(22, perRow - (tight ? 8 : perRow < 56 ? 12 : 18)))
        return VStack(spacing: 0) {
            ForEach(perks, id: \.self) { perk in
                row(perk, size: size, tight: tight)
                    .frame(maxHeight: tight ? perRow : nil)
            }
            Rectangle().fill(colors.ink).frame(height: 2)
        }
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ perk: ProPerk, size: CGFloat, tight: Bool) -> some View {
        let focused = perk == focus
        let terms = ask.proTerms
        return HStack(alignment: .bottom, spacing: 12) {
            Group {
                if let figure = perk.figure(terms) {
                    Text(figure).font(Typeface.number(size))
                } else {
                    Image(systemName: "infinity").font(.system(size: size * 0.74, weight: .black))
                }
            }
            .fixedSize()
            // The line box of a figure this large is mostly air; the row only keeps the digits' height.
            .frame(height: size * 0.84)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: tight ? 0 : 1) {
                Text(perk.label)
                    .font(.system(size: tight ? 12.5 : min(19, max(13.5, size * 0.2)), weight: .heavy))
                Text(perk.note(terms))
                    .font(.system(size: tight ? 10.5 : size < 42 ? 11.5 : 13, weight: .semibold))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.bottom, tight ? 1 : size * 0.06)
        }
        // Small or short screens shrink the figures; the rows tighten with them.
        .padding(.vertical, tight ? 2 : size < 44 ? 3 : size < 60 ? 4 : 8)
        .padding(.horizontal, focused ? 12 : 0)
        .foregroundStyle(focused ? colors.fill : colors.ink)
        .background(focused ? colors.ink : .clear, ignoresSafeAreaEdges: [])
        .padding(.horizontal, focused ? -12 : 0)
        .overlay(alignment: .top) { Rectangle().fill(colors.ink).frame(height: 2) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(perk.spoken(terms))，\(perk.note(terms))", comment: "VoiceOver label of a Pro perk: what Pro gives, then what the free version gives."))
        .accessibilityIdentifier("perk-\(perk.rawValue)")
        .accessibilityAddTraits(focused ? .isSelected : [])
    }

    // MARK: Panel

    /// The plan this person is on, marked on its card and not sold again.
    private var current: String? { model.pro.activeProductId }
    private var isLifetime: Bool { current == ProStore.lifetime }

    private var selected: String { isLifetime ? ProStore.lifetime : (picked ?? (current == nil ? ProStore.yearly : ProStore.lifetime)) }

    private func panel(floatingCard: Bool) -> some View {
        let short = adaptive.isShortHeight && !floatingCard
        return VStack(spacing: 0) {
            if current == nil {
                Text("刷新永远免费。上面这些，开了 Pro 就有。")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, short ? 14 : 22)
            }
            plans
            purchaseButton.padding(.top, short ? 10 : 14)
            footnote.padding(.top, short ? 6 : 8)
            links
        }
        .readableWidth(520, active: !floatingCard && adaptive.isRegularWidth)
        .padding(.horizontal, 20)
        .padding(.top, short ? 20 : 30)
        .padding(.bottom, floatingCard ? 12 : 4)
        .catPanel(cat, compact: short, floatingCard: floatingCard)
    }

    private var plans: some View {
        HStack(spacing: 8) {
            plan(ProStore.monthly, title: String(localized: "按月"), unit: String(localized: "每月"))
            plan(ProStore.yearly, title: String(localized: "按年"), unit: model.pro.product(ProStore.yearly).map { String(localized: "每月约 \(model.pro.monthlyEquivalent(of: $0))") } ?? String(localized: "每年"), badge: model.pro.availableTrialDays.map { String(localized: "先免费 \($0) 天") })
            plan(ProStore.lifetime, title: String(localized: "买断"), unit: String(localized: "一次付清"))
        }
    }

    private func plan(_ id: String, title: String, unit: String, badge: String? = nil) -> some View {
        let isSelected = selected == id
        let isCurrent = current == id
        let short = adaptive.isShortHeight && !usesSplitLayout
        let badge = isCurrent ? String(localized: "当前", comment: "Badge on the paywall's card of the plan the person is subscribed to.") : badge
        return Button {
            guard selected != id else { return }
            picked = id
            message = nil
            model.feedback.select()
        } label: {
            VStack(spacing: short ? 2 : 4) {
                Text(title).font(.system(size: 13, weight: .bold))
                Text(model.pro.product(id)?.displayPrice ?? "—")
                    .font(Typeface.number(short ? 24 : 28))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit).font(.system(size: 11.5)).foregroundStyle(Palette.ink2).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: short ? 76 : 92)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(isSelected ? Palette.ink : Palette.line, lineWidth: isSelected ? 2 : 1))
            .animation(.snappy(duration: 0.22), value: isSelected)
        }
        .buttonStyle(CardPressStyle())
        .disabled(isCurrent || isLifetime)
        // Outside the button, so the badge stays sharp on the dimmed current plan.
        .overlay(alignment: .top) {
            if let badge {
                Text(badge)
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(colors.fill)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2)
                    .background(colors.ink, in: Capsule())
                    .offset(y: -10)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("plan-\(id)")
    }

    // MARK: Purchase

    private var selectedProduct: Product? { model.pro.product(selected) }

    private var purchaseButton: some View {
        Button { Task { await buy() } } label: {
            HStack(spacing: 8) {
                if buying { ProgressView().tint(Palette.paper).controlSize(.small) }
                Text(buying ? String(localized: "处理中…") : callToAction)
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(buying || restoring || isLifetime || selectedProduct == nil || selected == current)
        .accessibilityIdentifier("purchase")
    }

    private var callToAction: String {
        if isLifetime { return String(localized: "已买断") }
        guard let product = selectedProduct else { return model.pro.loadError == nil ? String(localized: "正在获取价格…") : String(localized: "继续") }
        switch selected {
        case ProStore.yearly:
            if let days = model.pro.availableTrialDays { return String(localized: "免费试用 \(days) 天") }
            return String(localized: "订阅 · \(product.displayPrice)/年")
        case ProStore.monthly: return String(localized: "订阅 · \(product.displayPrice)/月")
        default: return String(localized: "买断 · \(product.displayPrice)")
        }
    }

    /// What the selected plan costs and when, right under the button. Errors take its place.
    private var footnote: some View {
        Group {
            if let message {
                Text(message).foregroundStyle(Palette.bad)
            } else if isLifetime {
                Text("你已拥有全部 Pro 权益，无需再次付费。")
            } else if model.pro.products.isEmpty, model.pro.loadError != nil {
                HStack(spacing: 2) {
                    Text("没连上 App Store，价格还没加载出来")
                    Button {
                        model.feedback.tap()
                        Task { await model.pro.loadProducts() }
                    } label: {
                        Text("重试")
                            .font(.system(size: 12.5, weight: .heavy))
                            .foregroundStyle(Palette.ink)
                            .underline()
                            .padding(.horizontal, 6)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.95, dim: 0.7))
                    .accessibilityIdentifier("retryPrices")
                }
            } else if let product = selectedProduct {
                Text(terms(for: product))
            } else {
                Text(verbatim: " ")
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Palette.ink2)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 34)
    }

    private func terms(for product: Product) -> String {
        switch selected {
        case ProStore.yearly:
            if let days = model.pro.availableTrialDays {
                return String(localized: "今天不扣费，\(days) 天试用结束前 24 小时取消就不花钱。之后 \(product.displayPrice)/年，自动续期。")
            }
            return String(localized: "\(product.displayPrice)/年，自动续期，到期前 24 小时取消就不再续费。")
        case ProStore.monthly:
            return String(localized: "\(product.displayPrice)/月，自动续期，到期前 24 小时取消就不再续费。")
        default:
            return String(localized: "只付一次 \(product.displayPrice)，一直能用，不会续费。")
        }
    }

    private var links: some View {
        HStack(spacing: 18) {
            if model.pro.subscriptionId != nil {
                Button { manage = true } label: {
                    Text("管理订阅").frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.96, dim: 0.6))
                .accessibilityIdentifier("manageSubscription")
            } else {
                Button { Task { await restore() } } label: {
                    HStack(spacing: 5) {
                        if restoring { ProgressView().controlSize(.mini) }
                        Text("恢复购买")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.96, dim: 0.6))
                .disabled(restoring || buying)
                .accessibilityIdentifier("restorePurchases")
            }
            Link(destination: URL(string: "https://snuffle.ai/terms")!) {
                Text("使用条款").frame(minHeight: 44).contentShape(Rectangle())
            }
            Link(destination: URL(string: "https://snuffle.ai/privacy")!) {
                Text("隐私政策").frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.ink2)
        .frame(maxWidth: .infinity)
    }

    private func buy() async {
        guard let product = selectedProduct else { return }
        buying = true
        message = nil
        defer { buying = false }
        let trial = product.id == ProStore.yearly && model.pro.availableTrialDays != nil
        do {
            let wasPro = model.pro.isPro
            let outcome = try await model.pro.purchase(product)
            Analytics.purchaseResolved(productId: product.id, reason: reason, trial: trial, outcome: outcome)
            guard outcome == .purchased else { return }
            if !wasPro, model.pro.isPro, !Task.isCancelled { didUpgrade?() }
            await celebrate()
            if product.id == ProStore.lifetime, model.pro.subscriptionRenews {
                closeAfterManage = true
                manage = true
            } else {
                dismiss()
            }
        } catch {
            Analytics.purchaseResolved(productId: product.id, reason: reason, trial: trial, outcome: .failed)
            model.reviews.setback()
            message = String(localized: "没能完成购买：\(error.localizedDescription)")
        }
    }

    /// Paid: the cat hops twice and purrs before the paywall goes.
    private func celebrate() async {
        model.feedback.sale()
        cat = CatState(out: true, reaction: .cheer, reactionToken: cat.reactionToken + 1)
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            model.feedback.purr()
        }
        try? await Task.sleep(for: .milliseconds(250))
    }

    private func restore() async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false }
        message = nil
        let wasPro = model.pro.isPro
        let synced = await model.pro.restore()
        Analytics.restoreResolved(.paywall, restored: model.pro.isPro)
        if model.pro.isPro {
            if synced, !wasPro, !Task.isCancelled { didUpgrade?() }
            model.feedback.success()
            dismiss()
        } else {
            model.feedback.warning()
            message = String(localized: "这个 Apple 账户下没有找到可以恢复的购买")
        }
    }
}

/// What the paywall promises, as the server says it (`AskStore.proTerms`): Pro's allowance for 问问 against the free
/// one, and the scheduled tasks each keeps.
struct ProTerms: Equatable {
    var multiple: Double
    var freeTasks: Int
    var proTasks: Int
}

/// What Pro adds, one poster row each.
enum ProPerk: String, CaseIterable {
    case ask, tasks, projects, history, widgets, cat

    init?(_ reason: PaywallReason) {
        switch reason {
        case .ask: self = .ask
        case .tasks: self = .tasks
        case .projects: self = .projects
        case .history: self = .history
        case .widgets: self = .widgets
        case .cat: self = .cat
        case .general: return nil
        }
    }

    /// The row that brought the person here goes first.
    static func ordered(first: ProPerk?) -> [ProPerk] {
        guard let first else { return allCases }
        return [first] + allCases.filter { $0 != first }
    }

    /// The giant figure; unlimited projects draw the infinity symbol instead.
    func figure(_ terms: ProTerms) -> String? {
        switch self {
        case .ask: "×" + AskQuota.multiple(terms.multiple)
        case .tasks: String(terms.proTasks)
        case .projects: nil
        case .history: "30"
        // The widget families in SnuffleWidgets.swift: three on the home screen (small, medium, large), two on the lock screen.
        case .widgets: "5"
        case .cat: "20+"
        }
    }

    var label: String {
        switch self {
        case .ask: String(localized: "问问额度", comment: "Paywall row after a big ×10: ten times the free allowance of questions to the AI.")
        case .tasks: String(localized: "个定时任务", comment: "Paywall row after a big 10: ten scheduled tasks (a morning brief, a question to the AI on a schedule, reminders).")
        case .projects: String(localized: "个项目", comment: "Paywall row after an infinity sign: unlimited projects.")
        case .history: String(localized: "天走势", comment: "Paywall row after a big 30: 30 days of history charts.")
        case .widgets: String(localized: "款小组件", comment: "Paywall row after a big 4: four widgets.")
        case .cat: String(localized: "种猫猫与装扮", comment: "Paywall row after a big 20+: twenty-plus cat breeds, coats, rare eye colours and accessories.")
        }
    }

    /// What the free version gives instead.
    func note(_ terms: ProTerms) -> String {
        switch self {
        case .ask: String(localized: "是免费版的 \(AskQuota.multiple(terms.multiple)) 倍", comment: "Pro's allowance of questions to the AI against the free version's.")
        case .tasks: String(localized: "能定时提问，免费版 \(terms.freeTasks) 个", comment: "Pro can ask the AI a question on a schedule; the free version keeps this many scheduled tasks.")
        case .projects: String(localized: "免费版最多 \(AppModel.freeProjectLimit) 个", comment: "Projects in the free version.")
        case .history: String(localized: "免费版看 7 天")
        case .widgets: String(localized: "桌面 3 款、锁屏 2 款，免费版没有")
        case .cat: String(localized: "金渐层、布偶、缅因、稀有瞳色与配饰")
        }
    }

    func spoken(_ terms: ProTerms) -> String {
        switch self {
        case .ask: label
        case .tasks: String(localized: "\(terms.proTasks) 个定时任务")
        case .projects: String(localized: "项目不限")
        case .history: String(localized: "30 天走势")
        case .widgets: String(localized: "5 款小组件")
        case .cat: String(localized: "20 种以上猫猫与装扮")
        }
    }
}
