import Foundation

/// Everything one refresh learned about one project. A metric is missing when no connected source provides it, or
/// when nothing on screen asked for it.
public struct ProjectSnapshot: Hashable, Sendable {
    public var projectId: UUID
    public var fetchedAt: Date
    /// Start of "today" in the project's time zone when this was fetched; deltas never cross it.
    public var dayStart: Date
    public var values: [Metric: Double]
    /// What each number is set against (`Metric.reference`): the total before today, the same count yesterday up to
    /// this time of day, or the window before this one.
    public var previous: [Metric: Double]
    /// People active on each of the last 14 days, oldest first; the last is today so far.
    public var dailyActive: [Int]
    /// Hourly (today + rolling 24h) and 7-day UV/PV/New curves for the card's traffic module, project-wide and per surface.
    public var traffic: TrafficSnapshot?
    /// Everyone counted in the total, by platform, largest first.
    public var platforms: [PlatformCount]
    /// Each shown surface's active people, and each system's of a surface split by system, when the card may show a
    /// row per surface (`Project.surfaceRows`) or a number of one (`Metric.surface`). A surface nobody used has none.
    public var surfaces: [SurfaceNumbers]
    public var revenueSource: ConnectorID?
    var revenueCatHistory: RevenueCatHistory?
    /// When the hourly metrics (`Metric.isHourly`) were last read without a failure, and which ones were read then,
    /// so one with nothing to show (Google has no vitals for a small app) waits for the hour like the rest.
    public var hourlyReadAt: Date?
    public var hourlyRead: Set<Metric>
    public var failures: [SourceFailure]
    /// When each of the project's sources was last read without a failure (`RefreshCache.land`): the time its numbers
    /// stop at while it fails.
    public var readAt: [ConnectorID: Date]
    /// The counting and scope its numbers were read under (`MetricSettings.inEffect`). Numbers that follow them
    /// (`Metric.followsCounting`) are never carried to, or shown for, other settings. Nil in caches from before.
    public var countedAs: MetricSettings?
    /// Everyone counted up to the start of a day, so the total adds the days since instead of rescanning all history.
    public var userTally: UserTally?
    /// When App Store reviews were last read without a key (Apple's public feed), which happens once an hour.
    public var publicReviewsReadAt: Date?

    public init(
        projectId: UUID,
        fetchedAt: Date,
        dayStart: Date,
        values: [Metric: Double] = [:],
        previous: [Metric: Double] = [:],
        dailyActive: [Int] = [],
        traffic: TrafficSnapshot? = nil,
        platforms: [PlatformCount] = [],
        surfaces: [SurfaceNumbers] = [],
        revenueSource: ConnectorID? = nil,
        hourlyReadAt: Date? = nil,
        hourlyRead: Set<Metric>? = nil,
        failures: [SourceFailure] = [],
        readAt: [ConnectorID: Date] = [:],
        countedAs: MetricSettings? = nil,
        userTally: UserTally? = nil,
        publicReviewsReadAt: Date? = nil
    ) {
        self.projectId = projectId
        self.fetchedAt = fetchedAt
        self.dayStart = dayStart
        self.values = values
        self.previous = previous
        self.dailyActive = dailyActive
        self.traffic = traffic
        self.platforms = platforms
        self.surfaces = surfaces
        self.revenueSource = revenueSource
        self.hourlyReadAt = hourlyReadAt
        self.hourlyRead = hourlyRead ?? Set(values.keys.filter(\.isHourly))
        self.failures = failures
        self.readAt = readAt
        self.countedAs = countedAs
        self.userTally = userTally
        self.publicReviewsReadAt = publicReviewsReadAt
    }

    public subscript(metric: Metric) -> Double? {
        get { values[metric] }
        set { values[metric] = newValue }
    }

    /// The values that mean the same under `settings`: those that follow counting only when read under it.
    public func values(countedAs settings: MetricSettings) -> [Metric: Double] {
        countedAs == settings.inEffect ? values : values.filter { !$0.key.followsCounting }
    }

    public var newUsers: Int? { values[.newUsers].map { Int($0) } }
    public var revenue: Double? { values[.revenue] }
    public var orders: Int? { values[.orders].map { Int($0) } }
    public var online: Int? { values[.online].map { Int($0) } }
    public var reviewsToAnswer: Int? { values[.reviewsToAnswer].map { Int($0) } }

    /// The failure of a source `metric` is read from in `project`, when one failed: its number stops where it was.
    public func failure(of metric: Metric, in project: Project) -> SourceFailure? {
        let connectors = metric.connectors(in: project)
        return failures.first { connectors.contains($0.connector) }
    }

    /// Drop only the money and paid order counts when the selected account changes.
    public mutating func discardSales() {
        revenueCatHistory = nil
        hourlyRead.subtract(Metric.history)
        for metric in Metric.sales + Metric.history {
            values[metric] = nil
            previous[metric] = nil
        }
        revenueSource = nil
    }

    /// Fills what this refresh did not read from the previous snapshot: hourly metrics between their hourly reads,
    /// and, on the same day, anything a failed source could not refresh, so one broken source never blanks the card.
    public func fillingGaps(from previous: ProjectSnapshot?) -> ProjectSnapshot {
        guard let previous else { return self }
        var merged = self
        let sameDay = previous.dayStart == dayStart
        let sameDayFailure = sameDay && !failures.isEmpty
        // Numbers read under other counting or scope count something else: never carry them over.
        let sameCounting = previous.countedAs == countedAs
        // A dashboard chart that could not be run keeps the day's last number, without failing all of PostHog.
        for (metric, value) in previous.values where merged.values[metric] == nil && (metric.isHourly || sameDayFailure || (sameDay && metric.isChart)) && (sameCounting || !metric.followsCounting) {
            merged.values[metric] = value
            if sameDay, metric.isChart, merged.previous[metric] == nil { merged.previous[metric] = previous.previous[metric] }
        }
        // A split chart can finish while a card refresh is in flight. Keep the newer history, also on a failed read.
        if sameCounting, let history = previous.revenueCatHistory,
           (revenueCatHistory == nil || history.readAt > fetchedAt) {
            merged.revenueCatHistory = history
            for metric in Metric.history {
                merged[metric] = previous[metric]
                merged.previous[metric] = previous.previous[metric]
            }
        }
        // Each surface's month is hourly like the project's.
        if sameCounting {
            for index in merged.surfaces.indices where merged.surfaces[index].month == nil {
                merged.surfaces[index].month = previous.surfaces.first { $0.id == merged.surfaces[index].id && $0.system == merged.surfaces[index].system }?.month
            }
        }
        if hourlyReadAt == nil && sameCounting {
            merged.hourlyReadAt = previous.hourlyReadAt
            merged.hourlyRead = previous.hourlyRead
        }
        if userTally == nil && sameCounting { merged.userTally = previous.userTally }
        if publicReviewsReadAt == nil { merged.publicReviewsReadAt = previous.publicReviewsReadAt }
        if sameDayFailure && sameCounting {
            merged.previous = self.previous.merging(previous.previous) { mine, _ in mine }
            if dailyActive.isEmpty { merged.dailyActive = previous.dailyActive }
            if traffic == nil { merged.traffic = previous.traffic }
            if platforms.isEmpty { merged.platforms = previous.platforms }
            if surfaces.isEmpty { merged.surfaces = previous.surfaces }
        }
        if sameDayFailure { merged.revenueSource = revenueSource ?? previous.revenueSource }
        return merged
    }

    /// Whether a refresh at `now` should read the hourly metrics in `wanted` again.
    public func needsHourlyRead(_ wanted: Set<Metric>, at now: Date) -> Bool {
        let hourly = wanted.filter(\.isHourly)
        guard !hourly.isEmpty else { return false }
        guard let read = hourlyReadAt, now.timeIntervalSince(read) < Metric.hourlyInterval else { return true }
        return !hourly.isSubset(of: hourlyRead)
    }

    /// Whether a refresh at `now` should read the App Store's reviews without a key again: once an hour, as they
    /// cost a request per storefront and Apple's feed often answers nothing.
    public func needsPublicReviewsRead(at now: Date) -> Bool {
        guard let read = publicReviewsReadAt else { return true }
        return now.timeIntervalSince(read) >= Metric.hourlyInterval
    }
}

extension ProjectSnapshot: Codable {
    enum CodingKeys: String, CodingKey {
        case projectId, fetchedAt, dayStart, values, previous, dailyActive, traffic, platforms, surfaces, revenueSource, revenueCatHistory, hourlyReadAt, hourlyRead, failures, readAt, countedAs, userTally, publicReviewsReadAt
    }

    /// Values are stored by metric id. A cache from before metrics had ids reads as empty: the next refresh fills it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectId = try container.decode(UUID.self, forKey: .projectId)
        fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        dayStart = try container.decode(Date.self, forKey: .dayStart)
        values = Self.decodeMetrics(try container.decodeIfPresent([String: Double].self, forKey: .values))
        previous = Self.decodeMetrics(try container.decodeIfPresent([String: Double].self, forKey: .previous))
        dailyActive = try container.decodeIfPresent([Int].self, forKey: .dailyActive) ?? []
        traffic = (try? container.decodeIfPresent(TrafficSnapshot.self, forKey: .traffic)) ?? nil
        platforms = try container.decodeIfPresent([PlatformCount].self, forKey: .platforms) ?? []
        surfaces = (try? container.decodeIfPresent([SurfaceNumbers].self, forKey: .surfaces)) ?? []
        revenueSource = try container.decodeIfPresent(ConnectorID.self, forKey: .revenueSource)
        revenueCatHistory = try container.decodeIfPresent(RevenueCatHistory.self, forKey: .revenueCatHistory)
        hourlyReadAt = try container.decodeIfPresent(Date.self, forKey: .hourlyReadAt)
        // Caches from before it was recorded: the hourly numbers they hold were read.
        hourlyRead = try container.decodeIfPresent([String].self, forKey: .hourlyRead).map { Set($0.compactMap(Metric.init(id:))) }
            ?? Set(values.keys.filter(\.isHourly))
        failures = try container.decodeIfPresent([SourceFailure].self, forKey: .failures) ?? []
        readAt = Dictionary((try container.decodeIfPresent([String: Date].self, forKey: .readAt) ?? [:]).map { (ConnectorID(rawValue: $0.key), $0.value) }, uniquingKeysWith: max)
        countedAs = try container.decodeIfPresent(MetricSettings.self, forKey: .countedAs)
        userTally = (try? container.decodeIfPresent(UserTally.self, forKey: .userTally)) ?? nil
        publicReviewsReadAt = try container.decodeIfPresent(Date.self, forKey: .publicReviewsReadAt)
    }

    fileprivate static func decodeMetrics(_ stored: [String: Double]?) -> [Metric: Double] {
        Dictionary((stored ?? [:]).compactMap { key, value in Metric(id: key).map { ($0, value) } }, uniquingKeysWith: { first, _ in first })
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(projectId, forKey: .projectId)
        try container.encode(fetchedAt, forKey: .fetchedAt)
        try container.encode(dayStart, forKey: .dayStart)
        try container.encode(Dictionary(uniqueKeysWithValues: values.map { ($0.key.id, $0.value) }), forKey: .values)
        try container.encode(Dictionary(uniqueKeysWithValues: previous.map { ($0.key.id, $0.value) }), forKey: .previous)
        try container.encode(dailyActive, forKey: .dailyActive)
        try container.encodeIfPresent(traffic, forKey: .traffic)
        try container.encode(platforms, forKey: .platforms)
        if !surfaces.isEmpty { try container.encode(surfaces, forKey: .surfaces) }
        try container.encodeIfPresent(revenueSource, forKey: .revenueSource)
        try container.encodeIfPresent(revenueCatHistory, forKey: .revenueCatHistory)
        try container.encodeIfPresent(hourlyReadAt, forKey: .hourlyReadAt)
        try container.encode(hourlyRead.map(\.id).sorted(), forKey: .hourlyRead)
        try container.encode(failures, forKey: .failures)
        try container.encode(Dictionary(uniqueKeysWithValues: readAt.map { ($0.key.rawValue, $0.value) }), forKey: .readAt)
        try container.encodeIfPresent(countedAs, forKey: .countedAs)
        try container.encodeIfPresent(userTally, forKey: .userTally)
        try container.encodeIfPresent(publicReviewsReadAt, forKey: .publicReviewsReadAt)
    }
}

/// One shown surface's active people (`ProjectSnapshot.surfaces`), or one system's of a surface split by system.
public struct SurfaceNumbers: Codable, Hashable, Sendable {
    /// The surface's id (`ProjectSurface.id`).
    public var id: String
    /// "iOS" or "Android" for a system's people; empty for the surface's.
    public var system: String
    /// People active on each of the last 14 days, oldest first; the last is today so far.
    public var daily: [Int]
    /// People active over the last 7 days counting today.
    public var week: Int
    /// People active over the 7 days before those; nil in caches from before it was kept.
    public var weekBefore: Int?
    /// People active over the last 30 days counting today, read hourly; nil when not read.
    public var month: Int?
    /// The days as the surface's dashboard chart has them (`ProjectSurface.chart`), oldest first and today last; nil
    /// for a surface counted by Snuffle alone.
    public var board: [Int]?

    public init(id: String, system: String = "", daily: [Int], week: Int, weekBefore: Int? = nil, month: Int? = nil, board: [Int]? = nil) {
        self.id = id
        self.system = system
        self.daily = daily
        self.week = week
        self.weekBefore = weekBefore
        self.month = month
        self.board = board
    }

    /// The days a row draws: its dashboard chart's when it follows one.
    public var days: [Int] { board ?? daily }

    /// Somebody was counted on it in the last 14 days, by Snuffle or by its chart.
    public var isUsed: Bool { daily.contains { $0 > 0 } || board?.contains { $0 > 0 } == true }

    /// The number a row shows for `metric` (`CardLayout.perSurface`). A chart only has days, so a row following one
    /// shows its own 7 and 30 days.
    public func value(_ metric: Metric) -> Int? {
        switch metric {
        case .activeWeek: week
        case .activeMonth: month
        default: days.last
        }
    }
}

/// How many of the people counted use one platform. `name` is the platform as PostHog has it: a surface's id
/// (`ProjectSurface.id`), or the value of the project's own platform property.
public struct PlatformCount: Codable, Hashable, Sendable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }

    /// Platforms sorted largest first, with empty names folded into one "unknown".
    public static func sorted(_ counts: [String: Int]) -> [PlatformCount] {
        var merged: [String: Int] = [:]
        for (name, count) in counts where count > 0 {
            let key = name.isEmpty || name == "null" ? "" : name
            merged[key, default: 0] += count
        }
        return merged.map { PlatformCount(name: $0.key, count: $0.value) }.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }
}

/// Everyone a project counts who was seen before a day began (`before`, a day start in its time zone), by the
/// platform they were first seen on. Read once from the whole history, then moved forward a day at a time by the
/// people new that day.
public struct UserTally: Codable, Hashable, Sendable {
    public var byPlatform: [String: Int]
    public var before: Date

    public init(byPlatform: [String: Int], before: Date) {
        self.byPlatform = byPlatform
        self.before = before
    }

    public var people: Int { byPlatform.values.reduce(0, +) }

    /// Adds the people first seen since `before`, as of `day`.
    public func moved(adding counts: [String: Int], to day: Date) -> UserTally {
        UserTally(byPlatform: byPlatform.merging(counts, uniquingKeysWith: +), before: day)
    }

    enum CodingKeys: String, CodingKey { case byPlatform, before }

    /// Tallies from before platforms were counted are dropped, so the next refresh reads them again.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        byPlatform = try container.decode([String: Int].self, forKey: .byPlatform)
        before = try container.decode(Date.self, forKey: .before)
    }
}

public struct SourceFailure: Codable, Hashable, Sendable, LocalizedError {
    public var connector: ConnectorID
    public var message: String
    /// Nil in caches written before kinds were recorded.
    public var kind: FailureKind?

    public init(connector: ConnectorID, message: String, kind: FailureKind? = nil) {
        self.connector = connector
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }

    enum CodingKeys: String, CodingKey {
        case connector = "platform", message, kind
    }
}

/// Signed changes between comparable readings on the same project day.
public struct SnapshotChange: Codable, Hashable, Sendable {
    /// Signed differences for metrics that moved.
    public var deltas: [Metric: Double]
    /// How much each surface row's number (`CardLayout.perSurface`) changed, by surface id.
    public var surfaces: [String: Double]
    /// How much each surface's today UV / PV / New UV changed, by surface id, for the overview card's traffic animations.
    public var trafficSurfaces: [String: TrafficSurfaceDelta]

    public static let none = SnapshotChange(deltas: [:])

    public init(deltas: [Metric: Double], surfaces: [String: Double] = [:], trafficSurfaces: [String: TrafficSurfaceDelta] = [:]) {
        self.deltas = deltas
        self.surfaces = surfaces
        self.trafficSurfaces = trafficSurfaces
    }

    /// The differences among `metrics` (what a card or the strip shows), and of each surface row's `perSurface` number when
    /// the card shows rows, measured from `old` to `new`. Numbers counted another way than before are not compared.
    public init(from old: ProjectSnapshot?, to new: ProjectSnapshot, metrics: some Sequence<Metric>, perSurface: Metric? = nil) {
        guard let old, old.dayStart == new.dayStart else {
            self = .none
            return
        }
        let sameCounting = old.countedAs == new.countedAs
        var deltas: [Metric: Double] = [:]
        for metric in Set(metrics) where metric.rise != .ignore && (sameCounting || !metric.followsCounting) {
            guard let before = old[metric], let after = new[metric], abs(after - before) > 0.004 else { continue }
            deltas[metric] = after - before
        }
        var surfaces: [String: Double] = [:]
        if let perSurface, sameCounting {
            let previous = Self.rows(old, perSurface)
            for (id, after) in Self.rows(new, perSurface) {
                guard let before = previous[id], after != before else { continue }
                surfaces[id] = Double(after - before)
            }
        }
        var trafficSurfaces: [String: TrafficSurfaceDelta] = [:]
        if sameCounting, let oldTraffic = old.traffic, let newTraffic = new.traffic {
            for (id, after) in newTraffic.surfacesToday {
                guard let before = oldTraffic.surfacesToday[id] else { continue }
                let delta = TrafficSurfaceDelta(
                    uv: after.uv.total - before.uv.total,
                    pv: after.pv.total - before.pv.total,
                    newUsers: after.newUsers.total - before.newUsers.total
                )
                if !delta.isEmpty { trafficSurfaces[id] = delta }
            }
        }
        self.init(deltas: deltas, surfaces: surfaces, trafficSurfaces: trafficSurfaces)
    }

    /// A missing entry has no comparable mark. An empty change represents the quiet card's +0.
    public static func overview(for project: Project, from old: ProjectSnapshot?, to new: ProjectSnapshot) -> Self? {
        let trafficMetrics: [Metric] = project.posthog != nil && project.card.trend ? [.activeToday, .pageviews, .newUsers] : []
        let metrics = project.cardNumbers + MetricsInUse.board + Metric.sales + trafficMetrics
        let perSurface = project.surfaceRows.isEmpty ? nil : project.card.perSurface
        let change = Self(from: old, to: new, metrics: metrics, perSurface: perSurface)
        if change.isNews { return change }
        return nothing(from: old, to: new, metrics: metrics, perSurface: perSurface) ? Self.none : nil
    }

    /// The positive marks used for celebrations and the other tabs.
    public var increases: Self {
        Self(
            deltas: deltas.filter { $0.value > 0 },
            surfaces: surfaces.filter { $0.value > 0 },
            trafficSurfaces: trafficSurfaces.mapValues(\.increases).filter { !$0.value.isEmpty }
        )
    }

    private enum CodingKeys: CodingKey { case deltas, surfaces, trafficSurfaces }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deltas = ProjectSnapshot.decodeMetrics(try values.decode([String: Double].self, forKey: .deltas))
        surfaces = try values.decode([String: Double].self, forKey: .surfaces)
        trafficSurfaces = (try? values.decodeIfPresent([String: TrafficSurfaceDelta].self, forKey: .trafficSurfaces)) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Dictionary(uniqueKeysWithValues: deltas.map { ($0.key.id, $0.value) }), forKey: .deltas)
        try values.encode(surfaces, forKey: .surfaces)
        if !trafficSurfaces.isEmpty { try values.encode(trafficSurfaces, forKey: .trafficSurfaces) }
    }

    /// Each surface's own number for `metric`, by id; a system's people are part of their surface's.
    private static func rows(_ snapshot: ProjectSnapshot, _ metric: Metric) -> [String: Int] {
        Dictionary(snapshot.surfaces.filter(\.system.isEmpty).compactMap { row in row.value(metric).map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    public subscript(metric: Metric) -> Double? { deltas[metric] }

    /// Something good went up: worth the cat's glee.
    public var isUp: Bool { deltas.contains { $0.value > 0 && $0.key.rise == .celebrate } }
    public var hasSale: Bool { deltas.contains { $0.value > 0 && $0.key.isSale } }
    /// Anything to mark, including a new review to answer.
    public var isNews: Bool { !deltas.isEmpty || !surfaces.isEmpty || !trafficSurfaces.isEmpty }

    /// Adds another project's deltas, for the strip; surface rows belong to their own card and are not added.
    public mutating func add(_ other: SnapshotChange) {
        deltas.merge(other.deltas, uniquingKeysWith: +)
    }

    /// Whether `new` read every one of `metrics` just as `old` held it, with no source failing: a refresh that found
    /// nothing. Never after the first read or across midnight, when every number is new. People online come and go,
    /// so they do not count.
    public static func nothing(from old: ProjectSnapshot?, to new: ProjectSnapshot, metrics: some Sequence<Metric>, perSurface: Metric? = nil) -> Bool {
        guard let old, old.dayStart == new.dayStart, new.failures.isEmpty else { return false }
        if let perSurface, rows(old, perSurface) != rows(new, perSurface) { return false }
        return Set(metrics).allSatisfy { metric in
            switch (old[metric], new[metric]) {
            case (nil, nil): true
            case let (before?, after?): metric == .online || abs(after - before) <= 0.004
            default: false
            }
        }
    }
}
