import Foundation

/// Reads real accounts. Each platform is fetched concurrently and fails on its own: a broken RevenueCat key never
/// stops the PostHog numbers from updating.
public struct LiveProvider: DataProvider {
    private let stripeHistory = StripeHistory()
    public var tokens: TokenBroker
    public var http: HTTPClient
    public var now: @Sendable () -> Date
    /// The phone's country (ISO alpha-2): where Google Play's rating is looked for first.
    public var home: String?

    public init(tokens: TokenBroker, http: HTTPClient = HTTPClient(), home: String? = Locale.current.region?.identifier, now: @escaping @Sendable () -> Date = { Date() }) {
        self.tokens = tokens
        self.http = http
        self.home = home?.lowercased()
        self.now = now
    }

    // MARK: Clients

    func withPostHog<T: Sendable>(_ connectionId: UUID, _ body: @Sendable (PostHogClient) async throws -> T) async throws -> T {
        try await body(tokens.posthogClient(connectionId, http: http))
    }

    func withGoogle<T: Sendable>(_ connectionId: UUID, _ body: @Sendable (GooglePlayClient) async throws -> T) async throws -> T {
        try await tokens.withGoogle(connectionId, http: http, body)
    }

    func revenueCat(_ connectionId: UUID) async throws -> RevenueCatClient {
        RevenueCatClient(secretKey: try await tokens.revenueCatKey(connectionId), http: http)
    }

    func appStore(_ connectionId: UUID) async throws -> AppStoreConnectClient {
        AppStoreConnectClient(token: try await tokens.appStoreToken(connectionId), http: http)
    }

    // MARK: Refresh

    private enum Part: Sendable {
        case values([Metric: Double])
        case previous([Metric: Double])
        case dailyActive([Int])
        case firstSeen(PostHogParsing.FirstSeen)
        case surfaceDays([SurfaceNumbers])
        case surfaceMonth([String: Int])
        /// The days of each surface that follows a dashboard chart, by surface id.
        case surfaceBoards([String: [Int]])
        case revenueSource(ConnectorID)
        case timeZone(String)
        case currency(String)
        case userTally(UserTally)
        case reviews(ConnectorID, [Review])
        case deletedReviews(Set<String>)
        case failure(SourceFailure)
        /// An hourly metric could not be read; the next refresh tries again, and the card keeps the last value.
        case hourlyFailed
    }

    public func refresh(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?, kept: [Review]) async -> RefreshResult {
        let clock = ProjectClock(now: RefreshNetwork.current?.date ?? now(), timeZoneIdentifier: project.posthog?.timeZone)
        let wanted = metrics.filter { $0.isAvailable(in: project) && !$0.isReading }
        // Hourly numbers read under other counting or scope are read again, not kept for the rest of the hour.
        let current = previous.flatMap { $0.countedAs == project.metrics.inEffect ? $0 : nil }
        let readHourly = current?.needsHourlyRead(wanted, at: clock.now) ?? wanted.contains(where: \.isHourly)
        let lookUp = project.googlePlay == nil ? [] : Review.toLookUp(kept, now: clock.now)
        let publicReviews = previous?.needsPublicReviewsRead(at: clock.now) ?? true
        // A card that just started showing each surface's month, or a row newly split by system, reads it now rather
        // than at the next hour.
        let readMonth = readHourly || (project.card.perSurface == .activeMonth && !Self.hasMonths(current, for: project))
        let (parts, counted) = await read(project, wanted: wanted, clock: clock, readHourly: readHourly, readMonth: readMonth, reviews: project.hasStore, publicReviews: publicReviews, lookUp: lookUp, tally: current?.userTally)
        var result = Self.assemble(parts, project: counted, wanted: wanted, clock: clock, readHourly: readHourly)
        if counted.metrics.surfaces != project.metrics.surfaces { result.surfaces = counted.metrics.surfaces }
        if project.appStore?.connectionId == nil, result.reviews[.appStore] != nil { result.snapshot.publicReviewsReadAt = clock.now }
        return result
    }

    /// Whether `snapshot` has the month of each surface row the card shows, and of its systems where it is split.
    static func hasMonths(_ snapshot: ProjectSnapshot?, for project: Project) -> Bool {
        project.surfaceRows(in: snapshot).allSatisfy { surface in
            let rows = snapshot?.surfaces.filter { $0.id == surface.id && $0.month != nil } ?? []
            let split = surface.splitBySystem && surface.rule.spansSystems
            return rows.contains { $0.system.isEmpty } && (!split || rows.contains { !$0.system.isEmpty })
        }
    }

    public func measure(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?) async throws -> [Metric: Double] {
        let clock = ProjectClock(now: now(), timeZoneIdentifier: project.posthog?.timeZone)
        let wanted = metrics.filter { $0.isAvailable(in: project) && !$0.isReading }
        guard !wanted.isEmpty else { return try await readings(metrics, of: project) }
        async let numbers = try? readings(metrics, of: project)
        let tally = previous.flatMap { $0.countedAs == project.metrics.inEffect ? $0.userTally : nil }
        let (parts, counted) = await read(project, wanted: wanted, clock: clock, readHourly: true, readMonth: true, reviews: wanted.contains(.reviewsToAnswer), publicReviews: true, lookUp: [], tally: tally)
        let result = Self.assemble(parts, project: counted, wanted: wanted, clock: clock, readHourly: true)
        let values = result.snapshot.values.filter { wanted.contains($0.key) }.merging(await numbers ?? [:]) { $1 }
        if values.isEmpty, let failure = result.snapshot.failures.first { throw failure }
        return values
    }

    public func read(_ plan: NumberPlan) async -> NumberResults {
        let context = NumberContext(http: http, tokens: tokens, now: now())
        let outcomes = await withTaskGroup(of: NumberResults.Outcome.self) { group in
            var outcomes: [String: NumberResults.Outcome] = [:]
            for (index, request) in plan.requests.enumerated() {
                if index >= 3, let done = await group.next() { outcomes[done.request.key] = done }
                guard !Task.isCancelled else { break }
                group.addTask {
                    guard let reader = Connectors[request.connector] as? any ReadsNumbers else { return .init(request: request, values: NumberValues()) }
                    do {
                        return .init(request: request, values: try await Self.withTimeout(request.connector) { try await reader.read(request, context: context) })
                    } catch {
                        return .init(request: request, failure: Self.failure(request.connector, error))
                    }
                }
            }
            for await outcome in group { outcomes[outcome.request.key] = outcome }
            return outcomes
        }
        return NumberResults(at: context.now, outcomes: plan.requests.compactMap { outcomes[$0.key] })
    }

    /// How long one connection may take to read its numbers before the refresh goes on without them.
    static let readTimeout: Duration = .seconds(40)

    /// `body`, or a network failure of `connector` once `readTimeout` passes: a slow service never holds up the cards.
    private static func withTimeout<T: Sendable>(_ connector: ConnectorID, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: readTimeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw SourceError.network(connector, URLError(.timedOut).localizedDescription) }
            return value
        }
    }

    public func surfaces(for project: Project, detecting: Bool) async throws -> SurfaceReading {
        guard let link = project.posthog else { return SurfaceReading(surfaces: []) }
        let clock = ProjectClock(now: now(), timeZoneIdentifier: link.timeZone)
        let detected = detecting ? try await detectSurfaces(for: project) ?? [] : []
        let surfaces = project.metrics.surfaces.map { SurfaceDetection.updating($0, with: detected) } ?? detected
        guard !surfaces.isEmpty else { return SurfaceReading(surfaces: []) }
        let rows = try await withPostHog(link.connectionId) {
            try await $0.query(projectId: link.projectId, PostHogQueries.surfaceToday(project.metrics, surfaces: surfaces, clock: clock), name: "snuffle_surface_today")
        }
        return SurfaceReading(surfaces: surfaces, today: PostHogParsing.surfaceToday(rows))
    }

    /// The project's surfaces as its last 30 days of events show them (`SurfaceDetection.detect`), keeping what was
    /// left out before surfaces were found; nil when it sent nothing.
    func detectSurfaces(for project: Project) async throws -> [ProjectSurface]? {
        guard let link = project.posthog else { return nil }
        let clock = ProjectClock(now: now(), timeZoneIdentifier: link.timeZone)
        let (rows, appURLs) = try await withPostHog(link.connectionId) { client in
            async let settings = try? client.settings(projectId: link.projectId)
            let rows = try await client.query(projectId: link.projectId, PostHogQueries.sightings(clock: clock), name: "snuffle_surfaces")
            return (rows, await settings?.appURLs ?? [])
        }
        let sightings = PostHogParsing.sightings(rows)
        guard sightings.contains(where: { $0.people > 0 }) else { return nil }
        return SurfaceDetection.detect(sightings, appHosts: appURLs, legacy: project.metrics.excludedSurfaces)
    }

    public func events(for project: Project) async throws -> [EventStat] {
        guard let link = project.posthog else { return [] }
        let since = now().addingTimeInterval(-7 * 86_400)
        let rows = try await withPostHog(link.connectionId) {
            try await $0.query(projectId: link.projectId, PostHogQueries.eventStats(since: since), name: "snuffle_event_stats")
        }
        return PostHogParsing.eventStats(rows)
    }

    public func revenueEvents(for project: Project) async throws -> [RevenueEvent] {
        guard let link = project.posthog else { return [] }
        let date = now()
        return try await withPostHog(link.connectionId) { try await $0.revenueEvents(projectId: link.projectId, surfaces: project.metrics.surfaces, now: date) }
    }

    public func paymentEvents(for project: Project) async throws -> [PaymentEvent] {
        guard let link = project.posthog else { return [] }
        let date = now()
        return try await withPostHog(link.connectionId) { try await $0.paymentEvents(projectId: link.projectId, surfaces: project.metrics.surfaces, now: date) }
    }

    /// Reads every source the wanted metrics need, at once; each fails on its own. `publicReviews`: the App Store's
    /// reviews are read without a key too (hourly, `ProjectSnapshot.needsPublicReviewsRead`). `lookUp` are older Google
    /// Play reviews to look up again by id. Returns the project as counted: with its surfaces when this read found them.
    private func read(_ project: Project, wanted: Set<Metric>, clock: ProjectClock, readHourly: Bool, readMonth: Bool, reviews: Bool, publicReviews: Bool, lookUp: [Review], tally: UserTally?) async -> ([Part], Project) {
        // Run PostHog (including one-time surface detection) concurrently with Stripe, RevenueCat and the stores.
        async let posthogOutcome: ([Part], Project) = {
            guard let link = project.posthog else { return ([], project) }
            var counted = project
            var activeTally = tally
            if counted.metrics.surfaces == nil, let found = try? await self.detectSurfaces(for: counted) {
                counted.metrics.surfaces = found
                // A tally read before the surfaces were found counts other people.
                activeTally = nil
            }
            let scope = PeopleScope(counted.metrics)
            let bySurface = (!counted.surfaceRows.isEmpty && counted.card.perSurface == .activeMonth) || wanted.contains { $0.isSurface(.month) }
            async let main = self.posthogPart(counted, link: link, wanted: wanted, clock: clock, scope: scope, tally: activeTally)
            async let month: [Part] = (readMonth && (wanted.contains(.activeMonth) || bySurface))
                ? await self.posthogMonth(link: link, clock: clock, scope: scope, bySurface: bySurface)
                : []
            return (await main + month, counted)
        }()
        let otherParts = await withTaskGroup(of: [Part].self) { group in
            if project.metrics.revenue == .stripe, !wanted.isDisjoint(with: Metric.sales) {
                group.addTask {
                    do {
                        let windows = try await stripeHistory.windows(project: project, client: stripe(project), now: clock.now)
                        return [.values(windows.values), .previous(windows.previous), .revenueSource(.stripe)]
                    } catch {
                        return [.failure(Self.failure(.stripe, error))]
                    }
                }
            }
            if let link = project.revenueCat {
                if project.metrics.revenue == .revenueCat {
                    group.addTask {
                        do {
                            let client = try await self.revenueCat(link.connectionId)
                            let from = clock.now.addingTimeInterval(-Double(SalesWindows.lookbackDays - 1) * 86_400)
                            let byDay = try await client.dailySales(projectId: link.projectId, from: RevenueCatClient.utcDate(from), to: RevenueCatClient.utcDate(clock.now))
                            let windows = RevenueCatClient.windows(byDay, today: clock.now)
                            return [.values(windows.values), .previous(windows.previous), .revenueSource(.revenueCat)]
                        } catch {
                            return [.failure(Self.failure(.revenueCat, error))]
                        }
                    }
                }
                if readHourly, wanted.contains(where: { $0.source == .revenueCat }) {
                    group.addTask {
                        do {
                            let overview = try await self.revenueCat(link.connectionId).overview(projectId: link.projectId)
                            var values: [Metric: Double] = [:]
                            values[.mrr] = overview.mrr
                            values[.activeSubscriptions] = overview.activeSubscriptions.map(Double.init)
                            values[.activeTrials] = overview.activeTrials.map(Double.init)
                            values[.revenueLast28Days] = overview.revenueLast28Days
                            return [.values(values)]
                        } catch {
                            // A failed overview is a RevenueCat failure like any other, but the card keeps the last value.
                            return [.failure(Self.failure(.revenueCat, error)), .hourlyFailed]
                        }
                    }
                }
            }
            if reviews, let link = project.appStore {
                group.addTask {
                    do {
                        if let connectionId = link.connectionId {
                            return [.reviews(.appStore, try await self.appStore(connectionId).reviews(appId: link.appId, projectId: project.id))]
                        }
                        guard publicReviews, !link.countries.isEmpty else { return [] }
                        let countries = Array(link.countries.prefix(PublicAppStoreClient.reviewCountries))
                        return [.reviews(.appStore, try await PublicAppStoreClient(http: self.http).reviews(appId: link.appId, countries: countries, projectId: project.id))]
                    } catch {
                        return [.failure(Self.failure(.appStore, error))]
                    }
                }
            }
            if reviews, let link = project.googlePlay {
                group.addTask {
                    do {
                        return try await self.withGoogle(link.connectionId) { client in
                            async let listed = client.reviews(packageName: link.packageName, projectId: project.id)
                            let found = await Self.lookUp(lookUp, with: client, packageName: link.packageName, at: clock.now)
                            return [.reviews(.googlePlay, try await listed + found.reviews), .deletedReviews(found.deleted)]
                        }
                    } catch {
                        return [.failure(Self.failure(.googlePlay, error))]
                    }
                }
            }
            let charts = ChartNumber.among(wanted)
            let following = project.surfaceRows.filter { $0.chart != nil }
            if !charts.isEmpty || !following.isEmpty {
                group.addTask { await self.chartPart(project, numbers: charts, surfaces: following, clock: clock) }
            }
            var all: [Part] = []
            for await batch in group { all += batch }
            return all
        }
        let (phParts, counted) = await posthogOutcome
        return (phParts + otherParts, counted)
    }

    /// The card's numbers and surface rows taken from dashboard charts, each chart run once. A chart that fails
    /// leaves its numbers out, and the card keeps the day's last ones (`ProjectSnapshot.fillingGaps`); a surface
    /// whose chart fails shows Snuffle's own days.
    private func chartPart(_ project: Project, numbers: [ChartNumber], surfaces: [ProjectSurface], clock: ProjectClock) async -> [Part] {
        let currency = project.posthog?.baseCurrency
        let used = Set(numbers.map(\.tile) + surfaces.compactMap(\.chart))
        let tiles = project.cardCharts.filter { used.contains($0.id) }
        let shapes = await withTaskGroup(of: (Int, InsightResult.Shape?).self) { group in
            for tile in tiles {
                group.addTask { (tile.id, try? await self.run(tile, for: project, fresh: false).shape(for: tile, currency: currency)) }
            }
            var shapes: [Int: InsightResult.Shape] = [:]
            for await (id, shape) in group { shapes[id] = shape }
            return shapes
        }
        let read = ChartNumber.readings(numbers, shapes: shapes)
        let boards = surfaces.reduce(into: [String: [Int]]()) { boards, surface in
            boards[surface.id] = surface.chart.flatMap { shapes[$0]?.surfaceDays(zone: clock.timeZone, now: clock.now) }
        }
        return [.values(read.values), .previous(read.previous), .surfaceBoards(boards)]
    }

    /// Looks `reviews` up by id, together. One whose lookup fails is left for a later refresh.
    private static func lookUp(_ reviews: [Review], with client: GooglePlayClient, packageName: String, at now: Date) async -> (reviews: [Review], deleted: Set<String>) {
        await withTaskGroup(of: (String, Review??).self) { group in
            for review in reviews {
                group.addTask { (review.storeId, try? await client.review(packageName: packageName, reviewId: review.storeId, projectId: review.projectId)) }
            }
            var found: [Review] = [], deleted: Set<String> = []
            for await (id, result) in group {
                switch result {
                case .some(.some(var review)):
                    review.checkedAt = now
                    found.append(review)
                case .some(.none): deleted.insert(id)
                case .none: break
                }
            }
            return (found, deleted)
        }
    }

    /// Every PostHog number a refresh shows, in at most six queries run together: today's people, the last 14 days of
    /// activity, first use (new users and today's part of the total), event-based counts, and the total's tally when
    /// it is missing or a day behind. A failure fails them all, so the card never mixes old and new numbers.
    private func posthogPart(_ project: Project, link: PostHogLink, wanted: Set<Metric>, clock: ProjectClock, scope: PeopleScope, tally: UserTally?) async -> [Part] {
        do {
            let settings = project.metrics
            let events = wanted.filter { if case .event = $0 { true } else { false } }.sorted { $0.id < $1.id }
            let eventNewUsers: Bool = if case .event = settings.newUsers { true } else { false }
            let wantsTotal = wanted.contains(.totalUsers) || wanted.contains { $0.isSurface(.total) }
            let needsFirstSeen = wantsTotal || (!eventNewUsers && (wanted.contains(.newUsers) || wanted.contains(.newWeek)))
            // The tally is for the counting in effect; one older than a year is read from the start again.
            let yearAgo = clock.todayStart.addingTimeInterval(-Double(PostHogQueries.tallyLookbackDays) * 86_400)
            let tally = tally.flatMap { $0.before >= yearAgo && $0.before <= clock.todayStart ? $0 : nil }
            return try await withPostHog(link.connectionId) { client in
                let countsQuery = PostHogQueries.counts(settings: settings, events: events, week: eventNewUsers && wanted.contains(.newWeek), clock: clock)
                async let countsRows: [[JSONValue]] = {
                    guard let countsQuery else { return [] }
                    return try await client.query(projectId: link.projectId, countsQuery.sql, name: "snuffle_counts")
                }()
                async let todayRows = client.query(projectId: link.projectId, PostHogQueries.peopleToday(scope, clock: clock), name: "snuffle_people_today")
                // A card with a row per surface, or a number of one, reads each surface's days in the same scan as the
                // project's.
                let readsSurfaces = !project.surfaceRows.isEmpty || wanted.contains { $0.isSurface(.today) } || wanted.contains { $0.isSurface(.week) }
                let bySurface = readsSurfaces ? PostHogQueries.peopleDaysBySurface(scope, clock: clock) : nil
                async let daysRows = client.query(projectId: link.projectId, bySurface ?? PostHogQueries.peopleDays(scope, clock: clock), name: bySurface == nil ? "snuffle_people_days" : "snuffle_people_days_by_surface")
                async let firstSeenRows: [[JSONValue]]? = {
                    guard needsFirstSeen else { return nil }
                    return try await client.query(projectId: link.projectId, PostHogQueries.firstSeen(scope, clock: clock), name: "snuffle_first_seen")
                }()
                async let tallyRows: [[JSONValue]]? = {
                    guard wantsTotal, tally?.before != clock.todayStart else { return nil }
                    if let tally {
                        return try await client.query(projectId: link.projectId, PostHogQueries.tallyMove(since: tally.before, scope, clock: clock), name: "snuffle_tally_move")
                    }
                    return try await client.query(projectId: link.projectId, PostHogQueries.tally(before: clock.todayStart, scope), name: "snuffle_tally")
                }()
                // Read alongside the queries, so it costs no extra wait; a failure here never fails the numbers.
                async let settingsRead = try? client.settings(projectId: link.projectId)

                var parts: [Part] = []
                if let countsQuery, let row = try await countsRows.first {
                    let counts = PostHogParsing.counts(row, columns: countsQuery.columns)
                    parts += [.values(counts.values), .previous(counts.previous)]
                    if case .posthogEvent = settings.revenue { parts.append(.revenueSource(.posthog)) }
                }
                let days = try await daysRows
                let split = bySurface == nil ? nil : PostHogParsing.bySurface(days)
                let people = PostHogParsing.people(today: try await todayRows.first ?? [], days: split?.total ?? days.first ?? [])
                parts += [.values(people.values), .previous(people.previous), .dailyActive(people.daily)]
                if let split { parts.append(.surfaceDays(PostHogParsing.surfaceDays(split.rows))) }
                if let rows = try await firstSeenRows { parts.append(.firstSeen(PostHogParsing.firstSeen(rows))) }
                if let rows = try await tallyRows {
                    let counts = PostHogParsing.platformCounts(rows)
                    parts.append(.userTally(tally.map { $0.moved(adding: counts, to: clock.todayStart) } ?? UserTally(byPlatform: counts, before: clock.todayStart)))
                } else if let tally {
                    parts.append(.userTally(tally))
                }
                let read = await settingsRead
                if let zone = read?.timeZone { parts.append(.timeZone(zone)) }
                if let currency = read?.baseCurrency { parts.append(.currency(currency)) }
                return parts
            }
        } catch {
            return [.failure(Self.failure(.posthog, error))]
        }
    }

    /// People active over the last 30 days, and each surface's when the card shows them: a month's scan, so hourly
    /// only.
    private func posthogMonth(link: PostHogLink, clock: ProjectClock, scope: PeopleScope, bySurface: Bool) async -> [Part] {
        do {
            let grouped = bySurface ? PostHogQueries.monthBySurface(scope, clock: clock) : nil
            let rows = try await withPostHog(link.connectionId) {
                try await $0.query(projectId: link.projectId, grouped ?? PostHogQueries.month(scope, clock: clock), name: grouped == nil ? "snuffle_month" : "snuffle_month_by_surface")
            }
            guard grouped != nil else { return [.values([.activeMonth: rows.first?.first?.double ?? 0])] }
            let split = PostHogParsing.bySurface(rows)
            let months = Dictionary(split.rows.map { ("\($0.id)/\($0.system)", $0.values.first?.int ?? 0) }, uniquingKeysWith: max)
            return [.values([.activeMonth: split.total.first?.double ?? 0]), .surfaceMonth(months)]
        } catch {
            return [.hourlyFailed]
        }
    }

    private static func assemble(_ parts: [Part], project: Project, wanted: Set<Metric>, clock: ProjectClock, readHourly: Bool) -> RefreshResult {
        var snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: clock.now, dayStart: clock.todayStart)
        var reviews: [ConnectorID: [Review]] = [:]
        var deletedReviews: Set<String> = []
        var hourlyFailed = false
        var zone: String?
        var currency: String?
        var firstSeen: PostHogParsing.FirstSeen?
        var months: [String: Int]?
        var boards: [String: [Int]] = [:]
        var surfacesRead = false
        for part in parts {
            switch part {
            case .values(let values): snapshot.values.merge(values) { $1 }
            case .previous(let values): snapshot.previous.merge(values) { $1 }
            case .dailyActive(let days): snapshot.dailyActive = days
            case .firstSeen(let seen): firstSeen = seen
            case .surfaceDays(let surfaces): snapshot.surfaces = surfaces; surfacesRead = true
            case .surfaceMonth(let read): months = read
            case .surfaceBoards(let read): boards = read
            case .revenueSource(let platform): snapshot.revenueSource = platform
            case .timeZone(let identifier): zone = identifier
            case .currency(let code): currency = code
            case .userTally(let tally): snapshot.userTally = tally
            case .reviews(let platform, let list): reviews[platform] = list
            case .deletedReviews(let ids): deletedReviews.formUnion(ids)
            case .hourlyFailed: hourlyFailed = true
            case .failure(let failure): snapshot.failures.append(failure)
            }
        }
        if let firstSeen {
            if project.metrics.newUsers == .firstSeen {
                snapshot.values[.newUsers] = Double(firstSeen.today)
                snapshot.previous[.newUsers] = Double(firstSeen.yesterday)
                snapshot.values[.newWeek] = Double(firstSeen.week)
                snapshot.previous[.newWeek] = Double(firstSeen.weekBefore)
            }
            // Everyone counted before today, plus today's first-timers.
            if let tally = snapshot.userTally {
                snapshot.values[.totalUsers] = Double(tally.people + firstSeen.today)
                snapshot.previous[.totalUsers] = Double(tally.people)
                snapshot.platforms = PlatformCount.sorted(tally.byPlatform.merging(firstSeen.todayByPlatform, uniquingKeysWith: +))
            }
        }
        if let months {
            for index in snapshot.surfaces.indices {
                snapshot.surfaces[index].month = months["\(snapshot.surfaces[index].id)/\(snapshot.surfaces[index].system)"]
            }
        }
        // Each surface's own numbers, from the rows read by surface and the tally by the surface each person was
        // first seen on. A surface nobody used reads as none.
        for metric in wanted {
            guard case .surface(let id, let number) = metric else { continue }
            let row = snapshot.surfaces.first { $0.id == id && $0.system.isEmpty }
            switch number {
            case .total:
                guard let tally = snapshot.userTally, let firstSeen else { continue }
                let before = tally.byPlatform[id] ?? 0
                snapshot.values[metric] = Double(before + (firstSeen.todayByPlatform[id] ?? 0))
                snapshot.previous[metric] = Double(before)
            case .today:
                if surfacesRead { snapshot.values[metric] = Double(row?.daily.last ?? 0) }
            case .week:
                if surfacesRead {
                    snapshot.values[metric] = Double(row?.week ?? 0)
                    snapshot.previous[metric] = Double(row?.weekBefore ?? 0)
                }
            case .month:
                if let months { snapshot.values[metric] = Double(months["\(id)/"] ?? 0) }
            }
        }
        // A surface nobody was seen on has no row of its own. When its days could not be read at all, the rows are
        // left for the previous snapshot's (`ProjectSnapshot.fillingGaps`).
        for (id, days) in boards {
            if let index = snapshot.surfaces.firstIndex(where: { $0.id == id && $0.system.isEmpty }) {
                snapshot.surfaces[index].board = days
            } else if surfacesRead {
                snapshot.surfaces.append(SurfaceNumbers(id: id, daily: [], week: 0, board: days))
            }
        }
        if readHourly && !hourlyFailed {
            snapshot.hourlyReadAt = clock.now
            snapshot.hourlyRead = wanted.filter(\.isHourly)
        }
        // What the stores that answered have to answer; `RefreshCache.land` counts again with the reviews kept, and
        // `fillingGaps` keeps the last count when no store answered at all.
        if !reviews.isEmpty { snapshot.values[.reviewsToAnswer] = Double(reviews.values.joined().count { $0.isRecentlyUnanswered(at: clock.now) }) }
        snapshot.failures.sort { $0.connector.rawValue < $1.connector.rawValue }
        snapshot.countedAs = project.metrics.inEffect
        return RefreshResult(snapshot: snapshot, reviews: reviews, deletedReviews: deletedReviews, posthogTimeZone: zone, posthogCurrency: currency)
    }

    static func failure(_ connector: ConnectorID, _ error: Error) -> SourceFailure {
        SourceFailure(connector: connector, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, kind: FailureKind(error))
    }

    // MARK: Detail screens

    public func revenueDetail(for project: Project, previous: RevenueDetail?) async throws -> RevenueDetail? {
        guard project.metrics.revenue != .none || project.revenueCat != nil || project.stripe != nil else { return nil }
        let now = now()
        async let subscriptions = subscriptions(for: project, previous: previous?.subscriptions, now: now)
        async let stripeCounts: StripeSubscriptions? = {
            guard project.stripe != nil else { return nil }
            if let saved = previous?.stripeSubscriptions, now.timeIntervalSince(saved.readAt) < RevenueDetail.subscriptionsStay { return saved }
            return try? await stripe(project).subscriptions(at: now)
        }()
        let days = try await salesDays(for: project, now: now)
        var detail = RevenueDetail(projectId: project.id, days: days, subscriptions: await subscriptions)
        detail.stripeSubscriptions = await stripeCounts
        return detail
    }

    public func payers(of order: Order, in project: Project) async throws -> Payer.Lookup? {
        switch project.metrics.revenue {
        case .revenueCat:
            guard let link = project.revenueCat, order.dayOnly == true else { return nil }
            return try await revenueCat(link.connectionId).payers(of: order, projectId: link.projectId)
        case .posthogEvent(let event, let property):
            guard let link = project.posthog, order.count == nil else { return nil }
            return try await withPostHog(link.connectionId) { client in
                try await client.payer(of: order, event: event, valueProperty: property, projectId: link.projectId, project: project.id)
            }
        case .stripe, .none:
            return nil
        }
    }

    public func payerActivity(of order: Order, in project: Project) async throws -> PayerActivity? {
        guard case .posthogEvent(let event, _) = project.metrics.revenue, let link = project.posthog, order.count == nil else { return nil }
        let clock = ProjectClock(now: Date(), timeZoneIdentifier: link.timeZone)
        return try await withPostHog(link.connectionId) { client in
            try await client.payerActivity(of: order, event: event, project: project, projectId: link.projectId, clock: clock)
        }
    }

    /// The days of `RevenueDetail` from the project's revenue source: five RevenueCat charts, or two PostHog queries.
    func salesDays(for project: Project, now: Date) async throws -> [RevenueDetail.Day] {
        switch project.metrics.revenue {
        case .stripe:
            return try await stripe(project).days(project: project, ending: now, count: RevenueDetail.span, orders: true)
        case .none:
            return []
        case .revenueCat:
            guard let link = project.revenueCat else { return [] }
            return try await revenueCat(link.connectionId).salesDays(projectId: link.projectId, for: project.id, today: now)
        case .posthogEvent(let event, let property):
            guard let link = project.posthog else { return [] }
            let clock = ProjectClock(now: now, timeZoneIdentifier: link.timeZone)
            let span = RevenueDetail.span
            return try await withPostHog(link.connectionId) { client in
                async let days = client.query(projectId: link.projectId, PostHogQueries.salesDays(event: event, valueProperty: property, clock: clock, days: span), name: "snuffle_sales_days")
                async let orders = client.query(projectId: link.projectId, PostHogQueries.orders(event: event, valueProperty: property, clock: clock, days: span), name: "snuffle_orders")
                let listed = PostHogParsing.orders(try await orders, projectId: project.id)
                return PostHogParsing.salesDays(try await days, orders: listed, projectId: project.id, clock: clock, days: span)
            }
        }
    }

    /// RevenueCat's subscriptions of a project linked to it, read again once `previous` is an hour old; a failed read
    /// keeps the ones before.
    private func subscriptions(for project: Project, previous: RevenueDetail.Subscriptions?, now: Date) async -> RevenueDetail.Subscriptions? {
        guard let link = project.revenueCat else { return nil }
        if let previous, !previous.isDue(at: now) { return previous }
        return (try? await revenueCat(link.connectionId).subscriptions(projectId: link.projectId, today: now)) ?? previous
    }

    public func overview(for project: Project) async throws -> SubscriptionOverview? {
        guard let link = project.revenueCat else { return nil }
        return try await revenueCat(link.connectionId).overview(projectId: link.projectId)
    }

    public func board(for project: Project, days: Int, total: [String: Int]?) async throws -> ProjectBoard {
        // The open project page reloads its board when its card lands, while other cards may still be reading.
        try await RefreshNetwork.$current.withValue(RefreshNetwork()) {
            let clock = ProjectClock(now: now(), timeZoneIdentifier: project.posthog?.timeZone ?? "UTC")
            async let revenueByDay = revenueHistory(for: project, days: days)
            var board = try await posthogBoard(for: project, days: days, total: total, clock: clock)
                ?? ProjectBoard(days: clock.dayStarts(days: days).map { ProjectBoard.Day(day: $0) }, weeks: [], platforms: [])
            // RevenueCat reports by UTC date; days are matched by calendar date, as the 收入 tile says "(UTC)".
            if let revenue = await revenueByDay {
                for index in board.days.indices { board.days[index].revenue = revenue[clock.dayKey(board.days[index].day)] ?? 0 }
            }
            return board
        }
    }

    private func posthogBoard(for project: Project, days: Int, total: [String: Int]?, clock: ProjectClock) async throws -> ProjectBoard? {
        guard let link = project.posthog else { return nil }
        let settings = project.metrics
        let scope = PeopleScope(settings)
        return try await withPostHog(link.connectionId) { client in
            async let projectSettings = try? client.settings(projectId: link.projectId)
            async let active = client.query(projectId: link.projectId, PostHogQueries.boardActive(scope, clock: clock, days: days), name: "snuffle_board_active")
            async let firstSeen = client.query(projectId: link.projectId, PostHogQueries.boardFirstSeen(scope, clock: clock, days: days), name: "snuffle_board_first_seen")
            async let signups: [[JSONValue]]? = {
                guard case .event(let event) = settings.newUsers else { return nil }
                return try await client.query(projectId: link.projectId, PostHogQueries.boardSignups(event: event, platform: scope.platform, clock: clock, days: days), name: "snuffle_board_signups")
            }()
            async let revenue: [[JSONValue]]? = {
                guard case .posthogEvent(let event, let property) = settings.revenue else { return nil }
                return try await client.query(projectId: link.projectId, PostHogQueries.boardRevenue(event: event, valueProperty: property, clock: clock, days: days), name: "snuffle_board_revenue")
            }()
            let weekStartsMonday = await projectSettings?.weekStartsMonday ?? false
            let firstWeek = Self.weekStart(of: clock.todayStart.addingTimeInterval(-11 * 7 * 86_400), mondays: weekStartsMonday, zone: clock.timeZone)
            async let weeks = client.query(projectId: link.projectId, PostHogQueries.weeks(scope, clock: clock, firstWeek: firstWeek, mode: weekStartsMonday ? 1 : 0), name: "snuffle_board_weeks")

            let activeByDay = PostHogParsing.dailyByPlatform(try await active)
            let firstByDay = PostHogParsing.dailyByPlatform(try await firstSeen)
            let signupsByDay = try await signups.map(PostHogParsing.dailyByPlatform)
            let revenueByDay = try await revenue.map(PostHogParsing.dailyAmounts)
            let starts = clock.dayStarts(days: days)
            let firstSeenDays = starts.map { firstByDay[clock.dayKey($0)] ?? [:] }
            let totals = total.map { ProjectBoard.totals(now: $0, firstSeen: firstSeenDays) }
            let boardDays = starts.enumerated().map { index, day in
                let key = clock.dayKey(day)
                return ProjectBoard.Day(
                    day: day,
                    active: activeByDay[key] ?? [:],
                    new: signupsByDay.map { $0[key] ?? [:] } ?? firstSeenDays[index],
                    total: totals?[index] ?? [:],
                    revenue: revenueByDay.map { $0[key] ?? 0 }
                )
            }
            let boardWeeks = try await weeks.compactMap { row -> ProjectBoard.Week? in
                guard row.count >= 3, let key = row[0].string, let start = DashboardReading.Counting.dayStart(String(key.prefix(10)), in: clock.timeZone) else { return nil }
                return ProjectBoard.Week(start: start, new: row[1].int ?? 0, returning: row[2].int ?? 0)
            }
            let mix = total ?? boardDays.reduce(into: [String: Int]()) { sum, day in sum.merge(day.active, uniquingKeysWith: +) }
            return ProjectBoard(days: boardDays, weeks: boardWeeks, platforms: ProjectBoard.order(mix))
        }
    }

    /// The start of the week holding `date`, weeks starting on Monday or Sunday.
    static func weekStart(of date: Date, mondays: Bool, zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.firstWeekday = mondays ? 2 : 1
        return calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// Daily RevenueCat revenue for projects that take revenue from it; nil when not used or unavailable, so the
    /// chart simply leaves revenue out rather than failing the whole board.
    private func revenueHistory(for project: Project, days: Int) async -> [String: Double]? {
        let today = now()
        if project.metrics.revenue == .stripe {
            guard let history = try? await stripe(project).days(project: project, ending: today, count: days, orders: false) else { return nil }
            let last = AskDay(today, in: .gmt)
            return Dictionary(uniqueKeysWithValues: history.enumerated().map { (last.adding(days: -$0.offset, in: .gmt).description, $0.element.revenue) })
        }
        guard let link = project.revenueCat, project.metrics.revenue == .revenueCat else { return nil }
        let from = RevenueCatClient.utcDate(today.addingTimeInterval(-Double(days + 1) * 86_400))
        return try? await revenueCat(link.connectionId).dailySales(projectId: link.projectId, from: from, to: RevenueCatClient.utcDate(today)).mapValues(\.revenue)
    }

    // MARK: Dashboards

    public func dashboards(for project: Project) async throws -> [DashboardSummary] {
        guard let link = project.posthog else { return [] }
        return try await withPostHog(link.connectionId) { try await $0.dashboards(projectId: link.projectId) }
    }

    public func dashboard(_ ref: DashboardRef, for project: Project) async throws -> DashboardDetail {
        guard let link = project.posthog else { return DashboardDetail(ref: ref, tiles: []) }
        return try await withPostHog(link.connectionId) { try await $0.dashboard(projectId: link.projectId, ref: ref) }
    }

    public func dashboardCounting(for project: Project) async throws -> DashboardReading.Counting? {
        guard let link = project.posthog else { return nil }
        let date = now()
        return try await withPostHog(link.connectionId) { try await $0.dashboardCounting(projectId: link.projectId, now: date) }
    }

    public func reachesEverySurface(_ counting: DashboardReading.Counting, for project: Project) async throws -> Bool {
        guard let link = project.posthog else { return true }
        let date = now()
        return try await withPostHog(link.connectionId) { try await $0.reachesEverySurface(counting, projectId: link.projectId, now: date) }
    }

    public func run(_ tile: InsightTile, for project: Project, fresh: Bool) async throws -> InsightResult {
        guard let link = project.posthog, let query = tile.query else { return InsightResult(fetchedAt: now()) }
        let date = now()
        return try await withPostHog(link.connectionId) { try await $0.run(projectId: link.projectId, query: query, fresh: fresh, now: date) }
    }

    public func searchInsights(terms: SearchTerms, for project: Project, limit: Int) async throws -> [InsightSearchHit] {
        guard let link = project.posthog else { return [] }
        let queries = terms.remoteInsightQueries
        guard !queries.isEmpty else { return [] }
        return try await withPostHog(link.connectionId) { client in
            var seen = Set<Int>()
            var combined: [InsightSearchHit] = []
            var firstError: Error?
            for query in queries {
                do {
                    let hits = try await client.searchInsights(projectId: link.projectId, query: query, limit: limit)
                    for hit in hits where seen.insert(hit.id).inserted {
                        combined.append(hit)
                    }
                } catch {
                    if Task.isCancelled || error is CancellationError { throw error }
                    firstError = firstError ?? error
                }
            }
            if combined.isEmpty, let firstError { throw firstError }
            return combined
        }
    }

    public func searchWork(terms: SearchTerms, for project: Project, limit: Int) async -> WorkSearchResult {
        guard !AskWork.sources(project).isEmpty, (!terms.remoteWorkWords.isEmpty || terms.exactRef != nil) else {
            return WorkSearchResult()
        }
        let words = terms.remoteWorkWords
        let exactRef = terms.exactRef
        let severalGitHub = project.links(.github).count > 1

        let (reads, failures) = await readWork(project) { client, links in
            var items: [WorkItem] = []
            if case .github(let repo, let number)? = exactRef {
                let targetLinks = repo.map { name in links.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame } } ?? links
                for link in targetLinks {
                    if let detail = try? await client.detail(repository: link.resourceId, number: number, qualified: severalGitHub) {
                        items.append(detail.item)
                    }
                }
            }
            if !words.isEmpty {
                let found = try await client.issues(repositories: links.map(\.resourceId), qualified: severalGitHub, words: words, state: .all, limit: limit)
                items.append(contentsOf: found.items)
            }
            return WorkRead(source: .github, items: items)
        } linear: { client, links in
            var items: [WorkItem] = []
            let teamIds = links.map(\.resourceId)
            if case .linear(let identifier)? = exactRef {
                if let found = try? await client.detail(identifier: identifier), teamIds.contains(found.team) {
                    items.append(found.detail.item)
                }
            }
            if !words.isEmpty {
                let found = try await client.issues(teams: teamIds, words: words, state: .all, limit: limit)
                items.append(contentsOf: found.items)
            }
            return WorkRead(source: .linear, items: items)
        }

        var seen = Set<String>()
        let items = reads.flatMap(\.items).filter { seen.insert($0.id).inserted }
        let failed = Array(Set(failures.map(\.source)))
        return WorkSearchResult(items: items, failedSources: failed)
    }

    public func workDetail(for item: WorkItem, in project: Project) async throws -> WorkDetail? {
        switch item.source {
        case .github:
            guard let ref = WorkRef(item.ref), case .github(let repo, let number) = ref else { return nil }
            let links = project.links(.github)
            let link = links.first { $0.name.caseInsensitiveCompare(repo ?? item.place) == .orderedSame } ?? links.first
            guard let link, let connectionId = link.connectionId else { return nil }
            let several = links.count > 1
            return try await tokens.withGitHub(connectionId, http: http) { client in
                try await client.detail(repository: link.resourceId, number: number, qualified: several)
            }
        case .linear:
            let teams = project.links(.linear)
            guard let connectionId = teams.first?.connectionId else { return nil }
            let found = try await tokens.withLinear(connectionId, http: http) { client in
                try await client.detail(identifier: item.ref)
            }
            guard let found, teams.contains(where: { $0.resourceId == found.team }) else { return nil }
            return found.detail
        default:
            return nil
        }
    }

    public func searchCode(words: [String], for project: Project) async throws -> CodeSearchResult {
        let links = project.links(.github)
        guard !links.isEmpty, !words.isEmpty else { return CodeSearchResult() }
        let cleanWords = CodeTool.words(words.joined(separator: " "))
        guard !cleanWords.isEmpty else { return CodeSearchResult() }
        var connections: [UUID] = []
        for link in links {
            if let id = link.connectionId, !connections.contains(id) { connections.append(id) }
        }
        var total = 0
        var hits: [CodeHit] = []
        for connectionId in connections {
            let ids = links.filter { $0.connectionId == connectionId }.map(\.resourceId)
            let found = try await tokens.withGitHub(connectionId, http: http) { client in
                let names = try await client.names(of: ids)
                return try await client.codeSearch(cleanWords, repositories: names)
            }
            total += found.total
            hits.append(contentsOf: found.hits)
        }
        return CodeSearchResult(total: total, hits: hits)
    }

    public func check(condition: String, for project: Project) async throws -> (kept: Int, total: Int) {
        guard let link = project.posthog else { return (0, 0) }
        let clock = ProjectClock(now: now(), timeZoneIdentifier: link.timeZone)
        let rows = try await withPostHog(link.connectionId) {
            try await $0.query(projectId: link.projectId, PostHogQueries.conditionCheck(condition, clock: clock), name: "snuffle_condition_check")
        }
        let row = rows.first ?? []
        return (row.first?.int ?? 0, row.count > 1 ? row[1].int ?? 0 : 0)
    }

    // MARK: Store listings

    public func listings(for project: Project, previous: StoreListings?) async -> StoreListings {
        let now = now()
        async let appStore: StoreListing? = {
            guard let link = project.appStore else { return nil }
            return await appStoreListing(link, previous: previous?.appStore, now: now)
        }()
        async let googlePlay: StoreListing? = {
            guard let link = project.googlePlay else { return nil }
            return await googlePlayListing(link, appStore: project.appStore?.countries ?? [], previous: previous?.googlePlay, now: now)
        }()
        return StoreListings(appStore: await appStore, googlePlay: await googlePlay)
    }

    /// Hourly: the lookups of the storefronts with ratings (rating, count, version) and, with a key, the review
    /// state; once a day every storefront instead, for ratings starting somewhere new. Every six hours: the product
    /// page of each storefront whose count moved since its split was read (`pagesPerPass` at most, all of them the
    /// first time).
    private func appStoreListing(_ link: AppStoreLink, previous: StoreListing?, now: Date) async -> StoreListing? {
        var listing = previous ?? StoreListing()
        let client = PublicAppStoreClient(http: http)
        if listing.needsRead(at: now) {
            async let release: Result<AppRelease?, Error>? = {
                guard let connectionId = link.connectionId else { return nil }
                do { return .success(try await self.appStore(connectionId).release(appId: link.appId)) } catch { return .failure(error) }
            }()
            if listing.needsSweep(.appStore, at: now) {
                if let apps = await client.sweep(appId: link.appId) {
                    listing.take(apps, at: now)
                    listing.sweptAt = now
                }
            } else {
                // An app nobody rated yet is still read where it sells, for its version.
                let countries = listing.regions.isEmpty ? Array(link.countries.prefix(1)) : listing.regions.map(\.country)
                if !countries.isEmpty, let apps = try? await client.storefronts(appId: link.appId, countries: countries) {
                    listing.take(apps, at: now)
                }
            }
            // A key whose role cannot read versions shows no state rather than an old one; the network keeps it.
            switch await release {
            case .success(let state)?:
                listing.release = state
                listing.releaseReadAt = now
            case .failure(let error)? where FailureKind(error).needsSignIn:
                listing.release = nil
                listing.releaseReadAt = nil
            default: break
            }
        }
        if listing.readAt != nil, listing.needsPages(at: now) {
            // The first time every split is read, so the bars show at once; after that only moved ones, a few at a time.
            let due = listing.regions.filter(\.needsStars).prefix(listing.stars == nil ? AppStoreLink.maxCountries : Self.pagesPerPass).map(\.country)
            let pages = StorePageClient(http: http)
            for (country, result) in await PublicAppStoreClient.each(due, width: PublicAppStoreClient.pageWidth, { try await pages.appStoreStars(appId: link.appId, country: $0) }) {
                guard case .success(let stars?) = result, let index = listing.regions.firstIndex(where: { $0.country == country }) else { continue }
                listing.regions[index].stars = stars
                listing.regions[index].starsCount = listing.regions[index].count
            }
            listing.stars = StoreListing.summed(listing.regions.map(\.stars))
            listing.pagesReadAt = now
        }
        return listing
    }

    /// App Store product pages are about 70 KB: once the bars show, a storefront past these waits for the next pass.
    static let pagesPerPass = 20

    /// Every six hours: the public page in each country known to show a rating, every three days in each candidate
    /// country (`GooglePlayRegions`), and the vitals. The total and installs are the same on every page.
    private func googlePlayListing(_ link: GooglePlayLink, appStore: [String], previous: StoreListing?, now: Date) async -> StoreListing {
        var listing = previous ?? StoreListing()
        guard listing.needsPages(at: now) else { return listing }
        async let vitals = try? withGoogle(link.connectionId) { try await $0.vitals(packageName: link.packageName, metrics: [.crashRate, .anrRate]) }
        let sweep = listing.needsSweep(.googlePlay, at: now)
        let known = listing.regions.map(\.country)
        let countries = sweep || known.isEmpty ? GooglePlayRegions.candidates(home: home, appStore: appStore) : known
        let client = StorePageClient(http: http)
        // Only the first read needs every candidate: a country found later waits for the next sweep.
        let read = await PublicAppStoreClient.each(sweep ? countries : known.isEmpty ? Array(countries.prefix(1)) : countries, width: PublicAppStoreClient.pageWidth) {
            try await client.googlePlay(packageName: link.packageName, country: $0)
        }
        // A page Google does not have (nil) is read like any other; only pages that failed are not.
        let pages: [(country: String, page: StoreListing?)] = read.compactMap { country, result in
            guard case .success(let page) = result else { return nil }
            return (country, page)
        }
        if !pages.isEmpty {
            let found = pages.compactMap { country, page in page.flatMap { $0.rating == nil ? nil : (country: country, page: $0) } }
            listing.regions = found.map { RegionRating(country: $0.country, rating: $0.page.rating, count: nil, stars: $0.page.stars) }
            listing.rating = nil
            listing.stars = nil
            listing.ratingCount = found.compactMap(\.page.ratingCount).max()
            let any = pages.lazy.compactMap(\.page).first
            listing.installs = any?.installs
            listing.updated = any?.updated
            listing.pagesReadAt = now
            listing.readAt = now
            if sweep { listing.sweptAt = now }
        }
        if let vitals = await vitals {
            listing.crashRate = vitals[.crashRate]
            listing.anrRate = vitals[.anrRate]
        }
        return listing
    }

    public func reply(to review: Review, text: String, in project: Project) async throws {
        switch review.platform {
        case .appStore:
            guard let connectionId = project.appStore?.connectionId else { throw SourceError.missingCredential(.appStore) }
            try await appStore(connectionId).reply(reviewId: review.storeId, text: text)
        case .googlePlay:
            guard let link = project.googlePlay else { throw SourceError.missingCredential(.googlePlay) }
            try await withGoogle(link.connectionId) { try await $0.reply(packageName: link.packageName, reviewId: review.storeId, text: text) }
        default:
            break
        }
    }
}
