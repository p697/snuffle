import Foundation

/// 问问 reads RevenueCat's overview and daily charts, and where the money came from. `revenue_breakdown` reads a
/// project's PostHog revenue event too, when that is how it counts revenue.
extension RevenueCatConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(RevenueTool()), ToolSpec(RevenueBreakdownTool()), ToolSpec(SubscriptionHealthTool())] }
}

struct RevenueTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var range: AskRange
        var chart: AskRevenueChart
    }

    let name = "revenue"
    let summary = "RevenueCat, in USD, across every store it sells in (a store not connected here is still counted): the overview (MRR, active subscriptions and trials now; 28-day revenue, new customers and active users) and per UTC day revenue, transactions, new customers, active subscriptions, MRR and refunds. Default: the last 28 UTC days."
    let parameters = [
        MetricArguments.day("from", "First UTC day"), MetricArguments.day("to", "Last UTC day"),
        ToolParameter("chart", ToolParameter.string("The line the answer can show; default revenue.", values: AskRevenueChart.allCases.map(\.rawValue)))
    ]
    let shapes: [ToolResultShape] = [.numbers, .trend]
    let doc = ToolDoc(
        arguments: "`project`, `from`, `to` (default the last 28 UTC days), `chart` (`revenue`, `mrr`, `active_subscriptions`, `new_customers`; default `revenue`)",
        result: "RevenueCat: the overview (MRR, active subscriptions and trials now; revenue, new customers and active users over 28 days; USD) and per UTC day revenue, transactions, new customers, active subscriptions, MRR, refunds and refunded revenue; a chart RevenueCat does not answer is listed in `\"unavailable\"`. Draws `chart`'s line a day."
    )

    func offered(to project: Project) -> Bool { project.revenueCat != nil }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let range = try read.range()
        return Arguments(range: range, chart: try read.choice("chart", AskRevenueChart.self, default: .revenue))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        switch arguments.chart {
        case .revenue: String(localized: "RevenueCat 收入和订阅", bundle: .module)
        case .mrr: String(localized: "RevenueCat 每天的 MRR", bundle: .module)
        case .activeSubscriptions: String(localized: "RevenueCat 每天的有效订阅", bundle: .module)
        case .newCustomers: String(localized: "RevenueCat 每天的新客户", bundle: .module)
        }
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { .revenueCat }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askRevenue(arguments.range, chart: arguments.chart, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.revenue(arguments.range, chart: arguments.chart, project: project)
    }
}

/// `revenue_breakdown` (`AskSales`): the last days against as many before, split, from the 30 days the 收入 tab reads.
struct RevenueBreakdownTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var days: Int
        /// The split to chart; nil charts the one where a part moved most.
        var split: RevenueDetail.Split?
    }

    let name = "revenue_breakdown"
    let summary = "Where the money came from: the last days through today against as many days just before, from the 30 days the phone reads (Stripe payments less refunds, RevenueCat, or the PostHog revenue event): revenue and orders by country, plan (RevenueCat's plan length: P1M, P1Y, lifetime; PostHog: the product), kind of sale (new, renewal, comeback, change, purchase) and store. The way to explain a change in revenue."
    let parameters = [
        ToolParameter("days", ToolParameter.integer("1–\(AskSales.maxDays), default 7: the days through today, set against as many before.")),
        ToolParameter("by", ToolParameter.string("The split to chart; default the one where a part moved most.", values: RevenueDetail.Split.allCases.map(\.rawValue)))
    ]
    let shapes: [ToolResultShape] = [.numbers, .split]
    let doc = ToolDoc(
        arguments: "`project`, `days` (1–\(AskSales.maxDays), default 7), `by` (`country`, `plan`, `kind`, `store`)",
        result: "The last `days` days through today against as many just before, from the 30 days the 收入 tab reads (Stripe or RevenueCat by UTC date, or the project's PostHog revenue event in its zone): revenue and orders in total and by country, plan (`byProduct` for PostHog), kind of sale and store (top 8 and `other`); sums only, never a single order. Charts `by`, else the split where one part moved most." // l10n-ignore: the protocol's doc, never shown
    )

    func offered(to project: Project) -> Bool { project.metrics.revenue != .none }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        Arguments(
            days: try read.int("days", in: 1...AskSales.maxDays, default: 7),
            split: read.has("by") ? try read.choice("by", RevenueDetail.Split.self, default: nil) : nil
        )
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        String(localized: "近 \(arguments.days) 天的钱从哪来", bundle: .module)
    }

    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? {
        switch project?.metrics.revenue {
        case .posthogEvent?: .posthog
        case .stripe?: .stripe
        case .revenueCat?: .revenueCat
        default: nil
        }
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        await provider.askSales(arguments.days, split: arguments.split, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        world.sales(arguments.days, split: arguments.split, project: project)
    }
}

/// The latest statuses in one RevenueCat chart, without enumerating customers.
struct SubscriptionHealthTool: SourceTool {
    let name = "subscription_health"
    let summary = "RevenueCat subscription health now: active, set to renew, set to cancel (auto-renew off), and billing issues. Add days for started and churned subscriptions. Null counts are unknown."
    let parameters = [ToolParameter("days", ToolParameter.integer("Only for movement: started (including reactivated) and churned over 1–30 UTC days through today."))]
    let shapes: [ToolResultShape] = [.numbers]
    let doc = ToolDoc(arguments: "`project`, optional `days` (1–30 for movement)", result: "Current RevenueCat subscription status counts: active, renewing, cancelling, billing issues, plus started and churned in the optional UTC window. Null means the measure was unavailable.")
    func offered(to project: Project) -> Bool { project.revenueCat != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Int? {
        try read.has("days") ? read.int("days", in: 1...30, default: 7) : nil
    }
    func title(_ days: Int?, project: Project?) -> String { "RevenueCat · " + String(localized: "订阅", bundle: .module) }
    func source(_ days: Int?, project: Project?) -> ConnectorID? { .revenueCat }

    func live(_ days: Int?, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.revenueCat else { return AskRun.notAvailable(.revenueCat, "Connect RevenueCat.") }
        do {
            let client = try await provider.revenueCat(link.connectionId)
            let chart = try await client.subscriptionStatus(projectId: link.projectId)
            var movement: AskJSON?
            if let days {
                let today = provider.now()
                do {
                    let series = try await client.movement(projectId: link.projectId, ending: today, days: days)
                    func total(_ name: String) -> Int? {
                        guard series.measure(name) != nil else { return nil }
                        return Int(RevenueCatClient.daily(series, name, today: today, days: days).reduce(0, +).rounded())
                    }
                    let started = total("new actives").flatMap { new in total("resubscription actives").map { new + $0 } }
                    movement = Self.range(days, today: today, started: started, churned: total("churned actives"))
                } catch {
                    movement = .obj(["error": "Movement unavailable"])
                }
            }
            return output(active: chart.latestCount("total active subscriptions"), renewing: chart.latestCount("active subscriptions set to renew"),
                          cancelling: chart.latestCount("active subscriptions set to cancel"), billing: chart.latestCount("active subscriptions billing issue"), movement: movement)
        } catch { return AskRun.failed(.revenueCat, error) }
    }

    func demo(_ days: Int?, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        let counts = DemoWorld.subscriptions(at: world.now)
        let movement = days.map { days in
            Self.range(days, today: world.now, started: counts.started.prefix(days).reduce(0, +), churned: counts.churned.prefix(days).reduce(0, +))
        }
        return output(active: counts.active, renewing: counts.renewing, cancelling: counts.cancelling, billing: counts.billingIssue, movement: movement)
    }

    private static func range(_ days: Int, today: Date, started: Int?, churned: Int?) -> AskJSON {
        let end = AskDay(today, in: .gmt)
        return .obj(["from": .string(end.adding(days: 1 - days, in: .gmt).description), "through": .string(end.description),
                     "zone": "UTC", "started": started.map(AskJSON.int) ?? .null, "churned": churned.map(AskJSON.int) ?? .null])
    }

    private func output(active: Int?, renewing: Int?, cancelling: Int?, billing: Int?, movement: AskJSON?) -> AskOutcome {
        AskOutcome(json: .obj(["active": active.map(AskJSON.int) ?? .null, "renewing": renewing.map(AskJSON.int) ?? .null,
                               "cancelling": cancelling.map(AskJSON.int) ?? .null, "billingIssue": billing.map(AskJSON.int) ?? .null, "movement": movement]), source: .revenueCat)
    }
}
