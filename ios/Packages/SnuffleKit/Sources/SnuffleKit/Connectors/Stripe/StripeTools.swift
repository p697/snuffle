import Foundation

extension StripeConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(StripeRevenueTool()), ToolSpec(StripeSubscriptionsTool())] }
}

struct StripeRevenueTool: SourceTool {
    let name = "stripe_revenue"
    let summary = "Stripe captured payments less successful refunds, gross payments, refund counts and amounts, paid order counts and proceeds after Stripe fees per UTC day, in the account currency. Default: last 28 days."
    let parameters = [MetricArguments.day("from", "First UTC day"), MetricArguments.day("to", "Last UTC day")]
    let shapes: [ToolResultShape] = [.numbers, .trend]
    let doc = ToolDoc(arguments: "`project`, `from`, `to` (default last 28 UTC days)",
                      result: "Daily revenue after refunds, gross payments, paid orders, refund counts and amounts, and proceeds when known, in the Stripe account currency.")

    func offered(to project: Project) -> Bool { project.stripe != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> AskRange { try read.range() }
    func title(_ arguments: AskRange, project: Project?) -> String { String(localized: "Stripe 收入", bundle: .module) }
    func source(_ arguments: AskRange, project: Project?) -> ConnectorID? { .stripe }

    func live(_ arguments: AskRange, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        let now = provider.now()
        let span = try AskSpan.resolve(arguments, defaultDays: 28, now: now, zone: .gmt)
        var stripeProject = project
        stripeProject.metrics.revenue = .stripe
        guard stripeProject.askRevenueCurrency != nil else {
            return AskSales.unknownSettlementCurrency
        }
        do {
            let days = try await provider.stripe(project).days(project: stripeProject, ending: min(now, span.end.addingTimeInterval(-1)), count: span.days, orders: false)
            return output(days, span: span, project: stripeProject)
        } catch { return AskRun.failed(.stripe, error) }
    }

    func demo(_ arguments: AskRange, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        guard project.stripe != nil else { return AskRun.notAvailable(.stripe, "Connect Stripe to this project.") }
        let span = try AskSpan.resolve(arguments, defaultDays: 28, now: world.now, zone: .gmt)
        let today = AskDay(world.now, in: .gmt)
        let detail = world.world.revenueDetail(for: project)
        let days = span.dayList(in: .gmt).reversed().map { day in
            detail?.days[safe: day.days(through: today) - 1] ?? RevenueDetail.Day()
        }
        return output(days, span: span, project: project)
    }

    private func output(_ days: [RevenueDetail.Day], span: AskSpan, project: Project) -> AskOutcome {
        func money(_ value: Double) -> AskJSON { .number(value, digits: Format.moneyDigits(project.revenueCurrency)) }
        let rows = Array(zip(span.dayList(in: .gmt), days.reversed()))
        let json: AskJSON = .object(AskOutput.spanFields(span) + [
            .init(key: "currency", value: .string(project.revenueCurrency)),
            .init(key: "columns", value: .array(["day", "revenue", "grossPayments", "orders", "refunds", "refundedAmount", "proceeds"].map { .string($0) })),
            .init(key: "rows", value: .array(rows.map { day, value in
                let refunded = value.refunded
                return .array([.string(day.description), money(value.revenue), money(value.revenue + refunded.revenue),
                               .int(value.orders), .int(refunded.orders), money(refunded.revenue), value.proceeds.map(money) ?? .null])
            }))
        ])
        return AskOutcome(json: json, source: .stripe,
                          visual: AskVisual.trend(rows.map { .init(label: $0.0.description, value: $0.1.revenue) },
                                                  money: true, currency: project.revenueCurrency, partialLast: span.partialDay != nil))
    }
}
