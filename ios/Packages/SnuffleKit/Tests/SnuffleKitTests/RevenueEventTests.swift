import Foundation
import Testing
@testable import SnuffleKit

@Suite("Revenue events")
struct RevenueEventTests {
    let link = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "p", timeZone: "UTC")

    @Test func searchSumsAmountsWithTheirSurfaces() {
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let plain = PostHogQueries.revenueEvents(since: since, surfaces: nil)
        #expect(plain.hasPrefix("SELECT event, k, count() AS n, sum(toFloat(replaceAll(JSONExtractRaw(properties, k), '\"', ''))) AS s, countIf(JSONHas(properties, 'currency')) AS c FROM events"))
        #expect(plain.contains("ARRAY JOIN ['value', 'amount', 'revenue', 'price', 'total'] AS k WHERE timestamp >= fromUnixTimestamp(1700000000) AND NOT startsWith(event, '$')"))
        #expect(plain.hasSuffix("GROUP BY event, k ORDER BY n DESC LIMIT 100"))

        let surfaces = [ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)), ProjectSurface(id: "ios", rule: .app(library: "posthog-ios", systems: []))]
        #expect(PostHogQueries.revenueEvents(since: since, surfaces: surfaces).contains(", groupUniqArray(20)(multiIf("))
    }

    @Test func moneyComesBeforeOtherNumbers() {
        // YouMind's shape: web checkouts in USD, and app events whose price is credits.
        let rows: [[JSONValue]] = [
            [.string("paid_skill_install_succeeded"), .string("price"), .number(40), .number(96_832), .number(0), .array([.string("ios")])],
            [.string("purchase"), .string("value"), .number(209), .number(32_450), .number(209), .array([.string("web"), .string("-")])],
            [.string("purchase"), .string("amount"), .number(3), .number(12), .number(3), .array([.string("web")])],
            [.string("broken")]
        ]
        let events = PostHogParsing.revenueEvents(rows)
        #expect(events.map(\.event) == ["purchase", "paid_skill_install_succeeded"])
        #expect(events[0] == RevenueEvent(event: "purchase", property: "value", hasCurrency: true, count: 209, sum: 32_450, surfaces: ["web"]))
        #expect(RevenueEvent.best(events)?.event == "purchase")
        // Credits are offered to pick by hand, never counted on their own.
        #expect(RevenueEvent.best(Array(events.dropFirst())) == nil)
    }

    @Test func postHogsOwnSettingComesFirst() {
        let sent = RevenueEvent(event: "purchase", property: "value", hasCurrency: true, count: 200, sum: 1)
        let named = RevenueEvent(event: "order_paid", property: "total", configured: true, hasCurrency: false, count: 3, sum: 1)
        #expect(RevenueEvent.ordered([sent, named]).map(\.event) == ["order_paid", "purchase"])
        #expect(RevenueEvent.best([sent, named]) == named)
    }

    @Test func eventsCountOnlyWhileNothingElseDoes() {
        let purchase = RevenueEvent(event: "purchase", property: "value", hasCurrency: true, count: 9, sum: 90)
        var project = Project(name: "p", tint: .ink, posthog: link)
        let adopted = project.adoptRevenue([purchase])
        #expect(adopted)
        #expect(project.metrics.revenue == .posthogEvent(event: "purchase", valueProperty: "value"))
        #expect(project.revenueChecked)

        var billed = Project(name: "p", tint: .ink, posthog: link, metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat))
        let replaced = billed.adoptRevenue([purchase])
        #expect(!replaced)
        #expect(billed.metrics.revenue == .revenueCat)
        #expect(billed.revenueChecked)

        // Money a billing service received replaces an event, never the other service.
        project.countRevenue(from: .stripe)
        #expect(project.metrics.revenue == .stripe)
        project.countRevenue(from: .revenueCat)
        #expect(project.metrics.revenue == .stripe)
    }

    @Test func reachSaysWhenAnEventMissesSurfaces() {
        let web = ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil))
        let ios = ProjectSurface(id: "ios", rule: .app(library: "posthog-ios", systems: []))
        var project = Project(name: "p", tint: .ink, posthog: link)
        let purchase = RevenueEvent(event: "purchase", property: "value", hasCurrency: true, count: 9, sum: 90, surfaces: ["web"])
        #expect(project.partialReach(of: purchase) == nil)
        project.metrics.surfaces = [web, ios]
        #expect(project.partialReach(of: purchase) == [web])
        var everywhere = purchase
        everywhere.surfaces = ["web", "ios"]
        #expect(project.partialReach(of: everywhere) == nil)
    }

    @Test func checkedIsKept() throws {
        var project = Project(name: "p", tint: .ink, posthog: link)
        project.revenueChecked = true
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.revenueChecked)
        // Projects saved before the search look once.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        json["revenueChecked"] = nil
        #expect(try !JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json)).revenueChecked)
    }
}
