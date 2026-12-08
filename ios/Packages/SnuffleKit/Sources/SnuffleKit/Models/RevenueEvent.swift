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
