import Foundation

/// A project's revenue month by month, the current month first, back to the first month that had any: what the 收入
/// tab shows for 12 个月 and 全部, and what the 12-month and all-time numbers add up (`Metric.revenueYear`,
/// `Metric.revenueTotal`). Months follow the source's calendar: UTC for RevenueCat and Stripe, the project's zone for
/// PostHog. Months carry splits but no orders listed; orders are only told apart by day (`RevenueDetail`).
public struct RevenueMonths: Hashable, Sendable {
    /// Read again after this long, like the other hourly numbers.
    public static let stay: TimeInterval = 3600
    /// The months of `Metric.revenueYear`, counting the current one.
    public static let year = 12
    /// No source reaches further back than this: RevenueCat began in 2017, and older PostHog events are not worth a
    /// scan of every partition.
    public static let earliest = DateComponents(year: 2015, month: 1, day: 1)

    public var projectId: UUID
    /// Each month's first moment, the current month first.
    public var starts: [Date]
    /// The same months' money; `months[0]` is the current month so far.
    public var months: [RevenueDetail.Day]
    public var timeZone: TimeZone
    public var readAt: Date

    public init(projectId: UUID, starts: [Date], months: [RevenueDetail.Day], timeZone: TimeZone, readAt: Date) {
        self.projectId = projectId
        self.starts = starts
        self.months = months
        self.timeZone = timeZone
        self.readAt = readAt
    }

    /// Months `range` (0 is the current one) added up.
    public func total(_ range: Range<Int>) -> RevenueDetail.Day {
        var sum = RevenueDetail.Day(proceeds: months.isEmpty ? nil : 0)
        for month in months[range.clamped(to: months.indices)] { sum.add(month) }
        return sum
    }

    /// The last 12 months, this one included.
    public var year: Double { total(0..<Self.year).revenue }
    /// The 12 months before those, when there was money before them; nil when everything is in the last 12.
    public var yearBefore: Double? { months.count > Self.year ? total(Self.year..<(2 * Self.year)).revenue : nil }
    public var allTime: Double { total(months.indices).revenue }

    public func isDue(at now: Date) -> Bool { now.timeIntervalSince(readAt) >= Self.stay || now < readAt }

    /// The first moments of the months from the current one back to `earliest`, in `zone`.
    public static func monthStarts(now: Date, in zone: TimeZone) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let current = calendar.dateInterval(of: .month, for: now)?.start,
              let first = calendar.date(from: earliest) else { return [] }
        var starts: [Date] = []
        var month = current
        while month >= first {
            starts.append(month)
            guard let earlier = calendar.date(byAdding: .month, value: -1, to: month) else { break }
            month = earlier
        }
        return starts
    }

    /// The month's key as sources write it: "yyyy-MM" of its start in `zone`.
    public static func key(_ start: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month], from: start)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// The months from `byKey` ("yyyy-MM", or any date string starting with it), the current one first, cut after the
    /// oldest month that had money or orders. Always keeps the current month.
    public static func from(_ byKey: [String: RevenueDetail.Day], projectId: UUID, now: Date, in zone: TimeZone) -> RevenueMonths {
        let all = monthStarts(now: now, in: zone)
        var months = all.map { byKey[key($0, in: zone)] ?? RevenueDetail.Day(proceeds: nil) }
        let oldest = months.lastIndex { $0.orders != 0 || abs($0.revenue) > 0.004 } ?? 0
        months = Array(months.prefix(oldest + 1))
        return RevenueMonths(projectId: projectId, starts: Array(all.prefix(months.count)), months: months, timeZone: zone, readAt: now)
    }

    /// The card's numbers: the 12 months with the 12 before, and everything.
    public var values: [Metric: Double] { [.revenueYear: year, .revenueTotal: allTime] }
    public var previous: [Metric: Double] { yearBefore.map { [.revenueYear: $0] } ?? [:] }
}
