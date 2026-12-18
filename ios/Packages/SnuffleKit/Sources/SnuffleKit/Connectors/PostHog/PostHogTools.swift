import Foundation

/// 问问 reads a project's PostHog with HogQL, counting the way its card does (`AskQueries`).
extension PostHogConnector: ProvidesTools {
    public var tools: [ToolSpec] {
        [
            ToolSpec(EventsTool()), ToolSpec(EventPropertiesTool()), ToolSpec(MetricDailyTool()), ToolSpec(MetricWindowTool()),
            ToolSpec(PropertyStatsTool()), ToolSpec(RetentionTool()), ToolSpec(EngagementTool()), ToolSpec(FunnelTool()), ToolSpec(TrafficSourcesTool()),
            ToolSpec(DashboardsTool()), ToolSpec(InsightTool()), ToolSpec(ChartTool()), ToolSpec(SQLTool()), ToolSpec(PostHogReadTool())
        ] + changeTools
    }
}

/// A tool that reads the project's PostHog.
protocol PostHogTool: SourceTool {}

extension PostHogTool {
    func offered(to project: Project) -> Bool { project.posthog != nil }
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { .posthog }
}

struct EventsTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var days: Int
        /// Words an event's name contains (any of them, case ignored); empty lists every event.
        var search: [String] = []
        var platform: String?
    }

    /// The most words one search takes.
    static let maxSearch = 10

    let name = "events"
    let summary = "The project's PostHog events in the last `days` days, most people first (up to 60): name, people, count. Use it to find event names for the other functions. A small event (a purchase on one platform) can sit past the first 60: search by words in its name to find it."
    let parameters = [
        ToolParameter("days", ToolParameter.integer("1–30, default 7.")),
        ToolParameter("search", ["type": "array", "items": ["type": "string"], "description": "Only events whose name contains one of these words, case ignored, e.g. [\"purchase\", \"subscri\", \"paywall\", \"checkout\", \"order\", \"trial\", \"refund\"] for payments."]),
        MetricArguments.platform
    ]
    let shapes: [ToolResultShape] = [.split]
    let doc = ToolDoc(
        arguments: "`project`, `days` (1–30, default 7), `search` (words in the name, any of them, case ignored), `platform`",
        result: "The project's events in the window, most people first (≤ 60): name, people, count. With `search`, only names containing one of its words; with `platform`, only that platform's sends."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let search = try read.texts("search")
        guard search.count <= Self.maxSearch else { throw ToolInvalid(detail: "\"search\" takes at most \(Self.maxSearch) words.") }
        return Arguments(days: try read.int("days", in: 1...30, default: 7), search: search, platform: try read.text("platform"))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        let label = arguments.search.isEmpty
            ? String(localized: "近 \(arguments.days) 天的事件", bundle: .module)
            : String(localized: "搜事件：\(arguments.search.joined(separator: " / "))", bundle: .module)
        return MetricTitle.on(arguments.platform, project: project, label)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askEvents(arguments, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.events(arguments, project: project)
    }
}

struct EventPropertiesTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var event: String
    }

    let name = "event_properties"
    let summary = "For an outcome by platform, inspect this event first: reporting SDKs and the event’s own attribution fields. From its newest sends of the last 30 days: name, type (number, boolean, text), the share of sends that carry it, distinct values, whether it can split counts, and its most sent values. Call it before where, breakdown \"property\" or property_stats on that event."
    let parameters = [ToolParameter("event", ToolParameter.string("PostHog event name, from events."), optional: false)]
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(
        arguments: "`project`, `event`",
        result: "Reporting SDKs ($lib) and the event's own properties in its newest sends of the last 30 days (≤ 10,000; ≤ 40 properties): type (`number`, `boolean`, `text`), share of sends carrying it, distinct values, whether it splits counts (few values, most sent by more than one person), and its most sent values that at least two people sent."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard let event = try read.text("event") else { throw ToolInvalid(detail: "\"event\" is required: the event's name.") }
        return Arguments(event: event)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        String(localized: "\(arguments.event) 的属性", bundle: .module)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        await provider.askProperties(arguments.event, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        world.properties(arguments.event, project: project)
    }
}

struct PropertyStatsTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var event: String
        var property: String
        var filters: [AskFilter]
        var range: AskRange
        var by: String?
        var order: PropertyStats.Order = .sends
    }

    let name = "property_stats"
    let summary = "One property over an event's sends in a range (default the last 30 days), each send counted once: a number's mean, median, p90, min, max and its spread in buckets; how many of a true/false property are true; a text property's values. With by, the same per value of another property (no spread). Pass rates, average scores, where people stop."
    let parameters = [
        ToolParameter("event", ToolParameter.string("PostHog event name."), optional: false),
        ToolParameter("property", ToolParameter.string("A property from event_properties: number, boolean, or text with split true."), optional: false),
        ToolParameter("where", AskFilter.parameter("Only the sends that meet these.")),
        MetricArguments.day("from", "First day"), MetricArguments.day("to", "Last day"),
        ToolParameter("by", ToolParameter.string("A property with split true in event_properties, for a number or boolean property.")),
        ToolParameter("order_by", ToolParameter.string("For boolean groups, rank by true_percent instead of sample size.", values: PropertyStats.Order.allCases.map(\.rawValue)))
    ]
    let shapes: [ToolResultShape] = [.numbers, .split]
    let doc = ToolDoc(
        arguments: "`project`, `event`, `property`, `where`, `from`, `to` (default the last 30 days), `by`, `order_by` (sends or true_percent for boolean groups)",
        result: "Over the event's sends in the range that carry the property, each counted once: sends and people, then for a number its mean, median, p90, min and max and the sends per bucket of a round width; for a boolean how many are true; for text its values (top 15). With `by` (a number or boolean), the same per value of that property (top 15), without buckets."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        guard let event = try read.text("event") else { throw ToolInvalid(detail: "\"event\" is required: the event's name.") }
        guard let property = try read.text("property") else { throw ToolInvalid(detail: "\"property\" is required: one of the event's properties.") }
        let by = try read.text("by")
        if by == property { throw ToolInvalid(detail: "\"by\" must be another property.") }
        let order = try read.choice("order_by", PropertyStats.Order.self, default: .sends)
        if order == .rate && by == nil { throw ToolInvalid(detail: "true_percent ranks groups and needs by.") }
        return Arguments(event: event, property: property, filters: try read.filters(), range: try read.range(), by: by, order: order)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        arguments.by.map { String(localized: "\(arguments.property)，按 \($0) 拆", bundle: .module) }
            ?? String(localized: "\(arguments.event) 的 \(arguments.property)", bundle: .module)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askPropertyStats(arguments, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.propertyStats(arguments, project: project)
    }

    /// The property and the split, checked against the event's catalog: `by` only for a number or boolean, and a text
    /// property only when it has few enough values to list.
    static func check(_ arguments: Arguments, in catalog: EventCatalog) throws(ToolInvalid) -> (property: EventProperty, filters: [AskFilter]) {
        let property = try catalog.property(arguments.property)
        if arguments.order == .rate && property.kind != .boolean { throw ToolInvalid(detail: "true_percent requires a boolean property.") }
        if property.kind == .text {
            guard arguments.by == nil else { throw ToolInvalid(detail: "\"by\" splits a number or boolean; for a text property use metric_window with breakdown \"property\".") }
            _ = try catalog.split(arguments.property)
        }
        if let by = arguments.by { _ = try catalog.split(by) }
        return (property, try catalog.check(arguments.filters))
    }
}

struct MetricDailyTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var measure: AskMeasure
        var range: AskRange
        var breakdown: AskBreakdown
        var platform: String?
    }

    let name = "metric_daily"
    let summary = "A metric per day, optionally by group or top 8 values. Whole-day statistics for the total, plus averages for named groups. Default: the last 14 days. Use groups for version families. Never sum distinct people across days or versions."
    let parameters = MetricArguments.measure + [
        ToolParameter("whole_days", ToolParameter.integer("For a typical daily level over the last N complete days (1–92), ending yesterday in the project's time zone. Use instead of from/to.")),
        ToolParameter("anchor_day", ToolParameter.string("Known change date (YYYY-MM-DD, project time). Compare daily averages over equal complete days before and after, excluding this date. Optional from/to bound both sides. Omit whole_days.")),
        ToolParameter("side_days", ToolParameter.integer("With anchor_day, up to this many days each side (1–\(AskRange.Anchor.maxSideDays), default 7). Both sides shorten together.")),
        MetricArguments.day("from", "First day"), MetricArguments.day("to", "Last day"),
        ToolParameter("breakdown", ToolParameter.string(MetricArguments.breakdownNote, values: MetricArguments.breakdowns)), MetricArguments.platform
    ] + MetricArguments.properties
    let shapes: [ToolResultShape] = [.trend]
    let doc = ToolDoc(
        arguments: "`project`, `metric`, `event`, `count`, `from`, `to` (default the last 14 days), optionally bounding `anchor_day` with `side_days` (1–\(AskRange.Anchor.maxSideDays), default 7), or `whole_days` ending yesterday, `breakdown`, `platform`, `where`, `property`, `groups` (up to 5 groups and 12 exact values or prefixes, optional exact `sdk` on app versions), `groups_only` (limit the total to the group union). " + AskGroup.scope,
        result: "One row per day (≤ 92 days), optionally split into named groups or top 8 values. For the remaining values, `more` flags omitted people breakdowns and `(other)` sums additive measures. With an anchor, `summary.comparison` compares total daily averages over equal complete days on either side. The anchor stays in the daily rows. Unsplit active-user series covering a whole number of weeks (at least two) also report Monday–Friday and Saturday–Sunday daily means over complete days."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let metric = try MetricArguments(read, daily: true)
        var range = try read.range()
        if let day = try read.day("anchor_day") {
            guard !read.has("whole_days") else { throw ToolInvalid(detail: "Use anchor_day or whole_days, never both.") }
            guard range.from.map({ $0 < day }) ?? true, range.to.map({ $0 > day }) ?? true else {
                throw ToolInvalid(detail: "anchor_day must fall strictly after from and before to.")
            }
            let limit = AskRange.Anchor.maxSideDays
            let value = read.has("side_days") ? read.values["side_days"] : .number(7)
            guard let number = value?.string.flatMap(Double.init), let days = Int(exactly: number), (1...limit).contains(days) else {
                throw ToolInvalid(detail: "side_days must be a whole number from 1 to \(limit).")
            }
            range.anchor = .init(day: day, sideDays: days)
        } else if read.has("side_days") {
            throw ToolInvalid(detail: "side_days requires anchor_day.")
        } else if read.has("whole_days") {
            guard range.from == nil, range.to == nil else { throw ToolInvalid(detail: "Use whole_days or from/to for one date range.") }
            guard let number = read.values["whole_days"]?.double, let days = Int(exactly: number), (1...AskSpan.maxDays).contains(days) else {
                throw ToolInvalid(detail: "whole_days must be a whole number from 1 to \(AskSpan.maxDays).")
            }
            range.wholeDays = days
        }
        return Arguments(measure: metric.measure, range: range, breakdown: metric.breakdown, platform: metric.platform)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        let label = MetricTitle.on(arguments.platform, project: project, String(localized: "每天\(MetricTitle.noun(arguments.measure))", bundle: .module))
        return MetricTitle.split(arguments.breakdown, label, property: arguments.measure.property) ?? label
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askDaily(arguments.measure, range: arguments.range, breakdown: arguments.breakdown, platform: arguments.platform, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.daily(arguments.measure, range: arguments.range, breakdown: arguments.breakdown, platform: arguments.platform, project: project)
    }
}

struct MetricWindowTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var measure: AskMeasure
        var window: AskWindow
        var range: AskRange
        var breakdown: AskBreakdown
        var platform: String?
    }

    let name = "metric_window"
    let summary = "For adjacent equal-length periods call once with the later window. The result includes the preceding period. Both return totals and breakdowns (top 15). Event count=people includes distinct people and occurrences at both levels. today compares with yesterday up to the same time, this_month with the same days of last month, last_month with the month before. Each person counts once per window. For daily averages use metric_daily."
    let parameters = MetricArguments.measure + [
        ToolParameter("window", ToolParameter.string("Default last_7_days, or custom when from and to are given.", values: AskWindow.allCases.map(\.rawValue))),
        MetricArguments.day("from", "For window \"custom\": first day"), MetricArguments.day("to", "For window \"custom\": last day"),
        ToolParameter("breakdown", ToolParameter.string("product: for revenue and orders only. \(MetricArguments.breakdownNote)", values: AskBreakdown.allCases.map(\.rawValue))),
        ToolParameter("order_by", ToolParameter.string("Rank groups before limiting. share is a fraction of all, increase/decrease rank gains/losses, growth ranks relative change. events and events_per_person need event people.", values: AskWindowOrder.allCases.map(\.rawValue))),
        MetricArguments.platform
    ] + MetricArguments.properties
    let shapes: [ToolResultShape] = [.numbers, .split]
    let doc = ToolDoc(
        arguments: "`project`, `metric`, `event`, `count`, `window` (default `last_7_days`, or `custom` when `from`/`to` are given), `from`, `to`, `breakdown`, `platform`, `where`, `property`, `groups` (up to 5 groups and 12 exact values or prefixes, optional exact `sdk` on app versions), `groups_only` (limit the total to the group union), `order_by` (current, share, increase, decrease, growth, events or events_per_person). " + AskGroup.scope,
        result: "Window totals independently aggregated across all groups, and per breakdown value; event people also returns occurrences for both windows (top 15, `\"more\"` when there are others). For distinct counts `groupCheck` compares the sum of displayed groups with each independent total."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let metric = try MetricArguments(read, daily: false)
        let window = try read.choice("window", AskWindow.self, default: read.has("from") || read.has("to") ? .custom : .last7)
        let range = window == .custom ? try read.range() : AskRange()
        if window == .custom, range.from == nil || range.to == nil {
            throw ToolInvalid(detail: "window \"custom\" needs \"from\" and \"to\" (YYYY-MM-DD).")
        }
        return Arguments(measure: metric.measure, window: window, range: range, breakdown: metric.breakdown, platform: metric.platform)
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        let label = MetricTitle.on(arguments.platform, project: project, MetricTitle.label(arguments.window, range: arguments.range, noun: MetricTitle.noun(arguments.measure)))
        return MetricTitle.split(arguments.breakdown, label, property: arguments.measure.property) ?? MetricTitle.against(arguments.window, range: arguments.range, label)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askWindow(arguments.measure, window: arguments.window, range: arguments.range, breakdown: arguments.breakdown, platform: arguments.platform, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.window(arguments.measure, window: arguments.window, range: arguments.range, breakdown: arguments.breakdown, platform: arguments.platform, project: project)
    }
}

struct RetentionTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var weeks: Int
        /// Day N (came back exactly N days after their first day) instead of calendar weeks.
        var byDay = false
        var platform: String?
        /// The event that puts someone in a cohort, the first time they send it; nil: the project's new users.
        var start: String?
        /// The event that counts as coming back; nil: any counted activity.
        var returning: String?
        var startPlatform: String?
        var returnPlatform: String?
        var startFilters: [AskFilter] = []
        var returnFilters: [AskFilter] = []
        var range = AskRange()

        var entrySurface: String? { startPlatform ?? platform }
        var returnSurface: String? { returnPlatform ?? platform }

        func entryEvent(_ settings: MetricSettings) -> String? {
            if let start { return start }
            if platform == nil, case .event(let event) = settings.newUsers { return event }
            return nil
        }

        func dates(clock: ProjectClock, mondays: Bool) throws(ToolInvalid) -> AskSpan {
            let first = LiveProvider.weekStarts(weeks, mondays: mondays, clock: clock)[0]
            let dates = range.from == nil ? AskRange(from: AskDay(first, in: clock.timeZone)) : range
            return try AskSpan.resolve(dates, defaultDays: weeks * 7, now: clock.now, zone: clock.timeZone)
        }

        func check(_ settings: MetricSettings) throws(ToolInvalid) {
            try AskQueries.check(platform: entrySurface, settings: settings)
            try AskQueries.check(platform: returnSurface, settings: settings)
            if !startFilters.isEmpty, entryEvent(settings) == nil {
                throw ToolInvalid(detail: "start_where needs a start event or event-defined new users.")
            }
            if !returnFilters.isEmpty, returning == nil && settings.activityEvent == nil {
                throw ToolInvalid(detail: "return_where needs a returning event or configured activity event.")
            }
        }
    }

    private enum Period: String, CaseIterable { case week, day }

    let name = "retention"
    let summary = "Cohort retention. One from/to enrollment range returns counts and rates per cohort week and pooled across weeks; follow-up extends past to. Entry and return each have their own event, property filters and sender platform. Use start_where for an outcome's origin and return_platform for the client activity asked about. Day N is exact, by project calendar day."
    let parameters = [
        ToolParameter("weeks", ToolParameter.integer("4–12, default 8. Rolling cohort weeks without dates; weekly output shows this many intervals including week 0.")),
        ToolParameter("period", ToolParameter.string("week: later calendar weeks; day: exactly N calendar days after entry (default with dates).", values: Period.allCases.map(\.rawValue))),
        MetricArguments.day("from", "First cohort entry day, inclusive; pair with to"),
        MetricArguments.day("to", "Last cohort entry day, inclusive; does not end follow-up"),
        ToolParameter("platform", ToolParameter.string("Optional legacy shared sender for both stages; without start this measures first use on the platform. Use separate stage filters for business outcomes.")),
        ToolParameter("start", ToolParameter.string("First matching entry event; default the project's new-user definition.")),
        ToolParameter("returning", ToolParameter.string("Event for the requested return action. Discover its exact name with events.")),
        ToolParameter("use_activity", ["type": "boolean", "description": "Set true only to measure general activity as defined by the project. For dated or stage-specific cohorts choose this or a returning event."]),
        ToolParameter("start_where", AskFilter.parameter("On the entry event, including attribution.")),
        ToolParameter("return_where", AskFilter.parameter("Properties on the return event only.")),
        ToolParameter("start_platform", ToolParameter.string("Sender of the entry event only. Omit for an outcome attributed across senders.")),
        ToolParameter("return_platform", ToolParameter.string("Sender of the return activity only. Use app:mobile across mobile SDKs, app:ios for iPhone and iPad across SDKs, app:android for Android across SDKs. A named SDK surface measures that implementation alone."))
    ]
    let shapes: [ToolResultShape] = [.retention]
    let doc = ToolDoc(
        arguments: "`project`, `weeks`, `period`, `from`, `to`, `platform`, `start`, `returning` or `use_activity`, `start_where`, `return_where`, `start_platform`, `return_platform`",
        result: "Weekly cohorts over the entry dates, with independent entry and return conditions. Day N includes returned and eligible people, and the pooled percentage over completed observation days."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let range = try read.range()
        guard (range.from == nil) == (range.to == nil) else { throw ToolInvalid(detail: "Give both from and to for cohort entry dates.") }
        let platform = try read.text("platform"), startPlatform = try read.text("start_platform"), returnPlatform = try read.text("return_platform")
        guard platform == nil || (startPlatform == nil && returnPlatform == nil) else {
            throw ToolInvalid(detail: "Use platform for both stages or set their sender platforms separately.")
        }
        let returning = try read.text("returning")
        let activity = read.values["use_activity"]
        guard activity == nil || activity == .null || activity == .bool(true) || activity == .bool(false) else {
            throw ToolInvalid(detail: "use_activity must be a boolean.")
        }
        let scoped = range.from != nil || startPlatform != nil || returnPlatform != nil || read.has("start_where") || read.has("return_where")
        if returning != nil && activity == .bool(true) {
            throw ToolInvalid(detail: "Choose one return definition: a returning event or the project's general activity.")
        }
        if scoped && returning == nil && activity != .bool(true) {
            throw ToolInvalid(detail: "Choose the return action. Look up the requested action with events and pass returning. For general activity retention pass use_activity=true.")
        }
        return Arguments(
            weeks: try read.int("weeks", in: 4...12, default: 8),
            byDay: try read.choice("period", Period.self, default: range.from == nil ? .week : .day) == .day,
            platform: platform, start: try read.text("start"), returning: returning,
            startPlatform: startPlatform, returnPlatform: returnPlatform,
            startFilters: try read.filters("start_where"), returnFilters: try read.filters("return_where"), range: range
        )
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        if arguments.range.from != nil { return String(localized: "留存", bundle: .module) }
        let label = arguments.byDay
            ? String(localized: "近 \(arguments.weeks) 周的每日留存", bundle: .module)
            : String(localized: "近 \(arguments.weeks) 周的留存", bundle: .module)
        return MetricTitle.on(arguments.platform, project: project, label)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askRetention(arguments, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.retention(arguments, project: project)
    }
}

struct EngagementTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var range: AskRange
        var platform: String?
    }

    /// The longest range it reads: one scan of every event with a session.
    static let maxDays = 31

    let name = "engagement"
    let summary = "How much people use the product over whole days (default the 7 before today), per platform and in total: active people, average daily active, daily over window active (DAU/MAU for 28–31 days), active days per person, sessions and minutes per person per active day (mean, median, 90th percentile, share under a minute). Minutes are estimated from sessions."
    let parameters = [
        ToolParameter("from", ToolParameter.string("First day, YYYY-MM-DD; whole days, at most \(EngagementTool.maxDays).")),
        ToolParameter("to", ToolParameter.string("Last day, YYYY-MM-DD, inclusive; default and latest yesterday.")),
        MetricArguments.platform
    ]
    let shapes: [ToolResultShape] = [.split]
    let doc = ToolDoc(
        arguments: "`project`, `from`, `to` (whole days, default the 7 before today, at most 31), `platform`",
        result: "Per platform and in total: active people, average daily active, daily over window active, active days per person, sessions and minutes per person per active day (mean, median, 90th percentile, share under a minute), from each session's first to last event."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        Arguments(range: try read.range(), platform: try read.text("platform"))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        MetricTitle.on(arguments.platform, project: project, String(localized: "使用时长与粘性", bundle: .module))
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askEngagement(arguments, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.engagement(arguments, project: project)
    }

    /// Whole days: `to` defaults to yesterday, today is never read.
    static func span(_ range: AskRange, now: Date, zone: TimeZone) throws(ToolInvalid) -> AskSpan {
        let yesterday = AskDay(now, in: zone).adding(days: -1, in: zone)
        var range = range
        range.to = min(range.to ?? yesterday, yesterday)
        if let from = range.from, from > yesterday { throw ToolInvalid(detail: "\"from\" must be before today: engagement reads whole days.") }
        if let from = range.from, let to = range.to, from < to.adding(days: -(maxDays - 1), in: zone) {
            throw ToolInvalid(detail: "Engagement reads at most \(maxDays) days: from \(to.adding(days: -(maxDays - 1), in: zone)) at the earliest for this \"to\".")
        }
        return try AskSpan.resolve(range, defaultDays: 7, now: now, zone: zone)
    }
}

struct FunnelTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var steps: [AskStep]
        var range: AskRange
        var windowDays: Int
        var byWeek: Bool
        var throughEnd = false
    }

    private enum By: String, CaseIterable { case week, none }

    let name = "funnel"
    let summary = "People who did the first step in the range and how many then did each later step in order, per week of the first step or overall, with conversion. Default: the last 28 days."
    let parameters = [
        ToolParameter("steps", ["type": "array", "items": AskStep.schema, "description": "2–4 events in order. Apply where and platform to each relevant step. React Native and Flutter alone do not identify the OS."], optional: false),
        MetricArguments.day("from", "First day"), MetricArguments.day("to", "Last day"),
        ToolParameter("windowDays", ToolParameter.integer("Days allowed from the first step to the last: 1–30, default 7.")),
        ToolParameter("through_end", ["type": "boolean", "description": "True when all steps must happen in the date range. Default false limits only entry; later steps may follow to + windowDays."]),
        ToolParameter("by", ToolParameter.string(values: By.allCases.map(\.rawValue)))
    ]
    let shapes: [ToolResultShape] = [.funnel]
    let doc = ToolDoc(
        arguments: "`project`, `steps` (2–4 event names or `{event, where, platform}`, including sender `$lib` equality and `$app_version` equality or `starts_with`), `from`, `to` (entry dates, default last 28 days), `windowDays` (1–30, default 7), `through_end` (cap all steps at `to`), `by` (`week` or `none`)",
        result: "People who did the first step in the range and how many then did each later step in order within `windowDays`, per week of the first step, with step denominators, observed conversion and whether observation is complete."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let steps = try read.steps("steps")
        guard (2...4).contains(steps.count) else { throw ToolInvalid(detail: "\"steps\" takes 2 to 4 event names, in order.") }
        let by = try read.choice("by", By.self, default: .week)
        let range = try read.range()
        let cap = read.values["through_end"]
        guard !read.has("through_end") || cap == .bool(true) || cap == .bool(false) else {
            throw ToolInvalid(detail: "through_end must be a boolean.")
        }
        return Arguments(steps: steps, range: range, windowDays: try read.int("windowDays", in: 1...30, default: 7),
                         byWeek: by == .week, throughEnd: cap == .bool(true))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        String(localized: "\(arguments.steps[0].event) 到 \(arguments.steps[arguments.steps.count - 1].event) 的转化", bundle: .module)
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askFunnel(arguments.steps, range: arguments.range, windowDays: arguments.windowDays, byWeek: arguments.byWeek,
                                     throughEnd: arguments.throughEnd, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.funnel(arguments.steps, range: arguments.range, windowDays: arguments.windowDays, byWeek: arguments.byWeek,
                         throughEnd: arguments.throughEnd, project: project)
    }
}

struct TrafficSourcesTool: PostHogTool {
    struct Arguments: Equatable, Sendable {
        var range: AskRange
        var breakdown: AskTrafficBreakdown
    }

    let name = "traffic_sources"
    let summary = "Web visitors and sessions by the source of each session's first page view (up to 15 rows). PostHog web page views only. Default: the last 7 days."
    let parameters = [
        MetricArguments.day("from", "First day"), MetricArguments.day("to", "Last day"),
        ToolParameter("breakdown", ToolParameter.string(values: AskTrafficBreakdown.allCases.map(\.rawValue)), optional: false)
    ]
    let shapes: [ToolResultShape] = [.split]
    let doc = ToolDoc(
        arguments: "`project`, `from`, `to` (default the last 7 days), `breakdown` (`referring_domain`, `utm_source`, `country`)",
        result: "Web visitors and sessions by the source of each session's first page view (≤ 15 rows); PostHog web page views only."
    )

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let range = try read.range()
        return Arguments(range: range, breakdown: try read.choice("breakdown", AskTrafficBreakdown.self, default: .referringDomain))
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        switch arguments.breakdown {
        case .referringDomain: String(localized: "访客从哪些网站来", bundle: .module)
        case .utmSource: String(localized: "访客的 UTM 来源", bundle: .module)
        case .country: String(localized: "访客来自哪些国家", bundle: .module)
        }
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        try await provider.askTraffic(arguments.range, breakdown: arguments.breakdown, project: project, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        try world.traffic(arguments.range, breakdown: arguments.breakdown, project: project)
    }
}

/// What `metric_daily` and `metric_window` both take: a metric (with its event), a breakdown and a platform.
struct MetricArguments {
    var measure: AskMeasure
    var breakdown: AskBreakdown
    var platform: String?

    private enum Count: String, CaseIterable { case people, times }

    init(_ read: ToolArguments, daily: Bool) throws(ToolInvalid) {
        if read.values["metric"]?.text == "app_version" {
            throw ToolInvalid(detail: "Use breakdown=app_version with the requested metric (active_users for usage, event for a specific action). Keep the platform.")
        }
        let metric = try read.choice("metric", AskMetric.self, default: nil)
        measure = AskMeasure(metric)
        if metric == .event {
            guard let event = try read.text("event") else { throw ToolInvalid(detail: "metric \"event\" needs \"event\", the event's name.") }
            measure.event = event
            measure.people = try read.choice("count", Count.self, default: .people) == .people
        }
        let property = try read.text("property")
        breakdown = try read.choice("breakdown", AskBreakdown.self, default: property == nil ? AskBreakdown.none : .property)
        if breakdown == .product, daily || !metric.isRevenue {
            throw ToolInvalid(detail: "breakdown \"product\" is for revenue and orders in metric_window.")
        }
        let filters = try read.filters()
        if metric != .event && metric != .newUsers, !filters.isEmpty || breakdown == .property {
            throw ToolInvalid(detail: "\"where\" and breakdown \"property\" need event or event-defined new_users.")
        }
        if (breakdown == .property) != (property != nil) {
            throw ToolInvalid(detail: "breakdown \"property\" goes with \"property\", the event property to split by.")
        }
        measure.filters = filters
        measure.property = property
        measure.groups = try AskGroup.read(read, breakdown: breakdown)
        if read.has("groups_only") {
            guard case .bool(let only) = read.values["groups_only"], !only || !measure.groups.isEmpty else {
                throw ToolInvalid(detail: "groups_only is boolean; true requires named groups.")
            }
            measure.groupsOnly = only
        }
        if !daily {
            measure.order = try read.choice("order_by", AskWindowOrder.self, default: .current)
            if measure.order != .current && breakdown == .none {
                throw ToolInvalid(detail: "order_by requires a breakdown.")
            }
            if (measure.order == .events || measure.order == .perPerson) && !measure.includesEventCounts {
                throw ToolInvalid(detail: "Use metric event with count people to rank by sends or sends per person.")
            }
        }
        let sender = try read.text("platform")
        if measure.comparesSharedAndNativeSDKs {
            guard let sender, read.values["platform"]?.text != nil else { throw ToolInvalid(detail: AskGroup.scope) }
            // This opt-in applies only to mixed version groups. Keep project values such as "all" literal.
            platform = sender == "app:all" ? nil : sender
        } else {
            platform = sender
        }
    }

    static let measure = [
        ToolParameter(
            "metric",
            ToolParameter.string(
                "pageviews: visits, the overview card's visits number (PostHog sessions, 30 idle minutes apart; a page or screen view sent without a session counts once). new_users: distinct people on the project's counting rule; for event-defined registrations, use new_users with where on the observed origin property. revenue and orders: the project's PostHog revenue event (counting.revenue); Stripe and RevenueCat have their own functions. Other payment events: metric \"event\".",
                values: AskMetric.allCases.map(\.rawValue)
            ),
            optional: false
        ),
        ToolParameter("event", ToolParameter.string("PostHog event name, for metric \"event\" only.")),
        ToolParameter("count", ToolParameter.string("For metric \"event\": people for users/accounts (default); times for event occurrences, including repeats.", values: Count.allCases.map(\.rawValue)))
    ]

    static let breakdowns = AskBreakdown.allCases.filter { $0 != .product }.map(\.rawValue)
    static let breakdownNote = "property: by the event property named in \"property\". A value an event does not carry is \"(none)\"."
    /// For metric `event`: which of its sends count, and the property breakdown `property` splits by.
    static let properties = [
        AskGroup.parameter, AskGroup.only,
        ToolParameter("where", AskFilter.parameter("For event or event-defined new_users: keep records matching these properties.")),
        ToolParameter("property", ToolParameter.string("For breakdown \"property\" with event or event-defined new_users: one of its properties with split true in event_properties."))
    ]
    static let platform = ToolParameter(
        "platform",
        ToolParameter.string("Filters senders: app:ios (includes iPadOS), app:android, app:mobile, web, id from counting.platforms or counting.watchedAlone, or a configured platform value. Omit for origin attribution. Inspect event_properties first and use where.")
    )

    static func day(_ name: String, _ what: String) -> ToolParameter {
        ToolParameter(name, ToolParameter.string("\(what), YYYY-MM-DD, inclusive. Ranges are at most \(AskSpan.maxDays) days; to is held at today."))
    }
}

/// How a metric's step is titled: "7 日新增，对比上 7 天", "Android 每天新增，按版本拆".
enum MetricTitle {
    /// What a metric counts, as a word that follows a time: "新增" in "7 日新增".
    static func noun(_ measure: AskMeasure) -> String {
        switch measure.metric {
        case .activeUsers: String(localized: "活跃", bundle: .module)
        case .newUsers: String(localized: "新增", bundle: .module)
        case .pageviews: String(localized: "访问", bundle: .module)
        case .revenue: String(localized: "收入", bundle: .module)
        case .orders: String(localized: "订单", bundle: .module)
        case .event:
            measure.people
                ? String(localized: "\(measure.event ?? "") 人数", bundle: .module)
                : String(localized: "\(measure.event ?? "") 次数", bundle: .module)
        }
    }

    static func label(_ window: AskWindow, range: AskRange, noun: String) -> String {
        switch window {
        case .today: String(localized: "今日\(noun)", bundle: .module)
        case .yesterday: String(localized: "昨天\(noun)", bundle: .module)
        case .last7, .last14, .last28, .last30: String(localized: "\(window.days!) 日\(noun)", bundle: .module)
        case .thisMonth: String(localized: "本月\(noun)", bundle: .module)
        case .lastMonth: String(localized: "上月\(noun)", bundle: .module)
        case .custom:
            if let from = range.from, let to = range.to {
                String(localized: "\(day(from))–\(day(to)) \(noun)", bundle: .module)
            } else {
                noun
            }
        }
    }

    /// "7 日新增，对比上 7 天".
    static func against(_ window: AskWindow, range: AskRange, _ label: String) -> String {
        switch window {
        case .today: return String(localized: "\(label)，对比昨天此时", bundle: .module)
        case .yesterday: return String(localized: "\(label)，对比前一天", bundle: .module)
        case .thisMonth: return String(localized: "\(label)，对比上月同期", bundle: .module)
        case .lastMonth: return String(localized: "\(label)，对比前一个月", bundle: .module)
        case .last7, .last14, .last28, .last30:
            return String(localized: "\(label)，对比上 \(window.days!) 天", bundle: .module)
        case .custom:
            guard let from = range.from, let to = range.to else { return label }
            return String(localized: "\(label)，对比上 \(from.days(through: to)) 天", bundle: .module)
        }
    }

    /// "7 日新增，按平台拆"; nil without a breakdown. The label leads, as in "7 日新增，对比上 7 天", so a label that
    /// starts with a number or a platform's name needs no space set before it.
    static func split(_ breakdown: AskBreakdown, _ label: String, property: String? = nil) -> String? {
        switch breakdown {
        case .none: nil
        case .property: String(localized: "\(label)，按 \(property ?? "") 拆", bundle: .module)
        case .platform: String(localized: "\(label)，按平台拆", bundle: .module)
        case .appVersion: String(localized: "\(label)，按版本拆", bundle: .module)
        case .country: String(localized: "\(label)，按国家拆", bundle: .module)
        case .product: String(localized: "\(label)，按产品拆", bundle: .module)
        }
    }

    /// "Android 每天新增": a metric on one platform.
    static func on(_ platform: String?, project: Project?, _ label: String) -> String {
        guard let platform else { return label }
        let name = project.map { AskOutput.platformName(platform, in: $0) } ?? platform
        return String(localized: "\(name) \(label)", bundle: .module)
    }

    /// "11/26", a day as the person writes it.
    static func day(_ day: AskDay) -> String {
        let utc = TimeZone(identifier: "UTC")!
        return Format.day(day.start(in: utc), in: utc)
    }
}
