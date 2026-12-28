import Foundation

/// Two adjacent, non-overlapping 86,400-second windows ending at the refresh instant.
public struct RollingPair: Codable, Hashable, Sendable {
    public let current: Double
    public let previous: Double?

    public init(_ current: Double, previous: Double?) {
        self.current = current
        self.previous = previous
    }
}

/// Only the numbers that can change with the folded range. Absence means unknown, never "use today".
public struct RollingDay: Codable, Hashable, Sendable {
    public var active: RollingPair?
    public var visits: RollingPair?
    public var newUsers: RollingPair?
    /// Growth of the all-time user count follows first use even when new users follow a sign-up event.
    public var firstUsers: Int?
    public var revenue: RollingPair?
    public var orders: RollingPair?

    public init(active: RollingPair? = nil, visits: RollingPair? = nil, newUsers: RollingPair? = nil,
                firstUsers: Int? = nil, revenue: RollingPair? = nil, orders: RollingPair? = nil) {
        self.active = active
        self.visits = visits
        self.newUsers = newUsers
        self.firstUsers = firstUsers
        self.revenue = revenue
        self.orders = orders
    }

    public subscript(_ metric: Metric) -> RollingPair? {
        switch metric {
        case .activeToday: active
        case .pageviews: visits
        case .newUsers: newUsers
        case .revenue: revenue
        case .orders: orders
        default: nil
        }
    }
}

extension Metric {
    public func usesRollingDay(in project: Project) -> Bool {
        switch self {
        case .activeToday, .newUsers, .pageviews: true
        case .revenue, .orders: project.revenueConnector == .posthog
        default: false
        }
    }
}
