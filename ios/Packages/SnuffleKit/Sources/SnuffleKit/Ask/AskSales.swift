import Foundation

/// `revenue_breakdown`: where the money of the last days came from, against as many days before, read from the 30
/// days the 收入 tab shows (`RevenueDetail`): revenue and orders by country, plan, kind of sale and store, and the
/// largest orders of both periods. RevenueCat counts UTC dates; a PostHog revenue event, the project's days.
enum AskSales {
    /// The longest range: the days before it must fit in the 30 the 收入 tab reads.
    static let maxDays = RevenueDetail.span / 2
    static let maxParts = 8
    static let maxOrders = 8

    /// `days` newest first, today first, as `DataProvider.revenueDetail` gives them; `zone` is the one they count in.
    static func run(_ days: [RevenueDetail.Day], project: Project, range: Int, split: RevenueDetail.Split?, zone: TimeZone, now: Date) -> AskOutcome {
        guard project.metrics.revenue != .none, !days.isEmpty else { return AskRun.noRevenue() }
        let revenueCat = project.metrics.revenue == .revenueCat
        var current = RevenueDetail.Day(), before = RevenueDetail.Day()
        for day in days.prefix(range) { current.add(day) }
        for day in days.dropFirst(range).prefix(range) { before.add(day) }

        let today = AskDay(now, in: zone)
        func period(_ first: Int, _ last: Int) -> AskJSON {
            .obj(["from": .string(today.adding(days: -last, in: zone).description), "to": .string(today.adding(days: -first, in: zone).description)])
        }
        let currency = revenueCat ? "USD" : project.posthog?.baseCurrency ?? "USD"
        let dated = zone.identifier == "UTC" || zone.identifier == "GMT" ? "UTC date" : "day in \(zone.identifier)"
        let source = switch project.metrics.revenue {
        case .posthogEvent(let event, let property): "PostHog event \(event), value \(property), in \(currency) by \(dated)"
        default: "RevenueCat, gross revenue in USD by \(dated)"
        }
        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string(
                "\(source). The range is the last \(range) days through today, which is not over; before is the \(range) days just ahead of it. A refund is a negative amount. Orders are worked out from the splits: one with count stands for several that could not be told apart."
            )),
            AskJSON.Field(key: "range", value: period(0, range - 1)),
            AskJSON.Field(key: "before", value: period(range, 2 * range - 1)),
            AskJSON.Field(key: "total", value: .obj([
                "revenue": .amount(current.revenue), "orders": .int(current.orders),
                "revenueBefore": .amount(before.revenue), "ordersBefore": .int(before.orders)
            ]))
        ]
        let ways = RevenueDetail.Split.allCases.filter { !parts($0, current, before).isEmpty }
        for way in ways {
            let shown = parts(way, current, before)
            var rows = shown.prefix(maxParts).map { part in
                AskJSON.obj([
                    "part": .string(part.key), "revenue": .amount(part.now.revenue), "orders": .int(part.now.orders),
                    "revenueBefore": .amount(part.before.revenue), "ordersBefore": .int(part.before.orders)
                ])
            }
            if shown.count > maxParts {
                let rest = shown.dropFirst(maxParts)
                rows.append(.obj([
                    "part": .string("other"), "parts": .int(rest.count),
                    "revenue": .amount(rest.reduce(0) { $0 + $1.now.revenue }), "orders": .int(rest.reduce(0) { $0 + $1.now.orders }),
                    "revenueBefore": .amount(rest.reduce(0) { $0 + $1.before.revenue }), "ordersBefore": .int(rest.reduce(0) { $0 + $1.before.orders })
                ]))
            }
            fields.append(AskJSON.Field(key: key(way, revenueCat: revenueCat), value: .array(rows)))
        }
        let orders = largest(current.sales, in: "range", zone: zone) + largest(before.sales, in: "before", zone: zone)
        if !orders.isEmpty { fields.append(AskJSON.Field(key: "orders", value: .array(orders))) }

        // The split asked for, else the one where a single part moved the most: the likeliest explanation.
        let charted = split.flatMap { ways.contains($0) ? $0 : nil } ?? ways.max { swing($0, current, before) < swing($1, current, before) }
        let visual = charted.flatMap { way in
            AskVisual.bars(parts(way, current, before).map { AskVisual.Point(label: $0.key, value: $0.now.revenue, previous: $0.before.revenue) }, money: true, split: way.rawValue)
        }
        let detail = String(localized: "\(Format.money(current.revenue, currency: currency)) · \(current.orders) 笔", bundle: .module)
        return AskOutcome(json: .object(fields), detail: detail, source: revenueCat ? .revenueCat : .posthog, visual: visual)
    }

    /// A split's parts in the range and before, the largest of either first; parts with nothing in both are left out.
    private static func parts(_ way: RevenueDetail.Split, _ current: RevenueDetail.Day, _ before: RevenueDetail.Day) -> [(key: String, now: RevenueDetail.Slice, before: RevenueDetail.Slice)] {
        let none = RevenueDetail.Slice(revenue: 0, orders: 0)
        let keys = Set((current.split[way] ?? [:]).keys).union((before.split[way] ?? [:]).keys)
        return keys.map { key in (key, current.split[way]?[key] ?? none, before.split[way]?[key] ?? none) }
            .filter { abs($0.now.revenue) > 0.004 || abs($0.before.revenue) > 0.004 || $0.now.orders + $0.before.orders > 0 }
            .sorted { (max($0.now.revenue, $0.before.revenue), $1.key) > (max($1.now.revenue, $1.before.revenue), $0.key) }
    }

    /// How far the part that moved most in a split moved; what is not known does not explain anything.
    private static func swing(_ way: RevenueDetail.Split, _ current: RevenueDetail.Day, _ before: RevenueDetail.Day) -> Double {
        let known = parts(way, current, before).filter { $0.key != "unknown" }
        guard known.count >= 2 else { return -1 }
        return known.map { abs($0.now.revenue - $0.before.revenue) }.max() ?? 0
    }

    private static func key(_ way: RevenueDetail.Split, revenueCat: Bool) -> String {
        switch way {
        case .country: "byCountry"
        case .plan: revenueCat ? "byPlan" : "byProduct"
        case .kind: "byKind"
        case .store: "byStore"
        }
    }

    private static func largest(_ orders: [Order], in period: String, zone: TimeZone) -> [AskJSON] {
        orders.sorted { abs($0.amount) > abs($1.amount) }.prefix(maxOrders).map { order in
            .obj([
                "period": .string(period),
                "date": .string(AskDay(order.date, in: zone).description),
                "amount": .amount(order.amount),
                "count": order.count.map { .int($0) },
                "country": order.country.map { .string($0) },
                "plan": (order.plan ?? order.product).map { .string($0) },
                "kind": order.kind.map { .string($0.rawValue) },
                "store": order.store.map { .string($0) }
            ])
        }
    }
}
