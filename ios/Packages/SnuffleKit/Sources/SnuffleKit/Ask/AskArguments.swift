import Foundation

/// The tools of toolset 1 (`server/PROTOCOL.md`, "Tools").
enum AskTool: String, CaseIterable, Sendable {
    case events
    case metricDaily = "metric_daily"
    case metricWindow = "metric_window"
    case retention
    case funnel
    case trafficSources = "traffic_sources"
    case revenue
    case revenueBreakdown = "revenue_breakdown"
    case reviews
}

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

/// What a metric tool counts: a metric, its event, and for an event whether people or times.
struct AskMeasure: Equatable, Sendable {
    var metric: AskMetric
    var event: String?
    /// For `event`: distinct people rather than how many times it was sent.
    var people: Bool

    init(_ metric: AskMetric, event: String? = nil, people: Bool = true) {
        self.metric = metric
        self.event = event
        self.people = people
    }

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
}

/// A tool call checked against the protocol: which project, and what to run.
struct AskRequest: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case events(days: Int)
        case daily(AskMeasure, range: AskRange, breakdown: AskBreakdown, platform: String?)
        case window(AskMeasure, window: AskWindow, range: AskRange, breakdown: AskBreakdown, platform: String?)
        case retention(weeks: Int)
        case funnel(steps: [String], range: AskRange, windowDays: Int, byWeek: Bool)
        case traffic(range: AskRange, breakdown: AskTrafficBreakdown)
        case revenue(range: AskRange, chart: AskRevenueChart)
        /// The last `days` through today against as many before, split; `split` is the one to chart.
        case sales(days: Int, split: RevenueDetail.Split?)
        case reviews(store: AskStore, stars: Set<Int>, days: Int, limit: Int)
    }

    var tool: AskTool
    /// The project argument as given; nil when the model left it out.
    var project: String?
    var kind: Kind

    /// The longest range any tool reads, in days.
    static let maxDays = 92

    /// Arguments that are not what the protocol allows.
    struct Invalid: Error, Equatable {
        var detail: String
    }

    init(_ call: AskToolCall) throws(Invalid) {
        guard let tool = AskTool(rawValue: call.name) else {
            throw Invalid(detail: "Unknown tool \"\(call.name)\". Tools: \(AskTool.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        let arguments = Arguments(call.arguments)
        self.tool = tool
        project = try arguments.text("project")
        switch tool {
        case .events:
            kind = .events(days: try arguments.int("days", in: 1...30, default: 7))
        case .metricDaily, .metricWindow:
            let metric = try arguments.choice("metric", AskMetric.self, default: nil)
            var measure = AskMeasure(metric)
            if metric == .event {
                guard let event = try arguments.text("event") else { throw Invalid(detail: "metric \"event\" needs \"event\", the event's name.") }
                measure.event = event
                measure.people = try arguments.choice("count", Count.self, default: .people) == .people
            }
            let breakdown = try arguments.choice("breakdown", AskBreakdown.self, default: AskBreakdown.none)
            if breakdown == .product, tool == .metricDaily || !metric.isRevenue {
                throw Invalid(detail: "breakdown \"product\" is for revenue and orders in metric_window.")
            }
            let platform = try arguments.text("platform")
            if tool == .metricDaily {
                kind = .daily(measure, range: try arguments.range(), breakdown: breakdown, platform: platform)
            } else {
                let window = try arguments.choice("window", AskWindow.self, default: arguments.has("from") || arguments.has("to") ? .custom : .last7)
                let range = window == .custom ? try arguments.range() : AskRange()
                if window == .custom, range.from == nil || range.to == nil {
                    throw Invalid(detail: "window \"custom\" needs \"from\" and \"to\" (YYYY-MM-DD).")
                }
                kind = .window(measure, window: window, range: range, breakdown: breakdown, platform: platform)
            }
        case .retention:
            kind = .retention(weeks: try arguments.int("weeks", in: 4...12, default: 8))
        case .funnel:
            let steps = try arguments.texts("steps")
            guard (2...4).contains(steps.count) else { throw Invalid(detail: "\"steps\" takes 2 to 4 event names, in order.") }
            let by = try arguments.choice("by", By.self, default: .week)
            kind = .funnel(steps: steps, range: try arguments.range(), windowDays: try arguments.int("windowDays", in: 1...30, default: 7), byWeek: by == .week)
        case .trafficSources:
            kind = .traffic(range: try arguments.range(), breakdown: try arguments.choice("breakdown", AskTrafficBreakdown.self, default: .referringDomain))
        case .revenue:
            kind = .revenue(range: try arguments.range(), chart: try arguments.choice("chart", AskRevenueChart.self, default: .revenue))
        case .revenueBreakdown:
            kind = .sales(
                days: try arguments.int("days", in: 1...AskSales.maxDays, default: 7),
                split: arguments.has("by") ? try arguments.choice("by", RevenueDetail.Split.self, default: nil) : nil
            )
        case .reviews:
            let stars = try arguments.ints("stars")
            guard stars.allSatisfy((1...5).contains) else { throw Invalid(detail: "\"stars\" takes numbers from 1 to 5.") }
            kind = .reviews(
                store: try arguments.choice("store", AskStore.self, default: .all),
                stars: Set(stars),
                days: try arguments.int("days", in: 1...365, default: 30),
                limit: try arguments.int("limit", in: 1...40, default: 20)
            )
        }
    }

    private enum Count: String, CaseIterable { case people, times }
    private enum By: String, CaseIterable { case week, none }

    /// Reads arguments leniently where the meaning is plain (a number sent as text, a single star for a list) and
    /// strictly where a guess could count the wrong thing (an unknown metric or a malformed day).
    private struct Arguments {
        var values: [String: JSONValue]

        init(_ json: JSONValue) {
            if case .object(let object) = json { values = object } else { values = [:] }
        }

        func has(_ key: String) -> Bool {
            guard let value = values[key] else { return false }
            return value != .null
        }

        func text(_ key: String) throws(Invalid) -> String? {
            guard let value = values[key], value != .null else { return nil }
            guard let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw Invalid(detail: "\"\(key)\" must be a non-empty string.")
            }
            guard text.count <= 200 else { throw Invalid(detail: "\"\(key)\" is too long.") }
            return text
        }

        func texts(_ key: String) throws(Invalid) -> [String] {
            guard let value = values[key], value != .null else { return [] }
            guard case .array(let items) = value else { throw Invalid(detail: "\"\(key)\" must be a list of strings.") }
            return try items.map { item throws(Invalid) in
                guard let text = item.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 200 else {
                    throw Invalid(detail: "\"\(key)\" must be a list of non-empty strings.")
                }
                return text
            }
        }

        /// A whole number, clamped into `range`.
        func int(_ key: String, in range: ClosedRange<Int>, default fallback: Int) throws(Invalid) -> Int {
            guard let value = values[key], value != .null else { return fallback }
            guard let number = value.double, number.isFinite else { throw Invalid(detail: "\"\(key)\" must be a number from \(range.lowerBound) to \(range.upperBound).") }
            return min(max(Int(number.rounded()), range.lowerBound), range.upperBound)
        }

        func ints(_ key: String) throws(Invalid) -> [Int] {
            guard let value = values[key], value != .null else { return [] }
            let items: [JSONValue] = if case .array(let list) = value { list } else { [value] }
            return try items.map { item throws(Invalid) in
                guard let number = item.int else { throw Invalid(detail: "\"\(key)\" must be a list of whole numbers.") }
                return number
            }
        }

        func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type, default fallback: T?) throws(Invalid) -> T where T.RawValue == String {
            let allowed = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
            guard let value = values[key], value != .null else {
                if let fallback { return fallback }
                throw Invalid(detail: "\"\(key)\" is required: one of \(allowed).")
            }
            guard let text = value.string, let found = T(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) else {
                throw Invalid(detail: "\"\(key)\" must be one of \(allowed).")
            }
            return found
        }

        func day(_ key: String) throws(Invalid) -> AskDay? {
            guard let text = try self.text(key) else { return nil }
            guard let day = AskDay(text) else { throw Invalid(detail: "\"\(key)\" must be a day as YYYY-MM-DD.") }
            return day
        }

        func range() throws(Invalid) -> AskRange {
            let range = AskRange(from: try day("from"), to: try day("to"))
            if let from = range.from, let to = range.to, from > to { throw Invalid(detail: "\"from\" is after \"to\".") }
            return range
        }
    }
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

    var days: Int { first.days(through: last) }

    /// Every day of the span, in order.
    func dayList(in zone: TimeZone) -> [AskDay] {
        (0..<days).map { first.adding(days: $0, in: zone) }
    }

    /// `range` in `zone` as of `now`: `to` defaults to today and is held there, `from` defaults to `defaultDays`
    /// before `to`. Longer than `AskRequest.maxDays`, or starting after today, is invalid.
    static func resolve(_ range: AskRange, defaultDays: Int, now: Date, zone: TimeZone) throws(AskRequest.Invalid) -> AskSpan {
        let today = AskDay(now, in: zone)
        if let from = range.from, from > today { throw AskRequest.Invalid(detail: "\"from\" is after today (\(today)).") }
        let last = min(range.to ?? today, today)
        let first = range.from ?? last.adding(days: -(defaultDays - 1), in: zone)
        let span = AskSpan(first: first, last: last, zone: zone, today: today)
        guard span.days <= AskRequest.maxDays else {
            throw AskRequest.Invalid(detail: "The range is \(span.days) days; at most \(AskRequest.maxDays) are read at once.")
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
    static func resolve(_ window: AskWindow, range: AskRange, clock: ProjectClock) throws(AskRequest.Invalid) -> AskWindowPair {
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
