import Foundation

/// A local, bounded projection of an existing chart. The model can select columns and
/// arrange them, but every value and comparison comes from the phone's original result.
/// Kept on the answer so two replies can show the same read differently.
public struct AskExploration: Codable, Hashable, Sendable {
    public let callId: String
    /// The other read of a pair: the same measure read once for each of two platforms, drawn as one chart.
    public let companionCallId: String?
    public let panel: Panel
    public let detail: Detail?

    public init(callId: String, panel: Panel, detail: Detail? = nil, companionCallId: String? = nil) {
        self.callId = callId
        self.companionCallId = companionCallId
        self.panel = panel
        self.detail = detail
    }

    /// A locally answerable follow-up. There is no network action, URL or tool to execute.
    public struct Detail: Codable, Hashable, Sendable {
        public let question: String
        public let answer: String
        public let panel: Panel?
        public let callId: String?

        public init(question: String, answer: String, panel: Panel? = nil, callId: String? = nil) {
            self.question = question
            self.answer = answer
            self.panel = panel
            self.callId = callId
        }
    }

    public struct Panel: Codable, Hashable, Sendable {
        /// `rates` (retention by day or week) and `versus` (one row a name) only come from a pair the phone makes.
        public enum Style: String, Codable, Sendable { case days, change, split, stages, rates, versus }

        public let style: Style
        /// A short, inert description of what the chart measures. The step keeps the technical title.
        public internal(set) var title: String?
        /// For comparisons these are ordered previous, current. Days may have one or two series.
        public let labels: [String]
        public let rows: [Row]
        public let money: Bool
        public let currency: String?
        public let partialLast: Bool
        public let caption: String?
        /// What a `rates` row counts in ("Day", "Week"); its label is the number of them.
        public let period: String?

        public init(style: Style, labels: [String], rows: [Row], money: Bool = false, currency: String? = nil,
                    partialLast: Bool = false, caption: String? = nil, title: String? = nil, period: String? = nil) {
            self.style = style
            self.title = title
            self.labels = labels
            self.rows = rows
            self.money = money
            self.currency = currency
            self.partialLast = partialLast
            self.caption = caption
            self.period = period
        }

        public func text(_ value: Double) -> String {
            if style == .rates { return Format.percent(AskVisual.RetentionDay.displayRate(value)) }
            if money, let currency { return Format.money(value, currency: currency) }
            return Format.decimal(value)
        }
    }

    public struct Row: Codable, Hashable, Sendable {
        /// ISO date for a day, otherwise a short category or step.
        public let label: String
        public let values: [Double]
        public let day: Date?
        public let delta: Double?
        /// The people behind each rate of a `rates` row, when the read has them.
        public let people: [AskVisual.RetentionDay]?

        public init(label: String, values: [Double], people: [AskVisual.RetentionDay]? = nil) {
            self.label = label
            self.values = values
            self.people = people
            day = AskDay(label)?.start(in: .gmt)
            // Calculate once at the source's decimal precision rather than subtracting formatted amounts.
            if values.count == 2, let start = Decimal(string: String(values[0])), let end = Decimal(string: String(values[1])) {
                delta = NSDecimalNumber(decimal: end - start).doubleValue
            } else {
                delta = nil
            }
        }
    }
}
