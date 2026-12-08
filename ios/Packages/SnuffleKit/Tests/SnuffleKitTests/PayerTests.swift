import Foundation
import Testing
@testable import SnuffleKit

@Suite("Payers of RevenueCat orders")
struct PayerTests {
    /// 2026-12-02 00:00 UTC.
    let day = Date(timeIntervalSince1970: 1_796_169_600)
    let projectId = UUID()

    func order(_ amount: Double, country: String? = "IT", store: String? = "play_store", kind: Order.Kind? = .new, count: Int? = nil) -> Order {
        Order(id: "rc:x", projectId: projectId, date: day, amount: amount, product: nil, country: country, kind: kind, plan: "P1M", store: store, count: count, dayOnly: true)
    }

    func events(_ json: String) throws -> [RevenueCatClient.Event] {
        try JSONDecoder().decode([RevenueCatClient.Event].self, from: Data(json.utf8))
    }

    var ms: Double { day.timeIntervalSince1970 * 1000 }

    @Test func paymentsKeepMoneyEventsNewestFirst() throws {
        let list = try events("""
        [
          {"id":"a","type":"PURCHASES_INITIAL_PURCHASE","occurred_at":\(ms - 9e8),"body":{"price":0,"period_type":"TRIAL","purchased_at_ms":\(ms - 9e8),"store":"PLAY_STORE","environment":"PRODUCTION"}},
          {"id":"b","type":"PURCHASES_RENEWAL","occurred_at":\(ms + 5e6),"body":{"price":2.38,"price_in_purchased_currency":2.19,"currency":"EUR","purchased_at_ms":\(ms + 5e6),"store":"PLAY_STORE","country_code":"IT","environment":"PRODUCTION","product_id":"pro"}},
          {"id":"c","type":"PURCHASES_CANCELLATION","occurred_at":\(ms + 9e6),"body":{"price":-2.38,"event_timestamp_ms":\(ms + 9e6),"purchased_at_ms":\(ms + 5e6),"store":"PLAY_STORE","environment":"PRODUCTION"}},
          {"id":"d","type":"PURCHASES_RENEWAL","occurred_at":\(ms + 1e6),"body":{"price":9.99,"purchased_at_ms":\(ms + 1e6),"environment":"SANDBOX"}},
          {"id":"e","type":"PURCHASES_BILLING_ISSUE","occurred_at":\(ms),"body":{"price":0}}
        ]
        """)
        let payments = RevenueCatClient.payments(list)
        #expect(payments.map(\.id) == ["c", "b", "a"])
        #expect(payments.map(\.kind) == [.refund, .renewal, .trial])
        #expect(payments[0].date == Date(timeIntervalSince1970: (ms + 9e6) / 1000))
        #expect(payments[1].store == "play_store" && payments[1].local == 2.19 && payments[1].currency == "EUR")
    }

    @Test func previewQueriesPurchaseDaysInUTC() throws {
        let client = RevenueCatClient(secretKey: "test")
        let request = try client.previewRequest(for: order(2.38), projectId: "demo")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/v2/projects/demo/audiences/actions/preview")
        let body = try JSONDecoder().decode([String: [String: [[String: [[String: String]]]]]].self, from: #require(request.httpBody))
        let groups = try #require(body["rules"]?["groups"])
        #expect(groups.count == 2)
        for (group, field) in zip(groups, ["mostRecentPurchaseAt", "firstPurchaseAt"]) {
            #expect(group["conditions"] == [
                ["field": field, "operator": "on", "value": RevenueCatClient.utcDate(day)],
                ["field": "latestStore", "operator": "is", "value": "play_store"],
                ["field": "latestStoreCountry", "operator": "is", "value": "IT"]
            ])
        }
    }

    @Test func aPaymentFitsByDayAmountStoreAndCountry() {
        func paid(_ amount: Double, at offset: TimeInterval, store: String = "play_store", country: String = "IT", kind: Payer.Payment.Kind = .first) -> Payer.Payment {
            Payer.Payment(id: "p", kind: kind, date: day.addingTimeInterval(offset), amount: amount, store: store, country: country)
        }
        #expect(RevenueCatClient.fits(paid(2.38, at: 3600), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(2.38, at: 86_400), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(2.38, at: -1), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(2.39, at: 3600), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(2.38, at: 3600, store: "app_store"), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(2.38, at: 3600, country: "FR"), order(2.38)))
        #expect(!RevenueCatClient.fits(paid(0, at: 3600, kind: .trial), order(0)))
        #expect(!RevenueCatClient.fits(paid(2.38, at: 3600, kind: .renewal), order(2.38)))
        // A row of two alike orders: each paid half.
        #expect(RevenueCatClient.fits(paid(2.38, at: 3600), order(4.76, count: 2)))
        #expect(RevenueCatClient.fits(paid(-2.38, at: 3600, kind: .refund), order(-2.38, kind: .new)))
    }

    @Test func renewingFollowsTheLatestEvent() throws {
        let list = try events("""
        [
          {"id":"a","type":"PURCHASES_INITIAL_PURCHASE","body":{"price":2.38,"event_timestamp_ms":1000,"product_id":"pro"}},
          {"id":"b","type":"PURCHASES_CANCELLATION","body":{"price":0,"event_timestamp_ms":2000,"product_id":"pro"}},
          {"id":"c","type":"PURCHASES_RENEWAL","body":{"price":9.99,"event_timestamp_ms":3000,"product_id":"other"}}
        ]
        """)
        #expect(RevenueCatClient.renewing(list, product: "pro", kind: .first) == false)
        #expect(RevenueCatClient.renewing(list, product: "other", kind: .renewal) == true)
        #expect(RevenueCatClient.renewing(list, product: "pro", kind: .purchase) == nil)
    }

    @Test func demoPayersAreStable() {
        let sale = DemoWorld.ferryOrder(id: "demo:1:0", at: day, plan: "P1M", kind: .renewal, amount: 2.99, country: "DE", store: "app_store")
        guard case .found(let first) = DemoWorld.payers(of: sale, now: day.addingTimeInterval(86_400)),
              case .found(let again) = DemoWorld.payers(of: sale, now: day.addingTimeInterval(86_400)) else {
            Issue.record("no demo payer")
            return
        }
        #expect(first == again)
        #expect(first[0].order.amount == 2.99 && first[0].payments.first?.kind == .renewal && first[0].payments.contains { $0.kind == .first })
        #expect(first[0].firstSeen < first[0].payments.last!.date)
    }
}
