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
}
