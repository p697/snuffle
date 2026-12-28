import Foundation

/// Which traffic series the overview card's curve module is displaying.
public enum TrafficMetric: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case uv
    case pv
    case newUsers = "new"

    public var id: String { rawValue }

    /// The matching card metric for today's count, used for refresh marks and fallbacks.
    public var todayMetric: Metric {
        switch self {
        case .uv: .activeToday
        case .pv: .pageviews
        case .newUsers: .newUsers
        }
    }
}

/// Time window selectable directly on an overview project card.
public enum TrafficRange: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case today
    case last24Hours = "24h"
    case week = "7d"
    case month = "30d"

    public var id: String { rawValue }

    /// Whether selecting this range requires Pro (like 30-day history on the project page).
    public var requiresPro: Bool { self == .month }
}

/// One scope's (project total or a single surface's) time series for one metric and range.
public struct TrafficSeries: Codable, Hashable, Sendable {
    /// Exact window total (deduplicated for UV; summed for PV, visits by the hour or day they began; deduplicated/first-seen
    /// for new users).
    public var total: Int
    /// Comparable previous-period total, when available (yesterday same time, yesterday full day, prior 7 days, prior 30 days).
    public var previousTotal: Int?
    /// Chronological bucket values, oldest first.
    public var points: [Int]
    /// Comparable previous-period bucket values for the dashed reference curve (e.g. yesterday's 24 hours, prior 7 days).
    public var previousPoints: [Int]

    public init(total: Int = 0, previousTotal: Int? = nil, points: [Int] = [], previousPoints: [Int] = []) {
        self.total = total
        self.previousTotal = previousTotal
        self.points = points
        self.previousPoints = previousPoints
    }

    public static let empty = TrafficSeries()

    /// Compresses `points` into `target` crisp vertical bars for a surface row's compact bar chart,
    /// preserving the rightmost bucket as the live bar.
    public func barBuckets(count target: Int) -> [Int] {
        guard target > 0, !points.isEmpty else { return [] }
        guard points.count > target else { return points }
        let step = Double(points.count) / Double(target)
        return (0..<target).map { index in
            let start = Int((Double(index) * step).rounded(.down))
            let end = max(start + 1, min(points.count, Int((Double(index + 1) * step).rounded(.down))))
            let slice = points[start..<end]
            let sum = slice.reduce(0, +)
            return Int((Double(sum) / Double(slice.count)).rounded())
        }
    }
}

/// UV, PV and New UV together for one scope (project total or one surface) and one window.
public struct TrafficBundle: Codable, Hashable, Sendable {
    public var uv: TrafficSeries
    public var pv: TrafficSeries
    public var newUsers: TrafficSeries

    public init(uv: TrafficSeries = .empty, pv: TrafficSeries = .empty, newUsers: TrafficSeries = .empty) {
        self.uv = uv
        self.pv = pv
        self.newUsers = newUsers
    }

    public static let empty = TrafficBundle()

    /// Visits per person in this window (visits over UV, both exact for the window): how often people came, whatever
    /// their number. Nil without people or visits.
    public var visitsPerPerson: Double? {
        guard uv.total > 0, pv.total > 0 else { return nil }
        return Double(pv.total) / Double(uv.total)
    }

    public subscript(_ metric: TrafficMetric) -> TrafficSeries {
        get {
            switch metric {
            case .uv: uv
            case .pv: pv
            case .newUsers: newUsers
            }
        }
        set {
            switch metric {
            case .uv: uv = newValue
            case .pv: pv = newValue
            case .newUsers: newUsers = newValue
            }
        }
    }
}

/// Hourly (today + rolling 24h) and 7-day traffic curves read with each refresh, for the project total and each shown
/// surface (including surfaces watched alone).
public struct TrafficSnapshot: Codable, Hashable, Sendable {
    /// Start of the current hour in the project's clock when this snapshot was read.
    public var hourStart: Date
    /// Elapsed hours of today including the current partial hour (1...24).
    public var hoursToday: Int
    /// Project-wide bundles (users' surfaces only, following the project's counting).
    public var today: TrafficBundle
    public var last24Hours: TrafficBundle
    /// Missing in snapshots saved before the folded range switch.
    public var rollingDay: RollingDay?
    public var week: TrafficBundle
    /// Per-surface bundles keyed by `ProjectSurface.id`.
    public var surfacesToday: [String: TrafficBundle]
    public var surfaces24Hours: [String: TrafficBundle]
    public var surfacesWeek: [String: TrafficBundle]
    /// False when sign-ups belong to no shown surface (sent from a server), so a surface's 新增 is unknown rather than 0.
    /// Nil in caches written before this was read.
    public var newUsersBySurface: Bool?

    /// Whether a surface's new users can be shown.
    public var showsSurfaceNewUsers: Bool { newUsersBySurface ?? true }

    /// Whether visits reach the project (or one surface): false when its last 14 days had people but neither a session
    /// nor a page view, as for a product that sends its events from a server. Its visits are then unknown rather
    /// than 0. Days never read prove nothing, so they count as tracked.
    public func tracksPageviews(surfaceId: String? = nil) -> Bool {
        let fortnight = bundle(for: .week, surfaceId: surfaceId)
        let views = fortnight.pv.previousPoints + fortnight.pv.points
        guard !views.isEmpty else { return true }
        return views.contains { $0 > 0 } || !(fortnight.uv.previousPoints + fortnight.uv.points).contains { $0 > 0 }
    }

    public init(
        hourStart: Date,
        hoursToday: Int,
        today: TrafficBundle = .empty,
        last24Hours: TrafficBundle = .empty,
        rollingDay: RollingDay? = nil,
        week: TrafficBundle = .empty,
        surfacesToday: [String: TrafficBundle] = [:],
        surfaces24Hours: [String: TrafficBundle] = [:],
        surfacesWeek: [String: TrafficBundle] = [:],
        newUsersBySurface: Bool? = nil
    ) {
        self.hourStart = hourStart
        self.hoursToday = max(1, min(24, hoursToday))
        self.today = today
        self.last24Hours = last24Hours
        self.rollingDay = rollingDay
        self.week = week
        self.surfacesToday = surfacesToday
        self.surfaces24Hours = surfaces24Hours
        self.surfacesWeek = surfacesWeek
        self.newUsersBySurface = newUsersBySurface
    }

    /// Bundle for `range` (except `.month`, which lives in `TrafficMonth`) and optional `surfaceId`.
    public func bundle(for range: TrafficRange, surfaceId: String? = nil) -> TrafficBundle {
        switch range {
        case .today:
            return surfaceId.flatMap { surfacesToday[$0] } ?? (surfaceId == nil ? today : .empty)
        case .last24Hours:
            return surfaceId.flatMap { surfaces24Hours[$0] } ?? (surfaceId == nil ? last24Hours : .empty)
        case .week:
            return surfaceId.flatMap { surfacesWeek[$0] } ?? (surfaceId == nil ? week : .empty)
        case .month:
            return .empty
        }
    }
}

/// On-demand 30-day traffic curve for a project (project total + per surface), cached hourly on the device so home
/// refreshes never scan 30 days eagerly.
public struct TrafficMonth: Codable, Hashable, Sendable {
    public var readAt: Date
    public var countedAs: MetricSettings?
    public var total: TrafficBundle
    public var surfaces: [String: TrafficBundle]

    public init(readAt: Date, countedAs: MetricSettings?, total: TrafficBundle = .empty, surfaces: [String: TrafficBundle] = [:]) {
        self.readAt = readAt
        self.countedAs = countedAs
        self.total = total
        self.surfaces = surfaces
    }

    public func isFresh(for settings: MetricSettings, at now: Date) -> Bool {
        countedAs == settings.inEffect && now.timeIntervalSince(readAt) < Metric.hourlyInterval
    }

    public func bundle(surfaceId: String? = nil) -> TrafficBundle {
        surfaceId.flatMap { surfaces[$0] } ?? (surfaceId == nil ? total : .empty)
    }
}

/// Signed per-surface traffic changes (UV, PV, New UV) from one refresh to the next on the same project day.
public struct TrafficSurfaceDelta: Codable, Hashable, Sendable {
    public var uv: Int
    public var pv: Int
    public var newUsers: Int

    public init(uv: Int = 0, pv: Int = 0, newUsers: Int = 0) {
        self.uv = uv
        self.pv = pv
        self.newUsers = newUsers
    }

    public subscript(_ metric: TrafficMetric) -> Int {
        switch metric {
        case .uv: uv
        case .pv: pv
        case .newUsers: newUsers
        }
    }

    public var isEmpty: Bool { uv == 0 && pv == 0 && newUsers == 0 }

    public var increases: TrafficSurfaceDelta {
        TrafficSurfaceDelta(uv: max(0, uv), pv: max(0, pv), newUsers: max(0, newUsers))
    }
}

extension ProjectSnapshot {
    /// Synthesizes a minimal `TrafficSnapshot` from legacy snapshot fields when a cached snapshot predates hourly
    /// traffic reads, so upgraded installs show their numbers before their first refresh. It has no hours: a curve of
    /// one point would draw today's total at midnight.
    /// Compatibility for caches written before the curve shipped (December 2026): remove once that release is a few
    /// versions behind, since every refresh since writes `traffic`.
    public var fallbackTraffic: TrafficSnapshot? {
        if let traffic { return traffic }
        guard values[.activeToday] != nil || values[.pageviews] != nil || values[.newUsers] != nil || !dailyActive.isEmpty else {
            return nil
        }
        let uvToday = Int((values[.activeToday] ?? 0).rounded())
        let uvPrev = previous[.activeToday].map { Int($0.rounded()) }
        let pvToday = Int((values[.pageviews] ?? 0).rounded())
        let newToday = Int((values[.newUsers] ?? 0).rounded())
        let newPrev = previous[.newUsers].map { Int($0.rounded()) }
        let weekUV = Int((values[.activeWeek] ?? 0).rounded())
        let weekUVPrev = previous[.activeWeek].map { Int($0.rounded()) }
        let weekNew = Int((values[.newWeek] ?? 0).rounded())
        let weekNewPrev = previous[.newWeek].map { Int($0.rounded()) }
        let last7 = Array(dailyActive.suffix(7))
        let prev7 = dailyActive.count >= 14 ? Array(dailyActive.prefix(7)) : []
        let elapsed = max(1, min(24, Int((fetchedAt.timeIntervalSince(dayStart) / 3600).rounded(.down)) + 1))
        let hourStart = dayStart.addingTimeInterval(Double(elapsed - 1) * 3600)
        var surfToday: [String: TrafficBundle] = [:]
        var surfWeek: [String: TrafficBundle] = [:]
        for row in surfaces where row.system.isEmpty {
            let todayVal = row.days.last ?? 0
            let last7Surf = Array(row.days.suffix(7))
            let prev7Surf = row.days.count >= 14 ? Array(row.days.prefix(7)) : []
            surfToday[row.id] = TrafficBundle(uv: TrafficSeries(total: todayVal))
            surfWeek[row.id] = TrafficBundle(uv: TrafficSeries(total: row.week, previousTotal: row.weekBefore, points: last7Surf, previousPoints: prev7Surf))
        }
        return TrafficSnapshot(
            hourStart: hourStart,
            hoursToday: elapsed,
            today: TrafficBundle(
                uv: TrafficSeries(total: uvToday, previousTotal: uvPrev, points: []),
                pv: TrafficSeries(total: pvToday, points: []),
                newUsers: TrafficSeries(total: newToday, previousTotal: newPrev, points: [])
            ),
            last24Hours: TrafficBundle(
                uv: TrafficSeries(total: uvToday, points: []),
                pv: TrafficSeries(total: pvToday, points: []),
                newUsers: TrafficSeries(total: newToday, points: [])
            ),
            week: TrafficBundle(
                uv: TrafficSeries(total: weekUV, previousTotal: weekUVPrev, points: last7, previousPoints: prev7),
                pv: TrafficSeries(total: pvToday, points: []),
                newUsers: TrafficSeries(total: weekNew, previousTotal: weekNewPrev, points: [])
            ),
            surfacesToday: surfToday,
            surfaces24Hours: surfToday,
            surfacesWeek: surfWeek
        )
    }
}
