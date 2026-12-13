import SnuffleKit
import SwiftUI

// What 收入 takes to 问问 (`AskAttachment`): its chart of days with the period's total, where the money came from, a
// project's subscriptions and one order, each as the page showed it.

extension MoneyPage {
    /// The days on the chart, oldest first, as the sources count them: UTC for RevenueCat, the project's zone for
    /// PostHog.
    private var zone: TimeZone {
        guard let project = shown.first, project.revenueConnector == .posthog else { return .gmt }
        return project.zone
    }

    /// The currency every project shown counts in, when they agree.
    var currency: String? {
        let currencies = Set(shown.map(Self.currency(of:)))
        return currencies.count == 1 ? currencies.first ?? nil : nil
    }

    static func currency(of project: Project) -> String? {
        project.revenueCurrency
    }

    /// The chart and its total: each day's money (by project when there are several), the days chosen and what they
    /// add up to.
    func attachment(period: RevenuePeriod, picked day: Int?) -> AskAttachment? {
        guard complete else { return nil }
        let span = (0..<RevenueDetail.span).reversed()
        let now = Date.now
        let days = span.map { index in AskAttachment.day(Calendar.current.date(byAdding: .day, value: -index, to: now) ?? now, in: zone) }
        let parts = shown.map { project in
            (project.name, span.map { index in details[project.id]?.days.indices.contains(index) == true ? details[project.id]!.days[index].revenue : 0 })
        }
        var extra: [String: JSONValue] = [
            "chosen": .string(day.map { "the day \(days[days.count - 1 - $0])" } ?? (period == .today ? "today" : "the last \(period.days) days, today included")),
            "chosenTotal": total.map { .number(($0 * 100).rounded() / 100) } ?? .null,
            "chosenOrders": orders.map { .number(Double($0)) } ?? .null
        ]
        if let currency { extra["currency"] = .string(currency) }
        if let before { extra["daysBeforeTotal"] = .number((before.amount * 100).rounded() / 100) }
        let scope = shown.count == 1 ? shown[0].id : nil
        var item = AskAttachment.pageDays(
            id: "revenue-\(scope.map { $0.uuidString.prefix(8).lowercased() } ?? "all")", title: String(localized: "收入"),
            about: "Revenue each day on the Revenue tab\(shown.count > 1 ? ", by project" : ""), as each project's counting takes revenue (Stripe and RevenueCat by UTC day, PostHog in the project's zone); `chosen` is the period the page added up.",
            days: days, parts: parts, money: true, extra: extra, project: scope, readAt: now
        )
        // A combined chart has no single project id. Bind exactly the projects whose data it shows.
        if scope == nil { item.authorization = .init(projects: shown) }
        return item
    }

    /// Where the chosen days' money came from, split one way.
    func attachment(by way: RevenueDetail.Split, parts: [Breakdown.Part], period: RevenuePeriod, picked day: Int?) -> AskAttachment {
        let rows: [JSONValue] = parts.map { part in
            .object(["name": .string(part.label), "revenue": .number((part.revenue * 100).rounded() / 100), "orders": .number(Double(part.orders))])
        }
        var values: [String: JSONValue] = ["by": .string(way.rawValue), "parts": .array(rows), "days": .string(day == nil ? "\(period.days)" : "1")]
        if let currency { values["currency"] = .string(currency) }
        let bars = AskVisual(kind: .bars, points: parts.map { AskVisual.Point(label: $0.label, value: $0.revenue) }, money: true, currency: currency, split: way.rawValue)
        let scope = shown.count == 1 ? shown[0].id : nil
        var item = AskAttachment.screenChart(
            id: "split-\(way.rawValue)-\(scope.map { $0.uuidString.prefix(8).lowercased() } ?? "all")", title: String(localized: "钱从哪来"),
            about: "Where the chosen days' revenue came from on the Revenue tab, split by \(way.rawValue); \"rest\" is the smaller parts together.",
            values: .object(values), visual: bars, project: scope, readAt: .now
        )
        if scope == nil { item.authorization = .init(projects: shown) }
        return item
    }
}

extension RevenueDetail.Subscriptions {
    /// A project's RevenueCat subscriptions as its card shows them, the moves added up over `range`.
    func attachment(of project: Project, range: Range<Int>, label: String) -> AskAttachment {
        let started = range.reduce(0) { $0 + (started.indices.contains($1) ? started[$1] : 0) }
        let churned = range.reduce(0) { $0 + (churned.indices.contains($1) ? churned[$1] : 0) }
        let values: [String: JSONValue] = [
            "active": .number(Double(active)), "renewing": .number(Double(renewing)), "cancelling": .number(Double(cancelling)),
            "billingIssue": .number(Double(billingIssue)),
            "mrr": .array(mrr.reversed().map { .number(($0 * 100).rounded() / 100) }),
            "mrrNote": .string("monthly recurring revenue each day, oldest first, the last today; USD"),
            "startedInChosenDays": .number(Double(started)), "churnedInChosenDays": .number(Double(churned)),
            "chosenDays": .string("\(range.count)")
        ]
        let trend = AskVisual(kind: .trend, points: mrr.reversed().enumerated().map { AskVisual.Point(label: "\($0.offset)", value: $0.element) }, money: true)
        return .screenChart(
            id: "subscriptions-\(AskContext.id(project))", title: String(localized: "订阅") + " · " + label,
            about: "The project's RevenueCat subscriptions on the Revenue tab: who is subscribed now and whether they renew, monthly recurring revenue by day, and subscriptions started and lost over the chosen days.",
            values: .object(values), visual: trend, project: project.id, readAt: readAt
        )
    }
}

extension Order {
    /// The order as 收入 lists it, to ask about.
    func attachment(in project: Project) -> AskAttachment {
        .order(self, title: MoneyText.title(of: self), currency: MoneyPage.currency(of: project))
    }
}

extension StripeSubscriptions {
    func attachment(of project: Project) -> AskAttachment {
        let title = String(localized: "订阅")
        return .screenChart(id: "stripe-subscriptions-\(project.id)", title: title,
                            about: "Active and trialing Stripe subscriptions now. Each count caps at 10,000.",
                            values: .object(["active": .number(Double(active)), "trialing": .number(Double(trialing))]),
                            visual: nil, project: project.id, readAt: readAt)
    }
}
