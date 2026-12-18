import Foundation

/// HogQL queries and parsers for the overview card's traffic curves (UV, visits and New UV across today, rolling 24h,
/// 7 days and on-demand 30 days, both project-wide and per shown surface).
public enum PostHogTraffic {
    static let pageviewCondition = "event IN ('$pageview', '$screen')"

    /// When the event's PostHog session began, read from its UUIDv7 id; NULL without such an id. The web and mobile
    /// SDKs start a session after 30 idle minutes and stamp it on every event, whatever the product logs itself.
    /// Whole seconds as a DateTime: HogQL refuses to mix the id's DateTime64(3) with `timestamp` in `ifNull`/`toDate`.
    static let visitStart = "if(match($session_id, '(?i)^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}$'), fromUnixTimestamp(toInt(toUnixTimestamp(UUIDv7ToDateTime(toUUID($session_id))))), NULL)"

    /// What a visit is keyed by: the session, or a page or screen view sent without one (each its own visit). Counting
    /// visits rather than `$pageview`/`$screen` rows keeps the number to how often people come, even for a product
    /// that reports each screen once a day to save events.
    static let visitKey = "if(isNotNull(\(visitStart)), $session_id, if(\(pageviewCondition), toString(uuid), NULL))"

    /// When a visit happened: its session's start, so a visit counts once, in the hour and day it began, and windows
    /// add up; a view without a session at its own time.
    static let visitTime = "ifNull(\(visitStart), timestamp)"

    /// Visits that began where `condition` (over `visitTime`) holds.
    static func visits(beganWhere condition: (String) -> String) -> String {
        "uniqExactIf(\(visitKey), \(condition(visitTime)))"
    }

    /// Hour bucket index of `column` relative to `clock.yesterdayStart`: `0..<24` for yesterday, `24..<(24 + hoursToday)`
    /// for today.
    static func hourBucket(clock: ProjectClock, of column: String = "timestamp") -> String {
        let yStart = PostHogQueries.seconds(clock.yesterdayStart)
        let tStart = PostHogQueries.seconds(clock.todayStart)
        return "if(\(column) < fromUnixTimestamp(\(tStart)), intDiv(toUnixTimestamp(\(column)) - \(yStart), 3600), 24 + intDiv(toUnixTimestamp(\(column)) - \(tStart), 3600))"
    }

    /// `s` must come first in the SELECT: HogQL resolves an alias only after it is defined, and `g` refers to `s`.
    static func surfaceAndGroup(_ scope: PeopleScope) -> (surface: String, group: String)? {
        guard let surface = scope.surface else { return nil }
        let group = scope.users.isEmpty
            ? "'a'"
            : "if(s IN (\(scope.users.map(PostHogQueries.literal).joined(separator: ", "))), 'u', 'a')"
        return (surface, group)
    }

    static func uvExpression(_ scope: PeopleScope) -> String {
        scope.activity.map { "uniqExactIf(\(scope.unit), \($0))" } ?? "uniqExact(\(scope.unit))"
    }

    /// People counted by `uvExpression` among the events that also meet `condition`.
    static func uvExpression(_ scope: PeopleScope, where condition: String) -> String {
        "uniqExactIf(\(scope.unit), \([scope.activity, condition].compactMap { $0 }.joined(separator: " AND ")))"
    }

    /// Days the on-demand month curve reads: its 30 and the 30 before, for the change and the dashed curve. Only that
    /// read scans them (when 30 天 is chosen, cached hourly), never a refresh.
    static let monthLength = 30
    static let monthReadDays = 2 * monthLength

    // MARK: Queries

    /// Hourly UV and visits from `yesterdayStart` to now (a 24–48 hour scan). `GROUP BY ROLLUP(h, g, s)` gives the
    /// users' total (`g = 'u', s = ''`) and each shown surface (including those watched alone) for every hour in one
    /// scan. A visit counts in the hour it began, through its event in that hour.
    public static func hourly(_ scope: PeopleScope, clock: ProjectClock, bySurface: Bool) -> String {
        let bucket = hourBucket(clock: clock)
        let metrics = "\(uvExpression(scope)), \(visits { "\(hourBucket(clock: clock, of: $0)) = \(bucket)" })"
        let start = PostHogQueries.at(clock.yesterdayStart)
        if bySurface, let sg = surfaceAndGroup(scope) {
            return "SELECT \(bucket) AS h, \(sg.surface) AS s, \(sg.group) AS g, \(metrics) FROM events WHERE timestamp >= \(start)"
                + "\(PostHogQueries.and(scope.shown)) GROUP BY ROLLUP(h, g, s)\(PostHogQueries.manyRows)"
        }
        return "SELECT \(bucket) AS h, '' AS s, 'u' AS g, \(metrics) FROM events WHERE timestamp >= \(start)"
            + "\(PostHogQueries.and(scope.filter)) GROUP BY h\(PostHogQueries.manyRows)"
    }

    /// Daily UV and visits over the last 30 days and the 30 before for the on-demand month curve, total and per shown
    /// surface. A visit counts on the day it began.
    public static func monthDays(_ scope: PeopleScope, clock: ProjectClock, bySurface: Bool) -> String {
        let day = PostHogQueries.day("timestamp", clock: clock)
        let metrics = "\(uvExpression(scope)), \(visits { "\(PostHogQueries.day($0, clock: clock)) = \(day)" })"
        let start = PostHogQueries.at(clock.historyStart(days: monthReadDays))
        if bySurface, let sg = surfaceAndGroup(scope) {
            return "SELECT \(day) AS d, \(sg.surface) AS s, \(sg.group) AS g, \(metrics) FROM events WHERE timestamp >= \(start)"
                + "\(PostHogQueries.and(scope.shown)) GROUP BY ROLLUP(d, g, s)\(PostHogQueries.manyRows)"
        }
        return "SELECT \(day) AS d, '' AS s, 'u' AS g, \(metrics) FROM events WHERE timestamp >= \(start)"
            + "\(PostHogQueries.and(scope.filter)) GROUP BY d\(PostHogQueries.manyRows)"
    }

    /// Exact deduplicated UV of the last 30 days and of the 30 before, for the project total and each shown surface, in
    /// one scan.
    public static func monthTotals(_ scope: PeopleScope, clock: ProjectClock, bySurface: Bool) -> String {
        let split = PostHogQueries.at(clock.historyStart(days: monthLength))
        let start = PostHogQueries.at(clock.historyStart(days: monthReadDays))
        let metrics = "\(uvExpression(scope, where: "timestamp >= \(split)")), \(uvExpression(scope, where: "timestamp < \(split)"))"
        if bySurface, let sg = surfaceAndGroup(scope) {
            return "SELECT \(sg.surface) AS s, \(sg.group) AS g, \(metrics) FROM events WHERE timestamp >= \(start)"
                + "\(PostHogQueries.and(scope.shown)) GROUP BY ROLLUP(g, s)\(PostHogQueries.manyRows)"
        }
        return "SELECT '' AS s, 'u' AS g, \(metrics) FROM events WHERE timestamp >= \(start)\(PostHogQueries.and(scope.filter))"
    }

    /// Sign-ups (event-based new users) by day over the last `days` days and by hour since yesterday (`h` is -1 before),
    /// for each surface: a scan of the sign-up event alone. Like `PostHogQueries.counts`, it is not limited to the shown
    /// surfaces, since sign-ups are often sent from a server, which belongs to no surface the card shows.
    public static func signUps(event: String, surface: String?, clock: ProjectClock, days: Int) -> String {
        let day = PostHogQueries.day("timestamp", clock: clock)
        let hour = "if(timestamp >= \(PostHogQueries.at(clock.yesterdayStart)), \(hourBucket(clock: clock)), -1)"
        return "SELECT \(day) AS d, \(hour) AS h, \(surface ?? "''") AS s, uniqExact(person_id) FROM events "
            + "WHERE event = \(PostHogQueries.literal(event)) AND timestamp >= \(PostHogQueries.at(clock.historyStart(days: days))) "
            + "GROUP BY d, h, s\(PostHogQueries.manyRows)"
    }

    /// Daily first-seen new users over the last 30 days and the 30 before, by surface/platform, when
    /// `newUsers == .firstSeen`.
    public static func monthFirstSeen(_ scope: PeopleScope, clock: ProjectClock) -> String {
        let start = clock.historyStart(days: monthReadDays)
        return "SELECT \(PostHogQueries.day("first", clock: clock)) AS d, p, count() "
            + "FROM \(PostHogQueries.firstUse(scope, from: start)) WHERE first >= \(PostHogQueries.at(start)) GROUP BY d, p\(PostHogQueries.manyRows)"
    }

    // MARK: Parsing

    public struct HourlySlice: Equatable, Sendable {
        /// 24 hourly buckets of yesterday (`0..<24`), followed by `hoursToday` buckets of today.
        public var uv: [Int]
        public var pv: [Int]

        public init(slots: Int) {
            uv = Array(repeating: 0, count: slots)
            pv = Array(repeating: 0, count: slots)
        }
    }

    public struct HourlyResult: Equatable, Sendable {
        public var total: HourlySlice
        public var surfaces: [String: HourlySlice]
    }

    /// Parses rows from `hourly(_:clock:bySurface:)`.
    public static func parseHourly(_ rows: [[JSONValue]], hoursToday: Int) -> HourlyResult {
        let slots = 24 + max(1, min(24, hoursToday))
        var total = HourlySlice(slots: slots)
        var surfaces: [String: HourlySlice] = [:]
        for row in rows where row.count >= 5 {
            guard let h = row[0].int, h >= 0, h < slots else { continue }
            let surface = row[1].string ?? ""
            let uv = row[3].int ?? 0
            let pv = row[4].int ?? 0
            if surface.isEmpty {
                guard row[2].string == "u" else { continue }
                total.uv[h] = uv
                total.pv[h] = pv
            } else if surface != PostHogQueries.unclaimed {
                var slice = surfaces[surface] ?? HourlySlice(slots: slots)
                slice.uv[h] = uv
                slice.pv[h] = pv
                surfaces[surface] = slice
            }
        }
        return HourlyResult(total: total, surfaces: surfaces)
    }

    /// New users by day (oldest first) and by hour (yesterday's 24, then today's), in total and by surface.
    public struct NewUsers: Equatable, Sendable {
        public var daily: [Int]
        public var dailyBySurface: [String: [Int]] = [:]
        public var hourly: [Int] = []
        public var hourlyBySurface: [String: [Int]] = [:]
    }

    /// Parses `signUps`: every sign-up counts in the total; those of a surface count in its own too.
    public static func parseSignUps(_ rows: [[JSONValue]], clock: ProjectClock, days: Int) -> NewUsers {
        let index = dayIndex(clock: clock, days: days)
        let slots = 24 + max(1, min(24, clock.hoursSoFar))
        var result = NewUsers(daily: Array(repeating: 0, count: days), hourly: Array(repeating: 0, count: slots))
        for row in rows where row.count >= 4 {
            guard let day = row[0].string?.prefix(10), let at = index[String(day)] else { continue }
            let hour = row[1].int ?? -1
            let surface = row[2].string ?? ""
            let count = row[3].int ?? 0
            let named = !surface.isEmpty && surface != PostHogQueries.unclaimed
            result.daily[at] += count
            if named { result.dailyBySurface[surface, default: Array(repeating: 0, count: days)][at] += count }
            guard hour >= 0, hour < slots else { continue }
            result.hourly[hour] += count
            if named { result.hourlyBySurface[surface, default: Array(repeating: 0, count: slots)][hour] += count }
        }
        return result
    }

    /// Parses `monthFirstSeen` (`d, p, count`) into new users by day.
    public static func parseFirstSeenDays(_ rows: [[JSONValue]], clock: ProjectClock, days: Int) -> NewUsers {
        let index = dayIndex(clock: clock, days: days)
        var result = NewUsers(daily: Array(repeating: 0, count: days))
        for row in rows where row.count >= 3 {
            guard let day = row[0].string?.prefix(10), let at = index[String(day)] else { continue }
            let platform = row[1].string ?? ""
            let count = row[2].int ?? 0
            result.daily[at] += count
            if !platform.isEmpty && platform != PostHogQueries.unclaimed {
                result.dailyBySurface[platform, default: Array(repeating: 0, count: days)][at] += count
            }
        }
        return result
    }

    static func dayIndex(clock: ProjectClock, days: Int) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: clock.dayStarts(days: days).enumerated().map { (clock.dayKey($0.element), $0.offset) })
    }

    /// Extracts rolling 24h series from a `24 + hoursToday` hourly array (ending at the current hour).
    public static func rolling24(_ hourly: [Int], hoursToday: Int) -> [Int] {
        let clamped = max(1, min(24, hoursToday))
        let end = min(hourly.count, 24 + clamped)
        let start = max(0, end - 24)
        let slice = Array(hourly[start..<end])
        return slice.count < 24 ? Array(repeating: 0, count: 24 - slice.count) + slice : slice
    }

    /// Parses `monthDays` and `monthTotals`, with new users by day over the same 60 days, into a `TrafficMonth`: the
    /// last 30 days are the curve, the 30 before its change and dashed curve. `compares` is false when the counting
    /// starts inside those 30 days before, so a part of a month is not set against a whole one.
    public static func parseMonth(dayRows: [[JSONValue]], totalRows: [[JSONValue]], newUsers: NewUsers, clock: ProjectClock, countedAs: MetricSettings?, compares: Bool = true) -> TrafficMonth {
        let days = monthReadDays
        let index = dayIndex(clock: clock, days: days)
        let zeros = Array(repeating: 0, count: days)
        var totalUV = zeros
        var totalPV = zeros
        var surfUV: [String: [Int]] = [:]
        var surfPV: [String: [Int]] = [:]
        for row in dayRows where row.count >= 5 {
            guard let day = row[0].string?.prefix(10), let at = index[String(day)] else { continue }
            let surface = row[1].string ?? ""
            let uv = row[3].int ?? 0
            let pv = row[4].int ?? 0
            if surface.isEmpty {
                guard row[2].string == "u" else { continue }
                totalUV[at] = uv
                totalPV[at] = pv
            } else if surface != PostHogQueries.unclaimed {
                surfUV[surface, default: zeros][at] = uv
                surfPV[surface, default: zeros][at] = pv
            }
        }

        typealias Exact = (now: Int, before: Int?)
        var exactTotalUV: Exact?
        var exactSurfUV: [String: Exact] = [:]
        for row in totalRows where row.count >= 3 {
            let surface = row[0].string ?? ""
            let uv: Exact = (row[2].int ?? 0, row.count >= 4 ? row[3].int ?? 0 : nil)
            if surface.isEmpty {
                if row[1].string == "u" { exactTotalUV = uv }
            } else if surface != PostHogQueries.unclaimed {
                exactSurfUV[surface] = uv
            }
        }

        /// The last `monthLength` of 60 days, with the days before as the comparison unless there is none.
        func series(_ all: [Int], exact: Exact? = nil) -> TrafficSeries {
            let points = Array(all.suffix(monthLength))
            let before = Array(all.prefix(all.count - points.count))
            let previous = exact.map { $0.before } ?? before.reduce(0, +)
            guard compares, let previous, previous > 0 else {
                return TrafficSeries(total: exact?.now ?? points.reduce(0, +), points: points)
            }
            return TrafficSeries(total: exact?.now ?? points.reduce(0, +), previousTotal: previous, points: points, previousPoints: before)
        }
        let total = TrafficBundle(uv: series(totalUV, exact: exactTotalUV), pv: series(totalPV), newUsers: series(newUsers.daily))
        var surfaces: [String: TrafficBundle] = [:]
        for id in Set(surfUV.keys).union(surfPV.keys).union(exactSurfUV.keys) {
            surfaces[id] = TrafficBundle(
                uv: series(surfUV[id] ?? zeros, exact: exactSurfUV[id]),
                pv: series(surfPV[id] ?? zeros),
                newUsers: series(newUsers.dailyBySurface[id] ?? zeros)
            )
        }
        return TrafficMonth(readAt: clock.now, countedAs: countedAs, total: total, surfaces: surfaces)
    }
}
