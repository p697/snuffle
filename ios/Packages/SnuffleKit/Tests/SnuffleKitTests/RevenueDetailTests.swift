import Foundation
import Testing
@testable import SnuffleKit

@Suite("收入 detail")
struct RevenueDetailTests {
    typealias Slice = RevenueDetail.Slice

    func slices(_ parts: [String: (Int, Double)]) -> [String: Slice] {
        parts.mapValues { Slice(revenue: $0.1, orders: $0.0) }
    }

    @Test func oneOrderTakesEachSplitsOnlyPart() {
        let pieces = OrderMatching.pieces([
            slices(["FI": (1, 3.27)]), slices(["P1M": (1, 3.27)]), slices(["renewal": (1, 3.27)]), slices(["app_store": (1, 3.27)])
        ])
        #expect(pieces == [OrderMatching.Piece(keys: ["FI", "P1M", "renewal", "app_store"], amount: 3.27, count: 1)])
    }

    @Test func amountsTellThreeOrdersApart() {
        // Two orders from the US and one from Finland on one day: only one way of matching the amounts fits.
        let pieces = OrderMatching.pieces([
            slices(["US": (2, 37.98), "FI": (1, 3.27)]),
            slices(["lifetime": (1, 34.99), "P1M": (2, 6.26)]),
            slices(["purchase": (1, 34.99), "new": (1, 2.99), "renewal": (1, 3.27)]),
            slices(["app_store": (3, 41.25)])
        ])
        #expect(Set(pieces ?? []) == [
            OrderMatching.Piece(keys: ["US", "lifetime", "purchase", "app_store"], amount: 34.99, count: 1),
            OrderMatching.Piece(keys: ["US", "P1M", "new", "app_store"], amount: 2.99, count: 1),
            OrderMatching.Piece(keys: ["FI", "P1M", "renewal", "app_store"], amount: 3.27, count: 1)
        ])
    }

    @Test func ordersWithTheSameEverythingStayTogether() {
        let pieces = OrderMatching.pieces([slices(["US": (2, 5.98)]), slices(["P1M": (2, 5.98)]), slices(["new": (2, 5.98)]), slices(["app_store": (2, 5.98)])])
        #expect(pieces == [OrderMatching.Piece(keys: ["US", "P1M", "new", "app_store"], amount: 5.98, count: 2)])
    }

    @Test func aRefundAloneIsOnePieceOfNoOrders() {
        let pieces = OrderMatching.pieces([slices(["ES": (0, -25.07)]), slices(["P1Y": (0, -25.07)]), slices(["new": (0, -25.07)]), slices(["app_store": (0, -25.07)])])
        #expect(pieces == [OrderMatching.Piece(keys: ["ES", "P1Y", "new", "app_store"], amount: -25.07, count: 0)])
        #expect(OrderMatching.pieces([slices([:]), slices([:])]) == [], "a day without sales has no orders")
    }

    @Test func daysThatFitSeveralWaysAreNotGuessed() {
        // Two $3 orders, one per country and one per store: either country could have paid in either store.
        #expect(OrderMatching.pieces([slices(["US": (1, 3), "DE": (1, 3)]), slices(["app_store": (1, 3), "play_store": (1, 3)])]) == nil)
        // A refund among sales.
        #expect(OrderMatching.pieces([slices(["US": (1, 2.99), "ES": (0, -25.07)]), slices(["app_store": (1, -22.08)])]) == nil)
        // Splits that disagree on the day.
        #expect(OrderMatching.pieces([slices(["US": (1, 2.99)]), slices(["app_store": (2, 2.99)])]) == nil)
    }

    @Test func splitChartsBecomeDaysWithOrders() {
        let today = ISO8601.parse("2026-11-20T01:30:00Z")!
        func sales(_ parts: [String: (Double, Double)]) -> [String: [String: RevenueCatClient.DaySales]] {
            ["2026-11-20": parts.mapValues { RevenueCatClient.DaySales(revenue: $0.0, transactions: $0.1) }]
        }
        let project = UUID()
        let days = RevenueCatClient.days(
            splits: [
                .country: sales(["United States": (37.98, 2), "Finland": (3.27, 1)]),
                .plan: sales(["Lifetime": (34.99, 1), "P1M": (6.26, 2)]),
                .kind: sales(["New one-time purchase": (34.99, 1), "New subscription": (2.99, 1), "Renewal": (3.27, 1)]),
                .store: sales(["App Store": (41.25, 3)])
            ],
            proceeds: sales(["United States": (26.58, 0), "Finland": (1.93, 0)]),
            names: ["country": ["United States": "US", "Finland": "FI"], "product_duration": ["Lifetime": "lifetime"], "store": ["App Store": "app_store"]],
            project: project, today: today
        )
        #expect(days.count == RevenueDetail.span)
        #expect(days[0].revenue == 41.25 && days[0].orders == 3 && days[0].proceeds == 28.51)
        #expect(days[0].split[.kind] == ["purchase": Slice(revenue: 34.99, orders: 1), "new": Slice(revenue: 2.99, orders: 1), "renewal": Slice(revenue: 3.27, orders: 1)])
        #expect(days[0].sales.map(\.amount) == [34.99, 3.27, 2.99], "largest first: the day has no times")
        let lifetime = days[0].sales[0]
        #expect(lifetime.country == "US" && lifetime.plan == "lifetime" && lifetime.kind == .purchase && lifetime.store == "app_store" && lifetime.dayOnly == true)
        #expect(lifetime.proceeds == 24.49, "the US proceeds shared by amount: 26.58 × 34.99 / 37.98")
        #expect(days[0].sales[1].proceeds == 1.93)
        #expect(days[1...].allSatisfy { $0.sales.isEmpty && $0.revenue == 0 })
    }

    @Test func aDayThatCannotBeWorkedOutIsOneRow() {
        let today = ISO8601.parse("2026-11-20T01:30:00Z")!
        func sales(_ parts: [String: (Double, Double)]) -> [String: [String: RevenueCatClient.DaySales]] {
            ["2026-11-20": parts.mapValues { RevenueCatClient.DaySales(revenue: $0.0, transactions: $0.1) }]
        }
        let days = RevenueCatClient.days(
            splits: [.country: sales(["US": (3, 1), "DE": (3, 1)]), .plan: sales(["P1M": (6, 2)]), .kind: sales(["Renewal": (6, 2)]), .store: sales(["App Store": (3, 1), "Play Store": (3, 1)])],
            proceeds: [:], names: [:], project: UUID(), today: today
        )
        #expect(days[0].sales.count == 1)
        #expect(days[0].sales[0].count == 2 && days[0].sales[0].amount == 6 && days[0].sales[0].country == nil)
        #expect(days[0].split[.country]?["DE"] == Slice(revenue: 3, orders: 1), "the splits still say where the money came from")
    }

    @Test func segmentedChartsLeaveTheTotalOut() throws {
        let json = #"{"measures":[{"display_name":"Revenue"},{"display_name":"Transactions"}],"segments":[{"display_name":"Total","is_total":true},{"display_name":"India","is_total":false}],"values":[{"cohort":1795132800,"measure":0,"segment":0,"value":41.75},{"cohort":1795132800,"measure":1,"segment":0,"value":1},{"cohort":1795132800,"measure":0,"segment":1,"value":41.75},{"cohort":1795132800,"measure":1,"segment":1,"value":1}]}"#
        let chart = try JSONDecoder().decode(RevenueCatClient.Chart.self, from: Data(json.utf8))
        #expect(RevenueCatClient.segmentedSales(from: chart) == ["2026-11-20": ["India": RevenueCatClient.DaySales(revenue: 41.75, transactions: 1)]])
    }

    @Test func subscriptionsReadNowAndEachDay() throws {
        let today = ISO8601.parse("2026-11-20T01:30:00Z")!
        let status = try JSONDecoder().decode(RevenueCatClient.Chart.self, from: Data(#"{"measures":[{"display_name":"Total Active Subscriptions"},{"display_name":"Active Subscriptions Set to Renew"},{"display_name":"Active Subscriptions Set to Cancel"},{"display_name":"Active Subscriptions Billing Issue"}],"values":[{"measure":0,"value":48},{"measure":1,"value":20},{"measure":2,"value":28},{"measure":3,"value":0}]}"#.utf8))
        let movement = try JSONDecoder().decode(RevenueCatClient.Chart.self, from: Data(#"{"measures":[{"display_name":"New Actives"},{"display_name":"Resubscription Actives"},{"display_name":"Churned Actives"}],"values":[{"cohort":1795132800,"measure":0,"value":1},{"cohort":1795132800,"measure":1,"value":1},{"cohort":1795132800,"measure":2,"value":2},{"cohort":1795046400,"measure":2,"value":-1}]}"#.utf8))
        let mrr = try JSONDecoder().decode(RevenueCatClient.Chart.self, from: Data(#"{"measures":[{"display_name":"MRR"}],"values":[{"cohort":1795132800,"measure":0,"value":90.12},{"cohort":1795046400,"measure":0,"value":91.7}]}"#.utf8))
        let subscriptions = RevenueCatClient.subscriptions(status: status, movement: movement, mrr: mrr, today: today)
        #expect(subscriptions.active == 48 && subscriptions.renewing == 20 && subscriptions.cancelling == 28 && subscriptions.billingIssue == 0)
        #expect(subscriptions.mrr.prefix(3) == [90.12, 91.7, 0] && subscriptions.mrr.count == RevenueDetail.span + 1)
        #expect(subscriptions.started.prefix(2) == [2, 0], "new and returning subscriptions together")
        #expect(subscriptions.churned.prefix(2) == [2, -1], "a churn taken back stays negative, so a range adds up")
        #expect(!subscriptions.isDue(at: today.addingTimeInterval(3599)) && subscriptions.isDue(at: today.addingTimeInterval(3600)))
    }

    @Test func posthogDaysListTheirOrdersAndTheRest() {
        let clock = ProjectClock(now: ISO8601.parse("2026-11-20T10:00:00Z")!, timeZoneIdentifier: "UTC")
        let project = UUID()
        func row(_ day: String, _ country: String, _ tier: String, _ count: Int, _ sum: Double) -> [JSONValue] {
            [.string(day), .string(country), .string("null"), .string("null"), .string("null"), .string(tier), .string("monthly"), .string("null"), .string("null"), .number(Double(count)), .number(sum)]
        }
        let rows = [row("2026-11-20", "US", "pro", 2, 40), row("2026-11-20", "", "max", 1, 100), row("2026-11-19", "JP", "pro", 3, 60), row("2026-10-01", "JP", "pro", 1, 20)]
        let orders = [
            Order(id: "a", projectId: project, date: ISO8601.parse("2026-11-20T09:00:00Z")!, amount: 100, product: "Max", country: nil),
            Order(id: "b", projectId: project, date: ISO8601.parse("2026-11-20T08:00:00Z")!, amount: 20, product: "Pro", country: "US"),
            Order(id: "c", projectId: project, date: ISO8601.parse("2026-11-20T07:00:00Z")!, amount: 20, product: "Pro", country: "US")
        ]
        let days = PostHogParsing.salesDays(rows, orders: orders, projectId: project, clock: clock, days: 30)
        #expect(days.count == 30)
        #expect(days[0].revenue == 140 && days[0].orders == 3 && days[0].proceeds == nil)
        #expect(days[0].sales.map(\.id) == ["a", "b", "c"], "every order of the day listed: no row for the rest")
        #expect(days[0].split[.country] == ["US": Slice(revenue: 40, orders: 2), "unknown": Slice(revenue: 100, orders: 1)])
        #expect(days[0].split[.plan]?.keys.sorted() == [PostHogQueries.planName("Max", yearly: false), PostHogQueries.planName("Pro", yearly: false)].sorted())
        #expect(days[1].sales.count == 1 && days[1].sales[0].count == 3 && days[1].sales[0].amount == 60, "none listed: one row for the day")
        #expect(days.reduce(0) { $0 + $1.revenue } == 200, "a day outside the 30 is left out")
    }

    @Test func rangesAddUpAcrossDaysAndProjects() {
        var a = RevenueDetail.Day(revenue: 10, orders: 1, proceeds: 7, split: [.country: ["US": Slice(revenue: 10, orders: 1)]])
        a.add(RevenueDetail.Day(revenue: 5, orders: 1, proceeds: nil, split: [.country: ["US": Slice(revenue: 5, orders: 1), "DE": Slice(revenue: 0, orders: 0)]]))
        #expect(a.revenue == 15 && a.orders == 2)
        #expect(a.proceeds == nil, "a project without proceeds hides them for the sum")
        #expect(a.split[.country]?["US"] == Slice(revenue: 15, orders: 2))
        let detail = RevenueDetail(projectId: UUID(), days: [RevenueDetail.Day(revenue: 1, orders: 1, proceeds: 1), RevenueDetail.Day(revenue: 2, orders: 1, proceeds: 1)])
        #expect(detail.total(0..<7).revenue == 3 && detail.total(0..<7).proceeds == 2)
        #expect(detail.total(1..<2).revenue == 2)
    }

    @Test func demoDaysAddUpToTheSnapshot() {
        var random = SplitMix64(seed: 7)
        let world = DemoWorld.make(now: ISO8601.parse("2026-11-20T15:00:00Z")!, random: &random)
        for project in DemoWorld.projects where project.metrics.revenue != .none {
            let snapshot = world.snapshot(for: project)!
            let detail = world.revenueDetail(for: project)!
            #expect(abs(detail.total(0..<30).revenue - snapshot[.revenueMonth]!) < 0.01)
            #expect(abs(detail.total(0..<7).revenue - snapshot[.revenueWeek]!) < 0.01)
            #expect(detail.days[0].revenue == snapshot[.revenue])
            #expect(detail.total(0..<30).orders == Int(snapshot[.ordersMonth]!))
            #expect(detail.days.allSatisfy { day in abs(day.sales.reduce(0) { $0 + $1.amount } - day.revenue) < 0.01 })
        }
        let ferry = world.revenueDetail(for: DemoWorld.projects.first { $0.id == DemoWorld.ferryId }!)!
        #expect(ferry.subscriptions?.active == 47 && ferry.subscriptions?.mrr.first == 87)
        #expect(ferry.days.flatMap(\.sales).allSatisfy { $0.dayOnly == true && $0.kind != nil && $0.proceeds != nil })
        #expect(world.revenueDetail(for: DemoWorld.projects.first { $0.id == DemoWorld.atlasId }!)?.stripeSubscriptions != nil)
    }
}
