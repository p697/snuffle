import Foundation
import Testing
@testable import SnuffleKit

@Suite("Revenue events")
struct RevenueEventTests {
    let link = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "p", timeZone: "UTC")

    @Test func searchSumsAmountsWithTheirSurfaces() {
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let plain = PostHogQueries.revenueEvents(since: since, surfaces: nil)
        #expect(plain.hasPrefix("SELECT event, countIf(toFloat(properties.value) > 0) AS n0, sumIf(toFloat(properties.value), toFloat(properties.value) > 0) AS s0, countIf(toFloat(properties.value) > 0 AND properties.currency IS NOT NULL) AS c0, countIf(toFloat(properties.amount) > 0) AS n1"))
        #expect(plain.contains("FROM events WHERE timestamp >= fromUnixTimestamp(1700000000) AND NOT startsWith(event, '$') AND (toFloat(properties.value) > 0 OR toFloat(properties.amount) > 0 OR"))
        #expect(!plain.contains("ARRAY JOIN"))
        #expect(plain.hasSuffix("GROUP BY event ORDER BY count() DESC LIMIT 100"))

        let surfaces = [ProjectSurface(id: "web", rule: .web(hosts: [], visitors: nil)), ProjectSurface(id: "ios", rule: .app(library: "posthog-ios", systems: []))]
        #expect(PostHogQueries.revenueEvents(since: since, surfaces: surfaces).contains(", groupUniqArray(20)(multiIf("))
    }

    @Test func moneyComesBeforeOtherNumbers() {
        // YouMind's shape: web checkouts in USD, and app events whose price is credits.
        // Per property of `RevenueEvent.amountProperties` (value, amount, revenue, price, total): sends, sum, with a currency.
        func row(_ event: String, _ counts: [String: (Double, Double, Double)], _ surfaces: [String]) -> [JSONValue] {
            [.string(event)] + RevenueEvent.amountProperties.flatMap { key -> [JSONValue] in
                let (n, s, c) = counts[key] ?? (0, 0, 0)
                return [.number(n), n > 0 ? .number(s) : .null, .number(c)]
            } + [.array(surfaces.map(JSONValue.string))]
        }
        let rows: [[JSONValue]] = [
            row("paid_skill_install_succeeded", ["price": (40, 96_832, 0)], ["ios"]),
            row("purchase", ["value": (209, 32_450, 209), "amount": (3, 12, 3)], ["web", "-"]),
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
