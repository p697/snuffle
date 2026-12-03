import Foundation

extension LiveProvider {
    public func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult {
        await AskRun.result(call, projects: projects) { request, project in
            await self.run(request, project: project, cache: cache)
        }
    }

    func run(_ request: AskRequest, project: Project, cache: RefreshCache) async -> AskOutcome {
        let now = now()
        do {
            switch request.kind {
            case .reviews(let store, let stars, let days, let limit):
                return AskReviews.run(project: project, store: store, stars: stars, days: days, limit: limit, cache: cache, now: now)
            case .revenue(let range, let chart):
                return try await askRevenue(range, chart: chart, project: project, now: now)
            case .sales(let days, let split):
                return await askSales(days, split: split, project: project, now: now)
            case .events(let days):
                return try await askEvents(days, project: project, now: now)
            case .daily(let measure, let range, let breakdown, let platform):
                return try await askDaily(measure, range: range, breakdown: breakdown, platform: platform, project: project, now: now)
            case .window(let measure, let window, let range, let breakdown, let platform):
                return try await askWindow(measure, window: window, range: range, breakdown: breakdown, platform: platform, project: project, now: now)
            case .retention(let weeks):
                return try await askRetention(weeks, project: project, now: now)
            case .funnel(let steps, let range, let windowDays, let byWeek):
                return try await askFunnel(steps, range: range, windowDays: windowDays, byWeek: byWeek, project: project, now: now)
            case .traffic(let range, let breakdown):
                return try await askTraffic(range, breakdown: breakdown, project: project, now: now)
            }
        } catch {
            return AskRun.invalid(error)
        }
    }

    // MARK: PostHog

    /// Runs one HogQL query for a tool; a failure becomes the tool's failure, with the query that failed.
    private func query(_ link: PostHogLink, _ sql: String, name: String) async -> Result<[[JSONValue]], AskFailure> {
        do {
            return .success(try await withPostHog(link.connectionId) { try await $0.query(projectId: link.projectId, sql, name: name) })
        } catch {
            return .failure(AskFailure(outcome: AskRun.failed(.posthog, error, query: sql)))
        }
    }

    /// The project's first day of the week, read with the query it is for; Sunday when it cannot be read.
    private func weekStartsMonday(_ link: PostHogLink) async -> Bool {
        (try? await withPostHog(link.connectionId) { try await $0.settings(projectId: link.projectId) })?.weekStartsMonday ?? false
    }

    private func askEvents(_ days: Int, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let span = try AskSpan.resolve(AskRange(), defaultDays: days, now: now, zone: clock.timeZone)
        let sql = AskQueries.events(days: days, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_events") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let events = rows.compactMap { row -> (name: String, people: Int, times: Int)? in
                guard row.count >= 3, let name = row[0].string else { return nil }
                return (name, row[1].int ?? 0, row[2].int ?? 0)
            }
            return AskOutput.events(events, project: project, span: span, query: sql)
        }
    }

    private func askDaily(_ measure: AskMeasure, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        var project = project
        project.metrics = AskQueries.counting(project.metrics, platform: platform)
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        guard let link = project.posthog, let scan = AskQueries.scan(measure, settings: project.metrics) else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let span = try AskSpan.resolve(range, defaultDays: 14, now: now, zone: clock.timeZone)
        let sql = AskQueries.daily(scan, settings: project.metrics, span: span, breakdown: breakdown, platform: platform, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_daily") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            return AskOutput.daily(Self.daily(rows, split: breakdown != .none), measure: measure, project: project, span: span, breakdown: breakdown, platform: platform, query: sql)
        }
    }

    /// The rows of `AskQueries.daily`: day and value, or day, breakdown value (empty for the day's total) and value.
    static func daily(_ rows: [[JSONValue]], split: Bool) -> AskOutput.Daily {
        var read = AskOutput.Daily()
        for row in rows {
            guard let day = row.first?.string.flatMap({ AskDay(String($0.prefix(10))) }) else { continue }
            if !split, row.count >= 2 {
                read.total[day] = row[1].double ?? 0
            } else if split, row.count >= 3 {
                let value = row[2].double ?? 0
                let name = row[1].string ?? ""
                if name.isEmpty { read.total[day] = value } else { read.values[name, default: [:]][day] = value }
            }
        }
        return read
    }

    private func askWindow(_ measure: AskMeasure, window: AskWindow, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        var project = project
        project.metrics = AskQueries.counting(project.metrics, platform: platform)
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        guard let link = project.posthog, let scan = AskQueries.scan(measure, settings: project.metrics) else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let pair = try AskWindowPair.resolve(window, range: range, clock: clock)
        let sql = AskQueries.window(scan, settings: project.metrics, pair: pair, breakdown: breakdown, platform: platform)
        switch await query(link, sql, name: "snuffle_ask_window") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            return AskOutput.window(Self.window(rows, split: breakdown != .none), measure: measure, project: project, window: window, pair: pair, breakdown: breakdown, platform: platform, now: now, query: sql)
        }
    }

    /// The rows of `AskQueries.window`: the current and previous count, or per value with the total first (empty).
    static func window(_ rows: [[JSONValue]], split: Bool) -> AskOutput.Window {
        guard split else {
            let row = rows.first ?? []
            return AskOutput.Window(current: row.first?.double ?? 0, previous: row.count > 1 ? row[1].double ?? 0 : 0)
        }
        var read = AskOutput.Window(current: 0, previous: 0)
        for row in rows where row.count >= 3 {
            let name = row[0].string ?? ""
            let current = row[1].double ?? 0, previous = row[2].double ?? 0
            if name.isEmpty {
                (read.current, read.previous) = (current, previous)
            } else if read.rows.count < AskQueries.windowTop {
                read.rows.append((name, current, previous))
            } else {
                read.more = true
            }
        }
        return read
    }

    private func askRetention(_ weeks: Int, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let mondays = await weekStartsMonday(link)
        let starts = Self.weekStarts(weeks, mondays: mondays, clock: clock)
        let sql = AskQueries.retention(settings: project.metrics, firstWeek: starts[0], mode: mondays ? 1 : 0, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_retention") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            var read = AskOutput.Retention()
            for row in rows where row.count >= 3 {
                guard let week = row[0].string.flatMap({ AskDay(String($0.prefix(10))) }), let later = row[1].int else { continue }
                read.cohorts[week, default: [:]][later] = row[2].int ?? 0
            }
            return AskOutput.retention(read, project: project, weeks: starts.map { AskDay($0, in: clock.timeZone) }, mondays: mondays, query: sql)
        }
    }

    /// The starts of the last `count` weeks, this one last.
    static func weekStarts(_ count: Int, mondays: Bool, clock: ProjectClock) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = clock.timeZone
        let current = weekStart(of: clock.todayStart, mondays: mondays, zone: clock.timeZone)
        return (0..<count).map { calendar.date(byAdding: .day, value: -7 * (count - 1 - $0), to: current)! }
    }

    private func askFunnel(_ steps: [String], range: AskRange, windowDays: Int, byWeek: Bool, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let span = try AskSpan.resolve(range, defaultDays: 28, now: now, zone: clock.timeZone)
        let mondays = await weekStartsMonday(link)
        let sql = AskQueries.funnel(steps: steps, span: span, windowDays: windowDays, mode: mondays ? 1 : 0, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_funnel") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let weeks = rows.compactMap { row -> (week: AskDay, steps: [Int])? in
                guard row.count == steps.count + 1, let week = row[0].string.flatMap({ AskDay(String($0.prefix(10))) }) else { return nil }
                return (week, row.dropFirst().map { $0.int ?? 0 })
            }
            return AskOutput.funnel(weeks, steps: steps, project: project, span: span, windowDays: windowDays, byWeek: byWeek, mondays: mondays, now: now, query: sql)
        }
    }

    private func askTraffic(_ range: AskRange, breakdown: AskTrafficBreakdown, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
        let span = try AskSpan.resolve(range, defaultDays: 7, now: now, zone: clock.timeZone)
        let sql = AskQueries.traffic(breakdown, span: span)
        switch await query(link, sql, name: "snuffle_ask_traffic") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            var read = AskOutput.Traffic()
            for row in rows where row.count >= 3 {
                let source = row[0].string ?? "", visitors = row[1].int ?? 0, sessions = row[2].int ?? 0
                if source.isEmpty {
                    (read.visitors, read.sessions) = (visitors, sessions)
                } else if read.rows.count < AskQueries.windowTop {
                    read.rows.append((source, visitors, sessions))
                } else {
                    read.more = true
                }
            }
            return AskOutput.traffic(read, project: project, span: span, breakdown: breakdown, query: sql)
        }
    }

    // MARK: RevenueCat

    /// The 收入 tab's 30 days, read afresh: five RevenueCat charts, or two PostHog queries.
    private func askSales(_ range: Int, split: RevenueDetail.Split?, project: Project, now: Date) async -> AskOutcome {
        let source: ConnectorID
        let zone: TimeZone
        switch project.metrics.revenue {
        case .none: return AskRun.noRevenue()
        case .revenueCat: (source, zone) = (.revenueCat, TimeZone(identifier: "UTC")!)
        case .posthogEvent: (source, zone) = (.posthog, AskOutput.zone(project))
        }
        do {
            return AskSales.run(try await salesDays(for: project, now: now), project: project, range: range, split: split, zone: zone, now: now)
        } catch {
            return AskRun.failed(source, error)
        }
    }

    /// The overview and the five daily charts, read together (RevenueCat allows 25 chart requests a minute). The
    /// revenue chart must answer; another that fails only leaves its columns out.
    private func askRevenue(_ range: AskRange, chart: AskRevenueChart, project: Project, now: Date) async throws(AskRequest.Invalid) -> AskOutcome {
        guard let link = project.revenueCat else { return AskRun.noRevenueCat() }
        let span = try AskSpan.resolve(range, defaultDays: 28, now: now, zone: TimeZone(identifier: "UTC")!)
        let from = span.first.description, to = span.last.description
        let query = AskRun.revenueQuery(projectId: link.projectId, span: span)
        let client: RevenueCatClient
        do {
            client = try await revenueCat(link.connectionId)
        } catch {
            return AskRun.failed(.revenueCat, error, query: query)
        }
        async let overview = try? client.overviewMetrics(projectId: link.projectId)
        let charts = await withTaskGroup(of: (RevenueCatClient.ChartName, Result<[String: [String: Double]], Error>).self) { group in
            for name in RevenueCatClient.ChartName.allCases {
                group.addTask {
                    do { return (name, .success(try await client.chart(name, projectId: link.projectId, from: from, to: to))) }
                    catch { return (name, .failure(error)) }
                }
            }
            var all: [RevenueCatClient.ChartName: Result<[String: [String: Double]], Error>] = [:]
            for await (name, result) in group { all[name] = result }
            return all
        }
        if case .failure(let error)? = charts[.revenue] { return AskRun.failed(.revenueCat, error, query: query) }
        var read = AskOutput.Revenue()
        read.overview = Dictionary((await overview ?? []).map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
        for name in RevenueCatClient.ChartName.allCases {
            switch charts[name] {
            case .success(let days)?:
                for (day, measures) in days { read.days[day, default: [:]].merge(measures) { $1 } }
            default:
                read.missing.append(name.rawValue)
            }
        }
        return AskOutput.revenue(read, project: project, span: span, chart: chart, query: query)
    }
}

/// A tool's failure as the outcome it becomes, so a `Result` can carry it.
struct AskFailure: Error {
    var outcome: AskOutcome
}
