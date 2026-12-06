import Foundation

/// 问问 reads RevenueCat's overview and daily charts, and where the money came from. `revenue_breakdown` reads a
/// project's PostHog revenue event too, when that is how it counts revenue.
extension RevenueCatConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(RevenueTool()), ToolSpec(RevenueBreakdownTool())] }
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
