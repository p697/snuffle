import Foundation

/// Demo mode's data source. It keeps one `DemoWorld`, saves it after every change so the widget shows the same numbers,
/// and waits a little like a network would so the refresh animation has something to wait for.
public actor DemoProvider: DataProvider {
    private var world: DemoWorld
    private var random = SystemRandomNumberGenerator()
    private let persist: @Sendable (DemoWorld) -> Void
    let latency: Duration

    /// `lateInDay`: see `DemoWorld.make`.
    public init(world: DemoWorld?, latency: Duration = .milliseconds(350), lateInDay: Bool = false, persist: @escaping @Sendable (DemoWorld) -> Void) {
        var random = SystemRandomNumberGenerator()
        self.world = world ?? DemoWorld.make(now: Date(), lateInDay: lateInDay, random: &random)
        self.latency = latency
        self.persist = persist
    }

    public var current: DemoWorld { world }

    public func setScenario(_ scenario: DemoWorld.Scenario) {
        world.scenario = scenario
        persist(world)
    }

    /// Today's numbers without any wait, so demo mode opens with full cards instead of dashes.
    public func seed() -> [RefreshResult] {
        DemoWorld.projects.compactMap { project in
            world.snapshot(for: project).map { RefreshResult(snapshot: Self.readNow($0), reviews: world.reviews(of: project)) }
        }
    }

    /// The demo's clock runs a few minutes ahead with every refresh, so its numbers move; the read itself happened
    /// now, which is the time a number that stops is marked with.
    private static func readNow(_ snapshot: ProjectSnapshot) -> ProjectSnapshot {
        var read = snapshot
        read.fetchedAt = Date()
        return read
    }

    /// Called once per refresh of all projects, before the per-project reads.
    public func advance() {
        world.advance(to: Date(), random: &random)
        persist(world)
    }

    public func refresh(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?, kept: [Review]) async -> RefreshResult {
        // Different source latencies demonstrate completion out of display order.
        let weight = project.id == DemoWorld.ferryId ? 1 : project.id == DemoWorld.atlasId ? 4 : 2
        try? await Task.sleep(for: latency * weight)
        guard var snapshot = world.snapshot(for: project) else {
            return RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: Date(), dayStart: world.dayStart))
        }
        // Dashboard charts the card takes numbers or surface rows from, drawn from the demo's own numbers.
        if !project.cardCharts.isEmpty {
            let now = Date()
            let board = world.board(for: project.id, days: 7, total: nil)
            let shapes = Dictionary(uniqueKeysWithValues: project.cardCharts.map { tile in
                (tile.id, DemoDashboards.result(tile, board: board, snapshot: snapshot, now: now).shape(for: tile, currency: nil))
            })
            let read = ChartNumber.readings(ChartNumber.among(metrics.filter { $0.isAvailable(in: project) }), shapes: shapes)
            snapshot.values.merge(read.values) { $1 }
            snapshot.previous.merge(read.previous) { $1 }
            for surface in project.surfaceRows {
                guard let days = surface.chart.flatMap({ shapes[$0]?.surfaceDays(zone: .current, now: now) }),
                      let index = snapshot.surfaces.firstIndex(where: { $0.id == surface.id && $0.system.isEmpty }) else { continue }
                snapshot.surfaces[index].board = days
            }
        }
        return RefreshResult(snapshot: Self.readNow(world.failing(snapshot, for: project)), reviews: world.reviews(of: project))
    }

    public func measure(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?) async throws -> [Metric: Double] {
        try? await Task.sleep(for: latency)
        let own = world.snapshot(for: project)?.values.filter { metrics.contains($0.key) && $0.key.isAvailable(in: project) } ?? [:]
        return own.merging(try await readings(metrics.filter { $0.isAvailable(in: project) }, of: project)) { $1 }
    }

    /// Each connector's demo numbers (`ReadsNumbers.demo`), after the same wait as a project's read.
    public func read(_ plan: NumberPlan) async -> NumberResults {
        guard !plan.isEmpty else { return NumberResults(at: Date()) }
        try? await Task.sleep(for: latency)
        let now = Date()
        return NumberResults(at: now, outcomes: plan.requests.map { request in
            let reader = Connectors[request.connector] as? any ReadsNumbers
            return .init(request: request, values: reader?.demo(request, at: now) ?? NumberValues())
        })
    }

    public func surfaces(for project: Project, detecting: Bool) async throws -> SurfaceReading {
        try? await Task.sleep(for: latency)
        return world.surfaceReading(for: project)
    }

    public func events(for project: Project) async throws -> [EventStat] {
        try? await Task.sleep(for: latency)
        return world.eventStats(for: project.id)
    }

    public func revenueEvents(for project: Project) async throws -> [RevenueEvent] {
        try? await Task.sleep(for: latency)
        return world.revenueEvents(for: project)
    }

    public func paymentEvents(for project: Project) async throws -> [PaymentEvent] {
        try? await Task.sleep(for: latency)
        return world.paymentEvents(for: project)
    }

    public func revenueDetail(for project: Project, previous: RevenueDetail?) async throws -> RevenueDetail? {
        try? await Task.sleep(for: latency)
        return world.revenueDetail(for: project)
    }

    public func revenueMonths(for project: Project, splits: Bool) async throws -> RevenueMonths? {
        try? await Task.sleep(for: latency)
        return world.revenueMonths(for: project)
    }

    public func payers(of order: Order, in project: Project) async throws -> Payer.Lookup? {
        if case .posthogEvent = project.metrics.revenue {
            try? await Task.sleep(for: latency * 2)
            return DemoWorld.person(of: order)
        }
        guard project.revenueCat != nil, order.dayOnly == true else { return nil }
        try? await Task.sleep(for: latency * 3)
        return DemoWorld.payers(of: order)
    }

    public func payerActivity(of order: Order, in project: Project) async throws -> PayerActivity? {
        guard case .posthogEvent = project.metrics.revenue else { return nil }
        try? await Task.sleep(for: latency * 5)
        return DemoWorld.activity(of: order, in: project)
    }

    public func overview(for project: Project) async throws -> SubscriptionOverview? {
        guard project.revenueCat != nil else { return nil }
        let values = world.snapshot(for: project)?.values ?? [:]
        return SubscriptionOverview(mrr: 87, activeSubscriptions: 47, activeTrials: 3, revenueLast28Days: values[.revenueLast28Days])
    }

    public func board(for project: Project, days: Int, total: [String: Int]?) async throws -> ProjectBoard {
        try? await Task.sleep(for: latency)
        return world.board(for: project.id, days: days, total: total)
    }

    public func trafficMonth(for project: Project) async throws -> TrafficMonth? {
        try await Task.sleep(for: latency * 2)
        return world.trafficMonth(for: project)
    }

    public func dashboards(for project: Project) async throws -> [DashboardSummary] {
        try? await Task.sleep(for: latency)
        return DemoDashboards.list(for: project.id)
    }

    public func dashboard(_ ref: DashboardRef, for project: Project) async throws -> DashboardDetail {
        try? await Task.sleep(for: latency)
        // PostHog keeps what it last computed; the demo's was computed a little while ago, worked out when asked.
        let detail = DemoDashboards.detail(ref)
        let cache = DashboardDetail.Cache.demo(
            board: world.board(for: project.id, days: 7, total: nil), snapshot: world.snapshot(for: project), at: Date().addingTimeInterval(-25 * 60)
        )
        return DashboardDetail(ref: detail.ref, tiles: detail.tiles, cache: cache)
    }

    /// Never followed on its own, so the demo shows what importing a dashboard changes.
    public func dashboardCounting(for project: Project) async throws -> DashboardReading.Counting? { nil }

    public func reachesEverySurface(_ counting: DashboardReading.Counting, for project: Project) async throws -> Bool { true }

    public func run(_ tile: InsightTile, for project: Project, fresh: Bool) async throws -> InsightResult {
        try? await Task.sleep(for: latency)
        return DemoDashboards.result(tile, board: world.board(for: project.id, days: 7, total: nil), snapshot: world.snapshot(for: project), now: Date())
    }

    public func check(condition: String, for project: Project) async throws -> (kept: Int, total: Int) { (0, 0) }

    public func listings(for project: Project, previous: StoreListings?) async -> StoreListings {
        try? await Task.sleep(for: latency)
        return world.listings(for: project, at: Date())
    }

    public func reply(to review: Review, text: String, in project: Project) async throws {
        try? await Task.sleep(for: latency)
        world.markReplied(review.id, text: text, at: Date())
        persist(world)
    }

    public func searchInsights(terms: SearchTerms, for project: Project, limit: Int) async throws -> [InsightSearchHit] {
        guard project.posthog != nil, !terms.isEmpty else { return [] }
        try? await Task.sleep(for: latency)
        let now = Date()
        let board = world.board(for: project.id, days: 7, total: nil)
        let snapshot = world.snapshot(for: project)
        var hits: [InsightSearchHit] = []
        var seen = Set<Int>()
        for summary in DemoDashboards.list(for: project.id, now: now) {
            let detail = DemoDashboards.detail(summary.ref)
            for tile in detail.tiles where tile.kind != .text && seen.insert(tile.id).inserted {
                let kindWords = SearchTerms.kindKeywords(for: tile.kind).joined(separator: " ")
                let secondary: [(String, Bool)] = [
                    (tile.detail ?? "", true),
                    (tile.tags.joined(separator: " "), false),
                    (summary.name, false),
                    (kindWords, false)
                ]
                guard SearchMatch.evaluate(terms, primary: [tile.name], secondary: secondary) != nil else { continue }
                let cached = DemoDashboards.result(tile, board: board, snapshot: snapshot, now: now.addingTimeInterval(-25 * 60))
                hits.append(InsightSearchHit(tile: tile, cachedResult: cached))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    public func searchWork(terms: SearchTerms, for project: Project, limit: Int) async -> WorkSearchResult {
        guard !AskWork.sources(project).isEmpty, !terms.isEmpty else { return WorkSearchResult() }
        try? await Task.sleep(for: latency)
        let now = Date()
        let reads = DemoWork.reads(for: project.id, today: world.dayStart, now: now)
        var matched: [WorkItem] = []
        for item in reads.flatMap(\.items) {
            let exact = terms.exactRef.map { wanted in
                WorkRef(item.ref).map { ChangeDetailTool.same($0, wanted, project: project) } ?? false
            } ?? false
            let secondary: [(String, Bool)] = [
                (item.text ?? "", true),
                (item.labels.joined(separator: " "), false),
                (item.place, false),
                (item.state ?? "", false)
            ]
            if SearchMatch.evaluate(terms, primary: [item.ref, item.title], secondary: secondary, exactRefMatch: exact) != nil {
                matched.append(item)
            }
        }
        return WorkSearchResult(items: Array(matched.prefix(limit)))
    }

    public func workDetail(for item: WorkItem, in project: Project) async throws -> WorkDetail? {
        try? await Task.sleep(for: latency)
        return DemoWork.detail(for: project.id, today: world.dayStart, now: Date()) { $0.ref == item.ref && $0.place == item.place }
    }

    public func searchCode(words: [String], for project: Project) async throws -> CodeSearchResult {
        let links = project.links(.github)
        let cleanWords = CodeTool.words(words.joined(separator: " "))
        guard !links.isEmpty, !cleanWords.isEmpty else { return CodeSearchResult() }
        try? await Task.sleep(for: latency)
        let files = DemoCode.files.filter { file in links.contains { $0.name == file.repository } }
        let hits = files.compactMap { file -> CodeHit? in
            let lines = file.text.components(separatedBy: "\n")
            guard cleanWords.allSatisfy({ word in file.text.localizedCaseInsensitiveContains(word) || file.path.localizedCaseInsensitiveContains(word) }) else { return nil }
            let at = lines.firstIndex { line in cleanWords.contains { line.localizedCaseInsensitiveContains($0) } } ?? 0
            let fragment = lines[max(0, at - 1)..<min(lines.count, at + 3)].joined(separator: "\n")
            return CodeHit(repository: file.repository, path: file.path, lines: [fragment], url: nil)
        }
        return CodeSearchResult(total: hits.count, hits: hits)
    }
}
