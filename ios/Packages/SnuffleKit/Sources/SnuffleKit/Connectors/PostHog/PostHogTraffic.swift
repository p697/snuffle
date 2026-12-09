import Foundation

/// HogQL queries and parsers for the overview card's traffic curves (UV, PV and New UV across today, rolling 24h,
/// 7 days and on-demand 30 days, both project-wide and per shown surface).
public enum PostHogTraffic {
    static let pageviewCondition = "event IN ('$pageview', '$screen')"

    /// Hour bucket index relative to `clock.yesterdayStart`: `0..<24` for yesterday, `24..<(24 + hoursToday)` for today.
    static func hourBucket(clock: ProjectClock) -> String {
        let yStart = PostHogQueries.seconds(clock.yesterdayStart)
        let tStart = PostHogQueries.seconds(clock.todayStart)
        return "if(timestamp < fromUnixTimestamp(\(tStart)), intDiv(toUnixTimestamp(timestamp) - \(yStart), 3600), 24 + intDiv(toUnixTimestamp(timestamp) - \(tStart), 3600))"
    }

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

    // MARK: Queries

    /// Hourly UV, PV (and event-based New UV when configured) from `yesterdayStart` to `now` (24–48h scan).
    /// Uses `GROUP BY ROLLUP(h, g, s)` so one scan yields both the users' total (`g = 'u', s = ''`) and each shown
    /// surface (`s != ''`, including surfaces watched alone) for every hour.
    public static func hourly(_ scope: PeopleScope, newUsers: MetricSettings.NewUsers, clock: ProjectClock, bySurface: Bool) -> String {
        let bucket = hourBucket(clock: clock)
        let uv = uvExpression(scope)
        let pv = "countIf(\(pageviewCondition))"
        let newCol: String? = {
            guard case .event(let name) = newUsers else { return nil }
            return "uniqExactIf(person_id, event = \(PostHogQueries.literal(name)))"
        }()
        let metrics = [uv, pv] + (newCol.map { [$0] } ?? [])
        let start = PostHogQueries.at(clock.yesterdayStart)
        if bySurface, let sg = surfaceAndGroup(scope) {
            let filter = PostHogQueries.and(scope.shown)
            return "SELECT \(bucket) AS h, \(sg.group) AS g, \(sg.surface) AS s, \(metrics.joined(separator: ", ")) "
                + "FROM events WHERE timestamp >= \(start)\(filter) GROUP BY ROLLUP(h, g, s)\(PostHogQueries.manyRows)"
        }
        let filter = PostHogQueries.and(scope.filter)
        return "SELECT \(bucket) AS h, 'u' AS g, '' AS s, \(metrics.joined(separator: ", ")) "
            + "FROM events WHERE timestamp >= \(start)\(filter) GROUP BY h\(PostHogQueries.manyRows)"
    }

    /// 30-day daily UV, PV (and event-based New UV) for on-demand `.month` curve, total and per shown surface.
    public static func monthDays(_ scope: PeopleScope, newUsers: MetricSettings.NewUsers, clock: ProjectClock, bySurface: Bool) -> String {
        let day = PostHogQueries.day("timestamp", clock: clock)
        let uv = uvExpression(scope)
        let pv = "countIf(\(pageviewCondition))"
        let newCol: String? = {
            guard case .event(let name) = newUsers else { return nil }
            return "uniqExactIf(person_id, event = \(PostHogQueries.literal(name)))"
        }()
        let metrics = [uv, pv] + (newCol.map { [$0] } ?? [])
        let start = PostHogQueries.at(clock.historyStart(days: 30))
        if bySurface, let sg = surfaceAndGroup(scope) {
            let filter = PostHogQueries.and(scope.shown)
            return "SELECT \(day) AS d, \(sg.group) AS g, \(sg.surface) AS s, \(metrics.joined(separator: ", ")) "
                + "FROM events WHERE timestamp >= \(start)\(filter) GROUP BY ROLLUP(d, g, s)\(PostHogQueries.manyRows)"
        }
        let filter = PostHogQueries.and(scope.filter)
        return "SELECT \(day) AS d, 'u' AS g, '' AS s, \(metrics.joined(separator: ", ")) "
            + "FROM events WHERE timestamp >= \(start)\(filter) GROUP BY d\(PostHogQueries.manyRows)"
    }

    /// Exact deduplicated 30-day UV (and event-based 30-day New UV) for the project total and each shown surface.
    public static func monthTotals(_ scope: PeopleScope, newUsers: MetricSettings.NewUsers, clock: ProjectClock, bySurface: Bool) -> String {
        let uv = uvExpression(scope)
        let newCol: String? = {
            guard case .event(let name) = newUsers else { return nil }
            return "uniqExactIf(person_id, event = \(PostHogQueries.literal(name)))"
        }()
        let cols = [uv] + (newCol.map { [$0] } ?? [])
        let start = PostHogQueries.at(clock.historyStart(days: 30))
        if bySurface, let sg = surfaceAndGroup(scope) {
            let filter = PostHogQueries.and(scope.shown)
            return "SELECT \(sg.group) AS g, \(sg.surface) AS s, \(cols.joined(separator: ", ")) "
                + "FROM events WHERE timestamp >= \(start)\(filter) GROUP BY ROLLUP(g, s)\(PostHogQueries.manyRows)"
        }
        let filter = PostHogQueries.and(scope.filter)
        return "SELECT 'u' AS g, '' AS s, \(cols.joined(separator: ", ")) FROM events WHERE timestamp >= \(start)\(filter)"
    }

    /// 30-day daily first-seen new users by surface/platform when `newUsers == .firstSeen`.
    public static func monthFirstSeen(_ scope: PeopleScope, clock: ProjectClock) -> String {
        let start = clock.historyStart(days: 30)
        return "SELECT \(PostHogQueries.day("first", clock: clock)) AS d, p, count() "
            + "FROM \(PostHogQueries.firstUse(scope, from: start)) WHERE first >= \(PostHogQueries.at(start)) GROUP BY d, p\(PostHogQueries.manyRows)"
    }

    // MARK: Parsing

    public struct HourlySlice: Equatable, Sendable {
        /// 24 hourly buckets of yesterday (`0..<24`), followed by `hoursToday` buckets of today.
        public var uv: [Int]
        public var pv: [Int]
        public var newUsers: [Int]

        public init(slots: Int) {
            uv = Array(repeating: 0, count: slots)
            pv = Array(repeating: 0, count: slots)
            newUsers = Array(repeating: 0, count: slots)
        }
    }

    public struct HourlyResult: Equatable, Sendable {
        public var total: HourlySlice
        public var surfaces: [String: HourlySlice]
        public var hasEventNewUsers: Bool
    }

    /// Parses rows from `hourly(_:newUsers:clock:bySurface:)`.
    public static func parseHourly(_ rows: [[JSONValue]], hoursToday: Int) -> HourlyResult {
        let clamped = max(1, min(24, hoursToday))
        let slots = 24 + clamped
        var total = HourlySlice(slots: slots)
        var surfaces: [String: HourlySlice] = [:]
        var hasNew = false
        for row in rows where row.count >= 5 {
            guard let h = row[0].int, h >= 0, h < slots else { continue }
            let group = row[1].string ?? ""
            let surface = row[2].string ?? ""
            let uv = row[3].int ?? 0
            let pv = row[4].int ?? 0
            let newVal = row.count >= 6 ? row[5].int : nil
            if newVal != nil { hasNew = true }
            if surface.isEmpty {
                if group == "u" {
                    total.uv[h] = uv
                    total.pv[h] = pv
                    if let newVal { total.newUsers[h] = newVal }
                }
            } else if surface != PostHogQueries.unclaimed {
                var slice = surfaces[surface] ?? HourlySlice(slots: slots)
                slice.uv[h] = uv
                slice.pv[h] = pv
                if let newVal { slice.newUsers[h] = newVal }
                surfaces[surface] = slice
            }
        }
        return HourlyResult(total: total, surfaces: surfaces, hasEventNewUsers: hasNew)
    }

    /// Extracts rolling 24h series from a `24 + hoursToday` hourly array (ending at the current hour).
    public static func rolling24(_ hourly: [Int], hoursToday: Int) -> [Int] {
        let clamped = max(1, min(24, hoursToday))
        let end = min(hourly.count, 24 + clamped)
        let start = max(0, end - 24)
        let slice = Array(hourly[start..<end])
        return slice.count < 24 ? Array(repeating: 0, count: 24 - slice.count) + slice : slice
    }

    /// Parses `monthDays`, `monthTotals` and optional `monthFirstSeen` into a `TrafficMonth`.
    public static func parseMonth(
        dayRows: [[JSONValue]],
        totalRows: [[JSONValue]],
        firstSeenRows: [[JSONValue]]?,
        clock: ProjectClock,
        countedAs: MetricSettings?
    ) -> TrafficMonth {
        let starts = clock.dayStarts(days: 30)
        let keyToIndex = Dictionary(uniqueKeysWithValues: starts.enumerated().map { (clock.dayKey($0.element), $0.offset) })

        var totalUV = Array(repeating: 0, count: 30)
        var totalPV = Array(repeating: 0, count: 30)
        var totalNew = Array(repeating: 0, count: 30)
        var surfUV: [String: [Int]] = [:]
        var surfPV: [String: [Int]] = [:]
        var surfNew: [String: [Int]] = [:]
        var hasEventNew = false

        for row in dayRows where row.count >= 5 {
            guard let rawDay = row[0].string?.prefix(10), let idx = keyToIndex[String(rawDay)] else { continue }
            let group = row[1].string ?? ""
            let surface = row[2].string ?? ""
            let uv = row[3].int ?? 0
            let pv = row[4].int ?? 0
            let newVal = row.count >= 6 ? row[5].int : nil
            if newVal != nil { hasEventNew = true }
            if surface.isEmpty {
                if group == "u" {
                    totalUV[idx] = uv
                    totalPV[idx] = pv
                    if let newVal { totalNew[idx] = newVal }
                }
            } else if surface != PostHogQueries.unclaimed {
                surfUV[surface, default: Array(repeating: 0, count: 30)][idx] = uv
                surfPV[surface, default: Array(repeating: 0, count: 30)][idx] = pv
                if let newVal { surfNew[surface, default: Array(repeating: 0, count: 30)][idx] = newVal }
            }
        }

        if !hasEventNew, let firstSeenRows {
            for row in firstSeenRows where row.count >= 3 {
                guard let rawDay = row[0].string?.prefix(10), let idx = keyToIndex[String(rawDay)] else { continue }
                let platform = row[1].string ?? ""
                let count = row[2].int ?? 0
                totalNew[idx] += count
                if !platform.isEmpty && platform != PostHogQueries.unclaimed {
                    surfNew[platform, default: Array(repeating: 0, count: 30)][idx] += count
                }
            }
        }

        var exactTotalUV: Int?
        var exactTotalNew: Int?
        var exactSurfUV: [String: Int] = [:]
        var exactSurfNew: [String: Int] = [:]

        for row in totalRows where row.count >= 3 {
            let group = row[0].string ?? ""
            let surface = row[1].string ?? ""
            let uv = row[2].int ?? 0
            let newVal = row.count >= 4 ? row[3].int : nil
            if surface.isEmpty {
                if group == "u" {
                    exactTotalUV = uv
                    exactTotalNew = newVal
                }
            } else if surface != PostHogQueries.unclaimed {
                exactSurfUV[surface] = uv
                if let newVal { exactSurfNew[surface] = newVal }
            }
        }

        let totalBundle = TrafficBundle(
            uv: TrafficSeries(total: exactTotalUV ?? totalUV.reduce(0, +), points: totalUV),
            pv: TrafficSeries(total: totalPV.reduce(0, +), points: totalPV),
            newUsers: TrafficSeries(total: exactTotalNew ?? totalNew.reduce(0, +), points: totalNew)
        )

        let surfaceIds = Set(surfUV.keys).union(surfPV.keys).union(surfNew.keys).union(exactSurfUV.keys)
        var surfaces: [String: TrafficBundle] = [:]
        for id in surfaceIds {
            let uvPts = surfUV[id] ?? Array(repeating: 0, count: 30)
            let pvPts = surfPV[id] ?? Array(repeating: 0, count: 30)
            let newPts = surfNew[id] ?? Array(repeating: 0, count: 30)
            surfaces[id] = TrafficBundle(
                uv: TrafficSeries(total: exactSurfUV[id] ?? uvPts.reduce(0, +), points: uvPts),
                pv: TrafficSeries(total: pvPts.reduce(0, +), points: pvPts),
                newUsers: TrafficSeries(total: exactSurfNew[id] ?? newPts.reduce(0, +), points: newPts)
            )
        }

        return TrafficMonth(readAt: clock.now, countedAs: countedAs, total: totalBundle, surfaces: surfaces)
    }
}
