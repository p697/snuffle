import Foundation

/// Demo mode's data source. It keeps one `DemoWorld`, saves it after every change so the widget shows the same numbers,
/// and waits a little like a network would so the refresh animation has something to wait for.
public actor DemoProvider: DataProvider {
    private var world: DemoWorld
    private var random = SystemRandomNumberGenerator()
    private let persist: @Sendable (DemoWorld) -> Void
    private let latency: Duration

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
        try? await Task.sleep(for: latency + .milliseconds(Int.random(in: 0...250)))
        guard let snapshot = world.snapshot(for: project) else {
            return RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: Date(), dayStart: world.dayStart))
        }
        return RefreshResult(snapshot: Self.readNow(world.failing(snapshot, for: project)), reviews: world.reviews(of: project))
    }

    public func measure(_ project: Project, metrics: Set<Metric>) async throws -> [Metric: Double] {
        try? await Task.sleep(for: latency)
        return world.snapshot(for: project)?.values.filter { metrics.contains($0.key) && $0.key.isAvailable(in: project) } ?? [:]
    }

    public func surfaces(for project: Project) async throws -> [SurfaceStat] {
        try? await Task.sleep(for: latency)
        return world.surfaceStats(for: project.id)
    }

    public func events(for project: Project) async throws -> [EventStat] {
        try? await Task.sleep(for: latency)
        return world.eventStats(for: project.id)
    }

    public func orders(for project: Project, days: Int) async throws -> [Order] {
        world.books.first { $0.projectId == project.id && project.metrics.revenue != .revenueCat }?.orders ?? []
    }

    public func overview(for project: Project) async throws -> SubscriptionOverview? {
        guard project.revenueCat != nil else { return nil }
        return SubscriptionOverview(mrr: 87, activeSubscriptions: 47, activeTrials: 3, revenueLast28Days: 96.4)
    }

    public func board(for project: Project, days: Int, total: [String: Int]?) async throws -> ProjectBoard {
        try? await Task.sleep(for: latency)
        return world.board(for: project.id, days: days, total: total)
    }

    public func dashboards(for project: Project) async throws -> [DashboardSummary] {
        try? await Task.sleep(for: latency)
        return DemoDashboards.list(for: project.id)
    }

    public func dashboard(_ ref: DashboardRef, for project: Project) async throws -> DashboardDetail {
        try? await Task.sleep(for: latency)
        // PostHog keeps what it last computed; the demo's was computed a little while ago.
        var detail = DemoDashboards.detail(ref)
        let board = world.board(for: project.id, days: 7, total: nil)
        let snapshot = world.snapshot(for: project)
        let computed = Date().addingTimeInterval(-25 * 60)
        for tile in detail.tiles where tile.canDraw {
            detail.cached[tile.id] = DemoDashboards.result(tile, board: board, snapshot: snapshot, now: computed)
        }
        return detail
    }

    /// Never followed on its own, so the demo shows what importing a dashboard changes.
    public func dashboardCounting(for project: Project) async throws -> DashboardReading.Counting? { nil }

    public func run(_ tile: InsightTile, for project: Project, refresh: InsightRefresh) async throws -> InsightResult {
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
