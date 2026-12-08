import Foundation
import Testing
@testable import SnuffleKit

@Suite("Payment events")
struct PaymentEventTests {
    let link = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "p", timeZone: "UTC")

    @Test func searchPicksEventsByName() throws {
        let sql = PostHogQueries.paymentEvents(since: Date(timeIntervalSince1970: 1_700_000_000), surfaces: nil)
        #expect(sql.hasPrefix("SELECT event, count() AS n, [] AS sf, countIf(toFloat(replaceAll(JSONExtractRaw(properties, 'value'), '\"', '')) > 0) AS a0"))
        #expect(sql.contains("WHERE timestamp >= fromUnixTimestamp(1700000000) AND NOT startsWith(event, '$')"))
        #expect(sql.hasSuffix("GROUP BY event ORDER BY n DESC LIMIT 20"))

        // The name rule, as PostHog's RE2 reads it (case ignored).
        func matches(_ pattern: String, _ name: String) -> Bool { name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        func payment(_ name: String) -> Bool {
            (matches(PaymentEvent.plain, name) || (matches(PaymentEvent.payment, name) && matches(PaymentEvent.done, name))) && !matches(PaymentEvent.undone, name)
        }
        for name in ["purchase", "app_paywall_purchase_succeeded", "Order Completed", "subscription_renewed", "checkout_completed", "Subscription"] {
            #expect(payment(name), "\(name)")
        }
        for name in ["paid_skill_install_succeeded", "skill_paid_model_blocked", "checkout_started", "app_paywall_purchase_failed",
                     "credit_pack_purchase_tapped", "paywall_restore_succeeded", "order_cancelled", "purchase_refunded"] {
            #expect(!payment(name), "\(name)")
        }
    }

    @Test func readsAmountAndSurfaces() {
        // A website's checkout with a price, and the apps' store purchase without one.
        let rows: [[JSONValue]] = [
            [.string("purchase"), .number(120), .array([.string("web")]), .number(120), .number(0), .number(0), .number(0), .number(0)],
            [.string("app_paywall_purchase_succeeded"), .number(8), .array([.string("lib:posthog-react-native"), .string("-"), .string("lib:posthog-ios")]),
             .number(0), .number(0), .number(0), .number(0), .number(0)],
            [.string("broken")]
        ]
        #expect(PostHogParsing.paymentEvents(rows) == [
            PaymentEvent(event: "purchase", amount: "value", surfaces: ["web"], count: 120),
            PaymentEvent(event: "app_paywall_purchase_succeeded", surfaces: ["lib:posthog-ios", "lib:posthog-react-native"], count: 8)
        ])
    }

    @Test func contextListsThemAndProjectsKeepThem() throws {
        var project = Project(name: "p", tint: .ink, posthog: link)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        project.payments = PaymentEvents(events: [
            PaymentEvent(event: "purchase", amount: "value", surfaces: ["web"], count: 9),
            PaymentEvent(event: "app_purchase_succeeded", count: 2)
        ], checkedAt: now)
        let counting = AskContext.counting(project)
        #expect(counting["paymentEvents"] == .array([.string("purchase (amount value; from web)"), .string("app_purchase_succeeded (no amount)")]))

        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        #expect(decoded.payments == project.payments)
        #expect(project.payments?.isStale(now: now.addingTimeInterval(86_400)) == false)
        #expect(project.payments?.isStale(now: now.addingTimeInterval(8 * 86_400)) == true)

        project.unlink(.posthog)
        #expect(project.payments == nil)
    }
}
