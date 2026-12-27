import Foundation

extension LiveProvider {
    public func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult {
        await AskRun.result(call, projects: projects) { checked, project in
            await checked.live(project, self, cache)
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

    func askEvents(_ arguments: EventsTool.Arguments, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        try AskQueries.check(platform: arguments.platform, settings: project.metrics)
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let span = try AskSpan.resolve(AskRange(), defaultDays: arguments.days, now: now, zone: clock.timeZone)
        let sql = AskQueries.events(days: arguments.days, clock: clock, search: arguments.search, platform: arguments.platform, settings: project.metrics)
        switch await query(link, sql, name: "snuffle_ask_events") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let events = rows.compactMap { row -> (name: String, people: Int, times: Int)? in
                guard row.count >= 3, let name = row[0].string else { return nil }
                return (name, row[1].int ?? 0, row[2].int ?? 0)
            }
            return AskOutput.events(events, arguments, project: project, span: span, query: sql)
        }
    }

    /// `event`'s properties, read at most once an hour (`EventCatalogs`), with the query when one was made.
    private func catalog(_ link: PostHogLink, zone: String?, event: String, now: Date) async -> Result<(catalog: EventCatalog, query: String?), AskFailure> {
        let key = (zone ?? "UTC") + "/" + EventCatalogs.key(link, event: event)
        if let held = await EventCatalogs.shared.catalog(key, now: now) { return .success((held, nil)) }
        let clock = ProjectClock(now: now, timeZoneIdentifier: zone)
        let names: [String]
        do {
            names = try await withPostHog(link.connectionId) { try await $0.propertyNames(projectId: link.projectId, event: event) }
        } catch {
            return .failure(AskFailure(outcome: AskRun.failed(.posthog, error, query: nil)))
        }
        var catalog = EventCatalog(event: event, sampled: 0, properties: [])
        var sql: String?
        // No names at all: not sent in the last 30 days.
        if !names.isEmpty {
            let read = AskQueries.catalog(event: event, names: Array(names.filter { !$0.hasPrefix("$") }.prefix(EventCatalog.names)), clock: clock)
            switch await query(link, read, name: "snuffle_ask_properties") {
            case .failure(let failure): return .failure(failure)
            case .success(let rows): catalog = EventCatalog.read(rows, event: event)
            }
            sql = read
        }
        await EventCatalogs.shared.keep(catalog, key: key, now: now)
        return .success((catalog, sql))
    }

    /// `measure` with its conditions and split checked against its event's properties; as it is without either.
    private func checked(_ input: AskMeasure, project: Project, link: PostHogLink, now: Date) async throws(ToolInvalid) -> Result<AskMeasure, AskFailure> {
        let measure = try input.resolvingEvent(in: project.metrics)
        guard let event = measure.event, measure.filters.needsCatalog || measure.property != nil else { return .success(measure) }
        switch await catalog(link, zone: project.reportingTimeZone, event: event, now: now) {
        case .failure(let failure): return .failure(failure)
        case .success(let read):
            var measure = measure
            measure.filters = try read.catalog.check(measure.filters)
            if let property = measure.property { _ = try read.catalog.split(property) }
            return .success(measure)
        }
    }

    func askProperties(_ event: String, project: Project, now: Date) async -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        switch await catalog(link, zone: project.reportingTimeZone, event: event, now: now) {
        case .failure(let failure): return failure.outcome
        case .success(let read):
            let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
            return AskOutput.catalog(read.catalog, project: project, query: read.query
                ?? AskQueries.catalog(event: event, names: read.catalog.properties.map(\.name), clock: clock))
        }
    }

    func askPropertyStats(_ arguments: PropertyStatsTool.Arguments, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let span = try AskSpan.resolve(arguments.range, defaultDays: 30, now: now, zone: clock.timeZone)
        let catalog: EventCatalog
        switch await self.catalog(link, zone: project.reportingTimeZone, event: arguments.event, now: now) {
        case .failure(let failure): return failure.outcome
        case .success(let read): catalog = read.catalog
        }
        let (property, filters) = try PropertyStatsTool.check(arguments, in: catalog)
        let sql = AskQueries.propertyStats(event: arguments.event, property: property, filters: filters, by: arguments.by, span: span, order: arguments.order)
        switch await query(link, sql, name: "snuffle_ask_property_stats") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let read = PropertyStats.read(rows, buckets: property.kind == .number && arguments.by == nil, order: arguments.order)
            return AskOutput.propertyStats(read, event: arguments.event, property: property, filters: filters, by: arguments.by, project: project, span: span, query: sql)
        }
    }

    func askDaily(_ measure: AskMeasure, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        try AskQueries.check(platform: platform, settings: project.metrics)
        var project = project
        project.metrics = AskQueries.counting(project.metrics, platform: platform)
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let span = try AskSpan.resolve(range, defaultDays: 14, now: now, zone: clock.timeZone)
        var measure = measure
        switch try await checked(measure, project: project, link: link, now: now) {
        case .failure(let failure): return failure.outcome
        case .success(let checked): measure = checked
        }
        guard let scan = AskQueries.scan(measure, settings: project.metrics) else { return AskRun.noPostHog() }
        let sql = AskQueries.daily(scan, settings: project.metrics, span: span, breakdown: breakdown, platform: platform, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_daily") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let amount = breakdown == .none ? 1 : 2
            if measure.metric == .revenue, !rows.allSatisfy({ $0.count > amount && PostHogParsing.validAmount($0[amount]) }) {
                return AskRun.failed(.posthog, PostHogParsing.incompleteRevenue, query: sql)
            }
            let read = Self.daily(rows, split: breakdown != .none)
            if span.anchorDay != nil {
                // Missing dates mean zero activity, but a malformed or duplicate daily cell cannot be a zero.
                guard read.values.values.reduce(read.total.count, { $0 + $1.count }) == rows.count,
                      read.total.keys.allSatisfy({ span.first <= $0 && $0 <= span.last }),
                      measure.metric == .revenue || rows.allSatisfy({ $0.count > amount && Self.validCount($0[amount]) }) else {
                    return AskRun.failed(.posthog, SourceError.invalidResponse(.posthog, "Invalid daily comparison rows."), query: sql)
                }
            }
            if !measure.groups.isEmpty || ((measure.metric == .revenue || span.anchorDay != nil) && breakdown != .none) {
                let labels = measure.groupLabels
                guard read.values.allSatisfy({ (measure.groups.isEmpty || labels.contains($0.key)) && $0.value.keys.allSatisfy { read.total[$0] != nil } }),
                      !measure.groupsOnly || read.total.allSatisfy({ day, total in
                          measure.covers(read.values.values.compactMap { $0[day] }, total: total)
                      }) else {
                    return AskRun.failed(.posthog, SourceError.invalidResponse(.posthog, "Missing daily total or unexpected groups."), query: sql)
                }
            }
            return AskOutput.daily(read, measure: measure, project: project, span: span, breakdown: breakdown, platform: platform, query: sql)
        }
    }

    /// Keep even the sum of every returned day or group inside Double's exact integer range.
    private static func validCount(_ cell: JSONValue) -> Bool {
        guard PostHogParsing.validAmount(cell), let count = cell.double, count >= 0, Int(exactly: count) != nil else { return false }
        return count <= Double((1 << 53) - 1) / Double(max(AskSpan.maxDays, AskQueries.windowTop))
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

    func askWindow(_ measure: AskMeasure, window: AskWindow, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        try AskQueries.check(platform: platform, settings: project.metrics)
        var project = project
        project.metrics = AskQueries.counting(project.metrics, platform: platform)
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        guard let link = project.posthog else { return AskRun.noPostHog() }
        var measure = measure
        switch try await checked(measure, project: project, link: link, now: now) {
        case .failure(let failure): return failure.outcome
        case .success(let checked): measure = checked
        }
        guard let scan = AskQueries.scan(measure, settings: project.metrics) else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let pair = try AskWindowPair.resolve(window, range: range, clock: clock)
        let sql = AskQueries.window(scan, settings: project.metrics, pair: pair, breakdown: breakdown, platform: platform, includeEventCounts: measure.includesEventCounts)
        switch await query(link, sql, name: "snuffle_ask_window") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let amount = breakdown == .none ? 0 : 1
            if measure.metric == .revenue, !rows.allSatisfy({
                $0.count > amount + 1 && PostHogParsing.validAmount($0[amount]) && PostHogParsing.validAmount($0[amount + 1])
            }) {
                return AskRun.failed(.posthog, PostHogParsing.incompleteRevenue, query: sql)
            }
            if breakdown != .none, !measure.isAdditive, !rows.allSatisfy({
                $0.count >= 3 && Self.validCount($0[1]) && Self.validCount($0[2])
            }) {
                return AskRun.failed(.posthog, SourceError.invalidResponse(.posthog, "Invalid grouped counts."), query: sql)
            }
            var read = Self.window(rows, split: breakdown != .none)
            if breakdown != .none, !rows.isEmpty, rows.count(where: { $0.count >= 3 && ($0[0].text == "" || $0[0] == .null) }) != 1 {
                return AskRun.failed(.posthog, SourceError.invalidResponse(.posthog, "No independent window total."), query: sql)
            }
            if rows.isEmpty && measure.includesEventCounts { read.eventCounts[""] = (0, 0) }
            if !measure.groups.isEmpty {
                let labels = measure.groupLabels
                let returned = Set(read.rows.map(\.value))
                guard returned.count == read.rows.count, returned.isSubset(of: labels), !read.more,
                      measure.covers(read.rows.map(\.current), total: read.current),
                      measure.covers(read.rows.map(\.previous), total: read.previous),
                      rows.allSatisfy({ $0.count >= (measure.includesEventCounts ? 5 : 3) }) else {
                    return AskRun.failed(.posthog, SourceError.invalidResponse(.posthog, "Unexpected window groups."), query: sql)
                }
                read.rank(measure)
            }
            return AskOutput.window(read, measure: measure, project: project, window: window, pair: pair, breakdown: breakdown, platform: platform, now: now, query: sql)
        }
    }

    /// The rows of `AskQueries.window`: the current and previous count, or per value with the total first (empty).
    static func window(_ rows: [[JSONValue]], split: Bool) -> AskOutput.Window {
        guard split else {
            let row = rows.first ?? []
            var read = AskOutput.Window(current: row.first?.double ?? 0, previous: row.count > 1 ? row[1].double ?? 0 : 0)
            if row.count >= 4 { read.eventCounts[""] = (row[2].int ?? 0, row[3].int ?? 0) }
            return read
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
                continue
            }
            if row.count >= 5 { read.eventCounts[name] = (row[3].int ?? 0, row[4].int ?? 0) }
        }
        return read
    }

    func askRetention(_ arguments: RetentionTool.Arguments, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        try arguments.check(project.metrics)
        var arguments = arguments
        if let event = arguments.entryEvent(project.metrics), arguments.startFilters.needsCatalog {
            switch await catalog(link, zone: project.reportingTimeZone, event: event, now: now) {
            case .failure(let failure): return failure.outcome
            case .success(let read): arguments.startFilters = try read.catalog.check(arguments.startFilters)
            }
        }
        if let event = arguments.returning ?? project.metrics.activityEvent, arguments.returnFilters.needsCatalog {
            switch await catalog(link, zone: project.reportingTimeZone, event: event, now: now) {
            case .failure(let failure): return failure.outcome
            case .success(let read): arguments.returnFilters = try read.catalog.check(arguments.returnFilters)
            }
        }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let mondays = await weekStartsMonday(link)
        let span = try arguments.dates(clock: clock, mondays: mondays)
        let sql = AskQueries.retention(settings: project.metrics, span: span, mode: mondays ? 1 : 0, clock: clock, arguments: arguments)
        switch await query(link, sql, name: "snuffle_ask_retention") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            var read = AskOutput.Retention()
            for row in rows where row.count >= 3 {
                guard let week = row[0].string.flatMap({ AskDay(String($0.prefix(10))) }), let later = row[1].int else { continue }
                if arguments.byDay {
                    read.days[week, default: [:]][later] = (row[2].int ?? 0, row.count > 3 ? row[3].int ?? 0 : 0)
                } else {
                    read.cohorts[week, default: [:]][later] = row[2].int ?? 0
                }
            }
            return AskOutput.retention(read, arguments, project: project, span: span, clock: clock, mondays: mondays, query: sql)
        }
    }

    func askEngagement(_ arguments: EngagementTool.Arguments, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        try AskQueries.check(platform: arguments.platform, settings: project.metrics)
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let span = try EngagementTool.span(arguments.range, now: now, zone: clock.timeZone)
        let sql = AskQueries.engagement(settings: project.metrics, span: span, platform: arguments.platform, clock: clock)
        switch await query(link, sql, name: "snuffle_ask_engagement") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            return AskOutput.engagement(rows.compactMap(AskOutput.Engagement.init), project: project, span: span, platform: arguments.platform, query: sql)
        }
    }

    /// The starts of the last `count` weeks, this one last.
    static func weekStarts(_ count: Int, mondays: Bool, clock: ProjectClock) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = clock.timeZone
        let current = weekStart(of: clock.todayStart, mondays: mondays, zone: clock.timeZone)
        return (0..<count).map { calendar.date(byAdding: .day, value: -7 * (count - 1 - $0), to: current)! }
    }

    func askFunnel(_ steps: [AskStep], range: AskRange, windowDays: Int, byWeek: Bool, throughEnd: Bool, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
        let span = try AskSpan.resolve(range, defaultDays: 28, now: now, zone: clock.timeZone)
        var steps = steps
        for step in steps { try AskQueries.check(platform: step.platform, settings: project.metrics) }
        async let mondaysTask = weekStartsMonday(link)
        let filtered = steps.indices.filter { steps[$0].filters.needsCatalog }
        let filteredEvents = Set(filtered.map { steps[$0].event })
        if !filteredEvents.isEmpty {
            let fetched = await withTaskGroup(of: (String, Result<(catalog: EventCatalog, query: String?), AskFailure>).self) { group in
                for event in filteredEvents {
                    group.addTask { (event, await self.catalog(link, zone: project.reportingTimeZone, event: event, now: now)) }
                }
                var results: [String: Result<(catalog: EventCatalog, query: String?), AskFailure>] = [:]
                for await (event, result) in group { results[event] = result }
                return results
            }
            for index in filtered {
                switch fetched[steps[index].event]! {
                case .failure(let failure): return failure.outcome
                case .success(let read): steps[index].filters = try read.catalog.check(steps[index].filters)
                }
            }
        }
        let mondays = await mondaysTask
        let sql = AskQueries.funnel(steps: steps, span: span, windowDays: windowDays, mode: mondays ? 1 : 0, clock: clock,
                                    settings: project.metrics, throughEnd: throughEnd)
        switch await query(link, sql, name: "snuffle_ask_funnel") {
        case .failure(let failure): return failure.outcome
        case .success(let rows):
            let weeks = rows.compactMap { row -> (week: AskDay, steps: [Int])? in
                guard row.count == steps.count + 1, let week = row[0].string.flatMap({ AskDay(String($0.prefix(10))) }) else { return nil }
                return (week, row.dropFirst().map { $0.int ?? 0 })
            }
            return AskOutput.funnel(weeks, steps: steps.map(\.label), project: project, span: span, windowDays: windowDays,
                                    byWeek: byWeek, mondays: mondays, now: now, query: sql, throughEnd: throughEnd)
        }
    }

    func askTraffic(_ range: AskRange, breakdown: AskTrafficBreakdown, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.posthog else { return AskRun.noPostHog() }
        let clock = ProjectClock(now: now, timeZoneIdentifier: project.reportingTimeZone)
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

    /// Read fresh aggregate breakdowns without fetching individual orders.
    func askSales(_ input: RevenueBreakdownTool.Arguments, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
        let source: ConnectorID
        let zone: TimeZone
        switch project.metrics.revenue {
        case .none: return AskRun.noRevenue(project)
        case .stripe: (source, zone) = (.stripe, .gmt)
        case .revenueCat: (source, zone) = (.revenueCat, TimeZone(identifier: "UTC")!)
        case .posthogEvent: (source, zone) = (.posthog, AskOutput.zone(project))
        }
        let window = try AskSales.Window(input, zone: zone, now: now)
        if source == .stripe && project.askRevenueCurrency == nil {
            return AskSales.unknownSettlementCurrency
        }
        do {
            let days = try await salesDays(for: project, now: now, comparing: (window.range, window.before))
            // The scoped PostHog query covers exactly two windows. Its other slots are placeholders.
            return AskSales.run(days, project: project, window: window, split: input.split, coversHistory: source != .posthog)
        } catch {
            return AskRun.failed(source, error)
        }
    }

    /// The overview and the five daily charts, read together (RevenueCat allows 25 chart requests a minute). The
    /// revenue chart must answer; another that fails only leaves its columns out.
    func askRevenue(_ range: AskRange, chart: AskRevenueChart, project: Project, now: Date) async throws(ToolInvalid) -> AskOutcome {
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
