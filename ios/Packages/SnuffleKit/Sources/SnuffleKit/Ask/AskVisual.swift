import Foundation

/// A function result the app can draw under an answer (`server/PROTOCOL.md`, "Answer"). The model names it by call id
/// in `charts`; the chart is drawn from what the function read on the phone, so none of its numbers pass through the
/// model and it cannot draw one that was not read.
public struct AskVisual: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// One value a day, oldest first.
        case trend
        /// A breakdown's values, largest first, each with the window before when there was one.
        case bars
        /// A funnel's steps (`funnel`), drawn as a dashboard's funnel is.
        case funnel
        /// Weekly cohorts and the share that came back each later week (`retention`), drawn as a dashboard's
        /// retention is.
        case retention
        /// Each store's rating (`ratings`), drawn as the 商店 tab draws it.
        case ratings
        /// A PostHog chart (`chart`, `insight`, `sql`): its tile and result, drawn as the dashboards draw them.
        case insight
    }

    /// A store's rating under an answer.
    public struct Rating: Codable, Hashable, Sendable, Identifiable {
        public var platform: ConnectorID
        public var shown: ShownRating

        public var id: ConnectorID { platform }

        public init(platform: ConnectorID, shown: ShownRating) {
            self.platform = platform
            self.shown = shown
        }
    }

    public struct Point: Codable, Hashable, Sendable {
        /// A day ("2026-12-01") for a trend; the value's name for bars.
        public var label: String
        public var value: Double
        public var previous: Double?

        public init(label: String, value: Double, previous: Double? = nil) {
            self.label = label
            self.value = value
            self.previous = previous
        }
    }

    /// Unlabelled decimals or percentages in percentage points (5.2 means 5.2%).
    public enum Unit: String, Codable, Sendable { case amount, percent }

    public var kind: Kind
    public var unit: Unit?
    public var points: [Point]
    /// Drawn as money rather than a count.
    public var currency: String?
    public var money = false
    /// A trend's last day is today, not over.
    public var partialLast = false
    /// The `RevenueDetail.Split` bars of revenue are parts of, which names their labels; nil for other bars.
    public var split: String?
    /// A funnel's, retention's, ratings' or PostHog chart's own shape; their points are empty.
    public var funnel: InsightResult.Funnel?
    public var retention: InsightResult.Retention?
    public var ratings: [Rating]?
    /// A PostHog chart's tile (its kind, display and query) and the result read for it.
    public var insight: InsightTile?
    public var result: InsightResult?

    public init(kind: Kind, points: [Point], money: Bool = false, currency: String? = nil, unit: Unit? = nil, partialLast: Bool = false, split: String? = nil,
                funnel: InsightResult.Funnel? = nil, retention: InsightResult.Retention? = nil, ratings: [Rating]? = nil,
                insight: InsightTile? = nil, result: InsightResult? = nil) {
        self.kind = kind
        self.unit = unit
        self.points = points
        self.money = money
        self.currency = currency
        self.partialLast = partialLast
        self.split = split
        self.funnel = funnel
        self.retention = retention
        self.ratings = ratings
        self.insight = insight
        self.result = result
    }

    /// The most a chart shows: bars past the eighth are too thin to read, and a trend is never longer than a function
    /// reads at once.
    static let maxBars = 8
    static let maxDays = 92

    /// A result's JSON with `"chart": name` (or another `key`) first, so the model can point at it.
    static func named(_ output: String, _ name: String, key: String = "chart") -> String {
        guard output.hasPrefix("{"), output.count > 2 else { return output }
        return #"{"\#(key)":"\#(name)","# + output.dropFirst()
    }

    /// A number as the chart's labels show it.
    public func text(_ value: Double) -> String {
        if unit == .amount { return Format.decimal(value) }
        if unit == .percent { return Format.percent(value / 100) }
        return money ? Format.money(value, currency: currency ?? "USD") : Format.number(Int(value.rounded()))
    }

    /// The days behind `value` when it is this trend's total, its average or latest whole day, or today so far: a
    /// number card draws them small under it. Nil for any other number, which the days would not explain.
    public func days(behind value: Double) -> [Double]? {
        guard kind == .trend, points.count >= 3, value.isFinite else { return nil }
        let values = points.map(\.value)
        let whole = partialLast ? Array(values.dropLast()) : values
        // As a sentence rounds it: to the unit, or half a percent of a large number.
        let near = { (candidate: Double) in abs(candidate - value) <= max(abs(value) * 0.005, 0.5) }
        let average = whole.isEmpty ? nil : whole.reduce(0, +) / Double(whole.count)
        let stands = [values.reduce(0, +), average, whole.last, values.last].compactMap { $0 }.contains(where: near)
        return stands ? values : nil
    }

    /// A trend that is worth drawing: at least three days, not all zero.
    static func trend(_ points: [Point], money: Bool, currency: String? = nil, unit: Unit? = nil, partialLast: Bool) -> AskVisual? {
        let points = rounded(points, money: money, currency: currency, unit: unit)
        guard points.count >= 3, points.contains(where: { $0.value != 0 }) else { return nil }
        return AskVisual(kind: .trend, points: Array(points.suffix(maxDays)), money: money, currency: currency, unit: unit, partialLast: partialLast)
    }

    /// Bars worth drawing: at least two values, not all zero.
    static func bars(_ points: [Point], money: Bool, currency: String? = nil, unit: Unit? = nil, split: String? = nil) -> AskVisual? {
        let shown = rounded(points, money: money, currency: currency, unit: unit)
            .filter { unit == .percent || $0.value > 0 || ($0.previous ?? 0) > 0 }.prefix(maxBars)
        guard shown.count >= 2, shown.contains(where: { $0.value > 0 || ($0.previous ?? 0) > 0 }) else { return nil }
        return AskVisual(kind: .bars, points: Array(shown), money: money, currency: currency, unit: unit, split: split)
    }

    /// A funnel worth drawing: someone did its first step.
    static func funnel(_ steps: [String], people: [Int]) -> AskVisual? {
        guard steps.count >= 2, steps.count == people.count, (people.first ?? 0) > 0 else { return nil }
        let funnel = InsightResult.Funnel(steps: zip(steps, people).map { InsightResult.Funnel.Step(name: $0, count: Double($1)) })
        return AskVisual(kind: .funnel, points: [], funnel: funnel)
    }

    /// Retention worth drawing: a cohort with people in it and a week after it.
    static func retention(_ retention: InsightResult.Retention) -> AskVisual? {
        guard retention.rows.contains(where: { $0.size > 0 && $0.rates.dropFirst().contains { $0 != nil } }) else { return nil }
        return AskVisual(kind: .retention, points: [], retention: retention)
    }

    /// Ratings worth drawing: a store that has one.
    static func ratings(_ ratings: [Rating]) -> AskVisual? {
        guard ratings.contains(where: { $0.shown.rating != nil }) else { return nil }
        return AskVisual(kind: .ratings, points: [], ratings: ratings)
    }

    /// Use the same precision as the tool result, including currencies with three decimal places.
    private static func rounded(_ points: [Point], money: Bool, currency: String?, unit: Unit?) -> [Point] {
        let digits = money ? currency.map(Format.moneyDigits) ?? 2 : unit == .amount ? 2 : unit == .percent ? 1 : 0
        let factor = pow(10, Double(digits))
        let round = { (value: Double) in (value * factor).rounded() / factor }
        return points.map { Point(label: $0.label, value: round($0.value), previous: $0.previous.map(round)) }
    }
}
