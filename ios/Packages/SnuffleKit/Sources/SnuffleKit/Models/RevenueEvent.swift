import Foundation

/// A PostHog event that carries money: a positive number under one of `amountProperties` in the last 7 days. Found
/// when a project connects PostHog (`PostHogClient.revenueEvents`), so revenue counts without the person naming an
/// event or a property.
public struct RevenueEvent: Hashable, Sendable, Identifiable {
    public var event: String
    /// The property holding the amount.
    public var property: String
    /// Named in PostHog's own revenue settings.
    public var configured: Bool
    /// Most of its events carry a currency: money, not credits or a score.
    public var hasCurrency: Bool
    /// Events and the amount summed over the last 7 days.
    public var count: Int
    public var sum: Double
    /// The project's surfaces it was sent from (`ProjectSurface.id`); empty when the project's surfaces are unknown.
    public var surfaces: [String]

    public init(event: String, property: String, configured: Bool = false, hasCurrency: Bool, count: Int, sum: Double, surfaces: [String] = []) {
        self.event = event
        self.property = property
        self.configured = configured
        self.hasCurrency = hasCurrency
        self.count = count
        self.sum = sum
        self.surfaces = surfaces
    }

    public var id: String { event }

    /// Properties that hold an amount, in the order one is preferred when an event has several.
    public static let amountProperties = ["value", "amount", "revenue", "price", "total"]

    /// Days the search looks back.
    public static let days = 7

    public var revenue: MetricSettings.Revenue { .posthogEvent(event: event, valueProperty: property) }

    /// Money for sure: named in PostHog's revenue settings, or carrying a currency.
    public var isMoney: Bool { configured || hasCurrency }

    /// The one counted by default: the first that is money (`ordered` puts PostHog's own first, then the most sent).
    public static func best(_ events: [RevenueEvent]) -> RevenueEvent? { ordered(events).first(where: \.isMoney) }

    /// PostHog's own revenue event first, then money, then by how often each is sent.
    public static func ordered(_ events: [RevenueEvent]) -> [RevenueEvent] {
        events.sorted { ($0.configured ? 0 : 1, $0.hasCurrency ? 0 : 1, -$0.count, $0.event) < ($1.configured ? 0 : 1, $1.hasCurrency ? 0 : 1, -$1.count, $1.event) }
    }
}

extension Project {
    /// The shown surfaces `event` reaches, when it reaches only some of them: the 收入 row says so ("只含网页"). Nil
    /// when it reaches them all or the surfaces are not known.
    public func partialReach(of event: RevenueEvent) -> [ProjectSurface]? {
        guard let surfaces = metrics.surfaces?.shown, !event.surfaces.isEmpty else { return nil }
        let reached = surfaces.filter { event.surfaces.contains($0.id) }
        return reached.isEmpty || reached.count == surfaces.count ? nil : reached
    }
}

/// An event that records a completed payment, with or without an amount, and the surfaces that send it. A product
/// often has one per platform: its website's checkout and its app's store purchase, which carries no amount. 问问
/// reads them all (`AskContext`), not only the one the revenue cards add up.
public struct PaymentEvent: Codable, Hashable, Sendable {
    public var event: String
    /// The property most of its sends carry a positive amount under (`RevenueEvent.amountProperties`), if any.
    public var amount: String?
    /// The project's surfaces it was sent from (`ProjectSurface.id`); empty when the surfaces are unknown.
    public var surfaces: [String]
    public var count: Int

    public init(event: String, amount: String? = nil, surfaces: [String] = [], count: Int) {
        self.event = event
        self.amount = amount
        self.surfaces = surfaces
        self.count = count
    }

    /// Days the search looks back: a new app's first purchases are few.
    public static let days = 30

    /// Looked for again after this long, since platforms and their events come and go.
    public static let staleAfter: TimeInterval = 7 * 86_400

    /// A name about paying (`payment`) that says it went through (`done`), and not that it did not (`undone`): an
    /// app's `purchase_succeeded` and a website's `Order Completed`, not `checkout_started`, `purchase_failed` or
    /// `paid_skill_install_succeeded`. An event named just "purchase" or "subscription" is one too. RE2, case ignored.
    static let payment = "purchase|subscri|payment|order|checkout|renew|billing|transaction"
    static let done = "succe|complet|confirm|purchased|renewed|created|paid"
    static let plain = "^(purchase|order|payment|transaction|subscribe|subscription)$"
    static let undone = "fail|cancel|error|refund|abandon|declin"
}

/// The payment events found and when they were looked for (`Project.payments`).
public struct PaymentEvents: Codable, Hashable, Sendable {
    public var events: [PaymentEvent]
    public var checkedAt: Date

    public init(events: [PaymentEvent], checkedAt: Date) {
        self.events = events
        self.checkedAt = checkedAt
    }

    public func isStale(now: Date) -> Bool { now.timeIntervalSince(checkedAt) > PaymentEvent.staleAfter }
}
