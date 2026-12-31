import Observation
import SnuffleKit
import StoreKit
import WidgetKit

/// Snuffle Pro through StoreKit 2: monthly, yearly (7-day free trial) and legacy lifetime entitlements; and packs of 问问 questions.
@MainActor
@Observable
final class ProStore {
    static let monthly = "ai.snuffle.pro.monthly"
    static let yearly = "ai.snuffle.pro.yearly"
    static let lifetime = "ai.snuffle.pro.lifetime"
    static let productIds = [monthly, yearly]
    /// A consumable pack of questions for 问问. Its transaction stays unfinished until the server has credited it
    /// (`AskStore.refreshAccount`).
    static let askPack = "ai.snuffle.ask.pack"
    /// The widget extension reads this to decide whether to draw numbers or the upgrade note.
    static let sharedFlag = "isPro"

    private static let sharedDefaults = UserDefaults(suiteName: SharedContainer.appGroup)

    private(set) var products: [Product] = []
    /// Until StoreKit answers, what it said last time (`sharedFlag`), so a Pro person's projects never show locked
    /// while the app starts, and a refresh reads them without waiting for StoreKit.
    private(set) var isPro = ProStore.sharedDefaults?.bool(forKey: sharedFlag) ?? false
    /// Lifetime when it was bought, even on top of a subscription; otherwise the subscription.
    private(set) var activeProductId: String?
    /// The subscription among the purchases, and whether it renews: someone who bought lifetime on top of one keeps
    /// paying for it until they cancel it.
    private(set) var subscriptionId: String?
    private(set) var subscriptionRenews = false
    /// The signed transaction behind Pro, which 问问's server checks to give a subscriber their questions.
    private(set) var entitlement: String?
    /// Called when what 问问 may ask with changes: Pro bought, restored, renewed or ended, or a pack bought on another
    /// device or approved later (Ask to Buy). A pack bought here is credited by `AskStore.buyPack` itself.
    @ObservationIgnored var onPurchasesChanged: (() -> Void)?
    private(set) var loadError: String?
    /// Whether this Apple account can still start the yearly plan's free trial. Someone who already had it,
    /// or any subscription in the group, pays from day one.
    private(set) var trialEligible = false

    @ObservationIgnored private var entitlementRead: Task<Transaction?, Never>?
    @ObservationIgnored private var productLoad: Task<Void, Never>?
    @ObservationIgnored private var lastEntitlementAt: Date?
    private var hasReadEntitlements = false
    private var entitlementExpiresAt: Date?
    private nonisolated(unsafe) var updates: Task<Void, Never>?

    deinit {
        updates?.cancel()
    }

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forcePro") { isPro = true }
        #endif
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                if transaction.productID == Self.askPack {
                    self?.onPurchasesChanged?()
                    continue
                }
                await transaction.finish()
                await self?.refreshEntitlements()
                self?.onPurchasesChanged?()
            }
        }
        // Entitlements come from StoreKit's local cache; prices need the network, so they wait past the first frame.
        Task { await refreshEntitlements() }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await loadProducts()
        }
    }

    func product(_ id: String) -> Product? { products.first { $0.id == id } }

    /// "monthly", "yearly" or "lifetime", for analytics.
    nonisolated static func planName(_ productId: String) -> String {
        switch productId {
        case monthly: "monthly"
        case yearly: "yearly"
        case lifetime: "lifetime"
        case askPack: "ask_pack"
        default: "unknown"
        }
    }

    /// Length of the yearly plan's free trial, read from App Store Connect rather than assumed.
    var trialDays: Int? {
        guard let offer = product(Self.yearly)?.subscription?.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        return Self.days(in: offer.period)
    }

    /// The trial this person would actually get: offered on the plan and not used before.
    var availableTrialDays: Int? { trialEligible ? trialDays : nil }

    /// The per-month equivalent displayed alongside the yearly price in the product’s currency.
    func monthlyEquivalent(of product: Product) -> String {
        (product.price / 12).formatted(product.priceFormatStyle)
    }

    var yearlySavings: String? {
        guard let month = product(Self.monthly), let year = product(Self.yearly),
              month.priceFormatStyle.currencyCode == year.priceFormatStyle.currencyCode,
              month.price > 0, year.price < month.price * 12 else { return nil }
        let fraction = 1 - NSDecimalNumber(decimal: year.price / (month.price * 12)).doubleValue
        return Format.percent(fraction)
    }

    nonisolated static func days(in period: Product.SubscriptionPeriod) -> Int {
        switch period.unit {
        case .day: period.value
        case .week: period.value * 7
        case .month: period.value * 30
        case .year: period.value * 365
        @unknown default: period.value
        }
    }

    func loadProducts() async {
        if let productLoad {
            await productLoad.value
            return
        }
        let task = Task {
            defer { productLoad = nil }
            loadError = nil
            do {
                products = try await Product.products(for: Self.productIds + [Self.askPack])
                loadError = products.allSatisfy({ $0.id == Self.askPack }) ? String(localized: "暂时拿不到价格，请稍后再试") : nil
            } catch {
                loadError = String(localized: "暂时拿不到价格：\(error.localizedDescription)")
            }
            await refreshTrialEligibility()
        }
        productLoad = task
        await task.value
    }

    private func refreshTrialEligibility() async {
        trialEligible = await product(Self.yearly)?.subscription?.isEligibleForIntroOffer ?? false
    }

    /// How the purchase sheet ended. Only `.purchased` unlocks Pro; an unverified transaction counts as failed.
    func purchase(_ product: Product) async throws -> Analytics.PurchaseOutcome {
        guard Self.productIds.contains(product.id) else { return .failed }
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification else { return .failed }
            await transaction.finish()
            // Local StoreKit can confirm a purchase before its entitlement becomes visible.
            // Give the verified receipt time to appear without unlocking from the product alone.
            let deadline = ContinuousClock.now + .seconds(3)
            await refreshEntitlements()
            while activeProductId == nil, ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                await refreshEntitlements()
            }
            onPurchasesChanged?()
            return .purchased
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .failed
        }
    }

    /// Buys a pack of questions. The transaction is left unfinished until 问问's server has credited it to the Apple
    /// Account.
    func purchasePack() async throws -> (outcome: Analytics.PurchaseOutcome, id: UInt64?) {
        guard let product = product(Self.askPack) else { return (.failed, nil) }
        switch try await product.purchase() {
        case .success(.verified(let transaction)):
            return (.purchased, transaction.id)
        case .pending:
            return (.pending, nil)
        case .userCancelled:
            return (.cancelled, nil)
        default:
            return (.failed, nil)
        }
    }

    /// Whether this build is not from the App Store: TestFlight, Xcode or the simulator. Only those take 问问's free
    /// test packs. A build whose origin cannot be read counts as one from the App Store.
    nonisolated static func isTestBuild() async -> Bool {
        #if DEBUG || targetEnvironment(simulator)
        return true
        #else
        // Development builds carry their provisioning profile; App Store and TestFlight builds do not.
        if Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil { return true }
        guard case .verified(let transaction)? = try? await AppTransaction.shared else { return false }
        return transaction.environment != .production
        #endif
    }

    /// Refresh even after cancellation. Callers waiting for this particular restore
    /// must distinguish a completed sync from an unrelated entitlement change.
    @discardableResult
    func restore() async -> Bool {
        let synced = (try? await AppStore.sync()) != nil
        await refreshEntitlements()
        onPurchasesChanged?()
        return synced
    }

    /// A relay request must wait for the local StoreKit proof, including on a cold start. Prices and renewal
    /// preferences can need the network and are independent of that proof.
    func askEntitlement(refresh: Bool = false) async -> String? {
        if refresh || !hasReadEntitlements || entitlementRead != nil || entitlementExpiresAt.map({ $0 <= .now }) == true {
            _ = await readEntitlements()
        }
        return entitlement
    }

    /// Back on screen. A plan that lapsed while the app was away sends no `Transaction.updates`, so StoreKit is read
    /// again; 问问 hears about it only when the plan changed.
    func refreshOnOpen() async {
        if let lastEntitlementAt, Date.now.timeIntervalSince(lastEntitlementAt) < 2 { return }
        let plan = activeProductId
        await refreshEntitlements()
        if activeProductId != plan { onPurchasesChanged?() }
    }

    func refreshEntitlements() async {
        // A purchase or refund may arrive during an older read. Scan again after that read completes.
        if let entitlementRead { _ = await entitlementRead.value }
        let subscription = await readEntitlements()
        let proof = entitlement
        let renews = if let subscription { await Self.renews(subscription) } else { false }
        if entitlement == proof { subscriptionRenews = renews }
        await refreshTrialEligibility()
    }

    private func readEntitlements() async -> Transaction? {
        if let entitlementRead { return await entitlementRead.value }
        let read = Task {
            defer { entitlementRead = nil }
            return await loadEntitlements()
        }
        entitlementRead = read
        return await read.value
    }

    private func loadEntitlements() async -> Transaction? {
        var lifetime: String?
        var subscription: (transaction: Transaction, jws: String)?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  Self.productIds.contains(transaction.productID) || transaction.productID == Self.lifetime,
                  transaction.revocationDate == nil else { continue }
            if transaction.productID == Self.lifetime {
                lifetime = result.jwsRepresentation
            } else {
                subscription = (transaction, result.jwsRepresentation)
            }
        }
        // Lifetime outranks a subscription, however recently that renewed, so 问问's server counts the lifetime plan.
        entitlementExpiresAt = lifetime == nil ? subscription?.transaction.expirationDate : nil
        entitlement = lifetime ?? subscription?.jws
        var active = lifetime != nil ? Self.lifetime : subscription?.transaction.productID
        subscriptionId = subscription?.transaction.productID
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-forcePro") { active = active ?? Self.lifetime }
        #endif
        activeProductId = active
        let flipped = isPro != (active != nil)
        if !hasReadEntitlements || flipped {
            isPro = active != nil
            Analytics.setPro(isPro)
            Self.sharedDefaults?.set(isPro, forKey: Self.sharedFlag)
            // Widgets draw numbers or the upgrade note from `sharedFlag`.
            if flipped { WidgetCenter.shared.reloadAllTimelines() }
        }
        hasReadEntitlements = true
        lastEntitlementAt = .now
        return subscription?.transaction
    }

    private static func renews(_ transaction: Transaction) async -> Bool {
        guard case .verified(let info)? = await transaction.subscriptionStatus?.renewalInfo else { return false }
        return info.willAutoRenew
    }
}
