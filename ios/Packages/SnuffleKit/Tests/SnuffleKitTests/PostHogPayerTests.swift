import Foundation
import Testing
@testable import SnuffleKit

@Suite("Payers of PostHog orders")
struct PostHogPayerTests {
    let projectId = UUID()
    /// 2026-12-07 15:13:08 UTC.
    let paidAt = Date(timeIntervalSince1970: 1_796_656_388)

    var order: Order { Order(id: "o3", projectId: projectId, date: paidAt, amount: 300, product: "Max 年付", country: "US") }

    /// A `payerPayments` row: uuid, time, value, country, seven product columns, person id, created_at, then email,
    /// $email, name, $name, country, city, utm source and referring domain.
    func row(_ id: String, _ time: String, _ value: Double, name: String?, city: String?) -> [JSONValue] {
        [.string(id), .string(time), .number(value), .string("US")] + Array(repeating: JSONValue.null, count: 7)
            + [.string("p-1"), .string("2025-12-21 06:03:16.000"), .string("a@example.com"), .null, name.map(JSONValue.string) ?? .null, .null,
               .string("US"), city.map(JSONValue.string) ?? .null, .string("null"), .string("$direct")]
    }

    @Test func payerReadsThePersonFromTheNewestSendAndPlacesTheOrder() throws {
        let rows = [
            row("o4", "2026-12-08 01:00:00.000000", 20, name: "Newest", city: "Cambridge"),
            row("o3", "2026-12-07 15:13:08.450000", 300, name: "Older", city: "Los Angeles"),
            row("o2", "2026-11-24 14:55:08.456000", 200, name: nil, city: nil),
            row("o1", "2026-04-21 03:34:44.125000", 10, name: nil, city: nil)
        ]
        let payer = try #require(PostHogParsing.payer(rows, order: order, projectId: projectId))
        #expect(payer.id == "p-1")
        #expect(payer.email == "a@example.com" && payer.name == "Newest" && payer.city == "Cambridge")
        #expect(payer.source == "$direct", "an unset utm source falls back to the referring domain")
        #expect(payer.firstSeen == ISO8601.parse("2025-12-21T06:03:16Z"))
        #expect(payer.payments.map(\.id) == ["o4", "o3", "o2", "o1"])
        #expect(payer.order.id == "o3" && payer.order.amount == 300)
        #expect(payer.ordinal == 3)
        #expect(payer.paid == 530)
    }

    @Test func aCutListHasNoOrdinal() throws {
        let rows = (0...PostHogQueries.payerPaymentLimit).map { row("o\($0)", "2026-12-07 15:13:08", 1, name: nil, city: nil) }
        let payer = try #require(PostHogParsing.payer(rows, order: Order(id: "o3", projectId: projectId, date: paidAt, amount: 1, product: nil, country: nil), projectId: projectId))
        #expect(!payer.complete && payer.ordinal == nil)
        #expect(payer.payments.count == PostHogQueries.payerPaymentLimit)
    }

    @Test func noRowsIsNoPayer() {
        #expect(PostHogParsing.payer([], order: order, projectId: projectId) == nil)
    }

    @Test func activityTalliesSurfacesAndEventsMostFirst() throws {
        var project = DemoWorld.projects.first { $0.id == DemoWorld.lumenId }!
        project.metrics.surfaces = [
            ProjectSurface(id: "web", rule: .web(hosts: [], visitors: false), name: "Web app"),
            ProjectSurface(id: "test", rule: .testHosts, role: .hidden)
        ]
        let row: [JSONValue] = [
            .string("2025-12-21 06:02:05.229000"), .string("2026-12-07 15:22:43.026000"), .number(5747), .number(623), .number(236), .number(27),
            .array([.array([.string("web"), .string("test"), .string("-")]), .array([.number(5700), .number(40), .number(7)])]),
            .array([.array([.string("button_click"), .string("skill_use_success"), .string("a"), .string("b"), .string("c"), .string("d")]),
                    .array([.number(353), .number(533), .number(5), .number(5), .number(4), .number(1)])])
        ]
        let activity = try #require(PostHogParsing.payerActivity([row], in: project))
        #expect(activity.events == 5747 && activity.sessions == 623 && activity.activeDays == 236 && activity.recentDays == 27)
        #expect(activity.surfaces == [PayerActivity.Use(title: "Web app", icon: .web, count: 5700)], "hidden surfaces and unclaimed events are left out")
        #expect(activity.top.map(\.name) == ["skill_use_success", "button_click", "a", "b", "c"])
        #expect(activity.lastSeen == ISO8601.parse("2026-12-07T15:22:43.026Z"))
    }

    @Test func aProjectWithoutFoundSurfacesNamesThePlatforms() throws {
        var project = DemoWorld.projects.first { $0.id == DemoWorld.lumenId }!
        project.metrics.surfaces = nil
        let row: [JSONValue] = [.null, .null, .number(3), .number(1), .number(1), .number(1),
                                .array([.array([.string("ios"), .string("web")]), .array([.number(1), .number(2)])]), .array([.array([]), .array([])])]
        let activity = try #require(PostHogParsing.payerActivity([row], in: project))
        #expect(activity.surfaces.map(\.icon) == [.web, .phone])
        #expect(activity.surfaces.map(\.title).last == "iOS")
    }

    @Test func aYearWithoutEventsIsNoActivity() {
        let row: [JSONValue] = [.null, .null, .number(0), .number(0), .number(0), .number(0), .array([.array([]), .array([])]), .array([.array([]), .array([])])]
        #expect(PostHogParsing.payerActivity([row], in: DemoWorld.projects[0]) == nil)
    }

    @Test func queriesFindThePersonByTheOrdersEvent() {
        let clock = ProjectClock(now: paidAt, timeZoneIdentifier: "Asia/Shanghai")
        let payments = PostHogQueries.payerPayments(of: order, event: "purchase", valueProperty: "value")
        let activity = PostHogQueries.payerActivity(of: order, event: "purchase", surfaces: nil, clock: clock)
        for hogql in [payments, activity] {
            #expect(hogql.contains("person_id IN (SELECT person_id FROM events WHERE event = 'purchase' AND uuid = 'o3' AND timestamp >= fromUnixTimestamp(1796569988) AND timestamp <= fromUnixTimestamp(1796742788) LIMIT 1)"))
        }
        #expect(payments.hasSuffix("LIMIT \(PostHogQueries.payerPaymentLimit + 1)"))
        #expect(activity.contains("timestamp >= fromUnixTimestamp(\(1_796_656_388 - 365 * 86_400))"))
        #expect(activity.contains("'Asia/Shanghai'"))
    }
}
