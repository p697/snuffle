import Foundation

/// What one refresh of one project returns. Reviews come along so the inbox never needs a second round trip.
public struct RefreshResult: Sendable {
    public var snapshot: ProjectSnapshot
    /// Each store's reviews as read this time; a store that is not connected, or could not be read, is absent.
    /// `RefreshCache.land` keeps them.
    public var reviews: [ConnectorID: [Review]]
    /// Store ids of kept Google Play reviews that Google no longer has: their writers deleted them.
    public var deletedReviews: Set<String>
    /// The PostHog project's current time zone, so a zone changed in PostHog after connecting is picked up.
    public var posthogTimeZone: String?
    /// The PostHog project's base currency, which its revenue charts count in.
    public var posthogCurrency: String?
    /// The project's surfaces, found from its events when it had none yet; the app saves them, so this is read once
    /// per project.
    public var surfaces: [ProjectSurface]?
    /// This project's portion of the batched connector reads, committed with its snapshot (`RefreshCache.land`).
    public var numbers: NumberResults?

    public init(
        snapshot: ProjectSnapshot, reviews: [ConnectorID: [Review]] = [:], deletedReviews: Set<String> = [], posthogTimeZone: String? = nil,
        posthogCurrency: String? = nil, surfaces: [ProjectSurface]? = nil, numbers: NumberResults? = nil
    ) {
        self.snapshot = snapshot
        self.reviews = reviews
        self.deletedReviews = deletedReviews
        self.posthogTimeZone = posthogTimeZone
        self.posthogCurrency = posthogCurrency
        self.surfaces = surfaces
        self.numbers = numbers
    }
}

extension DataProvider {
    /// A refresh of `project` on its own with no reviews kept yet, as when it is being connected: its snapshot
    /// already holds its connector numbers.
    public func refresh(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?) async -> RefreshResult {
        let plan = NumberPlan(projects: [(project, metrics)], store: ReadingStore(), now: Date())
        let network = RefreshNetwork()
        async let numbers = RefreshNetwork.$current.withValue(network) { await read(plan) }
        var result = await RefreshNetwork.$current.withValue(network) {
            await refresh(project, metrics: metrics, previous: previous, kept: [])
        }
        result.numbers = await numbers
        var store = ReadingStore()
        if let numbers = result.numbers { store.land(numbers) }
        result.snapshot.take(store, result.numbers, for: project)
        return result
    }

    /// Reads `metrics` under a counting no snapshot was read with.
    public func measure(_ project: Project, metrics: Set<Metric>) async throws -> [Metric: Double] {
        try await measure(project, metrics: metrics, previous: nil)
    }

    /// Runs one dashboard chart, taking a result PostHog still considers fresh.
    public func run(_ tile: InsightTile, for project: Project) async throws -> InsightResult {
        try await run(tile, for: project, fresh: false)
    }
}

/// The app talks to this; demo mode and live accounts are two implementations.
public protocol DataProvider: Sendable {
    /// Reads `project` for a refresh: today's numbers every time, `metrics` that are hourly only when `previous` has
    /// them older than an hour, and its reviews. `kept` are the reviews kept from earlier refreshes; a few older
    /// Google Play ones still waiting for a reply are looked up again (`Review.toLookUp`). Connector numbers
    /// (`Metric.reading`) are left to `read(_:)`.
    func refresh(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?, kept: [Review]) async -> RefreshResult
    /// Reads `plan`: each connection once, each failing on its own.
    func read(_ plan: NumberPlan) async -> NumberResults
    /// Reads `metrics` now, hourly ones included, to show what a choice would show before it is made. `previous`, the
    /// project's last snapshot, saves reading every first sighting again when it was counted the same way.
    func measure(_ project: Project, metrics: Set<Metric>, previous: ProjectSnapshot?) async throws -> [Metric: Double]
    /// The project's events of the last 7 days, for choosing one to count.
    func events(for project: Project) async throws -> [EventStat]
    /// The project's PostHog events that carry money, the one to count first (`PostHogClient.revenueEvents`).
    func revenueEvents(for project: Project) async throws -> [RevenueEvent]
    /// The project's PostHog events that record a completed payment, with or without an amount (`PaymentEvent`).
    func paymentEvents(for project: Project) async throws -> [PaymentEvent]
    /// The project's surfaces with any seen since they were found (`SurfaceDetection.updating`), or when not
    /// `detecting` its surfaces as they are, and today's people on each, for choosing which to count.
    func surfaces(for project: Project, detecting: Bool) async throws -> SurfaceReading
    /// The project's full days and its RevenueCat and Stripe subscriptions. Only pass `previous` from the
    /// same connected sources so that fresh subscription counts can be reused for an hour.
    func revenueDetail(for project: Project, previous: RevenueDetail?) async throws -> RevenueDetail?
    /// The project's revenue month by month back to its first sale (`RevenueMonths`); with `splits`, each month split
    /// the ways its source can. Nil for a project that takes no revenue.
    func revenueMonths(for project: Project, splits: Bool) async throws -> RevenueMonths?
    /// Who paid `order`: possible RevenueCat payers (`RevenueCatClient.payers`), or the PostHog person whose event it
    /// is (`PostHogClient.payer`); nil for an order neither can tell.
    func payers(of order: Order, in project: Project) async throws -> Payer.Lookup?
    /// What the PostHog person who paid `order` did in the last year (`PostHogClient.payerActivity`); nil for an order
    /// not read from PostHog, or a person with no event in the year.
    func payerActivity(of order: Order, in project: Project) async throws -> PayerActivity?
    func overview(for project: Project) async throws -> SubscriptionOverview?
    /// The project's board for the last `days` days. `total` is today's total by platform, from which the daily
    /// totals are worked back; nil leaves them out.
    func board(for project: Project, days: Int, total: [String: Int]?) async throws -> ProjectBoard
    /// On-demand 30-day traffic curve (UV, PV, New UV — project total and per shown surface) for the overview card.
    func trafficMonth(for project: Project) async throws -> TrafficMonth?
    /// The PostHog dashboards of the project.
    func dashboards(for project: Project) async throws -> [DashboardSummary]
    func dashboard(_ ref: DashboardRef, for project: Project) async throws -> DashboardDetail
    /// The counting the project's own dashboards use (`PostHogClient.dashboardCounting`).
    func dashboardCounting(for project: Project) async throws -> DashboardReading.Counting?
    /// Whether `counting` counts people on every surface of the project (`PostHogClient.reachesEverySurface`).
    func reachesEverySurface(_ counting: DashboardReading.Counting, for project: Project) async throws -> Bool
    /// Runs one dashboard chart's own query; `fresh` computes it now even when PostHog holds a result it considers
    /// fresh, for a pull on a dashboard.
    func run(_ tile: InsightTile, for project: Project, fresh: Bool) async throws -> InsightResult
    /// Searches saved PostHog insights by metadata (name, description, tags) without computing queries.
    func searchInsights(terms: SearchTerms, for project: Project, limit: Int) async throws -> [InsightSearchHit]
    /// Searches GitHub PRs/issues and Linear issues for `project`.
    func searchWork(terms: SearchTerms, for project: Project, limit: Int) async -> WorkSearchResult
    /// Loads full details (comments, related items, PR files) for one GitHub or Linear item.
    func workDetail(for item: WorkItem, in project: Project) async throws -> WorkDetail?
    /// Explicit on-demand GitHub code search (rate-limited to 10 requests/min; never called automatically).
    func searchCode(words: [String], for project: Project) async throws -> CodeSearchResult
    /// How many of the last day's events `condition` keeps, out of all of them: checks a hand-typed condition.
    func check(condition: String, for project: Project) async throws -> (kept: Int, total: Int)
    func reply(to review: Review, text: String, in project: Project) async throws
    /// What the project's stores show besides reviews (`StoreListing`), reading only the parts due since `previous`;
    /// a part that fails keeps its last value.
    func listings(for project: Project, previous: StoreListings?) async -> StoreListings
    /// Runs one of 问问's tools (`server/PROTOCOL.md`, "Tools") for the model: `projects` are the ones in the
    /// question's scope, `cache` holds the reviews and store listings the phone kept. Never throws: a failure is in
    /// the result.
    func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult
    /// Checks a change tool's call and reads what it would change (`ChangeTool`), for the app to show and, when it must,
    /// ask about before `perform`. The demo changes nothing.
    func prepare(_ call: AskToolCall, projects: [Project]) async -> ChangeStep
    /// Makes a prepared change: the model's result and the change as it now stands.
    func perform(_ prepared: PreparedChange) async -> (result: AskToolResult, change: AskChange)
    /// Takes a change back (`AskChange.undo`).
    func undo(_ undo: AskUndo) async throws
}

extension DataProvider {
    public func trafficMonth(for project: Project) async throws -> TrafficMonth? { nil }

    public func prepare(_ call: AskToolCall, projects: [Project]) async -> ChangeStep {
        let detail = "This is the demo: nothing can be changed. Say what would change instead."
        return .refused(AskToolResult(callId: call.id, output: AskJSON.obj(["error": "not_available", "detail": .string(detail)]).text, title: call.title(in: projects)))
    }

    public func perform(_ prepared: PreparedChange) async -> (result: AskToolResult, change: AskChange) {
        var change = prepared.change
        change.status = .failed
        return (AskToolResult(callId: change.id, output: AskJSON.obj(["error": "not_available"]).text, title: prepared.title), change)
    }

    public func undo(_ undo: AskUndo) async throws {}

    public func searchInsights(terms: SearchTerms, for project: Project, limit: Int) async throws -> [InsightSearchHit] { [] }
    public func searchWork(terms: SearchTerms, for project: Project, limit: Int) async -> WorkSearchResult { WorkSearchResult() }
    public func workDetail(for item: WorkItem, in project: Project) async throws -> WorkDetail? { nil }
    public func searchCode(words: [String], for project: Project) async throws -> CodeSearchResult { CodeSearchResult() }
}
