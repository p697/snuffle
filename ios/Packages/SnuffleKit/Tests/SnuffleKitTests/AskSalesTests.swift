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

    static let week = try! AskSales.Window(.init(days: 7, split: nil), zone: utc, now: now)

    @Test func setsTheDaysAgainstAsManyBeforeAndSplitsThem() throws {
        let outcome = AskSales.run(Self.sold, project: Self.ferry, window: Self.week, split: nil)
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

        #expect(json["orders"] == nil && json["sales"] == nil, "sums only: a single order is one person's purchase")
        #expect(!outcome.json.text.contains("2026-11-12"), "no order's date")

        // Charted where one part moved most: lifetime fell by 79.98, more than any country.
        let visual = try #require(outcome.visual)
        #expect(visual.split == "plan" && visual.money)
        #expect(visual.points.map(\.label) == ["lifetime", "P1Y", "P1M"])
        #expect(visual.points[0].value == 0 && visual.points[0].previous == 79.98)
        #expect(outcome.source == .revenueCat)
    }

    @Test func chartsTheSplitAskedFor() {
        let outcome = AskSales.run(Self.sold, project: Self.ferry, window: Self.week, split: .country)
        #expect(outcome.visual?.split == "country")
        #expect(outcome.visual?.points.map(\.label) == ["FR", "IN", "US"], "France and India sold before, ahead of the US now")
    }

    @Test func anAlternativeUsesOnlyACoveredDayAndKeepsTheOriginalResult() throws {
        let sales = Self.days([
            Self.order(24.99, daysAgo: 1, country: "JP", plan: "P1M", kind: .renewal),
            Self.order(70, daysAgo: 1, country: "US", plan: "P1Y", kind: .new),
            Self.order(120, daysAgo: 2, country: "JP", plan: "P1Y", kind: .new),
            Self.order(52.49, daysAgo: 8, country: "US", plan: "P1M", kind: .renewal)
        ])
        let date = AskDay(Self.now, in: Self.utc).adding(days: -1, in: Self.utc)
        for gap in [1, 7] {
            let prior = date.adding(days: -gap, in: Self.utc)
            let input = RevenueBreakdownTool.Arguments(days: 1, split: .plan, to: date, compareTo: prior)
            let window = try AskSales.Window(input, zone: Self.utc, now: Self.now)
            let source = AskSales.run(sales, project: Self.ferry, window: window, split: .plan)
            #expect(source.visual?.alternateRevenue == nil)
            let complete = AskSales.run(sales, project: Self.ferry, window: window, split: .plan, coversHistory: true)
            #expect(complete.json.text == source.json.text && complete.visual?.points == source.visual?.points)
            let visual = try #require(complete.visual)
            let body = try #require(JSONValue.parse(source.json.text))
            let selection: JSONValue = ["view": "change", "columns": [], "labels": []]
            let rendered = try #require(AskProjection.panel(selection, tool: "revenue_breakdown", body: body))
            let other = try #require(visual.comparison(for: rendered))
            #expect(other.current == "2026-11-19")
            #expect(other.compared == (gap == 1 ? "2026-11-12" : "2026-11-18"))
            #expect(other.amount == 94.99 && other.baseline == (gap == 1 ? 52.49 : 120))
            #expect(other.difference == (gap == 1 ? 42.5 : -25.01))
            #expect(other.sameWeekday == (gap == 1) && other.currency == "USD")
            let panel = try #require(other.panel)
            #expect(panel.rows.first?.label == "P1Y")
            #expect(panel.rows.first?.values == [gap == 1 ? 0 : 120, 70])
            #expect(panel.rows.last?.values == [gap == 1 ? 52.49 : 0, 24.99])
            #expect(visual.comparison(for: panel) == nil, "Do not apply the other dimension or swap twice")
            let chip = AskAttachment.answerChart(step: "a", title: "Gross", visual: visual,
                                                query: "Original window", project: Self.ferry.id, at: Self.now)
            let picked = chip.focusedOnOtherBaseline(for: rendered)
            #expect(picked.selectedRevenue == other && picked.withoutSelection() == chip)
            #expect(picked.selectedChart?.points == other.points)
            #expect(picked.thumb(zone: .gmt)?.value == visual.text(94.99))
            let json = try #require(JSONValue.parse(picked.json(projects: [Self.ferry], cap: 4_000)))
            #expect(json["ran"] == nil)
            #expect(json["selected"]?["comparedFrom"]?.text == other.compared && json["selected"]?["currentTo"]?.text == other.current)
            #expect(json["total"]?["revenueDelta"]?.double == other.difference)
            #expect(json["shown"]?["points"]?.items?.first?["previous"]?.double == other.points.first?.previous)
            let persisted = try JSONDecoder().decode(AskVisual.self, from: JSONEncoder().encode(visual))
            #expect(persisted == visual && persisted.comparison(for: rendered) == other)
            let original = try #require(source.visual)
            #expect(AskAttachment.shown(visual).text == AskAttachment.shown(original).text)
        }
        let single = try AskSales.Window(.init(days: 1, split: .plan, to: date), zone: Self.utc, now: Self.now)
        func result(_ days: [RevenueDetail.Day], _ window: AskSales.Window) -> AskRevenueComparison? {
            AskSales.run(days, project: Self.ferry, window: window, split: .plan, coversHistory: true).visual?.alternateRevenue
        }
        #expect(result(sales, Self.week) == nil)
        #expect(result(Array(sales.prefix(7)), single) == nil)
        var incomplete = sales
        incomplete[8].split[.plan] = [:]
        #expect(result(incomplete, single) == nil)
        let gap = try AskSales.Window(.init(days: 1, split: .plan, to: date, compareTo: date.adding(days: -5, in: Self.utc)),
                                      zone: Self.utc, now: Self.now)
        #expect(result(sales, gap) == nil)
        let today = try AskSales.Window(.init(days: 1, split: .plan), zone: Self.utc, now: Self.now)
        #expect(result(sales, today) == nil)
    }

    @Test func subscriptionSubtotalUsesReconciledKindsRatherThanPlanNames() throws {
        func result(_ days: [RevenueDetail.Day]) throws -> JSONValue {
            let output = AskSales.run(days, project: Self.ferry, window: Self.week, split: .country)
            return try #require(JSONValue.parse(output.json.text))
        }
        let mixed = try result(Self.sold)
        #expect(mixed["subscriptions"] == ["revenue": 27.98, "revenueBefore": 24.99])
        #expect(mixed["total"]?["revenueBefore"] == 104.97)
        #expect(mixed["byCountry"]?.items?.allSatisfy { $0["subscriptions"] == nil } == true)
        var unavailable = Self.sold
        unavailable[0].split[.kind] = ["unknown": .init(revenue: 2.99, orders: 1)]
        let unknown = try result(unavailable)
        #expect(unknown["subscriptions"] == ["revenue": .null, "revenueBefore": 24.99])
        unavailable[0].split[.kind] = ["new": .init(revenue: 1.99, orders: 1)]
        unavailable[3].split[.kind] = ["new": .init(revenue: 25.99, orders: 1)]
        let mismatched = try result(unavailable)
        #expect(mismatched["subscriptions"]?["revenue"] == .null, "daily discrepancies cannot cancel")
        #expect(mismatched["total"]?["revenue"] == 27.98)
    }

    @Test func dailyRevenueDoesNotSubtractRefundsTwiceOrInventMissingMeasures() throws {
        let span = try AskToolsTests.span("2026-11-16", "2026-11-17")
        let read = AskOutput.Revenue(days: ["2026-11-16": ["revenue": 35, "mrr": 10, "refunded revenue": 5],
                                           "2026-11-17": ["revenue": -2, "mrr": 10, "refunded revenue": 2]])
        let output = AskOutput.revenue(read, project: Self.ferry, span: span, chart: .mrr, query: nil)
        let value = try #require(JSONValue.parse(output.json.text))
        #expect(value["sums"] == ["revenue": 33, "refundedRevenue": 7])
        #expect(value["definition"]?.string?.contains("one-time") == true)
        #expect(value["definition"]?.string?.contains("payout") == true)
    }

    @Test func onlyPaymentRelatedSamplesExplainCollectionLimits() {
        func response(_ event: String, project: Project = Self.ferry) -> AskJSON {
            AskOutput.catalog(.init(event: event, sampled: 20, properties: []), project: project, query: nil).json
        }
        #expect(response("note_saved")["paymentScope"] == nil)
        #expect(response("CheckoutCompleted")["paymentScope"] != nil)
        var project = Self.ferry
        project.metrics.revenue = .posthogEvent(event: "fulfilled", valueProperty: "fee")
        #expect(response("fulfilled", project: project)["paymentScope"] != nil)
    }

    @Test func onlyCompleteRevenueCatColumnsCanSupplySumsAndTrends() throws {
        let span = try AskToolsTests.span("2026-11-15", "2026-11-17")
        var read = AskOutput.Revenue(days: [
            "2026-11-15": ["revenue": 8, "refunded transactions": 0],
            "2026-11-16": ["refunded transactions": 0],
            "2026-11-17": ["revenue": 20, "refunded transactions": 1]
        ])
        func result(_ data: AskOutput.Revenue) -> AskOutcome {
            AskOutput.revenue(data, project: Self.ferry, span: span, chart: .revenue, query: nil)
        }
        let gap = result(read)
        #expect(gap.json["sums"]?["refunds"]?.text == "1")
        #expect(gap.json["sums"]?["revenue"] == nil && gap.visual == nil)
        read.days["2026-11-16"]?["revenue"] = 0
        let full = result(read)
        #expect(full.json["sums"]?["revenue"]?.text == "28")
        #expect(full.visual?.points.map(\.value) == [8, 0, 20])
    }

    @Test func overdueSubscriptionCountCannotPredictChurn() async throws {
        let shop = try #require(DemoWorld.projects.first { $0.id == DemoWorld.atlasId })
        let result = await AskToolsTests.demo("stripe_subscriptions", #"{"status":"past_due"}"#, project: shop)
        let status = try #require(JSONValue.parse(result.output))
        #expect(status["status"] == "past_due" && status["count"] != nil)
        #expect(status["definition"]?.string?.contains("churn") == true)
        let today = AskDay(AskToolsTests.world.simulatedNow, in: .gmt)
        let first = today.adding(days: -RevenueDetail.span, in: .gmt)
        let end = today.adding(days: -1, in: .gmt)
        let month = await AskToolsTests.demo("stripe_revenue", #"{"from":"\#(first)","to":"\#(end)"}"#, project: shop)
        #expect(JSONValue.parse(month.output)?["days"] == 30)
    }

    @Test func saysWhenThereIsNoRevenue() throws {
        let quiet = AskToolsTests.project()
        let json = try AskToolsTests.object(AskSales.run([], project: quiet, window: Self.week, split: nil).json.text)
        #expect(json["error"] as? String == "not_available")
        #expect(try AskToolsTests.object(AskSales.run([], project: Self.ferry, window: Self.week, split: nil).json.text)["error"] as? String == "failed")
    }

    @Test func readsItsArguments() throws {
        let tool = RevenueBreakdownTool()
        #expect(try AskToolsTests.read(tool) == .init(days: 7, split: nil))
        #expect(try AskToolsTests.read(tool, #"{"days":14,"by":"Kind"}"#) == .init(days: 14, split: .kind))
        #expect(throws: ToolInvalid.self) { try AskToolsTests.read(tool, #"{"days":30}"#) }
        #expect(throws: ToolInvalid.self) { try AskToolsTests.read(tool, #"{"by":"product"}"#) }
        let call = AskToolsTests.call("revenue_breakdown", #"{"days":7}"#)
        #expect(call.title(in: [Self.ferry]) == AskToolsTests.local("近 \(7) 天的钱从哪来"))
        #expect(call.source(in: [Self.ferry]) == .revenueCat)
    }

    @Test func comparesTheExactWeekdayIgnoringBothTodayAndTheInterveningDays() throws {
        let args = try AskToolsTests.read(RevenueBreakdownTool(), #"{"days":1,"to":"2026-11-19","compare_to":"2026-11-12"}"#)
        let window = try AskSales.Window(args, zone: Self.utc, now: Self.now)
        let result = AskSales.run(Self.sold, project: Self.ferry, window: window, split: nil)
        let total = try #require(result.json["total"])
        #expect(window.range == 1..<2 && window.before == 8..<9)
        #expect(result.json["range"]?["from"] == .string("2026-11-19"))
        #expect(result.json["before"]?["to"] == .string("2026-11-12"))
        #expect(result.json["partialDay"] == nil)
        #expect(total["revenue"]?.text == "0" && total["revenueBefore"]?.text == "39.99")
        #expect(total["orders"] == .int(0) && total["ordersBefore"] == .int(1))
        #expect(total["changePercent"]?.text == "-100")
        #expect(total["revenueDelta"]?.text == "-39.99")
        #expect(total["ordersDelta"]?.text == "-1")
        #expect(total["revenuePerOrder"] == .null && total["revenuePerOrderBefore"]?.text == "39.99")
        #expect(result.json["currency"] == .string("USD"))
        let short = AskSales.run(Array(Self.sold.prefix(8)), project: Self.ferry, window: window, split: nil)
        #expect(short.json["error"] == .string("failed"))
    }

    @Test func crossesMonthAndDaylightSavingInTheSourcesCalendar() throws {
        let clock = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(ISO8601.parse("2026-11-03T03:15:00Z"))
        let input = RevenueBreakdownTool.Arguments(days: 2, split: nil, to: AskDay("2026-11-01"))
        let window = try AskSales.Window(input, zone: clock, now: now)
        #expect(window.range == 1..<3 && window.before == 3..<5)
        #expect(window.period(window.range)["from"] == .string("2026-10-31"))
        #expect(window.period(window.before)["to"] == .string("2026-10-30"))
        #expect(try AskSales.Window(input, zone: .gmt, now: now).range == 2..<4)
    }

    @Test func onlyOffersSupportedComparisonsAndCharts() throws {
        var unknown = Self.ferry
        unknown.metrics.revenue = .posthogEvent(event: "paid", valueProperty: "amount")
        let result = AskSales.run(Self.sold, project: unknown, window: Self.week, split: nil)
        #expect(result.json["currency"] == .null && result.visual == nil)
        #expect(result.json["partialDay"] == .string("2026-11-20"))
        #expect(result.json["total"]?["changePercent"] == nil)
        #expect(result.json["total"]?["revenueDelta"] == nil)
        #expect(result.json["total"]?["ordersDelta"] == nil)
        var onlyCountry = Self.sold
        for index in onlyCountry.indices { onlyCountry[index].split.removeValue(forKey: .plan) }
        let missing = AskSales.run(onlyCountry, project: Self.ferry, window: Self.week, split: .plan)
        #expect(missing.visual == nil && missing.json["byCountry"] != nil)
    }

    @Test func signedDeltasUseBothSourceAmountsAtTheirCurrencyPrecision() throws {
        #expect(AskSales.difference(15.004, 11.996, currency: "USD") == 3)
        #expect(AskSales.difference(1364, 3593.6, currency: "USD") == -2229.6)
        #expect(AskSales.difference(20.1, 14.6, currency: nil) == 5.5)
        #expect(AskSales.difference(1.234, 1.232, currency: "KWD") == 0.002)
    }

    @Test func noTransactionsMeasurePreservesRevenueWithoutClaimingZeroSales() throws {
        let days = RevenueCatClient.days(
            splits: [.country: ["2026-11-20": ["DE": .init(revenue: 36.75, transactions: nil)]]],
            proceeds: [:], names: [:], project: Self.ferry.id, today: Self.now, breakdownOnly: true
        )
        #expect(days[0].sales.isEmpty && days[0].proceeds == nil)
        let result = AskSales.run(days, project: Self.ferry, window: Self.week, split: nil)
        let total = try #require(result.json["total"])
        #expect(total["revenue"]?.text == "36.75" && total["orders"] == .null && total["revenuePerOrder"] == .null)
        #expect(total["ordersDelta"] == nil)
        #expect(JSONValue.parse(result.json.text)?["byCountry"]?.items?.first?["orders"] == .null)
    }

    @Test func demoOrderAndProductAnswersReconcileAcrossTools() async throws {
        let shop = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let today = AskDay(AskToolsTests.world.simulatedNow, in: AskOutput.zone(shop))
        let yesterday = today.adding(days: -1, in: AskOutput.zone(shop))
        let read = await AskToolsTests.demo("revenue_breakdown", #"{"days":1,"to":"\#(yesterday)"}"#, project: shop)
        let breakdown = try #require(JSONValue.parse(read.output))
        let products = try #require(breakdown["byProduct"]?.items)
        for metric in ["orders", "revenue"] {
            let result = await AskToolsTests.demo("metric_window", #"{"window":"yesterday","metric":"\#(metric)","breakdown":"product"}"#, project: shop)
            let window = try #require(JSONValue.parse(result.output))
            #expect(window["total"]?["current"] == breakdown["total"]?[metric])
            #expect(window["total"]?["previous"] == breakdown["total"]?[metric + "Before"])
            for product in products {
                let row = try #require(window["rows"]?.items?.first { $0.items?.first == product["part"] }?.items)
                #expect(row[1] == product[metric] && row[2] == product[metric + "Before"])
            }
        }
    }

    @Test func financialToolsStayOnTheConnectedProject() async throws {
        let atlas = try #require(DemoWorld.projects.first { $0.id == DemoWorld.atlasId })
        let shop = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        for (name, target) in [("subscription_health", atlas), ("stripe_subscriptions", shop), ("stripe_revenue", shop)] {
            let result = await AskToolsTests.demo(name, "{}", project: target)
            #expect(JSONValue.parse(result.output)?["error"]?.string == "not_available")
        }
    }

    @Test func currentCancellationShareNeverBorrowsTheMovementWindow() async throws {
        let ferry = try #require(DemoWorld.projects.first { $0.id == DemoWorld.ferryId })
        let read = await AskToolsTests.demo("subscription_health", #"{"days":7}"#, project: ferry)
        let json = try #require(JSONValue.parse(read.output))
        #expect(json["active"]?.int == 47 && json["cancelling"]?.int == 15)
        #expect(json["cancellingPercent"]?.double == 31.9)
        #expect(json["definition"]?.string?.contains("no switch dates") == true)
        #expect(json["movement"]?["churned"] != nil)
    }
}

extension LiveProviderTests {
    @Test func revenueBreakdownValidatesBeforeReadingAndOnlyAsksForAggregates() async throws {
        var shop = project
        shop.metrics.revenue = .posthogEvent(event: "paid", valueProperty: "amount")
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19","DE","Monthly",null,null,null,null,null,null,2,18.80],["2026-11-18","US","Monthly",null,null,null,null,null,null,1,9.75]]}"#)])
        for bad in [
            #"{"days":0}"#, #"{"days":1.5}"#, #"{"days":15,"to":"2026-11-19"}"#,
            #"{"from":"2026-11-18"}"#, #"{"to":"2026-11-21"}"#, #"{"to":"2026-11-31"}"#,
            #"{"days":7,"to":"2026-11-19","compare_to":"2026-11-14"}"#,
            #"{"days":1,"to":"2026-11-19","compare_to":"2026-10-21"}"#
        ] {
            let read = await ask("revenue_breakdown", bad, project: shop)
            #expect(JSONValue.parse(read.output)?["error"]?.string == "invalid")
        }
        #expect(StubProtocol.seen.isEmpty)
        let result = await ask("revenue_breakdown", #"{"days":1,"to":"2026-11-19"}"#, project: shop)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_sales_days"])
        let json = try #require(JSONValue.parse(result.output))
        #expect(json["total"]?["orders"]?.int == 2 && json["total"]?["revenuePerOrder"]?.double == 9.40)
        #expect(json["total"]?["revenuePerOrderBefore"]?.double == 9.75)
        #expect(json["byProduct"]?.items?.first?["part"]?.string == "Monthly")
        #expect(json["currency"] == .null)
    }
}
