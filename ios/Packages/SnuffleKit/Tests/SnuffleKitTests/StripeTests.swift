import Foundation
import Testing
@testable import SnuffleKit

extension LiveProviderTests {
    @Test func stripeOAuthBindsStateAndSharesOneRotationAcrossBrokers() async throws {
        let store = MemoryCredentialStore()
        let live = provider(store: store)
        let auth = StripeOAuth(clientId: "fixture", live: false)
        let callback = URL(string: "https://snuffle.ai/oauth/stripe?code=ac_fixture&state=good")!
        let endpoint = "snuffle.ai/api/v1/stripe/oauth"
        StubProtocol.reset([endpoint: (200, #"{"access":"old","refresh":"old-refresh","livemode":false,"account":"acct_fixture"}"#)])
        await #expect(throws: SourceError.unauthorized(.stripe)) {
            try await auth.exchange(callback: callback, state: "wrong", http: live.http)
        }
        #expect(StubProtocol.seen.isEmpty)
        var token = try await auth.exchange(callback: callback, state: "good", http: live.http)
        #expect(token.accountRef == "test:acct_fixture")
        token.expiresAt = .distantPast
        try store.save(.oauth(token), for: posthogAccount)
        let widget = TokenBroker(store: store, http: live.http)
        StubProtocol.reset([endpoint: (200, #"{"access":"new","refresh":"new-refresh","livemode":false,"account":"acct_fixture"}"#),
                            "api.stripe.com/v1/subscriptions/search": (200, #"{"total_count":1}"#)])
        var project = Project(name: "Demo", tint: .ink)
        project.setLink(.stripe, SourceLink(connector: .stripe, connectionId: posthogAccount, resourceId: "test:acct_fixture", name: "Demo"))
        async let credential = widget.fresh(posthogAccount, for: .stripe)
        let counts = try await live.stripe(project).subscriptions(at: Date())
        guard case .oauth(let saved) = try await credential else { Issue.record("Expected OAuth"); return }
        #expect(saved.refreshToken == "new-refresh")
        #expect(counts.active == 1)
        #expect(StubProtocol.seen.filter { $0.url?.host == "snuffle.ai" }.count == 1)
        #expect(StubProtocol.seen.filter { $0.value(forHTTPHeaderField: "Authorization") == "Bearer new" }.count == 2)
        StubProtocol.reset([endpoint: (200, #"{"access":"bad","refresh":"bad","livemode":false,"account":"acct_other"}"#)])
        await #expect(throws: SourceError.unauthorized(.stripe)) {
            try await widget.fresh(posthogAccount, for: .stripe, force: true)
        }
        #expect(try store.credential(for: posthogAccount) == .oauth(saved))
    }

    @Test func stripeTotalsRefundDatesAndToolPrivacy() async throws {
        let live = provider(store: MemoryCredentialStore([posthogAccount: .token(APIToken(value: "fixture"))]))
        let now = Int(live.now().timeIntervalSince1970)
        let payment = #"{"id":"charge-private","created":\#(now - 86400),"currency":"jpy","status":"succeeded","captured":true,"amount":900,"amount_captured":850,"billing_details":{"address":{"country":"JP"},"email":"private"},"balance_transaction":{"amount":850,"net":818,"currency":"jpy"}}"#
        let declined = #"{"id":"failed","created":\#(now),"currency":"jpy","status":"failed","captured":false,"amount":700}"#
        let refund = #"{"id":"refund-private","created":\#(now),"currency":"jpy","status":"succeeded","amount":250,"balance_transaction":{"amount":-250,"net":-250,"currency":"jpy"}}"#
        StubProtocol.reset(["api.stripe.com/v1/charges": (200, #"{"data":[\#(payment),\#(declined)],"has_more":false}"#),
                            "api.stripe.com/v1/refunds": (200, #"{"data":[\#(refund)],"has_more":false}"#)])
        var project = Project(name: "Shop", tint: .ink)
        project.setLink(.stripe, SourceLink(connector: .stripe, connectionId: posthogAccount, resourceId: "test", name: "Demo", details: ["currency": .string("JPY")]))
        project.metrics.revenue = .stripe
        let snapshot = await live.refresh(project, metrics: Set(Metric.sales), previous: nil).snapshot
        #expect(snapshot.revenueSource == .stripe)
        #expect(snapshot.values[.revenue] == -250)
        #expect(snapshot.values[.revenueWeek] == 600)
        #expect(snapshot.values[.ordersWeek] == 1)
        let detail = try await live.salesDays(for: project, now: live.now())
        #expect(detail[0].refunds == 1 && detail[1].proceeds == 818 && detail[1].sales.first?.country == "JP")
        let result = await live.ask(AskToolCall(id: "test", name: "stripe_revenue", arguments: [:]), projects: [project], cache: RefreshCache())
        #expect(result.failure == nil && result.source == .stripe)
        #expect(result.output.contains("JPY") && !result.output.contains("private"))
        let output = try #require(JSONValue.parse(result.output))
        let today = try #require(output["rows"]?.items?.last?.items)
        #expect(output["columns"]?.items?.compactMap(\.string) == ["day", "revenue", "grossPayments", "orders", "refunds", "refundedAmount", "proceeds"])
        #expect(today[1].double == -250 && today[2].double == 0 && today[4].int == 1 && today[5].double == 250)
        #expect(output["days"] == 28 && output["partialDay"] == "2026-11-20")
        #expect(output["sums"] == ["grossPayments": 850, "orders": 1, "refunds": 1, "refundedAmount": 250,
                                    "revenue": 600, "proceeds": 568])
        let breakdown = await live.ask(AskToolsTests.call("revenue_breakdown", #"{"days":1}"#), projects: [project], cache: RefreshCache())
        let amounts = try #require(JSONValue.parse(breakdown.output))
        #expect(amounts["currency"]?.string == "JPY" && amounts["refunds"]?["amount"]?.int == 250)
        #expect(amounts["total"]?["revenue"]?.int == -250 && amounts["total"]?["revenuePerOrder"] == .null)
        #expect(amounts["total"]?["ordersBefore"]?.int == 1 && amounts["total"]?["revenuePerOrderBefore"]?.int == 850)
        #expect(amounts["byCountry"] != nil && !breakdown.output.contains("private"))
        let second = await live.refresh(project, metrics: Set(Metric.sales), previous: snapshot)
        #expect(second.snapshot.values[.revenueWeek] == 600)
        let last = StubProtocol.lock.withLock { StubProtocol.seen.suffix(2).compactMap(\.url) }
        let start = String(Int(AskDay(live.now(), in: .gmt).start(in: .gmt).timeIntervalSince1970))
        #expect(last.count == 2 && last.allSatisfy {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.contains(.init(name: "created[gte]", value: start)) == true
        })
        project.unlink(.stripe)
        #expect(project.metrics.revenue == .none && !Metric.revenue.isAvailable(in: project))
    }

    @Test func stripeSumsKeepUnknownFeesAndHonorTheReadWindow() async throws {
        let live = provider(store: MemoryCredentialStore([posthogAccount: .token(APIToken(value: "fixture"))]))
        let now = Int(live.now().timeIntervalSince1970)
        let payment = #"{"id":"private","created":\#(now - 6 * 86400),"currency":"usd","status":"succeeded","captured":true,"amount":825}"#
        StubProtocol.reset(["api.stripe.com/v1/charges": (200, #"{"data":[\#(payment)],"has_more":false}"#),
                            "api.stripe.com/v1/refunds": (200, #"{"data":[],"has_more":false}"#)])
        var shop = Project(name: "Shop", tint: .ink)
        shop.setLink(.stripe, SourceLink(connector: .stripe, connectionId: posthogAccount, resourceId: "test", name: "Demo", details: ["currency": .string("USD")]))
        let call = AskToolsTests.call("stripe_revenue", #"{"from":"2026-11-14","to":"2026-11-20"}"#)
        let result = await live.ask(call, projects: [shop], cache: RefreshCache())
        let output = try #require(JSONValue.parse(result.output))
        #expect(output["days"] == 7 && output["rows"]?.items?.count == 7)
        #expect(output["sums"] == ["grossPayments": 8.25, "orders": 1, "refunds": 0, "refundedAmount": 0,
                                    "revenue": 8.25, "proceeds": .null])
        #expect(StubProtocol.seen.count == 2 && !result.output.contains("private"))
    }

    @Test func stripeRejectsTruncatedPagesAndUnrestrictedKeys() async throws {
        #expect(!StripeClient.accepts("sk_live_example") && !StripeClient.accepts("pk_test_example"))
        #expect(StripeClient.accepts("rk_test_example") && StripeClient.accepts("rk_live_example"))
        let live = provider(store: MemoryCredentialStore([:]))
        let client = StripeClient(key: "fixture", http: live.http)
        StubProtocol.reset(["api.stripe.com/v1/charges": (200, #"{"data":[],"has_more":true}"#),
                            "api.stripe.com/v1/refunds": (200, #"{"data":[],"has_more":false}"#)])
        await #expect(throws: SourceError.self) {
            try await client.days(project: Project(name: "Shop", tint: .ink), ending: live.now(), count: 1, orders: false)
        }
    }
}

extension LiveSmokeTests {
    /// Use a dedicated sandbox containing exactly one USD 12.34 payment and one USD 2.34 partial refund today.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SNUFFLE_STRIPE_FIXTURE_KEY"] != nil))
    func stripeSandbox() async throws {
        let key = try #require(env["SNUFFLE_STRIPE_FIXTURE_KEY"])
        guard StripeClient.isSandboxKey(key) else { Issue.record("Requires a restricted sandbox key"); return }
        let client = StripeClient(key: key)
        let account = try await client.verify()
        var project = Project(name: "Sandbox", tint: .ink)
        let connection = UUID()
        project.setLink(.stripe, SourceLink(connector: .stripe, connectionId: connection, resourceId: "test", name: "Sandbox", details: ["currency": .string(account.currency)]))
        project.metrics.revenue = .stripe
        let provider = LiveProvider(tokens: TokenBroker(store: MemoryCredentialStore([connection: .token(APIToken(value: key))])))
        let snapshot = await provider.refresh(project, metrics: Set(Metric.sales), previous: nil).snapshot
        #expect(snapshot.values[.ordersWeek] == 1)
        #expect(abs((snapshot.values[.revenueWeek] ?? 0) - 10) < 0.001)
        let detail = try #require(try await provider.revenueDetail(for: project, previous: nil))
        let sum = detail.total(0..<7)
        #expect(sum.sales.count == 2 && sum.refunds == 1 && sum.orders == 1)
        #expect(abs(sum.revenue - 10) < 0.001 && sum.proceeds != nil)
        #expect(detail.stripeSubscriptions != nil)
        #expect(sum.sales.allSatisfy { $0.stripeChargeId != nil })
        for name in ["stripe_revenue", "stripe_subscriptions", "revenue_breakdown"] {
            let result = await provider.ask(AskToolCall(id: "test", name: name, arguments: [:]), projects: [project], cache: RefreshCache())
            #expect(result.failure == nil && result.source == .stripe)
            #expect(!result.output.contains("ch_") && !result.output.contains("re_"))
        }
    }
}
