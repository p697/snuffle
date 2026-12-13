import Foundation

/// Two windows into the same source snapshot, newest day at index zero. Disjoint periods prevent
/// a comparison from including the day it is meant to explain.
enum AskSales {
    static let maxDays = RevenueDetail.span / 2
    static let maxParts = 8

    // The daily and breakdown tools read the same revenue sources.
    static let revenueCatBasis = "RevenueCat USD by UTC date. Revenue can include one-time sales, reflects refunds and precedes store deductions. Do not subtract refunds again or treat revenue as a payout."
    static let stripeBasis = "Stripe only, by UTC date. Revenue is captured payments less successful refunds on their refund dates. Bank deposits require payout reconciliation."
    static let eventBasis = "Client prices and currencies support estimates only. Verify charges and refunds with billing records and deposits with payout statements."

    /// The same vocabulary as payment discovery. Used to qualify evidence, never to count sales.
    static func paymentSignal(_ name: String, in project: Project) -> Bool {
        if case .posthogEvent(let event, _) = project.metrics.revenue, name == event { return true }
        func matches(_ pattern: String) -> Bool {
            name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        return matches(PaymentEvent.plain) || (matches(PaymentEvent.payment) && matches(PaymentEvent.done) && !matches(PaymentEvent.undone))
    }

    /// Subtract the amounts that the two visible periods actually show. Rounding a
    /// raw difference instead can disagree by a minor unit or make a zero net nonzero.
    static func difference(_ current: Double, _ previous: Double, currency: String?) -> Double {
        let factor = pow(10.0, Double(currency.map(Format.moneyDigits) ?? 2))
        return ((current * factor).rounded() - (previous * factor).rounded()) / factor
    }

    struct Window {
        let range: Range<Int>
        let before: Range<Int>
        let today: AskDay
        let zone: TimeZone

        init(_ input: RevenueBreakdownTool.Arguments, zone: TimeZone, now: Date) throws(ToolInvalid) {
            let today = AskDay(now, in: zone)
            let offset = (input.to ?? today).days(through: today) - 1
            let prior = input.compareTo.map { $0.days(through: today) - 1 } ?? (offset + input.days)
            guard (1...maxDays).contains(input.days), offset >= 0, prior >= offset + input.days,
                  prior + input.days <= RevenueDetail.span else {
                let first = today.adding(days: 1 - RevenueDetail.span, in: zone)
                throw ToolInvalid(detail: "Use two separate \(input.days)-day periods in \(first)…\(today), compare_to earlier. For longer history use the source's daily series.")
            }
            range = offset..<(offset + input.days)
            before = prior..<(prior + input.days)
            self.today = today
            self.zone = zone
        }

        func period(_ offsets: Range<Int>) -> AskJSON {
            .obj(["from": .string(today.adding(days: 1 - offsets.upperBound, in: zone).description),
                  "to": .string(today.adding(days: -offsets.lowerBound, in: zone).description)])
        }
    }

    /// RevenueCat's transaction types must reconcile on each date. Opposing errors on different
    /// days cannot cancel out, and unclassified amounts cannot silently become subscriptions.
    private static func subscriptionRevenue(_ days: ArraySlice<RevenueDetail.Day>) -> AskJSON {
        var subscriptions = 0.0
        for day in days {
            var total = 0.0
            var orders = 0
            for (key, part) in day.split[.kind] ?? [:] {
                switch Order.Kind(rawValue: key) {
                case .new, .renewal, .change, .comeback: subscriptions += part.revenue
                case .purchase: break
                case .other, nil: return .null
                }
                total += part.revenue
                orders += part.orders
            }
            guard difference(total, day.revenue, currency: "USD") == 0,
                  !day.ordersKnown || orders == day.orders else { return .null }
        }
        return .amount(subscriptions)
    }

    static var unknownSettlementCurrency: AskOutcome {
        AskOutcome(json: .obj(["error": "not_available", "source": "stripe",
                               "detail": "Stripe settlement currency unknown. Cannot combine payments and refunds."]), source: .stripe)
    }

    static func run(_ days: [RevenueDetail.Day], project: Project, window: Window, split: RevenueDetail.Split?,
                    coversHistory: Bool = false) -> AskOutcome {
        guard project.metrics.revenue != .none else { return AskRun.noRevenue(project) }
        guard days.count >= window.before.upperBound else {
            return AskOutcome(json: .obj(["error": "failed", "detail": "The revenue source did not cover both requested periods."]))
        }
        let revenueCat = project.metrics.revenue == .revenueCat
        let current = days[window.range].reduce(into: RevenueDetail.Day()) { $0.add($1) }
        let before = days[window.before].reduce(into: RevenueDetail.Day()) { $0.add($1) }
        let zone = window.zone
        let currency = project.askRevenueCurrency
        let unit = currency ?? "unspecified currency"
        func money(_ value: Double) -> AskJSON { .number(value, digits: currency.map(Format.moneyDigits) ?? 2) }
        let dated = zone.identifier == "UTC" || zone.identifier == "GMT" ? "UTC date" : "day in \(zone.identifier)"
        let source = switch project.metrics.revenue {
        case .posthogEvent(let event, let property): "PostHog event \(event), value \(property), in \(unit) by \(dated). \(eventBasis)"
        case .stripe: stripeBasis
        default: "\(revenueCatBasis) byKind.purchase is one-time. Other or unknown kinds are unclassified. Country and kind are separate splits."
        }
        func perOrder(_ day: RevenueDetail.Day) -> AskJSON {
            day.ordersKnown && day.orders > 0 ? money(day.revenue / Double(day.orders)) : .null
        }
        let partial = window.range.lowerBound == 0
        let caution = partial ? " Today is incomplete. Before includes whole days." : ""
        var fields: [AskJSON.Field] = [
            .init(key: "project", value: .string(AskRun.id(of: project))),
            .init(key: "currency", value: currency.map(AskJSON.string) ?? .null),
            .init(key: "definition", value: .string("\(source) Revenue per order is an average, not a price.\(caution)")),
            .init(key: "range", value: window.period(window.range)),
            .init(key: "before", value: window.period(window.before)),
            .init(key: "total", value: .obj([
                "revenue": money(current.revenue), "orders": current.ordersKnown ? .int(current.orders) : .null,
                "revenueBefore": money(before.revenue), "ordersBefore": before.ordersKnown ? .int(before.orders) : .null,
                "revenueDelta": partial ? nil : money(difference(current.revenue, before.revenue, currency: currency)),
                "ordersDelta": !partial && current.ordersKnown && before.ordersKnown ? .int(current.orders - before.orders) : nil,
                "revenuePerOrder": perOrder(current), "revenuePerOrderBefore": perOrder(before),
                "changePercent": partial ? nil : .change(current.revenue, from: before.revenue)
            ]))
        ]
        if partial { fields.append(.init(key: "partialDay", value: .string(window.today.description))) }
        let purchase = Order.Kind.purchase.rawValue
        if revenueCat, current.split[.kind]?[purchase] != nil || before.split[.kind]?[purchase] != nil {
            // byKind already carries one-time revenue. Add only the subscription subtotal.
            fields.append(.init(key: "subscriptions", value: .obj([
                "revenue": subscriptionRevenue(days[window.range]),
                "revenueBefore": subscriptionRevenue(days[window.before])
            ])))
        }
        if project.metrics.revenue == .stripe {
            fields.append(.init(key: "refunds", value: .obj([
                "count": .int(current.refunded.orders), "amount": money(current.refunded.revenue),
                "countBefore": .int(before.refunded.orders), "amountBefore": money(before.refunded.revenue)
            ])))
        }
        let splits = RevenueDetail.Split.allCases.map { ($0, parts($0, current, before)) }.filter { !$0.1.isEmpty }
        for (way, shown) in splits {
            var rows = shown.prefix(maxParts).map { part in
                AskJSON.obj([
                    "part": .string(part.key), "revenue": money(part.now.revenue), "orders": current.ordersKnown ? .int(part.now.orders) : .null,
                    "revenueBefore": money(part.before.revenue), "ordersBefore": before.ordersKnown ? .int(part.before.orders) : .null
                ])
            }
            if shown.count > maxParts {
                let rest = shown.dropFirst(maxParts)
                rows.append(.obj([
                    "part": .string("other"), "parts": .int(rest.count),
                    "revenue": money(rest.reduce(0) { $0 + $1.now.revenue }), "orders": current.ordersKnown ? .int(rest.reduce(0) { $0 + $1.now.orders }) : .null,
                    "revenueBefore": money(rest.reduce(0) { $0 + $1.before.revenue }), "ordersBefore": before.ordersKnown ? .int(rest.reduce(0) { $0 + $1.before.orders }) : .null
                ]))
            }
            fields.append(AskJSON.Field(key: key(way, revenueCat: revenueCat), value: .array(rows)))
        }

        // A missing requested dimension must not turn into an unrelated chart.
        let charted = if let split { splits.first { $0.0 == split } } else { splits.max { swing($0.1) < swing($1.1) } }
        var visual: AskVisual? = charted.flatMap { way, shown in
            guard let currency, !shown.contains(where: { $0.now.revenue < 0 || $0.before.revenue < 0 }) else { return nil }
            return AskVisual.bars(shown.prefix(maxParts).map { AskVisual.Point(label: $0.key, value: $0.now.revenue, previous: $0.before.revenue) },
                                  money: true, currency: currency, split: way.rawValue)
        }
        if let (way, _) = charted, visual != nil {
            fields.append(.init(key: "chartGroup", value: .string(key(way, revenueCat: revenueCat))))
            if coversHistory, !partial, let currency, let source = project.revenueConnector {
                visual?.alternateRevenue = alternative(days, window: window, way: way, currency: currency, source: source)
            }
        }
        let amount = currency.map { Format.money(current.revenue, currency: $0) } ?? Format.decimal(current.revenue)
        let detail = current.ordersKnown ? String(localized: "\(amount) · \(current.orders) 笔", bundle: .module) : amount
        return AskOutcome(json: .object(fields), detail: detail, source: project.revenueConnector, visual: visual)
    }

    /// Offer one meaningful change of baseline. No extra calls, extended time range or extra
    /// fields in the model response. Check the split size before taking a union or sorting it.
    private static func alternative(_ days: [RevenueDetail.Day], window: Window, way: RevenueDetail.Split,
                                    currency: String, source: ConnectorID) -> AskRevenueComparison? {
        let offset = window.range.lowerBound
        let interval = window.before.lowerBound - offset
        guard window.range.count == 1, offset > 0, interval == 1 || interval == 7 else { return nil }
        let extra = offset + (interval == 1 ? 7 : 1)
        guard extra < RevenueDetail.span, days.indices.contains(extra) else { return nil }
        let now = days[offset], other = days[extra]
        for day in [now, other] {
            let cells = day.split[way] ?? [:]
            guard cells.count <= maxParts, day.revenue.isFinite, day.revenue >= 0,
                  cells.values.allSatisfy({ $0.revenue.isFinite && $0.revenue >= 0 }),
                  difference(day.revenue, cells.values.reduce(0) { $0 + $1.revenue }, currency: currency) == 0 else { return nil }
        }
        let shown = parts(way, now, other)
        guard (2...maxParts).contains(shown.count), let labels = AskProjection.names(shown.map(\.key)),
              let bars = AskVisual.bars(zip(shown, labels).map {
                  .init(label: $1, value: $0.now.revenue, previous: $0.before.revenue)
              }, money: true, currency: currency), bars.points.count == shown.count else { return nil }
        let currentDay = window.today.adding(days: -offset, in: window.zone)
        let comparedDay = window.today.adding(days: -extra, in: window.zone)
        return AskRevenueComparison(current: currentDay.description, compared: comparedDay.description,
                                    sameWeekday: interval == 1, currency: currency, source: AskRun.sourceName(source),
                                    amount: difference(now.revenue, 0, currency: currency),
                                    baseline: difference(other.revenue, 0, currency: currency), points: bars.points)
    }

    private typealias Part = (key: String, now: RevenueDetail.Slice, before: RevenueDetail.Slice)

    /// A split's parts in the range and before, the largest of either first; parts with nothing in both are left out.
    private static func parts(_ way: RevenueDetail.Split, _ current: RevenueDetail.Day, _ before: RevenueDetail.Day) -> [Part] {
        let none = RevenueDetail.Slice(revenue: 0, orders: 0)
        let keys = Set((current.split[way] ?? [:]).keys).union((before.split[way] ?? [:]).keys)
        return keys.map { key in (key, current.split[way]?[key] ?? none, before.split[way]?[key] ?? none) }
            .filter { abs($0.now.revenue) > 0.004 || abs($0.before.revenue) > 0.004 || $0.now.orders + $0.before.orders > 0 }
            .sorted { (max($0.now.revenue, $0.before.revenue), $1.key) > (max($1.now.revenue, $1.before.revenue), $0.key) }
    }

    /// How far the part that moved most in a split moved; what is not known does not explain anything.
    private static func swing(_ parts: [Part]) -> Double {
        let known = parts.filter { $0.key != "unknown" }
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
}

extension Project {
    /// Only a currency supplied by the configured source is evidence for a unit.
    var askRevenueCurrency: String? {
        let code: String? = switch metrics.revenue {
        case .stripe: stripe?.details["currency"]?.string
        case .revenueCat: "USD"
        case .posthogEvent: posthog?.baseCurrency
        case .none: nil
        }
        guard let code, code.utf8.count == 3, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return code.uppercased()
    }
}
