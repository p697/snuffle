import SnuffleKit
import StoreKit
import SwiftUI

/// Show the triggering benefit before the subscription options. Existing owners manage their plan here.
struct PaywallView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptive) private var adaptive
    /// The cat plays on the panel here, so home shows none while this is up.
    @Environment(CatDirector.self) private var director: CatDirector?
    @State private var picked: String?
    @State private var manage = false
    @State private var comparing = false
    @State private var buying = false
    @State private var restoring = false
    @State private var message: String?
    @State private var cat = CatState()
    @State private var sheetWidth: CGFloat = 0
    private let focus: ProPerk?
    private let reason: PaywallReason
    private let didUpgrade: (() -> Void)?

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
        VStack(spacing: 0) {
            header
            GeometryReader { space in
                ScrollView {
                    if usesSplitLayout {
                        HStack(spacing: max(24, adaptive.paneGap)) {
                            poster
                            panel(floatingCard: true).padding(.top, 84)
                        }
                        .padding(.horizontal, 24)
                        .frame(minHeight: space.size.height)
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            poster.padding(.horizontal, 24).frame(maxWidth: 520)
                                .padding(.bottom, adaptive.isShortHeight ? 62 : 82)
                            Spacer(minLength: 0)
                            panel(floatingCard: false)
                        }
                        .frame(minHeight: space.size.height)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(colors.fill.ignoresSafeArea(edges: [.top, .horizontal]))
        .background((usesSplitLayout ? colors.fill : Palette.paper).ignoresSafeArea())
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
        .sheet(isPresented: $comparing) {
            ScrollView {
                VStack(spacing: 12) {
                    HStack {
                        Text("比较全部权益").font(.headline)
                        Spacer()
                        Button { comparing = false } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                            .accessibilityLabel("关闭")
                            .accessibilityIdentifier("closeComparison")
                    }
                    ForEach(ProPerk.ordered(first: focus), id: \.self) { perk in
                        Divider()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(perk.spoken(ask.proTerms)).bold()
                            Text(perk.note(ask.proTerms)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("compare-\(perk.rawValue)")
                    }
                    Text("刷新永远免费。上面这些，开了 Pro 就有。").font(.footnote)
                }
                .padding(24)
                .frame(maxWidth: 520)
            }
            .disableVerticalToolbarIfAvailable()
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

    private var header: some View {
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
            closeButton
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

    private var poster: some View {
        VStack(alignment: .leading, spacing: adaptive.isShortHeight ? 8 : 14) {
            Text(focus?.spoken(ask.proTerms) ?? String(localized: "每天早上，少翻几个后台"))
                .font(.system(size: adaptive.isShortHeight ? 25 : 31, weight: .black))
                .accessibilityIdentifier("perk-\(focus?.rawValue ?? "general")")
                .accessibilityAddTraits(focus == nil ? [] : .isSelected)
            if let focus {
                Text(focus.note(ask.proTerms)).font(.subheadline)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(exampleTitle, systemImage: exampleIcon)
                    Spacer()
                    Text("示例").foregroundStyle(Palette.ink2)
                }
                .font(.system(size: 13, weight: .bold))
                Divider()
                example
            }
            .padding(15)
            .foregroundStyle(Palette.ink)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.ink, lineWidth: 1.5))
            .background(RoundedRectangle(cornerRadius: 16).fill(Palette.ink).offset(y: 4))
            .rotationEffect(.degrees(-1.5))
        }
        .foregroundStyle(colors.ink)
        .padding(.top, adaptive.isShortHeight ? 4 : 12)
    }

    private var exampleIcon: String {
        switch focus {
        case .ask: "bubble.left"
        case .projects: "square.stack"
        case .history: "chart.xyaxis.line"
        case .widgets: "square.grid.2x2"
        case .cat: "pawprint"
        default: "clock"
        }
    }

    private var exampleTitle: String {
        switch focus {
        case .ask: String(localized: "问问")
        case .projects: String(localized: "项目不限")
        case .history: String(localized: "30 天走势")
        case .widgets: String(localized: "小组件")
        case .cat: String(localized: "猫猫的样子")
        case .tasks: String(localized: "每天")
        case nil: String(localized: "8 点早报")
        }
    }

    @ViewBuilder private var example: some View {
        switch focus {
        case .projects:
            HStack {
                ForEach(["Orbit", "Mori", "Pico"], id: \.self) { name in
                    Text(verbatim: name).bold().frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(accent.opacity(0.25), in: Capsule())
                }
            }
        case .ask:
            Text("收入为什么变了？").font(.headline)
            HStack {
                Text("新增")
                Text(verbatim: "+" + Format.percent(0.18)).bold()
                Spacer()
                Text("收入")
                Text(verbatim: "+" + Format.percent(0.24)).bold()
            }
            .font(.subheadline)
        case .tasks:
            Label("每天 8 点给我发早报", systemImage: "sunrise.fill").font(.headline)
            Label("收入为什么变了？", systemImage: "bubble.left").font(.subheadline)
        case .cat:
            HStack {
                ForEach([Color.orange, Color.gray, Color.brown], id: \.self) { color in
                    Image(systemName: "cat.fill").font(.largeTitle).foregroundStyle(color).frame(maxWidth: .infinity)
                }
            }
        case nil:
            HStack(spacing: 8) {
                metric(String(localized: "收入"), Format.money(1286))
                metric(String(localized: "新增"), Format.number(42))
                metric(String(localized: "评论"), Format.number(3))
            }
        case .widgets, .history:
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("收入").font(.caption.bold())
                    Text(verbatim: Format.money(1286)).font(Typeface.number(24))
                }
                Spacer()
                Path { path in
                    for (i, y) in [32, 22, 29, 14, 20, 7, 12, 2].enumerated() {
                        let point = CGPoint(x: i * 12, y: y)
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                .stroke(Palette.ink, style: StrokeStyle(lineWidth: 3, lineJoin: .round))
                .frame(width: 85, height: 36)
            }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.caption.bold()).foregroundStyle(Palette.ink2)
            Text(verbatim: value).font(Typeface.number(25))
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // A verified purchase changes the store before the success animation finishes.
    // Keep the checkout geometry stable until the sheet dismisses.
    private var current: String? { buying ? nil : model.pro.activeProductId }
    private var isLifetime: Bool { current == ProStore.lifetime }

    private var selected: String {
        if let picked, model.pro.product(picked) != nil { return picked }
        return model.pro.product(ProStore.yearly) == nil && model.pro.product(ProStore.monthly) != nil
            ? ProStore.monthly : ProStore.yearly
    }

    private func panel(floatingCard: Bool) -> some View {
        let short = adaptive.isShortHeight
        return VStack(spacing: short ? 5 : 9) {
            VStack(alignment: .leading, spacing: short ? 5 : 9) {
                Label("项目不限，查看 30 天走势", systemImage: "checkmark")
                Label("\(AskQuota.multiple(ask.proTerms.multiple)) 倍问问额度，可接自己的模型", systemImage: "checkmark")
                Label("\(ask.proTerms.proTasks) 个定时任务，支持定时提问", systemImage: "checkmark")
                Button { comparing = true } label: {
                    Text("比较全部权益").underline().font(.footnote).frame(minHeight: 36)
                }
                .accessibilityIdentifier("comparePlans")
                .foregroundStyle(Palette.ink2)
            }
            .font(.system(size: short ? 14 : 15, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            if isLifetime {
                Text("已买断").bold()
                footnote
            } else if let current {
                plan(current, title: current == ProStore.yearly ? String(localized: "按年") : String(localized: "按月"))
            } else {
                plan(ProStore.yearly, title: String(localized: "按年"))
                plan(ProStore.monthly, title: String(localized: "按月"))
                purchaseButton
                footnote
            }
            links
        }
        .foregroundStyle(Palette.ink)
        .readableWidth(520, active: !floatingCard && adaptive.isRegularWidth)
        .padding(.horizontal, 20)
        .padding(.top, short ? 17 : 23)
        .padding(.bottom, 8)
        .catPanel(cat, compact: short, floatingCard: floatingCard)
    }

    private func plan(_ id: String, title: String) -> some View {
        let active = id == (current ?? selected)
        let product = model.pro.product(id)
        return Button {
            picked = id
            message = nil
            model.feedback.select()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                Text(title).bold()
                if current == id {
                    Text("当前").font(.caption.bold())
                } else if id == ProStore.yearly, let savings = model.pro.yearlySavings {
                    Text("省 \(savings)").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(accent, in: Capsule()).foregroundStyle(Palette.onAccent)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(product?.displayPrice ?? "—").font(Typeface.number(21))
                    if id == ProStore.yearly, let product {
                        Text("每月约 \(model.pro.monthlyEquivalent(of: product))").font(.caption).foregroundStyle(Palette.ink2)
                    }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, 14)
            .frame(minHeight: adaptive.isShortHeight ? 47 : 57)
            .background(active ? accent.opacity(0.16) : Palette.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(active ? Palette.ink : Palette.line, lineWidth: active ? 2 : 1))
        }
        .buttonStyle(CardPressStyle())
        .disabled(current != nil || product == nil || buying || restoring)
        .accessibilityAddTraits(active ? .isSelected : [])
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
        if selected == ProStore.yearly {
            if let days = model.pro.availableTrialDays { return String(localized: "免费试用 \(days) 天") }
            return String(localized: "订阅 · \(product.displayPrice)/年")
        }
        return String(localized: "订阅 · \(product.displayPrice)/月")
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
        if selected == ProStore.yearly {
            if let days = model.pro.availableTrialDays {
                return String(localized: "今天不扣费，\(days) 天试用结束前 24 小时取消就不花钱。之后 \(product.displayPrice)/年，自动续期。")
            }
            return String(localized: "\(product.displayPrice)/年，自动续期，到期前 24 小时取消就不再续费。")
        }
        return String(localized: "\(product.displayPrice)/月，自动续期，到期前 24 小时取消就不再续费。")
    }

    private var links: some View {
        HStack(spacing: 12) {
            if !buying, model.pro.subscriptionId != nil {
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
        .lineLimit(1).minimumScaleFactor(0.72)
        .foregroundStyle(Palette.ink2)
        .frame(maxWidth: .infinity)
    }

    private func buy() async {
        guard model.pro.activeProductId == nil, !buying, !restoring, let product = selectedProduct else { return }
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
            dismiss()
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

/// What Pro adds, ordered by the feature that opened the sheet.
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
        case .ask: String(localized: "问问额度")
        case .tasks: String(localized: "\(terms.proTasks) 个定时任务")
        case .projects: String(localized: "项目不限")
        case .history: String(localized: "30 天走势")
        case .widgets: String(localized: "5 款小组件")
        case .cat: String(localized: "20 种以上猫猫与装扮")
        }
    }
}
