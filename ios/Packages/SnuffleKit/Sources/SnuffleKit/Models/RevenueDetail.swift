import Foundation

/// What the 收入 tab shows of a project beyond the totals a refresh reads: each of the last `span` days with its
/// orders and how its money splits, plus current subscriptions. The 收入 tab and the Snuffle chart picker in
/// 问问 share this read (`DataProvider.revenueDetail`).
public struct RevenueDetail: Hashable, Sendable {
    /// Days covered, counting today.
    public static let span = 30
    /// The subscriptions are read again after this long.
    public static let subscriptionsStay: TimeInterval = 3600

    /// The ways a day's money is split: where it came from, the plan's length (RevenueCat) or the product (PostHog),
    /// the kind of sale and the store (RevenueCat).
    public enum Split: String, CaseIterable, Sendable {
        case country, plan, kind, store
    }

    public struct Slice: Hashable, Sendable {
        public var revenue: Double
        public var orders: Int

        public init(revenue: Double, orders: Int) {
            self.revenue = revenue
            self.orders = orders
        }
    }

    public struct Day: Hashable, Sendable {
        public var revenue: Double
        public var orders: Int
        /// RevenueCat's estimated proceeds or the net of Stripe balance transactions, when available.
        public var proceeds: Double?
        /// Each split's parts, keyed by an id: a country code, a plan length, an `Order.Kind`, a store, or "unknown".
        public var split: [Split: [String: Slice]]
        /// The day's orders, newest first. A row with a `count` stands for orders that could not be told apart or
        /// were not listed.
        public var sales: [Order]

        public init(revenue: Double = 0, orders: Int = 0, proceeds: Double? = nil, split: [Split: [String: Slice]] = [:], sales: [Order] = []) {
            self.revenue = revenue
            self.orders = orders
            self.proceeds = proceeds
            self.split = split
            self.sales = sales
        }

        /// A revenue chart may carry amounts without counts. Never use that zero for an average.
        var ordersKnown = true

        /// Stripe counts refunds even for a daily summary that does not list the underlying orders.
        var refundSummary: Slice?
        var refunded: Slice {
            if let refundSummary { return refundSummary }
            return sales.reduce(into: Slice(revenue: 0, orders: 0)) { total, order in
                if order.isRefund { total.revenue -= order.amount; total.orders += 1 }
            }
        }
        public var refunds: Int { refunded.orders }

        /// Another day, or the same day of another project, added in. Proceeds stay known only when both know them.
        public mutating func add(_ other: Day) {
            if refundSummary != nil || other.refundSummary != nil {
                let mine = refunded, theirs = other.refunded
                refundSummary = Slice(revenue: mine.revenue + theirs.revenue, orders: mine.orders + theirs.orders)
            }
            revenue += other.revenue
            orders += other.orders
            ordersKnown = ordersKnown && other.ordersKnown
            proceeds = proceeds.flatMap { mine in other.proceeds.map { mine + $0 } }
            for (way, parts) in other.split {
                for (key, slice) in parts {
                    var sum = split[way]?[key] ?? Slice(revenue: 0, orders: 0)
                    sum.revenue += slice.revenue
                    sum.orders += slice.orders
                    split[way, default: [:]][key] = sum
                }
            }
            sales += other.sales
        }
    }

    /// Subscriptions as RevenueCat counts them.
    public struct Subscriptions: Hashable, Sendable {
        /// Active subscriptions now: those set to renew, those whose renewal was turned off, those stuck on a billing
        /// issue.
        public var active: Int
        public var renewing: Int
        public var cancelling: Int
        public var billingIssue: Int
        /// Monthly recurring revenue each day, today first, back to `span` days ago (one more than the days); new (and
        /// returning) and lost subscriptions each day. A day's loss can be negative when RevenueCat takes an earlier one
        /// back, so add up a range before showing it.
        public var mrr: [Double]
        public var started: [Int]
        public var churned: [Int]
        public var readAt: Date

        public init(active: Int, renewing: Int, cancelling: Int, billingIssue: Int, mrr: [Double], started: [Int], churned: [Int], readAt: Date) {
            self.active = active
            self.renewing = renewing
            self.cancelling = cancelling
            self.billingIssue = billingIssue
            self.mrr = mrr
            self.started = started
            self.churned = churned
            self.readAt = readAt
        }

        public func isDue(at now: Date) -> Bool { now.timeIntervalSince(readAt) >= RevenueDetail.subscriptionsStay }
    }

    public var projectId: UUID
    /// Today first, `span` of them, by the source's calendar: UTC for RevenueCat, the project's own for PostHog. Empty
    /// for a project that takes no revenue.
    public var days: [Day]
    public var subscriptions: Subscriptions?
    public var stripeSubscriptions: StripeSubscriptions?

    public init(projectId: UUID, days: [Day], subscriptions: Subscriptions? = nil) {
        self.projectId = projectId
        self.days = days
        self.subscriptions = subscriptions
    }

    /// Days `range` (0 is today) added up.
    public func total(_ range: Range<Int>) -> Day {
        var sum = Day(proceeds: days.isEmpty ? nil : 0)
        for day in days[range.clamped(to: days.indices)] { sum.add(day) }
        return sum
    }
}
