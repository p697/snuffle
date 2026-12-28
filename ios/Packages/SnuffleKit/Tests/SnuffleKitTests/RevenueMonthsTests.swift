import Foundation
import Testing
@testable import SnuffleKit

struct RevenueMonthsTests {
    let utc = TimeZone(identifier: "UTC")!
    let now = ISO8601.parse("2026-11-20T01:30:00Z")!

    @Test func monthsStopAtTheFirstSaleAndCountTheYearBefore() {
        let months = RevenueMonths.from([
            "2026-11": RevenueDetail.Day(revenue: 10, orders: 1),
            "2026-01": RevenueDetail.Day(revenue: 5, orders: 1),
            "2025-11": RevenueDetail.Day(revenue: 2, orders: 1)
        ], projectId: UUID(), now: now, in: utc)
        #expect(months.months.count == 13, "back to November 2025, nothing older")
        #expect(RevenueMonths.key(months.starts.last!, in: utc) == "2025-11")
        #expect(months.year == 15 && months.yearBefore == 2 && months.allTime == 17)
        #expect(months.values == [.revenueYear: 15, .revenueTotal: 17] && months.previous == [.revenueYear: 2])

        let young = RevenueMonths.from(["2026-10": RevenueDetail.Day(revenue: 3, orders: 1)], projectId: UUID(), now: now, in: utc)
        #expect(young.months.count == 2 && young.yearBefore == nil && young.previous.isEmpty)
        let none = RevenueMonths.from([:], projectId: UUID(), now: now, in: utc)
        #expect(none.months.count == 1 && none.allTime == 0, "the current month stays")
    }

    @Test func monthStartsFollowTheZone() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 01:30 UTC on Nov 20 is already Nov 20 in Tokyo; a moment before midnight UTC on Oct 31 is Nov 1 there.
        let edge = ISO8601.parse("2026-10-31T20:00:00Z")!
        #expect(RevenueMonths.key(RevenueMonths.monthStarts(now: edge, in: tokyo)[0], in: tokyo) == "2026-11")
        #expect(RevenueMonths.key(RevenueMonths.monthStarts(now: edge, in: utc)[0], in: utc) == "2026-10")
        #expect(RevenueMonths.key(RevenueMonths.monthStarts(now: now, in: utc).last!, in: utc) == "2015-01")
    }

    @Test func posthogMonthsReadSplitAndPlainRows() throws {
        let clock = ProjectClock(now: now, timeZoneIdentifier: "UTC")
        let split: [[JSONValue]] = [
            ["2026-11-01", "US", "Pro", .null, .null, .null, .null, .null, .null, 2, 20],
            ["2026-11-01", "JP", "Pro", .null, .null, .null, .null, .null, .null, 1, 8.5],
            ["2025-02-01", .null, .null, .null, .null, .null, .null, .null, .null, 1, 4]
        ]
        let months = try PostHogParsing.salesMonths(split, projectId: UUID(), clock: clock)
        #expect(months.months.count == 22 && months.months[0].revenue == 28.5 && months.months[0].orders == 3)
        #expect(months.months[0].split[.country]?["JP"]?.revenue == 8.5 && months.months[21].split[.country]?["unknown"]?.orders == 1)
        let plain = try PostHogParsing.salesMonths([["2026-10-01", 4, 12.0]], projectId: UUID(), clock: clock)
        #expect(plain.months.count == 2 && plain.months[1].revenue == 12 && plain.months[1].orders == 4)
        let sql = PostHogQueries.salesMonths(event: "purchase", valueProperty: "value", clock: clock, splits: false)
        #expect(sql.contains("toStartOfMonth(toTimeZone(timestamp, ") && sql.contains("GROUP BY month"))
    }
}

extension LiveProviderTests {
    /// The 12-month and all-time numbers come from one monthly chart, read only when something shows them.
    @Test func revenueCatMonthsFillTheYearAndEverything() async throws {
        // November 2026 (this month), October 2026, November 2025 (a year back) and June 2025.
        let chart = #"{"measures":[{"display_name":"Revenue"},{"display_name":"Transactions"}],"values":[{"cohort":1793491200,"measure":0,"value":7},{"cohort":1793491200,"measure":1,"value":1},{"cohort":1790812800,"measure":0,"value":5},{"cohort":1790812800,"measure":1,"value":1},{"cohort":1761955200,"measure":0,"value":4},{"cohort":1761955200,"measure":1,"value":1},{"cohort":1748736000,"measure":0,"value":2},{"cohort":1748736000,"measure":1,"value":1}]}"#
        StubProtocol.reset(["api.revenuecat.com/v2/projects/proj1/charts/revenue": (200, chart)])
        var project = project
        project.posthog = nil
        let live = provider(store: store)
        let plain = await live.refresh(project, metrics: [.revenueMonth], previous: nil).snapshot
        #expect(plain[.revenueYear] == nil && StubProtocol.seen.count == 1, "no monthly read unless shown")
        StubProtocol.reset(["api.revenuecat.com/v2/projects/proj1/charts/revenue": (200, chart)])
        let snapshot = await live.refresh(project, metrics: [.revenueMonth, .revenueYear, .revenueTotal], previous: nil).snapshot
        #expect(snapshot[.revenueYear] == 12 && snapshot.previous[.revenueYear] == 6 && snapshot[.revenueTotal] == 18)
        #expect(snapshot.hourlyRead.isSuperset(of: [.revenueYear, .revenueTotal]))
        let monthly = try #require(StubProtocol.seen.first { $0.url?.query()?.contains("resolution=2") == true })
        #expect(monthly.url?.query()?.contains("start_date=2015-01-01&end_date=2026-11-20") == true)
    }

    @Test func revenueCatRefreshReplacesTheOpenMonthWithoutAnotherChart() async throws {
        var project = project
        project.posthog = nil
        let live = provider(store: store)
        let path = "api.revenuecat.com/v2/projects/proj1/charts/revenue"
        let monthly = path + "?start_date=2015-01-01"
        let history = #"{"values":[{"cohort":1761955200,"measure":0,"value":4},{"cohort":1790812800,"measure":0,"value":25},{"cohort":1793491200,"measure":0,"value":7}]}"#
        func daily(_ amount: Double) -> String {
            // Last month's sale is inside the daily window but already included in closed months.
            #"{"values":[{"cohort":1793404800,"measure":0,"value":25},{"cohort":1793491200,"measure":0,"value":7},{"cohort":1795132800,"measure":0,"value":\#(amount)}]}"#
        }
        let now = live.now()
        var cache = RefreshCache()
        let metrics: Set<Metric> = [.revenueYear, .revenueTotal]
        StubProtocol.reset([path: (200, daily(0)), monthly: (200, history)])
        let first = await refreshed(live, project, metrics: metrics, cache: &cache, at: now).1
        #expect(first[.revenueTotal] == 36 && StubProtocol.seen.count == 2)
        cache = try JSONDecoder().decode(RefreshCache.self, from: JSONEncoder().encode(cache))
        for (step, sale) in [9.99, 9.99, -2.0].enumerated() {
            StubProtocol.reset([path: (200, daily(sale))])
            let result = await refreshed(live, project, metrics: metrics, cache: &cache, at: now.addingTimeInterval(Double(step + 1))).1
            #expect(abs(try #require(result[.revenueTotal]) - (36 + sale)) < 0.001)
            #expect(abs(try #require(result[.revenueYear]) - (32 + sale)) < 0.001)
            #expect(result.previous[.revenueYear] == 4 && result.hourlyReadAt == now)
            #expect(StubProtocol.seen.count == 1 && StubProtocol.seen.first?.url?.query()?.contains("resolution=0") == true)
        }
        StubProtocol.reset([path: (403, "{}")])
        let failed = await refreshed(live, project, metrics: metrics, cache: &cache, at: now.addingTimeInterval(10)).1
        #expect(failed[.revenueTotal] == 34 && !failed.failures.isEmpty)

        // A pre-upgrade cache has totals and a fresh hourly timestamp, but no month baseline.
        cache.snapshots[project.id]?.revenueCatHistory = nil
        StubProtocol.reset([path: (200, daily(9.99)), monthly: (200, history)])
        let upgraded = await refreshed(live, project, metrics: metrics, cache: &cache, at: now.addingTimeInterval(20)).1
        #expect(upgraded[.revenueTotal] == 45.99 && StubProtocol.seen.count == 2)
        StubProtocol.reset([path: (200, daily(9.99)), monthly: (200, history)])
        _ = await refreshed(live, project, metrics: metrics, cache: &cache, at: now.addingTimeInterval(3_620))
        #expect(StubProtocol.seen.count == 2, "closed months are reconciled after one hour")
    }

    @Test func revenueCatSplitReadUpdatesOnlyItsProjectAndSurvivesAnOlderRefresh() throws {
        let now = try #require(ISO8601.parse("2026-10-31T23:59:59Z"))
        let linked = project
        let months = RevenueMonths.from(["2026-10": .init(revenue: 10)], projectId: linked.id, now: now, in: .gmt)
        var card = ProjectSnapshot(projectId: months.projectId, fetchedAt: now.addingTimeInterval(-10), dayStart: now,
                                   values: [.revenueTotal: 3], countedAs: linked.metrics.inEffect)
        let older = card
        let applied = card.applyRevenueCatMonths(months, for: linked)
        #expect(applied)
        #expect(card[.revenueTotal] == 10 && card.hourlyReadAt == nil)
        #expect(older.fillingGaps(from: card)[.revenueTotal] == 10)
        let baseline = try #require(card.revenueCatHistory)
        let link = try #require(linked.revenueCat)
        #expect(baseline.matches(link, at: now))
        #expect(!baseline.matches(link, at: now.addingTimeInterval(2)))
        var other = link
        other.projectId = "another"
        #expect(!baseline.matches(other, at: now))
        card.fetchedAt = now.addingTimeInterval(2)
        let stale = card.applyRevenueCatMonths(months, for: linked)
        #expect(!stale)
    }

    @Test func stripeMonthsBucketPaymentsAndRefundsByUTCMonth() async throws {
        let live = provider(store: MemoryCredentialStore([posthogAccount: .token(APIToken(value: "fixture"))]))
        let october = 1790812800 + 86400 * 3, november = 1793491200 + 3600
        let payment = #"{"id":"a","created":\#(october),"currency":"usd","status":"succeeded","captured":true,"amount":900,"billing_details":{"address":{"country":"DE"}},"balance_transaction":{"amount":900,"net":850,"currency":"usd"}}"#
        let later = #"{"id":"b","created":\#(november),"currency":"usd","status":"succeeded","captured":true,"amount":500,"balance_transaction":{"amount":500,"net":470,"currency":"usd"}}"#
        let refund = #"{"id":"r","created":\#(november),"currency":"usd","status":"succeeded","amount":200,"balance_transaction":{"amount":-200,"net":-200,"currency":"usd"}}"#
        StubProtocol.reset(["api.stripe.com/v1/charges": (200, #"{"data":[\#(later),\#(payment)],"has_more":false}"#),
                            "api.stripe.com/v1/refunds": (200, #"{"data":[\#(refund)],"has_more":false}"#)])
        var project = Project(name: "Shop", tint: .ink)
        project.setLink(.stripe, SourceLink(connector: .stripe, connectionId: posthogAccount, resourceId: "test", name: "Demo", details: ["currency": .string("USD")]))
        project.metrics.revenue = .stripe
        let months = try #require(try await live.revenueMonths(for: project, splits: true))
        #expect(months.months.count == 2)
        #expect(months.months[0].revenue == 3 && months.months[0].orders == 1 && months.months[0].refunds == 1)
        #expect(months.months[1].revenue == 9 && months.months[1].proceeds == 8.5 && months.months[1].split[.country]?["DE"]?.orders == 1)
    }
}
