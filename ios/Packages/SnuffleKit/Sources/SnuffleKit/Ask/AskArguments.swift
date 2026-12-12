import Foundation

enum AskMetric: String, CaseIterable, Sendable {
    case activeUsers = "active_users"
    case newUsers = "new_users"
    case pageviews
    case event
    case revenue
    case orders

    /// Read from the project's revenue event.
    var isRevenue: Bool { self == .revenue || self == .orders }
}

/// The line `revenue` draws under an answer, one value a day.
enum AskRevenueChart: String, CaseIterable, Sendable {
    case revenue
    case mrr
    case activeSubscriptions = "active_subscriptions"
    case newCustomers = "new_customers"

    /// Its key in `AskOutput.revenueColumns`.
    var column: String {
        switch self {
        case .revenue: "revenue"
        case .mrr: "mrr"
        case .activeSubscriptions: "activeSubscriptions"
        case .newCustomers: "newCustomers"
        }
    }
}

/// What a metric tool counts: a metric, its event, and for an event whether people or times, which of its sends
/// (`filters`) and the property breakdown `property` splits by.
struct AskMeasure: Equatable, Sendable {
    var metric: AskMetric
    var event: String?
    /// For `event`: distinct people rather than how many times it was sent.
    var people: Bool
    /// For `event`: only the sends whose properties meet all of these.
    var filters: [AskFilter] = []
    /// For `event` split by breakdown `property`: the property.
    var property: String?
    var groups: [AskGroup] = []
    var groupsOnly = false
    var order: AskWindowOrder = .current

    var groupLabels: Set<String> {
        Set(groups.map(\.label) + (groupsOnly ? [] : [AskQueries.other, AskQueries.missing]))
    }

    /// Only version groups have an SDK. Comparing a cross-platform SDK with a native one needs
    /// an explicit population even when the version prefixes look disjoint.
    var comparesSharedAndNativeSDKs: Bool {
        let libraries = groups.compactMap(\.sdk)
        return libraries.contains(where: PostHogQueries.sharedLibraries.contains)
            && libraries.contains(where: PostHogQueries.nativeLibraries.contains)
    }

    /// A named-group union can be smaller than the sum when people used both versions, but cannot
    /// exceed it or be smaller than a single group. The count itself always comes from the rollup.
    func covers(_ parts: [Double], total: Double) -> Bool {
        guard groupsOnly, !isAdditive else { return true }
        return total >= 0 && parts.allSatisfy { $0 >= 0 && $0 <= total } && total <= parts.reduce(0, +)
    }

    init(_ metric: AskMetric, event: String? = nil, people: Bool = true, filters: [AskFilter] = [], property: String? = nil) {
        self.metric = metric
        self.event = event
        self.people = people
        self.filters = filters
        self.property = property
    }

    /// Resolve property filters against this project's configured event, retaining the new-user counting unit.
    func resolvingEvent(in settings: MetricSettings) throws(ToolInvalid) -> AskMeasure {
        guard metric == .newUsers, !filters.isEmpty || property != nil else { return self }
        guard case .event(let name) = settings.newUsers else {
            throw ToolInvalid(detail: "This project counts new users by first seen. It has no outcome event to filter by property.")
        }
        var resolved = self
        resolved.event = name
        return resolved
    }

    var includesEventCounts: Bool { metric == .event && people }

    /// Adds up across days and breakdown values: totals, not distinct people.
    var isAdditive: Bool {
        switch metric {
        case .pageviews, .revenue, .orders: true
        case .event: !people
        case .activeUsers, .newUsers: false
        }
    }
}

enum AskBreakdown: String, CaseIterable, Sendable {
    case none, platform
    case appVersion = "app_version"
    case country, product
    /// One of the event's own properties (`AskMeasure.property`).
    case property
}

/// The requested metric must rank the full result before the query's top-15 cut. A group's share uses the
/// independent total, so its rank is the count rank, unlike growth or occurrences per person.
enum AskWindowOrder: String, CaseIterable, Sendable {
    case current, share, increase, decrease, growth, events
    case perPerson = "events_per_person"

    var sql: String {
        let rank = switch self {
        case .current, .share: ""
        case .increase: "toFloat(current) - toFloat(previous) DESC, "
        case .decrease: "toFloat(previous) - toFloat(current) DESC, "
        case .growth: "current / nullIf(previous, 0) DESC, "
        case .events: "current_events DESC, "
        case .perPerson: "current_events / nullIf(current, 0) DESC, "
        }
        let defined = self == .growth ? "previous > 0 DESC, " : self == .perPerson ? "current > 0 DESC, " : ""
        let unranked = self == .current ? "" : "b IN ('(none)', '(other)') ASC, "
        return defined + unranked + rank + "current DESC, previous DESC, b"
    }

    func score(current: Double, previous: Double, events: Int) -> Double {
        switch self {
        case .current, .share: current
        case .increase: current - previous
        case .decrease: previous - current
        case .growth: previous > 0 ? current / previous : -.infinity
        case .events: Double(events)
        case .perPerson: current > 0 ? Double(events) / current : -.infinity
        }
    }
}

enum AskWindow: String, CaseIterable, Sendable {
    case today, yesterday
    case last7 = "last_7_days"
    case last14 = "last_14_days"
    case last28 = "last_28_days"
    case last30 = "last_30_days"
    case thisMonth = "this_month"
    case lastMonth = "last_month"
    case custom

    var days: Int? {
        switch self {
        case .last7: 7
        case .last14: 14
        case .last28: 28
        case .last30: 30
        default: nil
        }
    }
}

enum AskTrafficBreakdown: String, CaseIterable, Sendable {
    case referringDomain = "referring_domain"
    case utmSource = "utm_source"
    case country
}

enum AskStore: String, CaseIterable, Sendable {
    case all
    case appStore = "app_store"
    case googlePlay = "google_play"
}

/// A calendar day as the protocol writes it, "YYYY-MM-DD", in the project's time zone (RevenueCat: UTC).
struct AskDay: Comparable, Hashable, Sendable, CustomStringConvertible {
    var year: Int
    var month: Int
    var day: Int

    init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        // Rejects days a month does not have: 2026-02-30.
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: year, month: month, day: day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, in zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year!
        month = parts.month!
        day = parts.day!
    }

    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    static func < (a: AskDay, b: AskDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    /// The day's start in `zone`.
    func start(in zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func adding(days: Int, in zone: TimeZone) -> AskDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return AskDay(calendar.date(byAdding: .day, value: days, to: start(in: zone))!, in: zone)
    }

    /// Days from `self` to `other`, counting both.
    func days(through other: AskDay) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let utc = TimeZone(identifier: "UTC")!
        return (calendar.dateComponents([.day], from: start(in: utc), to: other.start(in: utc)).day ?? 0) + 1
    }
}

/// `from` and `to` as the model gave them, before the project's clock settles the defaults.
struct AskRange: Equatable, Sendable {
    var from: AskDay?
    var to: AskDay?
    /// A trailing window ending yesterday in the project’s time zone.
    var wholeDays: Int?
    /// Compare equal numbers of complete days on each side of a known date.
    struct Anchor: Equatable, Sendable {
        var day: AskDay
        var sideDays: Int

        static let maxSideDays = (AskSpan.maxDays - 1) / 2
    }
    var anchor: Anchor?
}

/// A range settled against the project's clock: whole days from `first` through `last`, read as
/// `[start, end)`. The last may be today, which is not over.
struct AskSpan: Equatable, Sendable {
    var first: AskDay
    var last: AskDay
    var start: Date
    var end: Date
    /// Today, when the span reaches it.
    var partialDay: AskDay?
    /// The middle day stays in the daily rows, outside both comparison periods.
    var anchorDay: AskDay?

    var days: Int { first.days(through: last) }

    /// The longest range any tool reads, in days.
    static let maxDays = 92

    /// Every day of the span, in order.
    func dayList(in zone: TimeZone) -> [AskDay] {
        (0..<days).map { first.adding(days: $0, in: zone) }
    }

    /// Project-calendar weeks intersecting the entry dates, including partial boundary weeks.
    func cohortWeeks(mondays: Bool, zone: TimeZone) -> [AskDay] {
        let week = AskDay(LiveProvider.weekStart(of: start, mondays: mondays, zone: zone), in: zone)
        return stride(from: 0, to: week.days(through: last), by: 7).map { week.adding(days: $0, in: zone) }
    }

    /// `range` in `zone` as of `now`: `to` defaults to today and is held there, `from` defaults to `defaultDays`
    /// before `to`. Longer than `maxDays`, or starting after today, is invalid.
    static func resolve(_ range: AskRange, defaultDays: Int, now: Date, zone: TimeZone) throws(ToolInvalid) -> AskSpan {
        let today = AskDay(now, in: zone)
        if let anchor = range.anchor {
            let day = anchor.day
            let yesterday = today.adding(days: -1, in: zone)
            let before = range.from.map { $0.days(through: day) - 1 } ?? anchor.sideDays
            let after = day.days(through: min(range.to ?? yesterday, yesterday)) - 1
            let count = min(anchor.sideDays, before, after)
            guard (1...AskRange.Anchor.maxSideDays).contains(count) else {
                throw ToolInvalid(detail: "Need a complete day on each side of anchor_day \(day). Today is \(today) in the project. No before/after comparison yet.")
            }
            var span = AskSpan(first: day.adding(days: -count, in: zone), last: day.adding(days: count, in: zone), zone: zone, today: today)
            guard span.first.days(through: day) == count + 1, day.days(through: span.last) == count + 1 else {
                throw ToolInvalid(detail: "Cannot form matching calendar periods around anchor_day \(day).")
            }
            span.anchorDay = day
            return span
        }
        if let from = range.from, from > today { throw ToolInvalid(detail: "\"from\" is after today (\(today)).") }
        let last = range.wholeDays == nil ? min(range.to ?? today, today) : today.adding(days: -1, in: zone)
        let first = range.from ?? last.adding(days: 1 - (range.wholeDays ?? defaultDays), in: zone)
        let span = AskSpan(first: first, last: last, zone: zone, today: today)
        guard span.days <= maxDays else {
            throw ToolInvalid(detail: "The range is \(span.days) days; at most \(maxDays) are read at once.")
        }
        return span
    }

    init(first: AskDay, last: AskDay, zone: TimeZone, today: AskDay) {
        self.first = first
        self.last = last
        start = first.start(in: zone)
        end = last.adding(days: 1, in: zone).start(in: zone)
        partialDay = last == today ? today : nil
    }
}

/// A `metric_window` window and the one it is set against, as `[start, end)` instants.
struct AskWindowPair: Equatable, Sendable {
    var current: AskSpan
    var previous: AskSpan
    /// Today, read up to now and set against yesterday up to the same time of day.
    var sameTime: Bool

    /// Calendar months are set against the month before (this month so far against the same days of the last one);
    /// every other window against the same number of days just before it.
    static func resolve(_ window: AskWindow, range: AskRange, clock: ProjectClock) throws(ToolInvalid) -> AskWindowPair {
        let zone = clock.timeZone
        let today = AskDay(clock.now, in: zone)
        func span(_ first: AskDay, _ last: AskDay) -> AskSpan { AskSpan(first: first, last: last, zone: zone, today: today) }
        func before(_ current: AskSpan) -> AskSpan {
            span(current.first.adding(days: -current.days, in: zone), current.first.adding(days: -1, in: zone))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let monthStart = AskDay(calendar.dateInterval(of: .month, for: clock.now)!.start, in: zone)
        let lastMonthStart = AskDay(calendar.date(byAdding: .month, value: -1, to: monthStart.start(in: zone))!, in: zone)
        let monthBeforeStart = AskDay(calendar.date(byAdding: .month, value: -2, to: monthStart.start(in: zone))!, in: zone)
        switch window {
        case .today:
            var current = span(today, today)
            current.end = clock.now
            var previous = span(today.adding(days: -1, in: zone), today.adding(days: -1, in: zone))
            previous.end = clock.sameTimeYesterday
            return AskWindowPair(current: current, previous: previous, sameTime: true)
        case .yesterday:
            let current = span(today.adding(days: -1, in: zone), today.adding(days: -1, in: zone))
            return AskWindowPair(current: current, previous: before(current), sameTime: false)
        case .last7, .last14, .last28, .last30:
            let current = span(today.adding(days: -(window.days! - 1), in: zone), today)
            return AskWindowPair(current: current, previous: before(current), sameTime: false)
        case .thisMonth:
            let current = span(monthStart, today)
            let previousLast = min(lastMonthStart.adding(days: current.days - 1, in: zone), monthStart.adding(days: -1, in: zone))
            return AskWindowPair(current: current, previous: span(lastMonthStart, previousLast), sameTime: false)
        case .lastMonth:
            return AskWindowPair(
                current: span(lastMonthStart, monthStart.adding(days: -1, in: zone)),
                previous: span(monthBeforeStart, lastMonthStart.adding(days: -1, in: zone)),
                sameTime: false
            )
        case .custom:
            let current = try AskSpan.resolve(range, defaultDays: 7, now: clock.now, zone: zone)
            return AskWindowPair(current: current, previous: before(current), sameTime: false)
        }
    }
}
