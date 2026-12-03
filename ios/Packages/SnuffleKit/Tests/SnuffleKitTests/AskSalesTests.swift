import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问's revenue breakdown")
struct AskSalesTests {
    static let now = AskToolsTests.now
    static let utc = TimeZone(identifier: "UTC")!
    static let ferry = AskToolsTests.project(revenueCat: true, metrics: MetricSettings(newUsers: .event("user_signed_up"), revenue: .revenueCat))

    static func order(_ amount: Double, daysAgo: Int, country: String, plan: String, kind: Order.Kind) -> Order {
        Order(id: "\(daysAgo):\(amount)", projectId: ferry.id, date: now.addingTimeInterval(-Double(daysAgo) * 86_400), amount: amount, product: nil, country: country, kind: kind, plan: plan, store: "app_store")
    }

    /// Thirty days, today first, from the orders on them, the way the demo builds them.
    static func days(_ orders: [Order]) -> [RevenueDetail.Day] {
        (0..<RevenueDetail.span).map { offset in
            DemoWorld.day(orders.filter { Int((now.timeIntervalSince($0.date) / 86_400).rounded()) == offset })
        }
    }

    static let sold = days([
        order(2.99, daysAgo: 0, country: "US", plan: "P1M", kind: .renewal),
        order(24.99, daysAgo: 3, country: "US", plan: "P1Y", kind: .new),
        order(39.99, daysAgo: 8, country: "FR", plan: "lifetime", kind: .purchase),
        order(39.99, daysAgo: 10, country: "IN", plan: "lifetime", kind: .purchase),
        order(24.99, daysAgo: 12, country: "US", plan: "P1Y", kind: .new),
        order(9.99, daysAgo: 20, country: "JP", plan: "P1Y", kind: .new)
    ])

    @Test func setsTheDaysAgainstAsManyBeforeAndSplitsThem() throws {
        let outcome = AskSales.run(Self.sold, project: Self.ferry, range: 7, split: nil, zone: Self.utc, now: Self.now)
        let json = try AskToolsTests.object(outcome.json.text)
        let total = try #require(json["total"] as? [String: Any])
        #expect(total["revenue"] as? Double == 27.98 && total["orders"] as? Int == 2)
        #expect(total["revenueBefore"] as? Double == 104.97 && total["ordersBefore"] as? Int == 3, "the 20-day-old order is in neither")
        #expect((json["range"] as? [String: String]) == ["from": "2026-11-14", "to": "2026-11-20"])
        #expect((json["before"] as? [String: String]) == ["from": "2026-11-07", "to": "2026-11-13"])

        let plans = try #require(json["byPlan"] as? [[String: Any]])
        #expect(plans.map { $0["part"] as? String } == ["lifetime", "P1Y", "P1M"], "the largest of either period first")
        #expect(plans[0]["revenue"] as? Double == 0 && plans[0]["revenueBefore"] as? Double == 79.98)
        #expect((json["byCountry"] as? [[String: Any]])?.count == 3)
        #expect(json["byStore"] != nil && json["byKind"] != nil)

        let orders = try #require(json["orders"] as? [[String: Any]])
        #expect(orders.map { $0["period"] as? String } == ["range", "range", "before", "before", "before"])
        #expect(orders[2]["amount"] as? Double == 39.99 && orders[2]["plan"] as? String == "lifetime" && orders[2]["date"] as? String == "2026-11-12")

        // Charted where one part moved most: lifetime fell by 79.98, more than any country.
        let visual = try #require(outcome.visual)
        #expect(visual.split == "plan" && visual.money)
        #expect(visual.points.map(\.label) == ["lifetime", "P1Y", "P1M"])
        #expect(visual.points[0].value == 0 && visual.points[0].previous == 79.98)
        #expect(outcome.source == .revenueCat)
    }

    @Test func chartsTheSplitAskedFor() {
        let outcome = AskSales.run(Self.sold, project: Self.ferry, range: 7, split: .country, zone: Self.utc, now: Self.now)
        #expect(outcome.visual?.split == "country")
        #expect(outcome.visual?.points.map(\.label) == ["FR", "IN", "US"], "France and India sold before, ahead of the US now")
    }

    @Test func saysWhenThereIsNoRevenue() throws {
        let quiet = AskToolsTests.project()
        let json = try AskToolsTests.object(AskSales.run([], project: quiet, range: 7, split: nil, zone: Self.utc, now: Self.now).json.text)
        #expect(json["error"] as? String == "not_available")
        #expect(try AskToolsTests.object(AskSales.run([], project: Self.ferry, range: 7, split: nil, zone: Self.utc, now: Self.now).json.text)["error"] as? String == "not_available")
    }

    @Test func readsItsArguments() throws {
        #expect(try AskRequest(AskToolsTests.call("revenue_breakdown")).kind == .sales(days: 7, split: nil))
        #expect(try AskRequest(AskToolsTests.call("revenue_breakdown", #"{"days":14,"by":"Kind"}"#)).kind == .sales(days: 14, split: .kind))
        #expect(try AskRequest(AskToolsTests.call("revenue_breakdown", #"{"days":30}"#)).kind == .sales(days: 15, split: nil), "the days before must fit in 30")
        #expect(throws: AskRequest.Invalid.self) { try AskRequest(AskToolsTests.call("revenue_breakdown", #"{"by":"product"}"#)) }
        let call = AskToolsTests.call("revenue_breakdown", #"{"days":7}"#)
        #expect(call.title(in: [Self.ferry]) == AskToolsTests.local("近 \(7) 天的钱从哪来"))
        #expect(call.source(in: [Self.ferry]) == .revenueCat)
    }
}
