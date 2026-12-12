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
        result: "RevenueCat: the overview (MRR, active subscriptions and trials now; revenue, new customers and active users over 28 days; USD) and per UTC day revenue, transactions, new customers, active subscriptions, MRR, refunds and refunded revenue; a chart RevenueCat does not answer is listed in `\"unavailable\"`. Sums and the daily trend require reported values on every date. `incompleteSums` names measures with missing days."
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

/// Compares two non-overlapping periods within the source's most recent 30 calendar days.
struct RevenueBreakdownTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var days: Int
        var split: RevenueDetail.Split?
        var to: AskDay?
        var compareTo: AskDay?
    }

    let name = "revenue_breakdown"
    let summary = "Explain sales, orders and revenue per order by country, plan or product, sale kind and store. Use the configured source and the exact signed deltas in total for a difference. Both periods must fit the last 30 calendar days (Stripe and RevenueCat UTC, PostHog project time)."
    let parameters = [
        ToolParameter("days", ToolParameter.integer("Days per period, 1–\(AskSales.maxDays), default 7. For one day set 1.")),
        ToolParameter("to", ToolParameter.string("Last day YYYY-MM-DD. Default today (partial). For a past change use the actual day.")),
        ToolParameter("compare_to", ToolParameter.string("Last day YYYY-MM-DD of a separate earlier period. Default immediately preceding. Use for same weekday.")),
        ToolParameter("by", ToolParameter.string("Only set when they specify a split. Omit to chart the biggest driver.", values: RevenueDetail.Split.allCases.map(\.rawValue)))
    ]
    let shapes: [ToolResultShape] = [.numbers, .split]
    let doc = ToolDoc(
        arguments: "`project`, `days` (1–\(AskSales.maxDays), default 7), `to` (default today), `compare_to` (default the day before the range starts), `by` (`country`, `plan`, `kind`, `store`)",
        result: "Two equal, non-overlapping periods within 30 days (Stripe and RevenueCat UTC, PostHog project time). Revenue, orders, signed deltas for complete periods, revenue per order when known and independent splits (top 8 and other). Stripe includes successful refunds. With one-time sales, RevenueCat includes subscription revenue only where daily sale kinds reconcile. Today is partial."
    )

    func offered(to project: Project) -> Bool { project.metrics.revenue != .none }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let days = try read.int("days", in: 1...AskSales.maxDays, default: 7)
        guard !read.has("days") || read.values["days"]?.double == Double(days) else {
            throw ToolInvalid(detail: "Use 1–\(AskSales.maxDays) whole days per period. Use daily revenue for longer spans.")
        }
        guard !read.has("from") else { throw ToolInvalid(detail: "Use days and to, not from.") }
        return Arguments(
            days: days,
            split: read.has("by") ? try read.choice("by", RevenueDetail.Split.self, default: nil) : nil,
            to: try read.day("to"), compareTo: try read.day("compare_to")
        )
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        guard let to = arguments.to else { return String(localized: "近 \(arguments.days) 天的钱从哪来", bundle: .module) }
        let label = MetricTitle.noun(AskMeasure(.revenue))
        if arguments.days == 1 { return MetricTitle.day(to) + " · " + label }
        let range = AskRange(from: to.adding(days: 1 - arguments.days, in: .gmt), to: to)
        return MetricTitle.label(.custom, range: range, noun: label)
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
        try await provider.askSales(arguments, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.sales(arguments, project: project)
    }
}

/// The latest statuses in one RevenueCat chart, without enumerating customers.
struct SubscriptionHealthTool: SourceTool {
    let name = "subscription_health"
    let summary = "RevenueCat subscription health now: active, set to renew, set to cancel (auto-renew off), and billing issues. Add days for started and churned subscriptions. Null counts are unknown."
    let parameters = [ToolParameter("days", ToolParameter.integer("Only for movement: started (including reactivated) and churned over 1–30 UTC days through today."))]
    let shapes: [ToolResultShape] = [.numbers]
    let doc = ToolDoc(arguments: "`project`, optional `days` (1–30 for movement)", result: "Current RevenueCat status counts, auto-renew off as a percentage of active subscriptions when known, plus actual starts and churn in the optional UTC window. Settings can change. Null means unavailable.")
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
        guard project.revenueCat != nil else { return AskRun.noRevenueCat() }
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
        let share = active.flatMap { total in
            cancelling.flatMap { count in total > 0 && (0...total).contains(count) ? AskJSON.percent(Double(count) / Double(total)) : nil }
        }
        return AskOutcome(json: .obj([
            "definition": "Current snapshot. Cancelling and renewing subscriptions remain active with auto-renew off and on respectively. This read has no switch dates. Movement counts starts and churn across the project, without linking them to current settings.",
            "cancellingPercent": share,
            "active": active.map(AskJSON.int) ?? .null, "renewing": renewing.map(AskJSON.int) ?? .null,
            "cancelling": cancelling.map(AskJSON.int) ?? .null, "billingIssue": billing.map(AskJSON.int) ?? .null, "movement": movement
        ]), source: .revenueCat)
    }
}
