import Foundation

extension DemoProvider {
    /// 问问's tools in demo mode: the same steps, JSON and queries as live, answered from the demo world, the same
    /// every time for the same world.
    public func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult {
        try? await Task.sleep(for: latency)
        let demo = AskDemo(world: current)
        return await AskRun.result(call, projects: projects) { checked, project in
            checked.demo(project, demo, cache)
        }
    }
}

/// The demo world read the way the live tools read PostHog, RevenueCat and the stores. Days come from the demo's
/// made-up history (`DemoWorld.board`), split by the demo's platform, version, country and product shares.
struct AskDemo: Sendable {
    var world: DemoWorld
    var now: Date { world.simulatedNow }

    private func clock(_ project: Project) -> ProjectClock {
        ProjectClock(now: now, timeZoneIdentifier: project.posthog?.timeZone)
    }

    private var mondays: Bool { Calendar.current.firstWeekday == 2 }

    private func pace(_ project: Project) -> DemoWorld.Pace? {
        world.books.first { $0.projectId == project.id }?.pace
    }

    /// How much of the demo's today has passed.
    private func fraction(_ clock: ProjectClock) -> Double {
        min(1, max(0.08, now.timeIntervalSince(clock.todayStart) / 86_400))
    }

    // MARK: Shares

    static let sdk = ["server": "posthog-node", "ios": "posthog-ios", "android": "posthog-android"]

    /// App versions per platform (web and extensions carry none).
    static let versions: [UUID: [String: [(String, Double)]]] = [
        DemoWorld.lumenId: ["ios": [("3.2.0", 0.58), ("3.1.4", 0.27), ("3.1.0", 0.15)], "android": [("3.4.1", 0.49), ("3.4.0", 0.33), ("3.3.2", 0.18)]],
        DemoWorld.ferryId: ["ios": [("2.4.1", 0.71), ("2.4.0", 0.29)], "android": [("2.4.1", 0.64), ("2.3.9", 0.36)]],
        DemoWorld.atlasId: ["android": [("2.0.3", 0.52), ("2.0.2", 0.3), ("1.9.8", 0.18)], "ios": [("2.0.1", 0.77), ("1.9.8", 0.23)]]
    ]

    static let countries: [UUID: [(String, Double)]] = [
        DemoWorld.lumenId: [
            ("US", 0.27), ("CN", 0.14), ("JP", 0.1), ("DE", 0.07), ("GB", 0.06), ("IN", 0.06), ("BR", 0.05), ("FR", 0.04), ("KR", 0.04),
            ("CA", 0.03), ("ES", 0.03), ("IT", 0.02), ("NL", 0.02), ("AU", 0.02), ("SG", 0.02), ("TW", 0.01), ("MX", 0.01), ("SE", 0.01)
        ],
        DemoWorld.ferryId: [("JP", 0.38), ("US", 0.24), ("TW", 0.1), ("HK", 0.08), ("KR", 0.07), ("CA", 0.05), ("GB", 0.04), ("SG", 0.04)],
        DemoWorld.atlasId: [("US", 0.31), ("GB", 0.16), ("DE", 0.11), ("IN", 0.1), ("BR", 0.08), ("FR", 0.06), ("ID", 0.05), ("PL", 0.04), ("TR", 0.03), (AskQueries.missing, 0.06)]
    ]

    /// Lumen's plans as its orders pick them: by orders, and by revenue.
    static let visitorsPerDay: [UUID: Double] = [DemoWorld.lumenId: 19_000, DemoWorld.ferryId: 96, DemoWorld.atlasId: 460]

    static let referrers: [UUID: [(String, Double)]] = [
        DemoWorld.lumenId: [
            ("$direct", 0.41), ("www.google.com", 0.29), ("t.co", 0.06), ("news.ycombinator.com", 0.05), ("www.reddit.com", 0.04),
            ("github.com", 0.03), ("chatgpt.com", 0.03), ("duckduckgo.com", 0.02), ("www.bing.com", 0.02), ("www.producthunt.com", 0.02),
            ("www.youtube.com", 0.01), ("medium.com", 0.01), ("www.linkedin.com", 0.005), ("search.brave.com", 0.003), ("l.facebook.com", 0.002), ("substack.com", 0.002)
        ],
        DemoWorld.ferryId: [("$direct", 0.5), ("www.google.com", 0.2), ("apps.apple.com", 0.15), ("t.co", 0.1), ("www.reddit.com", 0.05)],
        DemoWorld.atlasId: [("$direct", 0.45), ("www.google.com", 0.3), ("play.google.com", 0.15), ("www.reddit.com", 0.06), ("www.bing.com", 0.04)]
    ]

    static let campaigns: [UUID: [(String, Double)]] = [
        DemoWorld.lumenId: [(AskQueries.missing, 0.78), ("newsletter", 0.08), ("twitter", 0.06), ("producthunt", 0.05), ("google_ads", 0.03)],
        DemoWorld.ferryId: [(AskQueries.missing, 0.9), ("appstore", 0.1)],
        DemoWorld.atlasId: [(AskQueries.missing, 0.85), ("reddit", 0.1), ("newsletter", 0.05)]
    ]

    // MARK: PostHog tools

    func events(_ arguments: EventsTool.Arguments, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil else { return AskRun.noPostHog() }
        let clock = clock(project)
        let span = try AskSpan.resolve(AskRange(), defaultDays: arguments.days, now: now, zone: clock.timeZone)
        let elapsed = Double(arguments.days - 1) + fraction(clock)
        let named = DemoWorld.askEvents(project.id).filter { event in
            arguments.search.isEmpty || arguments.search.contains { event.name.localizedCaseInsensitiveContains($0) }
        }
        let rows = named.compactMap { event -> (name: String, people: Int, times: Int)? in
            let share = platformShare(event.name, arguments.platform, project: project)
            let times = Int(event.perDay * elapsed * share)
            guard times > 0 else { return nil }
            let people = event.peopleShare >= 1 ? times : Int(event.perDay * share * event.peopleShare * Self.distinct(elapsed))
            return (event.name, people, times)
        }.sorted { ($0.people, $1.name) > ($1.people, $0.name) }
        let query = AskQueries.events(days: arguments.days, clock: clock, search: arguments.search, platform: arguments.platform, settings: project.metrics)
        return AskOutput.events(Array(rows.prefix(AskQueries.eventsLimit)), arguments, project: project, span: span, query: query)
    }

    /// The part of a demo event's sends that come from `platform`: all or none for one sent from a single platform,
    /// else the platform's share of the people.
    func platformShare(_ event: String, _ platform: String?, project: Project) -> Double {
        let only = DemoWorld.onlyOn[project.id]?[event]
        guard let platform else { return 1 }
        if let only { return only == platform ? 1 : 0 }
        return DemoWorld.shares(project.id, counting: project.metrics.surfaces)[platform] ?? 0
    }

    func daily(_ measure: AskMeasure, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project) throws(ToolInvalid) -> AskOutcome {
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        let measure = try checked(measure, project: project)
        let clock = clock(project)
        let span = try AskSpan.resolve(range, defaultDays: 14, now: now, zone: clock.timeZone)
        let days = span.dayList(in: clock.timeZone)
        let board = board(project, reaching: span.first, zone: clock.timeZone)
        var read = AskOutput.Daily()
        var values: [String: [AskDay: Double]] = [:]
        for day in days {
            let parts = parts(measure, day: board[day], project: project, platform: platform)
            let bucket = partition(parts, breakdown, measure: measure, project: project, day: day)
            read.total[day] = bucket.total
            for (name, value) in bucket.values { values[name, default: [:]][day] = value }
        }
        if measure.isAdditive && values.count > AskQueries.dailyTop {
            let totals = values.mapValues { $0.values.reduce(0, +) }
            let ranked = values.keys.sorted { (totals[$0]!, $1) > (totals[$1]!, $0) }
            for name in ranked.prefix(AskQueries.dailyTop) { read.values[name] = values[name] }
            for name in ranked.dropFirst(AskQueries.dailyTop) {
                read.values[AskQueries.other, default: [:]].merge(values[name]!, uniquingKeysWith: +)
            }
        } else {
            read.values = values
        }
        let scan = AskQueries.scan(measure, settings: project.metrics)
        let query = scan.map { AskQueries.daily($0, settings: project.metrics, span: span, breakdown: breakdown, platform: platform, clock: clock) }
        return AskOutput.daily(read, measure: measure, project: project, span: span, breakdown: breakdown, platform: platform, query: query)
    }

    func window(_ measure: AskMeasure, window: AskWindow, range: AskRange, breakdown: AskBreakdown, platform: String?, project: Project) throws(ToolInvalid) -> AskOutcome {
        if let unavailable = AskRun.unavailable(measure, in: project) { return unavailable }
        let measure = try checked(measure, project: project)
        let clock = clock(project)
        let zone = clock.timeZone
        let pair = try AskWindowPair.resolve(window, range: range, clock: clock)
        let board = board(project, reaching: pair.previous.first, zone: zone)
        let event = countedEvent(measure, project: project)
        // First appearances and single-send events (e.g. signup) have no repeats to subtract.
        let unique = event.map { name in
            DemoWorld.askEvents(project.id).first { $0.name == name }?.peopleShare == 1
        } ?? (measure.metric == .newUsers)
        // Establish one population for the whole window before narrowing it to a platform or a group.
        // Reuse the card's people scale for event occurrences, without deduplicating the occurrences.
        func count(_ span: AskSpan, card: Double?, upTo share: Double = 1, counting: AskMeasure = measure) -> (total: Double, values: [String: Double]) {
            let days = span.dayList(in: zone)
            func allPlatforms(_ metric: AskMeasure) -> [[String: Double]] {
                days.map { parts(metric, day: board[$0], project: project, platform: nil) }
            }
            var rows = allPlatforms(counting)
            let daysCount = Double(days.count)
            let distinct = unique ? 1 : Self.distinct(daysCount) / daysCount
            var people = counting
            people.people = true
            let splitSends = counting.metric == .event && !counting.people && !unique && (card != nil || share != 1)
            let base = splitSends ? allPlatforms(people) : rows
            let population = base.reduce(0.0) { $0 + $1.values.reduce(0, +) } * distinct
            var scale = share
            if let card, population > 0 { scale = card / population }
            let peopleScale = scale * distinct
            if !counting.isAdditive { scale = peopleScale }
            if scale != 1 {
                // Round cumulative counts in fixed platform and day order so even small parts add up.
                func take(_ value: Double, from running: inout Double) -> Double {
                    let before = running.rounded()
                    running += value
                    return running.rounded() - before
                }
                // A sender contributes one occurrence first. The remaining occurrences continue
                // from the end of that allocation so their rounding cannot take a sender's place.
                var running = 0.0, repeats = population * scale
                for name in Set(rows.flatMap { $0.keys }).sorted() {
                    for index in rows.indices {
                        guard let value = rows[index][name] else { continue }
                        let scaled = value * scale
                        if splitSends {
                            let first = (base[index][name] ?? 0) * peopleScale
                            rows[index][name] = take(first, from: &running) + take(scaled - first, from: &repeats)
                        } else {
                            rows[index][name] = counting.metric == .revenue ? scaled : take(scaled, from: &running)
                        }
                    }
                }
            }
            var total = 0.0, values: [String: Double] = [:]
            for (day, row) in zip(days, rows) {
                let bucket = partition(selected(row, platform: platform), breakdown, measure: counting, project: project, day: day)
                total += bucket.total
                values.merge(bucket.values, uniquingKeysWith: +)
            }
            return (total, values)
        }
        let sameTime = pair.sameTime ? fraction(clock) : 1
        let totals = card(measure, window: window, project: project)
        let current = count(pair.current, card: totals?.0)
        let previous = count(pair.previous, card: totals?.1, upTo: sameTime)
        var read = AskOutput.Window(current: current.total, previous: previous.total)
        let names = Set(current.values.keys).union(previous.values.keys)
        if measure.includesEventCounts {
            var events = measure
            events.people = false
            let eventsNow = count(pair.current, card: totals?.0, counting: events)
            let eventsBefore = count(pair.previous, card: totals?.1, upTo: sameTime, counting: events)
            read.eventCounts[""] = (Int(eventsNow.total), Int(eventsBefore.total))
            for name in names {
                read.eventCounts[name] = (Int(eventsNow.values[name] ?? 0), Int(eventsBefore.values[name] ?? 0))
            }
        }
        read.rows = names.map {
            ($0, current.values[$0] ?? 0, previous.values[$0] ?? 0)
        }
        read.rank(measure)
        let scan = AskQueries.scan(measure, settings: project.metrics)
        let query = scan.map { AskQueries.window($0, settings: project.metrics, pair: pair, breakdown: breakdown, platform: platform, includeEventCounts: measure.includesEventCounts) }
        return AskOutput.window(read, measure: measure, project: project, window: window, pair: pair, breakdown: breakdown, platform: platform, now: now, query: query)
    }

    /// The card's own numbers where the window is one the card shows, so the answer matches the card.
    private func card(_ measure: AskMeasure, window: AskWindow, project: Project) -> (Double, Double)? {
        guard measure.filters.isEmpty else { return nil }
        let sameEvent = measure.metric == .event && measure.event.map { project.metrics.newUsers == .event($0) } == true
        let metric: Metric? = switch (sameEvent ? .newUsers : measure.metric, window) {
        case (.activeUsers, .today): .activeToday
        case (.activeUsers, .last7): .activeWeek
        case (.newUsers, .today): .newUsers
        case (.newUsers, .last7): .newWeek
        default: nil
        }
        guard let metric, let snapshot = world.snapshot(for: project),
              let current = snapshot.values[metric], let previous = snapshot.previous[metric] else { return nil }
        return (current, previous)
    }

    func retention(_ arguments: RetentionTool.Arguments, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil, pace(project) != nil else { return AskRun.noPostHog() }
        try arguments.check(project.metrics)
        var arguments = arguments
        let entry = arguments.entryEvent(project.metrics)
        if let event = entry, !arguments.startFilters.isEmpty { arguments.startFilters = try catalog(event, project: project).check(arguments.startFilters) }
        let returning = arguments.returning ?? project.metrics.activityEvent
        if let event = returning, !arguments.returnFilters.isEmpty { arguments.returnFilters = try catalog(event, project: project).check(arguments.returnFilters) }
        let clock = clock(project)
        let span = try arguments.dates(clock: clock, mondays: mondays)
        let starts = span.cohortWeeks(mondays: mondays, zone: clock.timeZone)
        let weeks = arguments.weeks
        let firstWeek = [DemoWorld.lumenId: 0.42, DemoWorld.ferryId: 0.35, DemoWorld.atlasId: 0.28][project.id] ?? 0.3
        let board = board(project, reaching: span.first, zone: clock.timeZone)
        let measure = AskMeasure(entry == nil ? .newUsers : .event, event: entry, filters: arguments.startFilters)
        let repeated = DemoWorld.askEvents(project.id).contains { $0.name == entry && $0.peopleShare < 1 }
        let days = Double(span.days)
        let firstShare = repeated ? Self.distinct(days) / days : 1
        let returnShare = share(returning, arguments.returnFilters, project: project)
            * (arguments.returnSurface == nil || arguments.returnSurface == arguments.entrySurface ? 1 : 0.5)
        let today = AskDay(now, in: clock.timeZone)
        var read = AskOutput.Retention()
        for week in starts {
            let first = max(week, span.first), last = min(week.adding(days: 6, in: clock.timeZone), span.last)
            let joined = first.days(through: last)
            let sizes = (0..<joined).map { offset in
                let day = first.adding(days: offset, in: clock.timeZone)
                return parts(measure, day: board[day], project: project, platform: arguments.entrySurface).values.reduce(0, +)
            }
            let size = Int((sizes.reduce(0, +) * firstShare).rounded())
            if arguments.byDay {
                var cells = [0: (eligible: size, back: 0)]
                for day in AskQueries.retentionDays.dropFirst() {
                    let over = max(0, min(joined, first.days(through: today) - day - 1))
                    let eligible = size * over / joined
                    guard eligible > 0 else { continue }
                    cells[day] = (eligible, Int(Double(eligible) * returnShare * firstWeek * 0.8 * pow(Double(day), -0.55)))
                }
                read.days[week] = cells
            } else {
                var cells = [0: size]
                let age = (week.days(through: today) - 1) / 7
                for later in 1..<weeks where later <= age {
                    let partial = later == age ? 0.6 : 1
                    cells[later] = Int(Double(size) * returnShare * firstWeek * pow(Double(later), -0.5) * partial)
                }
                read.cohorts[week] = cells
            }
        }
        let query = AskQueries.retention(settings: project.metrics, span: span, mode: mondays ? 1 : 0, clock: clock, arguments: arguments)
        return AskOutput.retention(read, arguments, project: project, span: span, clock: clock, mondays: mondays, query: query)
    }

    func engagement(_ arguments: EngagementTool.Arguments, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil, let pace = pace(project) else { return AskRun.noPostHog() }
        try AskQueries.check(platform: arguments.platform, settings: project.metrics)
        let clock = clock(project)
        let span = try EngagementTool.span(arguments.range, now: now, zone: clock.timeZone)
        let shares = DemoWorld.shares(project.id, counting: project.metrics.surfaces)
        // Apps are opened more often and for longer than the web; a third of web days are a glance.
        func row(_ platform: String, share: Double) -> AskOutput.Engagement {
            let app = platform == "ios" || platform == "android"
            let daily = pace.activePerDay * share
            let personDays = Int(daily * Double(span.days))
            let people = Int(daily * (app ? 2.6 : 3.4) * min(4, sqrt(Double(span.days) / 7)))
            return AskOutput.Engagement(platform: platform, personDays: personDays, people: max(1, people), sessions: Int(Double(personDays) * (app ? 2.4 : 1.5)),
                                        mean: app ? 11.8 : 6.4, median: app ? 4.2 : 1.6, p90: app ? 31 : 17, short: Int(Double(personDays) * (app ? 0.18 : 0.34)))
        }
        let parts = shares.filter { arguments.platform == nil || $0.key == arguments.platform }.sorted { $0.value > $1.value }.map { row($0.key, share: $0.value) }
        var rows = parts
        if arguments.platform == nil {
            let days = parts.reduce(0) { $0 + $1.personDays }
            rows.insert(AskOutput.Engagement(platform: "", total: true, personDays: Int(Double(days) * 0.93), people: Int(Double(parts.reduce(0) { $0 + $1.people }) * 0.9),
                                             sessions: parts.reduce(0) { $0 + $1.sessions }, mean: 9.1, median: 2.8, p90: 26, short: Int(Double(days) * 0.24)), at: 0)
        }
        let query = AskQueries.engagement(settings: project.metrics, span: span, platform: arguments.platform, clock: clock)
        return AskOutput.engagement(rows, project: project, span: span, platform: arguments.platform, query: query)
    }

    func funnel(_ steps: [AskStep], range: AskRange, windowDays: Int, byWeek: Bool, throughEnd: Bool, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil else { return AskRun.noPostHog() }
        guard !throughEnd, steps.allSatisfy({ $0.platform == nil }) else {
            throw ToolInvalid(detail: "Demo events have no per-step sender or completion timestamp.")
        }
        let clock = clock(project)
        let zone = clock.timeZone
        let span = try AskSpan.resolve(range, defaultDays: 28, now: now, zone: zone)
        var steps = steps
        for index in steps.indices { steps[index].filters = try catalog(steps[index].event, project: project).check(steps[index].filters) }
        let events = DemoWorld.events[project.id] ?? []
        func people(_ step: AskStep) -> Double {
            (events.first { $0.name == step.event }.map { $0.perDay * $0.peopleShare } ?? 0) * share(step.event, step.filters, project: project)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let board = board(project, reaching: span.first, zone: zone)
        let typical = max(1, pace(project)?.activePerDay ?? 1)
        var weeks: [(week: AskDay, steps: [Int])] = []
        var start = LiveProvider.weekStart(of: span.start, mondays: mondays, zone: zone)
        while start < span.end {
            let next = calendar.date(byAdding: .day, value: 7, to: start)!
            let days = (min(next, span.end, max(now, span.start)).timeIntervalSince(max(start, span.start))) / 86_400
            // As busy as the demo's days that week.
            let active = span.dayList(in: zone).filter { (start..<next).contains($0.start(in: zone)) }.compactMap { board[$0] }
            let level = active.isEmpty ? 1 : active.reduce(0) { $0 + Double($1.active.values.reduce(0, +)) } / Double(active.count) / typical
            var count = people(steps[0]) * Self.distinct(max(0, days)) * level
            var row = [Int(count.rounded())]
            for (before, step) in zip(steps, steps.dropFirst()) {
                count *= people(before) > 0 ? min(0.85, max(0.04, people(step) / people(before) * 0.7)) : 0
                row.append(Int(count.rounded()))
            }
            if row[0] > 0 { weeks.append((AskDay(start, in: zone), row)) }
            start = next
        }
        let query = AskQueries.funnel(steps: steps, span: span, windowDays: windowDays, mode: mondays ? 1 : 0, clock: clock, settings: project.metrics)
        return AskOutput.funnel(weeks, steps: steps.map(\.label), project: project, span: span, windowDays: windowDays, byWeek: byWeek, mondays: mondays, now: now, query: query)
    }

    func traffic(_ range: AskRange, breakdown: AskTrafficBreakdown, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard project.posthog != nil else { return AskRun.noPostHog() }
        let clock = clock(project)
        let span = try AskSpan.resolve(range, defaultDays: 7, now: now, zone: clock.timeZone)
        let days = Double(span.days - (span.partialDay == nil ? 0 : 1)) + (span.partialDay == nil ? 0 : fraction(clock))
        let perDay = Self.visitorsPerDay[project.id] ?? 0
        let visitors = perDay * Self.distinct(days), sessions = perDay * 1.35 * days
        let shares = switch breakdown {
        case .referringDomain: Self.referrers[project.id] ?? []
        case .utmSource: Self.campaigns[project.id] ?? []
        case .country: Self.countries[project.id] ?? []
        }
        var read = AskOutput.Traffic(visitors: Int(visitors), sessions: Int(sessions))
        read.rows = shares.prefix(AskQueries.windowTop).map { ($0.0, Int(visitors * $0.1), Int(sessions * $0.1)) }
        read.more = shares.count > AskQueries.windowTop
        return AskOutput.traffic(read, project: project, span: span, breakdown: breakdown, query: AskQueries.traffic(breakdown, span: span))
    }

    // MARK: Counting

    /// Distinct people over `days` days against one day's: most come back, so far fewer than the days' sum.
    static func distinct(_ days: Double) -> Double { days <= 1 ? days : pow(days, 0.63) }

    /// The demo's history reaching back to `first`, by day: 60 days when that is enough, so the same day reads the
    /// same in every answer.
    func board(_ project: Project, reaching first: AskDay, zone: TimeZone) -> [AskDay: ProjectBoard.Day] {
        let needed = first.days(through: AskDay(now, in: zone))
        let board = world.board(for: project.id, days: needed <= 60 ? 60 : min(needed, 400), total: nil)
        return Dictionary(board.days.map { (AskDay($0.day, in: zone), $0) }, uniquingKeysWith: { $1 })
    }

    /// Replay the same simulated orders the revenue tab uses. Fixed product proportions and
    /// dividing revenue by a typical price both lose the signal of a promotion.
    func salesDay(_ day: AskDay, project: Project, zone: TimeZone) -> RevenueDetail.Day {
        guard let book = world.books.first(where: { $0.projectId == project.id }) else { return .init() }
        let offset = 1 - day.days(through: AskDay(now, in: zone))
        if offset == 0 { return DemoWorld.day(book.orders) }
        let date = Calendar.current.date(byAdding: .day, value: offset, to: world.dayStart)!
        return DemoWorld.day(DemoWorld.history(project.id, day: date, today: world.dayStart, pace: book.pace))
    }

    private func ordersByPlatform(_ day: ProjectBoard.Day, project: Project, shares: [String: Double]) -> [String: Double] {
        let zone = AskOutput.zone(project)
        let date = AskDay(day.day, in: zone)
        let count = salesDay(date, project: project, zone: zone).orders
        return whole(Double(count), shares.sorted { $0.key < $1.key }, day: date)
    }

    private func countedEvent(_ measure: AskMeasure, project: Project) -> String? {
        if measure.metric == .newUsers, case .event(let event) = project.metrics.newUsers { return event }
        return measure.event
    }

    /// One day of a metric by platform (surface id); on one platform only when asked.
    func parts(_ measure: AskMeasure, day: ProjectBoard.Day?, project: Project, platform: String?) -> [String: Double] {
        guard let day, let pace = pace(project) else { return [:] }
        let shares = DemoWorld.shares(project.id, counting: project.metrics.surfaces)
        // The day's level against a typical one; today's is the part of the day so far.
        let level = Double(day.active.values.reduce(0, +)) / max(1, pace.activePerDay)
        func spread(_ total: Double, whole: Bool = true) -> [String: Double] {
            shares.mapValues { whole ? (total * $0).rounded() : total * $0 }
        }
        // An event sent from one platform only stays on it.
        func sent(_ event: String?, _ total: Double) -> [String: Double] {
            guard let event, let only = DemoWorld.onlyOn[project.id]?[event] else { return spread(total) }
            return [only: total.rounded()]
        }
        let events = DemoWorld.askEvents(project.id)
        let event = countedEvent(measure, project: project)
        let parts: [String: Double] = switch measure.metric {
        case .activeUsers: day.active.mapValues(Double.init)
        case .newUsers where event == nil: day.new.mapValues(Double.init)
        case .pageviews:
            spread(events.filter { $0.name == "$pageview" || $0.name == "$screen" }.reduce(0) { $0 + $1.perDay } * level)
        case .event, .newUsers:
            // Signup events are the very same people recorded on the board, each sending exactly once.
            if event == MetricSettings.signupEvent, events.contains(where: { $0.name == event }) {
                day.new.mapValues { (Double($0) * share(event, measure.filters, project: project)).rounded() }
            } else {
                sent(event, (events.first { $0.name == event }.map { $0.perDay * level * (measure.people ? $0.peopleShare : 1) } ?? 0)
                    * share(event, measure.filters, project: project))
            }
        case .revenue: spread(day.revenue ?? 0, whole: false)
        case .orders: ordersByPlatform(day, project: project, shares: shares)
        }
        return selected(parts, platform: platform)
    }

    private func selected(_ parts: [String: Double], platform: String?) -> [String: Double] {
        switch platform {
        case "app:mobile": return parts.filter { $0.key == "ios" || $0.key == "android" }
        case "app:ios": return parts.filter { $0.key == "ios" }
        case "app:android": return parts.filter { $0.key == "android" }
        case let name?: return parts.filter { $0.key == name }
        case nil: return parts
        }
    }

    /// A day's platform parts split by `breakdown`; empty without one.
    /// `total` sends shared out in whole numbers that add up to it, each day from its own starting point: a rare
    /// event's one send a day lands on each value about as often as its share over the days, instead of rounding to
    /// none in every day.
    private func whole(_ total: Double, _ shares: [(String, Double)], day: AskDay) -> [String: Double] {
        let position = day.start(in: .gmt).timeIntervalSince1970 / 86_400 * 0.618_034
        let offset = position - position.rounded(.down)
        // Allocate from the remainder. One more send adds either zero or one to each
        // bucket, so a larger occurrence count cannot give a group fewer than its people.
        var values: [String: Double] = [:], left = total, weight = 1.0
        for (index, item) in shares.enumerated() {
            let (name, share) = item
            let amount: Double
            if index == shares.count - 1 || share >= weight {
                amount = left
            } else {
                let phase = (offset / weight).truncatingRemainder(dividingBy: 1)
                amount = (left * (share / weight) + phase).rounded(.down)
            }
            values[name, default: 0] += amount
            left -= amount
            weight -= share
        }
        return values
    }

    /// Only in the synthetic world are the assigned shares mutually exclusive. Real totals come from ROLLUP.
    private func partition(_ parts: [String: Double], _ breakdown: AskBreakdown, measure: AskMeasure, project: Project, day: AskDay)
        -> (total: Double, values: [String: Double]) {
        var values = split(parts, breakdown, measure: measure, project: project, day: day)
        guard measure.groupsOnly else { return (parts.values.reduce(0, +), values) }
        values.removeValue(forKey: AskQueries.missing)
        values.removeValue(forKey: AskQueries.other)
        return (values.values.reduce(0, +), values)
    }

    private func split(_ parts: [String: Double], _ breakdown: AskBreakdown, measure: AskMeasure, project: Project, day: AskDay) -> [String: Double] {
        let total = parts.values.reduce(0, +)
        if measure.metric.isRevenue, breakdown == .country || breakdown == .product {
            let sales = salesDay(day, project: project, zone: AskOutput.zone(project))
            let source = sales.split[breakdown == .country ? .country : .plan] ?? [:]
            if measure.metric == .orders {
                guard sales.orders > 0 else { return [:] }
                let weights = source.sorted { $0.key < $1.key }.map { ($0.key, Double($0.value.orders) / Double(sales.orders)) }
                return whole(total.rounded(), weights, day: day)
            }
            let factor = sales.revenue == 0 ? 1 : total / sales.revenue
            return source.mapValues { $0.revenue * factor }
        }
        switch breakdown {
        case .none, .product: return [:]
        case .platform: return parts
        case .country: return whole(total, Self.countries[project.id] ?? [], day: day)
        case .property:
            let shares = propertyShares(measure, project: project).map { (AskGroup.name($0.0, groups: measure.groups), $0.1) }
            return whole(total, shares, day: day)
        case .appVersion:
            var values: [String: Double] = [:]
            for (platform, value) in parts {
                guard let versions = Self.versions[project.id]?[platform] else {
                    values[AskQueries.missing, default: 0] += value
                    continue
                }
                // The same whole counts back both individual versions and their named groups.
                let shares = versions.map { (AskGroup.name($0.0, groups: measure.groups, sdk: Self.sdk[platform]), $0.1) }
                if measure.metric == .revenue {
                    for (name, share) in shares { values[name, default: 0] += value * share }
                } else {
                    values.merge(whole(value, shares, day: day), uniquingKeysWith: +)
                }
            }
            return values
        }
    }

    // MARK: RevenueCat

    func revenue(_ range: AskRange, chart: AskRevenueChart, project: Project) throws(ToolInvalid) -> AskOutcome {
        guard let link = project.revenueCat, let pace = pace(project) else { return AskRun.noRevenueCat() }
        let span = try AskSpan.resolve(range, defaultDays: 28, now: now, zone: TimeZone(identifier: "UTC")!)
        let query = AskRun.revenueQuery(projectId: link.projectId, span: span)
        if world.scenario == .failure {
            let error = SourceError.http(.revenueCat, 503, String(localized: "服务暂时不可用", bundle: .module))
            return AskRun.failed(.revenueCat, error, query: query)
        }
        let snapshot = world.snapshot(for: project)
        let mrr = snapshot?.values[.mrr] ?? 0, actives = snapshot?.values[.activeSubscriptions] ?? 0
        let zone = Calendar.current.timeZone
        let board = board(project, reaching: span.first, zone: zone)
        let recent = board.filter { $0.key.days(through: AskDay(now, in: zone)) <= 28 }
        var read = AskOutput.Revenue()
        read.overview = [
            "mrr": mrr, "active_subscriptions": actives, "active_trials": snapshot?.values[.activeTrials] ?? 0,
            "revenue": snapshot?.values[.revenueLast28Days] ?? 0,
            "new_customers": Double(recent.values.reduce(0) { $0 + $1.new.values.reduce(0, +) }),
            "active_users": (pace.activePerDay * Self.distinct(28)).rounded()
        ]
        let days = span.dayList(in: TimeZone(identifier: "UTC")!)
        for (index, day) in days.enumerated() {
            guard let entry = board[day] else { continue }
            let sales = salesDay(day, project: project, zone: .gmt)
            let growth = 0.85 + 0.15 * Double(index + 1) / Double(days.count)
            read.days[day.description] = [
                "revenue": sales.revenue,
                "transactions": Double(sales.orders),
                "new customers": Double(entry.new.values.reduce(0, +)),
                "actives": (actives * growth).rounded(),
                "mrr": (mrr * growth * 100).rounded() / 100,
                "refunded transactions": Double(sales.refunds),
                "refunded revenue": sales.refunded.revenue
            ]
        }
        return AskOutput.revenue(read, project: project, span: span, chart: chart, query: query)
    }

    /// `revenue_breakdown` from the 30 days the demo's 收入 tab shows.
    func sales(_ input: RevenueBreakdownTool.Arguments, project: Project) throws(ToolInvalid) -> AskOutcome {
        let zone: TimeZone = project.revenueConnector == .posthog ? AskOutput.zone(project) : .gmt
        let window = try AskSales.Window(input, zone: zone, now: now)
        return AskSales.run(world.revenueDetail(for: project)?.days ?? [], project: project, window: window,
                            split: input.split, coversHistory: true)
    }

    // MARK: Stores

    /// The reviews and listings the app keeps, or the demo world's when it has kept none yet.
    func held(_ project: Project, cache: RefreshCache) -> RefreshCache {
        var held = cache
        if held.reviews[project.id] == nil { held.reviews[project.id] = world.reviews.filter { $0.projectId == project.id } }
        if held.listings[project.id] == nil { held.listings[project.id] = world.listings(for: project, at: now) }
        return held
    }
}
