import Foundation

/// One precomputed switch for a complete day. The app keeps the requested comparison intact
/// and attaches the alternative only when the person explicitly chooses that view.
public struct AskRevenueComparison: Hashable, Codable, Sendable {
    public let current: String
    public let compared: String
    public let sameWeekday: Bool
    public let currency: String
    public let source: String
    public let amount: Double
    public let baseline: Double
    let points: [AskVisual.Point]

    public var difference: Double { AskSales.difference(amount, baseline, currency: currency) }

    /// Use the same local date rendering as the original table. No date is computed from the
    /// current device time: reopening a conversation leaves both comparison days unchanged.
    public var panel: AskExploration.Panel? {
        guard let prior = AskCard.Period(["from": .string(compared), "to": .string(compared)]),
              let day = AskCard.Period(["from": .string(current), "to": .string(current)]),
              compared < current, (2...AskSales.maxParts).contains(points.count) else { return nil }
        let rows = points.compactMap { point -> AskExploration.Row? in
            guard let value = point.previous, value.isFinite, point.value.isFinite else { return nil }
            return .init(label: point.label, values: [value, point.value])
        }
        guard rows.count == points.count else { return nil }
        return .init(style: .change, labels: [prior.label, day.label], rows: rows, money: true, currency: currency)
    }
}

extension AskVisual {
    /// A reply may have selected a different dimension from the tool's preview. In that case
    /// the precomputed split is not an alternative to the visible chart, even for the same ID.
    public func comparison(for panel: AskExploration.Panel) -> AskRevenueComparison? {
        guard let comparison = alternateRevenue, panel.style == .change, panel.money, !panel.partialLast,
              kind == .bars, money, !partialLast, currency == comparison.currency, panel.currency == currency,
              points.count == panel.rows.count, points.count <= AskSales.maxParts,
              zip(points, panel.rows).allSatisfy({ point, row in
                  point.label == row.label && row.values.count == 2 && point.previous == row.values[0] && point.value == row.values[1]
              }) else { return nil }
        return comparison
    }
}

extension AskAttachment {
    /// Pin a measured alternative to an explicitly attached chart. The original chart remains
    /// unchanged, so removing the condition gives back the original query and values together.
    public func focusedOnOtherBaseline(for panel: AskExploration.Panel) -> Self {
        guard kind == .answerChart, let other = chart?.comparison(for: panel) else { return withoutSelection() }
        return focusedOnComparison(currentFrom: other.current, currentTo: other.current,
                                   comparedFrom: other.compared, comparedTo: other.compared,
                                   metric: "revenue", currency: other.currency, source: other.source)
    }

    public var selectedRevenue: AskRevenueComparison? {
        guard kind == .answerChart, let selection, let other = chart?.alternateRevenue,
              selection["metric"] == "revenue", selection["currency"]?.text == other.currency,
              selection["source"]?.text == other.source, selection["dailyAverage"] == false,
              selection["currentFrom"]?.text == other.current, selection["currentTo"]?.text == other.current,
              selection["comparedFrom"]?.text == other.compared, selection["comparedTo"]?.text == other.compared else { return nil }
        return other
    }

    /// A chip, its preview, and the follow-up context must describe the same dates and products.
    public var selectedChart: AskVisual? {
        guard var result = chart, let other = selectedRevenue else { return chart }
        result.points = other.points
        result.alternateRevenue = nil
        return result
    }
}
