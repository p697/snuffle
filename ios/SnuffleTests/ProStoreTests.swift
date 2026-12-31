import SnuffleKit
import StoreKit
import StoreKitTest
import XCTest
@testable import Snuffle

/// Buys Pro against the local StoreKit configuration.
@MainActor
final class ProStoreTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        #if targetEnvironment(simulator)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        try XCTSkipIf(os.majorVersion == 26 && os.minorVersion == 5,
                      "StoreKitTest fails on the iOS 26.5 simulator (SKInternalErrorDomain 3); run on iOS 18 or 26.6+.")
        #endif
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Products", withExtension: "storekit"))
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    func testYearlyTrialUnlocksProUntilItExpires() async throws {
        // The trial lapses on its own, as it does for real: `expireSubscription` is unreliable on the iOS 27.2 simulator
        // (StoreKit keeps reporting the subscription as active about half the time).
        session.timeRate = .oneRenewalEveryTenSeconds
        let store = ProStore()
        await store.loadProducts()
        XCTAssertEqual(Set(store.products.map(\.id)), Set(ProStore.productIds + [ProStore.askPack]))
        let yearly = try XCTUnwrap(store.product(ProStore.yearly))
        XCTAssertEqual(yearly.displayPrice, "$29.99")
        XCTAssertEqual(yearly.subscription?.introductoryOffer?.paymentMode, .freeTrial)
        XCTAssertEqual(store.product(ProStore.monthly)?.displayPrice, "$2.99")
        XCTAssertNil(store.product(ProStore.lifetime))
        XCTAssertEqual(store.trialDays, 7, "the trial length comes from the product, not the UI")
        XCTAssertTrue(store.trialEligible)
        XCTAssertEqual(store.availableTrialDays, 7)
        XCTAssertEqual(store.monthlyEquivalent(of: yearly), "$2.50")
        XCTAssertEqual(store.yearlySavings, Format.percent(1 - 29.99 / (12 * 2.99)))

        let outcome = try await store.purchase(yearly)
        XCTAssertEqual(outcome, .purchased)
        XCTAssertTrue(store.isPro)
        XCTAssertEqual(store.activeProductId, ProStore.yearly)

        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ProStore.yearly })
        try session.disableAutoRenewForTransaction(identifier: transaction.identifier)
        await Self.waitUntilNotPro(store, within: .seconds(20))
        XCTAssertFalse(store.isPro, "an expired subscription takes Pro away")
        XCTAssertFalse(store.trialEligible, "the trial is offered once per Apple account")
        XCTAssertNil(store.availableTrialDays)
    }

    /// A plan that simply lapses sends no `Transaction.updates`; coming back to the app reads it again.
    func testLapsedPlanDropsProOnOpen() async throws {
        session.timeRate = .oneRenewalEveryTenSeconds
        let store = ProStore()
        await store.loadProducts()
        _ = try await store.purchase(try XCTUnwrap(store.product(ProStore.monthly)))
        XCTAssertTrue(store.isPro)
        await store.refreshOnOpen()
        XCTAssertTrue(store.isPro, "a plan still running stays")
        var told = false
        store.onPurchasesChanged = { told = true }

        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ProStore.monthly })
        try session.disableAutoRenewForTransaction(identifier: transaction.identifier)
        await Self.waitUntilNotPro(store, within: .seconds(20)) { await $0.refreshOnOpen() }
        XCTAssertFalse(store.isPro, "a lapsed plan takes Pro away on open")
        XCTAssertNil(store.activeProductId)
        XCTAssertFalse(try XCTUnwrap(UserDefaults(suiteName: SharedContainer.appGroup)).bool(forKey: ProStore.sharedFlag))
        XCTAssertTrue(told, "问问 hears that Pro ended")
    }

    func testStartsFromLastAnswerUntilStoreKitChecks() async throws {
        let shared = try XCTUnwrap(UserDefaults(suiteName: SharedContainer.appGroup))
        shared.set(true, forKey: ProStore.sharedFlag)
        let store = ProStore()
        XCTAssertTrue(store.isPro, "Pro last time: no locked projects while StoreKit is asked")
        await store.refreshEntitlements()
        XCTAssertFalse(store.isPro, "StoreKit finds no purchase")
        XCTAssertFalse(shared.bool(forKey: ProStore.sharedFlag))
    }

    func testAskColdStartAndLateFreeBalances() async throws {
        let purchase = try await session.buyProduct(identifier: ProStore.monthly, options: [])
        guard try await Self.waitForTestPurchase(purchase) else {
            return XCTFail("The StoreKit fixture did not publish the verified monthly purchase")
        }
        let store = ProStore()
        let model = AppModel(credentials: MemoryCredentialStore(), pro: store)
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = false }
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: "askAccount")
        defer { defaults.set(saved, forKey: "askAccount") }

        var free = AskAccount(plan: .free, credits: .init(left: 0, allowance: 200, today: 0, bonus: 0, pack: 500),
                              resetsAt: Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) + 3600), state: .out, proMultiple: 10, features: [:],
                              tasks: 1, byok: false)
        defaults.set(try AskClient.encoder.encode(free), forKey: "askAccount")
        let ask = AskStore(model: model)
        XCTAssertFalse(ask.isOut, "An old free balance must not lock the input on launch")
        let entitlement = await store.askEntitlement()
        let proof = try XCTUnwrap(entitlement, "The first relay request carries the existing monthly subscription")
        XCTAssertEqual(store.activeProductId, ProStore.monthly)

        var paid = free
        paid.plan = .pro
        paid.state = .ok
        paid.credits.allowance = 2000
        paid.credits.left = 1400
        ask.remember(paid, entitlement: proof)
        ask.remember(free, entitlement: nil)
        XCTAssertEqual(ask.account, paid, "An earlier unsigned request cannot replace the subscriber's balance")
        ask.remember(free, entitlement: proof)
        XCTAssertEqual(ask.accountFailure?.code, "plan")
        XCTAssertFalse(ask.isOut)
        XCTAssertEqual(ask.account, paid)
        XCTAssertEqual(try AskClient.decoder.decode(AskAccount.self, from: XCTUnwrap(defaults.data(forKey: "askAccount"))), paid)

        paid.credits.left = 0
        paid.state = .out
        ask.remember(paid, entitlement: proof)
        XCTAssertTrue(ask.isOut, "Confirmed exhaustion still applies to a subscriber")
        XCTAssertNil(ask.accountFailure)

        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ProStore.monthly })
        try session.refundTransaction(identifier: transaction.identifier)
        await Self.waitUntilNotPro(store)
        ask.remember(paid, entitlement: proof)
        XCTAssertNil(ask.account, "A refunded subscription's late answer cannot restore its balance")
        ask.remember(free, entitlement: nil)
        XCTAssertTrue(ask.isOut, "A verified free account is still limited")
        free.resetsAt = .now.addingTimeInterval(-1)
        ask.remember(free, entitlement: nil)
        XCTAssertFalse(ask.isOut, "A finished cycle cannot lock the next one")
    }

    func testLifetimePurchaseIsPro() async throws {
        let store = ProStore()
        await store.loadProducts()
        let legacy = try await session.buyProduct(identifier: ProStore.lifetime, options: [])
        let visible = try await Self.waitForTestPurchase(legacy)
        XCTAssertTrue(visible)
        await store.refreshEntitlements()
        XCTAssertEqual(ProStore.planName(ProStore.lifetime), "lifetime")
        XCTAssertTrue(store.isPro)
        XCTAssertEqual(store.activeProductId, ProStore.lifetime)
        XCTAssertNotNil(store.entitlement, "问问's server reads Pro from the signed transaction")

        let original = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ProStore.lifetime })
        let restored = ProStore()
        let synced = await restored.restore()
        XCTAssertTrue(synced)
        XCTAssertEqual(restored.activeProductId, ProStore.lifetime)
        XCTAssertNotNil(restored.entitlement)
        XCTAssertEqual(session.allTransactions().filter { $0.productIdentifier == ProStore.lifetime }.map(\.identifier), [original.identifier])
    }

    /// A subscriber who buys lifetime is on lifetime, for 问问's server too, even after the subscription renews.
    func testLifetimeOverSubscriptionOutranksIt() async throws {
        let store = ProStore()
        await store.loadProducts()
        _ = try await store.purchase(try XCTUnwrap(store.product(ProStore.monthly)))
        XCTAssertEqual(store.activeProductId, ProStore.monthly)
        XCTAssertEqual(store.subscriptionId, ProStore.monthly)
        XCTAssertTrue(store.subscriptionRenews)

        _ = try await session.buyProduct(identifier: ProStore.lifetime, options: [])
        try session.forceRenewalOfSubscription(productIdentifier: ProStore.monthly)
        try? await Task.sleep(for: .milliseconds(500))
        await store.refreshEntitlements()
        XCTAssertEqual(store.activeProductId, ProStore.lifetime)
        XCTAssertEqual(store.subscriptionId, ProStore.monthly, "the subscription keeps renewing until it is cancelled")
        let latest = await StoreKit.Transaction.latest(for: ProStore.lifetime)
        let lifetime = try XCTUnwrap(latest)
        XCTAssertEqual(store.entitlement, lifetime.jwsRepresentation, "问问's server counts the lifetime plan")
    }

    /// A pack of questions stays unfinished until 问问's server has credited it; it never makes anyone Pro.
    func testPackIsLeftForTheServerToRedeem() async throws {
        let store = ProStore()
        await store.loadProducts()
        XCTAssertEqual(store.product(ProStore.askPack)?.displayPrice, "$1.99")
        let (outcome, id) = try await store.purchasePack()
        XCTAssertEqual(outcome, .purchased)
        var unfinished: [StoreKit.Transaction] = []
        for await result in StoreKit.Transaction.unfinished {
            if case .verified(let transaction) = result, transaction.productID == ProStore.askPack { unfinished.append(transaction) }
        }
        XCTAssertEqual(unfinished.count, 1)
        XCTAssertEqual(id, unfinished.first?.id)
        await store.refreshEntitlements()
        XCTAssertFalse(store.isPro)
        XCTAssertNil(store.entitlement)
        XCTAssertEqual(ProStore.planName(ProStore.askPack), "ask_pack")
    }

    func testRefundTakesProAway() async throws {
        let store = ProStore()
        await store.loadProducts()
        let outcome = try await store.purchase(try XCTUnwrap(store.product(ProStore.monthly)))
        XCTAssertEqual(outcome, .purchased)
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ProStore.monthly })
        try session.refundTransaction(identifier: transaction.identifier)
        await Self.waitUntilNotPro(store)
        XCTAssertFalse(store.isPro, "a refund takes Pro away")
    }

    /// A simulated purchase can complete before the local cache lists it as an existing entitlement.
    private static func waitForTestPurchase(_ purchase: StoreKit.Transaction) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            for await case .verified(let transaction) in StoreKit.Transaction.currentEntitlements {
                if transaction.id == purchase.id, transaction.productID == purchase.productID { return true }
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        return false
    }

    /// StoreKit's local entitlement cache catches up a moment after expiry or refund.
    private static func waitUntilNotPro(_ store: ProStore, within limit: Duration = .seconds(4),
                                        refresh: (ProStore) async -> Void = { await $0.refreshEntitlements() }) async {
        let deadline = ContinuousClock.now + limit
        while store.isPro, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            await refresh(store)
        }
    }

}
