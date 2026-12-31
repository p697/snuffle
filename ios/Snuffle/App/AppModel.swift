import Observation
import SnuffleKit
import SwiftUI
import WidgetKit

/// Where a project card is in the refresh sequence. Its numbers stay on screen throughout.
enum CardStage: Equatable {
    case rest
    /// Waiting its turn.
    case waiting
    /// Its turn: lifted, a short stroke running round its outline.
    case loading
}

/// What 待你处理 still waits for in a refresh the person started: its reviews until the last project that answers them
/// lands, and the connections whose own numbers are being read. Each cell shows it is being read until its source lands.
struct ToDoReads: Equatable {
    var reviews = false
    var connections: Set<UUID> = []

    func contains(_ todo: ToDo) -> Bool {
        switch todo.kind {
        case .reviews: reviews
        case .number(_, let connection): connections.contains(connection)
        }
    }
}

/// How the cat looks: the refresh's choreography behind the button, and what each seat shows (`CatDirector`).
struct CatState: Equatable {
    /// `look`: nothing changed anywhere; the cat looks left and right and has nothing to say. `stare`: a milestone
    /// (`Award`); ears up, it stares at the cards a moment before diving into the button for it. `flat`: a source failed;
    /// ears back, it looks up at the cards. `meet`: the first read of a product of the person's own; it looks up at
    /// the cards and blinks slowly, and never hops for it. `yawn`: it stretches up and yawns, waking after days away or
    /// with nothing new late at night. 问问's answers: `calm` a slow blink, `concerned` ears back and eyes down,
    /// `puzzled` a tilt with one ear down.
    enum Reaction: Equatable { case glee, cheer, blink, flat, look, meet, yawn, calm, concerned, puzzled, stare }

    var out = false
    var sniffing = false
    /// Late at night its eyelids hang half shut while it sniffs.
    var sleepy = false
    var ducking = false
    var reaction: Reaction?
    /// Bumped to replay the same reaction twice in a row.
    var reactionToken = 0
    /// It glances aside now and then: toward 问问 while it thinks out of sight, at the question on 「回答好了」.
    var watching = false
    /// Ears up for what it hears (a web search).
    var listening = false
    var voiceLevel: Double?
    /// Its eyes run over words as they are written below it.
    var reading = false
    /// Where it watches instead of ahead (the caret as the person types), each -1…1.
    var gaze: CGPoint?
    /// Changes to make its ears twitch up (a key typed).
    var nudge = 0
    /// Changes to make it glance at what changed beside it and flick an ear (a new step).
    var notice = 0
    /// Up to its eyes over the edge, looking up: the refresh button held past a tap (`CatPlay`).
    var peeking = false
    /// Being petted: eyes shut happily, ears relaxed, a purr's shiver for as long as it lasts.
    var petted = false
    /// Thinking with nothing to look up yet: head tipped, eyes up, thoughts rising over its ear.
    var thinking = false
    /// Changes to make it nod: something it went to look at came back.
    var found = 0
    /// Changes to make its ears flatten briefly: something it went to look at failed.
    var failed = 0
    /// How many active tool boxes it is peeking over in 问问 (0 when not inside a box, 1 single, 2+ dual workbench).
    var rummaging = 0
}

/// App-wide state and the refresh choreography. Views read it; only its methods change it.
@MainActor
@Observable
final class AppModel {
    // MARK: Stored state

    private(set) var settings: AppSettings
    /// The theme still on screen while 问问's cat goes to pull the lamp's cord: the setting has changed, the colours
    /// change on the click (`AskLampCue`).
    var themeHeld: AppSettings.Theme?
    /// What the screens are drawn in: the theme set, or the one still held.
    var colorScheme: ColorScheme? { (themeHeld ?? settings.theme).colorScheme }
    private(set) var workspace: Workspace {
        didSet { workspaceRevision &+= 1 }
    }
    /// Lets an active question recheck project and connector grants only after a workspace edit.
    @ObservationIgnored private(set) var workspaceRevision: UInt64 = 0
    private(set) var cache: RefreshCache {
        didSet { syncUnseenReviews() }
    }
    /// Cached boolean derived from `cache` so RootView and TabBar do not observe every refresh landing.
    private(set) var hasUnseenReviews = false

    let credentials: any CredentialStore
    let feedback = Feedback()
    /// Asks for an App Store rating at a good moment.
    let reviews = ReviewAsker()
    let pro: ProStore

    private var demo: DemoProvider?
    private var firstSampleRefresh = false
    private var live: LiveProvider

    // MARK: Refresh choreography

    private(set) var isRefreshing = false
    /// While a refresh runs, when the one before it finished: it is recorded before the cat's last reaction.
    private(set) var refreshBefore: Date?
    private(set) var stages: [UUID: CardStage] = [:]
    /// What went up on each card in the latest refresh; shown as the highlighter and "+N" until it fades (`markFade`).
    private(set) var marks: [UUID: SnapshotChange] = [:]
    /// Signed marks currently presented on the overview, including its quiet cards.
    private(set) var overviewMarks: [UUID: SnapshotChange] = [:]
    private(set) var replayingOverview = false
    let replayFade = MarkFade(stay: AppModel.markStay)
    @ObservationIgnored private var replayTask: Task<Void, Never>?
    /// Where the latest refresh's marks have faded: each place `markStay` after it was seen.
    let markFade = MarkFade(stay: AppModel.markStay)
    /// Sum of this refresh's changes across projects, for the 收入 tab.
    private(set) var refreshMark: SnapshotChange?
    /// New store ratings this refresh found, per project and store; shown as "+N" on the 商店 tab with the marks.
    private(set) var ratingMarks: [UUID: [ConnectorID: Int]] = [:]
    /// Reviews this refresh read for the first time (`Review.id`), marked on the 商店 tab with the marks.
    private(set) var newReviews: Set<String> = []
    /// Orders the 收入 tab read for the first time while a refresh's marks were up (`Order.id`), marked with them.
    private(set) var newOrders: Set<String> = []
    /// The note above the tab bar when a source failed (`SourceProblem`), or a retry under way or done.
    private(set) var notice: RefreshNotice?
    private(set) var cat = CatState()
    /// What the cat remembers of the person (`CatMemory`).
    @ObservationIgnored private var catMemory = SharedContainer.catMemory.load() ?? CatMemory()
    /// Today is a day for the cat's hat: worked out at launch, when the app comes to the front and after a refresh.
    private var catHat = false
    /// A milestone the refresh just ended on, for the cat to bring from the button (`CatPlay.bring`).
    private(set) var arrivedAward: Award?
    /// Progress of the current refresh (0…1): the button's arrow grows back to full length as it rises.
    private(set) var refreshProgress: Double = 0
    /// From the cat's last reaction until it is back in, when no source failed: the button shows a tick.
    private(set) var refreshDone = false
    /// Bumped when the refresh streak is about to ask for a rating: three paws beside the button (`CatPlay.stampStreak`).
    private(set) var streakStamps = 0
    /// Every card of the running refresh has landed: only its end (the cat's reaction) is left, which a tap cuts short.
    private(set) var cardsLanded = false
    /// What 待你处理 is still reading; account numbers can outlast the refresh's cards.
    private(set) var toDoReads = ToDoReads()
    /// The review cells as they were when this refresh began: they land once, with the last project that answers
    /// reviews, instead of changing with each project.
    @ObservationIgnored private var heldReviews: [String: ToDo] = [:]

    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var iconAdoptionTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Counts refreshes' marks, so store ratings read for an earlier refresh get none.
    @ObservationIgnored private var markRound = 0
    @ObservationIgnored private var personalRead: Task<Void, Never>?
    @ObservationIgnored private var listingsRead: Task<Void, Never>?
    /// The 收入 tab's detail being read (`readRevenueDetails`).
    @ObservationIgnored private var revenueDetailTask: Task<Void, Never>?
    /// A picker asks for one project. Concurrent pickers extend this set, and the money tab requests
    /// all eligible projects (nil). Only the current serial pass retains a request.
    @ObservationIgnored private var revenueRequests: Set<UUID>? = []
    /// What each project's detail was last read for, and when.
    @ObservationIgnored private var revenueDetailRead: [UUID: (key: RevenueDetailKey, at: Date)] = [:]
    @ObservationIgnored private var revenueEventsRead: [UUID: (key: RevenueEventsKey, at: Date, events: [RevenueEvent])] = [:]
    /// Details that failed in the reads since the tab last asked: not tried again until it asks again.
    @ObservationIgnored private var revenueDetailTried: [UUID: RevenueDetailKey] = [:]
    /// Counts mode switches, so a detail read for the other mode is dropped.
    @ObservationIgnored private var revenueDetailRound = 0
    @ObservationIgnored private var revenueChangedAt: [UUID: Date] = [:]
    @ObservationIgnored private var activeRefresh: RefreshRun?
    @ObservationIgnored private var queuedRefresh: RefreshRun?
    /// The final pause, shortened when another refresh is queued.
    @ObservationIgnored private var endWait: Task<Void, Never>?
    /// The project page open on each tab (总览 and 项目 both push them): a refresh started there reads it first.
    @ObservationIgnored var openProjects: [Tab: UUID] = [:]
    /// The project whose page was opened last, which 添加 connects to first.
    @ObservationIgnored var recentProjectId: UUID?

    // MARK: Arranging

    /// 改动记录 (`ChangeLog`); loaded lazily on first read or write so cold launch skips decoding it.
    private var changeLog = ChangeLog()
    @ObservationIgnored private var changeLogLoaded = false
    private var demoChangeLog = ChangeLog()
    /// Demo mode's projects and 待你处理 as the person or 问问 arranged them since it was turned on.
    private var demoProjects: [Project]? {
        didSet { workspaceRevision &+= 1 }
    }
    private var demoToDos: ToDoLayout?

    // Local presentation only. Never rewrite a project's chosen metrics or sync a fold to another device.
    private static let foldedKey = "overview.collapsedProjects"
    private var folded = Set((UserDefaults.standard.stringArray(forKey: AppModel.foldedKey) ?? []).compactMap(UUID.init(uuidString:)))
    private var demoFolded = Set<UUID>()

    private static let foldedRangeKey = "overview.foldedRolling"
    private(set) var foldedRolling = UserDefaults.standard.bool(forKey: AppModel.foldedRangeKey)

    func selectFoldedRange(rolling: Bool) {
        guard rolling != foldedRolling else { return }
        foldedRolling = rolling
        UserDefaults.standard.set(rolling, forKey: Self.foldedRangeKey)
        feedback.select()
        Analytics.foldedRangeChanged(rolling: rolling)
    }

    func isCollapsed(_ id: UUID) -> Bool {
        (settings.demoMode ? demoFolded : folded).contains(id)
    }

    func toggleCard(_ id: UUID) {
        if settings.demoMode {
            demoFolded.formSymmetricDifference([id])
        } else {
            folded.formSymmetricDifference([id])
            saveFolds()
        }
        Analytics.cardCollapsed(isCollapsed(id))
    }

    private func saveFolds() {
        folded.formIntersection(workspace.projects.map(\.id))
        UserDefaults.standard.set(folded.map(\.uuidString), forKey: Self.foldedKey)
    }

    /// A change is being made: what it changes is kept once, by the outermost call (`recorded`).
    @ObservationIgnored private var recording = false
    private static let changeStore = FileStore<ChangeLog>(directory: .applicationSupportDirectory, name: "changes.json")

    // MARK: Connecting

    /// A key file opened in Snuffle from Files or AirDrop, waiting for the App Store connect page to take it.
    var openedKeyFile: KeyFile?
    /// How many connect flows are on screen, so an opened key file joins one instead of starting another.
    var openConnectFlows = 0

    /// How long a place's marks stay once it has been seen (`MarkFade`): a refresh's changes are read at a glance, and
    /// twelve seconds on screen felt slow.
    static let markStay: Duration = .seconds(5)
    /// Ten minutes after a refresh the cat starts flicking an ear: time to refresh again.
    static let chargeDuration: TimeInterval = 600
    static let freeProjectLimit = 2

    init(credentials: any CredentialStore, pro: ProStore) {
        self.credentials = credentials
        self.pro = pro
        let settings = SharedContainer.settings.load() ?? AppSettings()
        self.settings = settings
        workspace = SharedContainer.workspace.load() ?? Workspace()
        let loadedCache = (settings.demoMode ? SharedContainer.demoCache : SharedContainer.liveCache).load() ?? RefreshCache()
        cache = loadedCache
        hasUnseenReviews = loadedCache.hasUnseenReviews(at: Date())
        live = LiveProvider(tokens: TokenBroker(store: credentials))
        feedback.hapticsOn = settings.haptics
        feedback.soundOn = settings.sound
        if settings.demoMode { startDemo() }
        applyLaunchArguments()
        reconcileReportingDays()
        reviews.demoMode = { [unowned self] in settings.demoMode }
        reviews.refreshing = { [unowned self] in isRefreshing }
        reviews.stampStreak = { [unowned self] in streakStamps += 1 }
        syncAnalytics()
        updateCatDay()
    }

    private func syncAnalytics() {
        Analytics.setWorkspace(demoMode: settings.demoMode, projectCount: workspace.projects.count)
    }

    // MARK: The cat's days

    /// What the cat wears today: a hat on the person's anniversary or New Year.
    var catWear: CatWear { CatWear(hat: !Self.storeShots && catHat) }

    /// The cat's breed, coat, eye colours and accessories; App Store captures keep the original look.
    var catLook: CatLook { Self.storeShots ? .standard : settings.catLook }

    /// The person has been away long enough for the cat to have fallen asleep behind the button (`CatMemory.away`;
    /// not in demo mode, whose numbers are not theirs): the next refresh wakes it with a stretch, a yawn and a slow
    /// blink before it sniffs.
    var catAway: Bool {
        #if DEBUG
        if Self.catOverrides.contains("-catAway") { return true }
        #endif
        return !settings.demoMode && CatMemory.away(lastRefresh: cache.lastRefresh, now: Date())
    }

    /// Midnight to five in the morning: its eyelids hang while it sniffs, and nothing new gets a yawn.
    var catNight: Bool {
        guard !Self.storeShots else { return false }
        #if DEBUG
        if Self.catOverrides.contains("-catNight") { return true }
        #endif
        return Calendar.current.component(.hour, from: Date()) < 5
    }

    /// Works out today's hat; call when the day may have changed.
    func updateCatDay() {
        var hat = CatWear.today(memory: catMemory).hat
        #if DEBUG
        if Self.catOverrides.contains("-catHat") { hat = true }
        #endif
        if hat != catHat { catHat = hat }
    }

    #if DEBUG
    /// Debug builds launched with `-catAway`, `-catNight` or `-catHat` show those moments whatever the date; with
    /// `-catAward` a refresh ends on a thousand users for the first project, kept on the wall outside demo mode.
    private static let catOverrides = Set(ProcessInfo.processInfo.arguments.filter { $0.hasPrefix("-cat") })
    #endif

    // MARK: Derived

    var provider: any DataProvider { demo ?? live }
    /// Fresh tokens for the person's connections, renewed as they lapse.
    var tokens: TokenBroker { live.tokens }

    /// A picture an answer shows, fetched with the person's own sign-in (`AskImage`).
    func askImage(_ image: AskImage) async throws -> Data { try await live.image(image) }

    var projects: [Project] { settings.demoMode ? demoProjects ?? DemoWorld.projects : workspace.projects }

    /// The projects a change is made to: the person's, or demo mode's own, in memory for as long as it lasts.
    private var editableProjects: [Project] {
        get { projects }
        set {
            if settings.demoMode { demoProjects = newValue } else { workspace.projects = newValue }
        }
    }

    /// Keeps the workspace; demo mode's arrangement lives in memory only.
    private func saveWorkspace() {
        if !settings.demoMode { SharedContainer.workspace.save(workspace) }
    }

    /// Projects a refresh reads: the person's choice, and at most two without Pro.
    var refreshable: [Project] {
        let included = projects.filter(\.includeInRefresh)
        return settings.demoMode || pro.isPro ? included : Array(included.prefix(Self.freeProjectLimit))
    }

    func isLocked(_ project: Project) -> Bool {
        guard !settings.demoMode, !pro.isPro else { return false }
        return !projects.prefix(Self.freeProjectLimit).contains { $0.id == project.id }
    }

    /// A new project fits: always with Pro, otherwise while under the free limit.
    var canAddProject: Bool { pro.isPro || workspace.projects.count < Self.freeProjectLimit }

    var needsOnboarding: Bool { !settings.demoMode && workspace.projects.isEmpty }

    /// App Store captures hide sample marks and the cat's hat, and keep the demo and refresh appearance
    /// independent of the time of day.
    private static let storeShots: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-storeShots")
        #else
        false
        #endif
    }()

    /// Whether screens say the numbers are samples (`SharedContainer.hidesDemoMarks`).
    var marksDemo: Bool { settings.demoMode && !SharedContainer.hidesDemoMarks }

    func snapshot(_ projectId: UUID) -> ProjectSnapshot? { cache.snapshots[projectId] }

    func stage(_ projectId: UUID) -> CardStage { stages[projectId] ?? .rest }

    /// The reviews of `projects`, newest first.
    func reviews(of projects: [Project]) -> [Review] {
        projects.flatMap { cache.reviews[$0.id] ?? [] }.sorted { $0.createdAt > $1.createdAt }
    }

    /// How many of a project's reviews wait for a reply (`RefreshCache.waitsForReply`).
    func toAnswer(_ projectId: UUID) -> Int {
        cache.waitingForReply(projectId, at: Date()).count
    }

    /// Whether `review` waits for a reply: recent, unanswered and not set aside.
    func waitsForReply(_ review: Review, at now: Date = Date()) -> Bool {
        cache.waitsForReply(review, at: now)
    }

    /// 不用回: `review` stops waiting for a reply, or (`aside` false) waits again.
    func setAside(_ review: Review, _ aside: Bool = true) {
        cache.setAside(review, aside)
        saveCache()
        if aside { Analytics.reviewSetAside(review.platform) }
    }

    /// Everything that could be a cell of 待你处理, across the projects the person can open and their connections
    /// (`ToDos`); empty when nothing connected gives them something to do.
    var allToDos: [ToDo] {
        ToDos.list(projects: projects.filter { !isLocked($0) }, connections: personalConnections, cache: cache, now: Date())
    }

    /// 待你处理 as the card holds it (`card`) and what could go on it (`more`), reviews held while they are read. Demo
    /// mode has the standard card.
    var toDos: (card: [ToDo], more: [ToDo]) {
        var cells = allToDos
        if toDoReads.reviews {
            cells = cells.map { todo in
                if case .reviews = todo.kind, let held = heldReviews[todo.id] { held } else { todo }
            }
        }
        return toDoLayout.arrange(cells)
    }

    var toDoLayout: ToDoLayout { settings.demoMode ? demoToDos ?? ToDoLayout() : workspace.toDos }

    /// The person changes how 待你处理 sits on 总览 or what it holds.
    func updateToDos(_ change: (inout ToDoLayout) -> Void) {
        recorded {
            var next = toDoLayout
            change(&next)
            guard next != toDoLayout else { return }
            setToDos(next)
            saveWorkspace()
        }
    }

    private func setToDos(_ layout: ToDoLayout) {
        if settings.demoMode { demoToDos = layout } else { workspace.toDos = layout }
    }

    /// 总览's cards top to bottom: the projects, with 待你处理 in its place when `toDos` (it is on 总览).
    func homeCards(toDos: Bool) -> [HomeCard] {
        var cards = projects.map { HomeCard.project($0.id) }
        if toDos { cards.insert(.toDos, at: toDoLayout.index(among: cards.count)) }
        return cards
    }

    /// Trades places with the card `offset` places away (accessibility actions in 设置 › 项目).
    func moveOnHome(_ card: HomeCard, by offset: Int, toDos: Bool) {
        var cards = homeCards(toDos: toDos)
        guard let from = cards.firstIndex(of: card), cards.indices.contains(from + offset) else { return }
        cards.swapAt(from, from + offset)
        arrangeHome(cards)
    }

    /// Puts `card` where `target` is on 总览, the others making room (a drag in 设置 › 项目).
    func moveOnHome(_ card: HomeCard, to target: HomeCard, toDos: Bool) {
        var cards = homeCards(toDos: toDos)
        guard let from = cards.firstIndex(of: card), let to = cards.firstIndex(of: target), from != to else { return }
        cards.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        arrangeHome(cards)
    }

    /// 待你处理 under every project, now and after projects added later (移到最下面).
    func moveToDosToBottom() {
        updateToDos { $0.slot = ToDoLayout.bottom }
    }

    /// Saves 总览's cards in `cards` order: the projects', and where 待你处理 sits among them.
    private func arrangeHome(_ cards: [HomeCard]) {
        recorded {
            let ids = cards.compactMap { card -> UUID? in if case .project(let id) = card { id } else { nil } }
            guard reorder(ids) else { return }
            if let slot = cards.firstIndex(of: .toDos) {
                var toDos = toDoLayout
                toDos.place(at: slot, among: ids.count)
                setToDos(toDos)
            }
            saveWorkspace()
        }
    }

    /// Puts the projects in `ids` order; false, changing nothing, unless it names each once.
    private func reorder(_ ids: [UUID]) -> Bool {
        let byId = Dictionary(uniqueKeysWithValues: editableProjects.map { ($0.id, $0) })
        let ordered = ids.compactMap { byId[$0] }
        guard ordered.count == editableProjects.count, Set(ids).count == ids.count else { return false }
        editableProjects = ordered
        return true
    }

    private func syncUnseenReviews() {
        let unseen = cache.hasUnseenReviews(at: Date())
        if hasUnseenReviews != unseen { hasUnseenReviews = unseen }
    }

    private func ensureChangeLogLoaded() {
        guard !changeLogLoaded else { return }
        changeLogLoaded = true
        changeLog = Self.changeStore.load() ?? ChangeLog()
    }

    /// The 商店 tab is open: every review on it counts as seen, answered or not.
    func markReviewsSeen() {
        if cache.markReviewsSeen() { saveCache() }
    }

    func listings(_ projectId: UUID) -> StoreListings? { cache.listings[projectId] }

    /// `metric` added up across projects (the revenue on the 收入 tab); nil when no project has it.
    func total(_ metric: Metric) -> Double? {
        let values = projects.compactMap { project in metric.isAvailable(in: project) ? cache.snapshots[project.id]?[metric] : nil }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    /// What a project's card shows, leaving out numbers from sources it does not have.
    func layout(_ project: Project) -> CardLayout { project.card.visible(in: project) }

    var lastRefresh: Date? { cache.lastRefresh }

    var refreshCountToday: Int {
        guard let day = cache.refreshDay, Calendar.current.isDateInToday(day) else { return 0 }
        return cache.refreshCountToday
    }

    // MARK: Refresh

    var canStopRefresh: Bool { isRefreshing && !cardsLanded }

    func pressBegan() {
        cat.ducking = true
        feedback.press()
        feedback.prepare()
    }

    func pressEnded() {
        cat.ducking = false
    }

    /// Only an explicit button press stops a run. Pulls and automatic requests can still join it.
    func tapRefresh(first: UUID? = nil) {
        if canStopRefresh, let run = activeRefresh {
            stop(run)
        } else {
            _ = requestFullRefresh(first: first, trigger: .manual)
        }
    }

    /// A pull joins an ongoing round. Only the yellow button can stop it or skip the finale. A project page's pull
    /// reads its own project first.
    func pull(first: UUID? = nil) {
        if let activeRefresh, case .all = activeRefresh.selection { return }
        _ = requestFullRefresh(first: first, trigger: .manual)
    }

    func refreshAll(first: UUID? = nil, until: UUID? = nil, trigger: Analytics.RefreshTrigger = .manual) async {
        await requestFullRefresh(first: first, trigger: trigger).wait(until: until)
    }

    private func requestFullRefresh(first: UUID?, trigger: Analytics.RefreshTrigger) -> RefreshRun {
        if let queuedRefresh { return queuedRefresh }
        if let activeRefresh, case .all = activeRefresh.selection, !cardsLanded { return activeRefresh }
        let run = RefreshRun(.all(first: first), trigger: trigger)
        if activeRefresh == nil {
            start(run)
        } else {
            queuedRefresh = run
            endWait?.cancel()
        }
        return run
    }

    func refresh(_ projects: [Project], trigger: Analytics.RefreshTrigger) async {
        guard activeRefresh == nil else { return }
        let run = RefreshRun(.projects(projects), trigger: trigger)
        start(run)
        await run.wait()
    }

    private func start(_ run: RefreshRun) {
        let projects: [Project]
        switch run.selection {
        case .all(let first):
            let list = refreshable
            projects = list.filter { $0.id == first } + list.filter { $0.id != first }
        case .projects(let selected): projects = selected
        }
        guard !projects.isEmpty else { run.finish(); return }
        activeRefresh = run
        isRefreshing = true
        refreshBefore = cache.lastRefresh
        feedback.release()
        clearMarks()
        if run.trigger != .retry { show(nil) }
        refreshProgress = 0
        // Back after days away, it wakes first: a stretch and a yawn, then a slow blink, then the sniff.
        let waking = catAway
        cat = CatState(out: true, sniffing: !waking, sleepy: catNight)
        if waking { react(.yawn) }
        for project in projects { stages[project.id] = .waiting }
        run.task = Task {
            guard !Task.isCancelled else { return }
            if waking {
                try? await Task.sleep(for: .seconds(CatLife.yawnLength))
                guard !Task.isCancelled else { return }
                react(.calm)
                try? await Task.sleep(for: Self.reactionStay(.calm))
                guard !Task.isCancelled else { return }
                cat.sniffing = true
            }
            await reveal(projects, run: run)
            if activeRefresh === run { finish(run) }
        }
    }

    private func stop(_ run: RefreshRun) {
        let completed = run.completed.count
        cancel(run)
        if completed > 0 {
            saveCache(immediate: true)
            WidgetCenter.shared.reloadAllTimelines()
            markFade.run()
        }
        feedback.release()
        cat = CatState(out: true, reaction: .puzzled)
        let round = markRound
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            if markRound == round { cat = CatState() }
        }
        show(.stopped(completed))
        Analytics.refreshStopped(trigger: run.trigger, completed: completed)
    }

    private func cancel(_ run: RefreshRun) {
        personalRead?.cancel()
        endToDoReads()
        run.task?.cancel()
        endWait?.cancel()
        endWait = nil
        queuedRefresh?.finish()
        queuedRefresh = nil
        stages = [:]
        refreshProgress = 0
        refreshDone = false
        finish(run)
    }

    private func finish(_ run: RefreshRun) {
        run.finish()
        activeRefresh = nil
        isRefreshing = false
        cardsLanded = false
        if let next = queuedRefresh {
            queuedRefresh = nil
            start(next)
        }
    }

    private func reveal(_ projects: [Project], run: RefreshRun) async {
        let refreshStarted = ContinuousClock.now

        if let demo {
            let scenario = await demo.current.scenario
            guard self.demo === demo, !Task.isCancelled else { return }
            let offerSale = firstSampleRefresh && scenario == .natural
            firstSampleRefresh = false
            if offerSale { await demo.setScenario(.sale) }
            await demo.advance()
            if offerSale { await demo.setScenario(.natural) }
        }
        guard !Task.isCancelled else { return }
        let batch = read(projects)
        beginToDoReads(projects, batch: batch)
        await withTaskCancellationHandler {
            await revealCards(projects, batch: batch, run: run, started: refreshStarted)
        } onCancel: {
            batch.cancel()
        }
    }

    private func revealCards(_ projects: [Project], batch: RefreshBatch, run: RefreshRun, started refreshStarted: ContinuousClock.Instant) async {
        var total = SnapshotChange.none
        var anySale = false
        var failedProjects = 0
        var quietProjects = 0
        var met = false
        var entries: [RefreshRecord.ProjectEntry] = []
        guard !projects.isEmpty, !Task.isCancelled else { return }
        let meetings = settings.demoMode ? [] : Set(projects.indices.filter { cache.snapshots[projects[$0].id] == nil })
        for await action in RefreshRun.reveals(batch.events, count: projects.count, meetings: meetings) {
            guard !Task.isCancelled else { return }
            let index: Int, result: RefreshResult
            switch action {
            case .lift(let turn):
                stages[projects[turn].id] = .loading
                continue
            case .land(let landed, let read):
                (index, result) = (landed, read)
            }
            let project = projects[index]
            let meeting = meetings.contains(index)
            let previous = cache.snapshots[project.id]
            let known = Set((cache.reviews[project.id] ?? []).map(\.id))
            let snapshot = land(result, for: project)
            // A project read for the first time has nothing new: all of it is.
            let arrived = previous == nil ? [] : (cache.reviews[project.id] ?? []).filter { !known.contains($0.id) }
            newReviews.formUnion(arrived.map(\.id))
            let overview = SnapshotChange.overview(for: project, from: previous, to: snapshot)
            entries.append(RefreshRecord.ProjectEntry(project, snapshot: snapshot, change: overview, newReviews: arrived))
            overviewMarks[project.id] = overview
            let change = overview?.increases ?? .none
            stages[project.id] = nil

            if overview == SnapshotChange.none {
                quietProjects += 1
                feedback.settle()
            } else {
                let headline = layout(project).big[0]
                playTicks(columns: headline.format(snapshot[headline] ?? 0).filter(\.isNumber).count)
            }
            run.landed(project.id)
            landToDoReads(after: index, of: projects, batch: batch, run: run)
            if run.completed.count == 1 { observePersonal(batch.personal) }
            cardsLanded = run.completed.count == projects.count
            if change.isNews {
                marks[project.id] = change
                total.add(change)
                refreshMark = total
            }
            if meeting, !snapshot.values.isEmpty { met = true }
            if !snapshot.failures.isEmpty {
                failedProjects += 1
                result.snapshot.failures.forEach(Analytics.refreshSourceFailed)
            }
            if change.isUp { react(.glee) }
            if change.hasSale, !anySale {
                anySale = true
                feedback.sale()
            }
            refreshProgress = Double(run.completed.count) / Double(projects.count)
        }
        guard !Task.isCancelled, cardsLanded else { return }
        // The last card's rise is seen before the cat's own reaction takes over.
        await endPause(.milliseconds(300))
        guard !Task.isCancelled else { return }

        cache.recordRefresh(at: Date(), overviewMarks: overviewMarks)
        saveCache()
        var award: Award?
        if !settings.demoMode { catMemory = SharedContainer.catMemory.recordRefresh(at: Date()) }
        refreshLog.appendInBackground(RefreshRecord(
            at: Date(), place: .app, trigger: run.trigger.rawValue, number: settings.demoMode ? 0 : catMemory.refreshes, projects: entries
        ))
        if !settings.demoMode {
            updateCatDay()
            award = SharedContainer.awards.update { book in
                for project in projects {
                    if let snapshot = cache.snapshots[project.id] { book.observe(snapshot, of: project, refresh: catMemory.refreshes) }
                }
                return book.bring()
            }
        }
        #if DEBUG
        if award == nil, Self.catOverrides.contains("-catAward"), let project = projects.first {
            let refresh = catMemory.refreshes
            if settings.demoMode {
                award = Award(kind: .users(1_000), projectId: project.id, projectName: project.name, date: Date(), refresh: refresh)
            } else {
                award = SharedContainer.awards.update { book in
                    book.reach(.users(1_000), for: project, refresh: refresh)
                    return book.bring()
                }
            }
        }
        #endif
        batch.network.scheduleBackground {
            followDashboards(projects)
            findRevenue(projects)
            findPayments(projects)
            rereadFollowedDashboards()
            readListings(projects, marked: true)
        }
        Analytics.refreshCompleted(
            trigger: run.trigger, projects: projects.count, failedProjects: failedProjects,
            wentUp: total.isUp, sale: anySale, duration: ContinuousClock.now - refreshStarted
        )
        WidgetCenter.shared.reloadAllTimelines()
        markFade.run()
        let problem = SourceProblem(projects: projects, snapshot: snapshot(_:), muted: settings.mutedSources)

        cat.sniffing = false
        refreshDone = problem == nil
        let nothingNew = quietProjects == projects.count
        let finale = award == nil ? Self.finale(sale: anySale, met: met, wentUp: total.isUp, failed: problem != nil, nothingNew: nothingNew, night: cat.sleepy) : .stare
        react(finale)
        await endPause(Self.finalePause(finale))
        guard !Task.isCancelled else { return }
        // Before the cat goes back in, so it dives for the award instead.
        arrivedAward = award
        cat = CatState()
        refreshProgress = 0
        refreshDone = false
        if !settings.demoMode { reviews.refreshed(failed: problem != nil, awarded: award != nil) }
        // The refresh queued next says how it went instead.
        guard queuedRefresh == nil else { return }
        // Once the cat is back in, so it never covers the note.
        if case .retrying(let tried) = notice, problem == nil {
            show(.fixed(tried))
        } else {
            show(problem.map(RefreshNotice.problem))
        }
    }

    /// Reads `projects` again after their counting, sources or card changed, without a refresh's show: no cat, no
    /// lifted cards, not counted as a refresh. The show is only for what the person starts (the button, a pull, 重试,
    /// a new connection, or coming back with "打开 App 时自动刷新" on), never for reads Snuffle decides on itself.
    /// Reads after the refresh running, if any, and lands only if no refresh started meanwhile: that one read the
    /// projects as they are now too, and later.
    func reread(_ projects: [Project]) async {
        guard !projects.isEmpty else { return }
        await untilIdle()
        let round = markRound
        var results: [(Project, RefreshResult)] = []
        let batch = read(projects)
        for await event in batch.events {
            if case .ready(let index, let result) = event { results.append((projects[index], result)) }
        }
        await untilIdle()
        guard !Task.isCancelled, markRound == round else { batch.cancel(); return }
        observePersonal(batch.personal)
        for (project, result) in results {
            land(result, for: project)
            overviewMarks[project.id] = nil
        }
        saveCache()
        WidgetCenter.shared.reloadAllTimelines()
        batch.network.scheduleBackground { readListings(projects, marked: false) }
        // A note about these projects' sources says what is wrong now: a source signed in to again takes it away.
        if case .problem(let shown) = notice, projects.contains(where: { shown.projects.contains($0.id) }) {
            let noted = refreshable.filter { shown.projects.contains($0.id) }
            show(SourceProblem(projects: noted, snapshot: snapshot(_:), muted: settings.mutedSources).map(RefreshNotice.problem))
        }
    }

    /// Account-only results can arrive after the last card. A new round or a stop invalidates the old read.
    private func observePersonal(_ task: Task<NumberResults, Never>?) {
        guard let task else { return }
        personalRead = Task {
            let numbers = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            cache.readings.land(numbers)
            toDoNumbersLanded(numbers.outcomes.compactMap(\.request.connectionId))
            if !isRefreshing || cardsLanded { saveCache() }
            personalRead = nil
        }
    }

    private func read(_ projects: [Project]) -> RefreshBatch {
        personalRead?.cancel()
        // Account numbers a refresh was still reading are read again, and land without a show.
        if !toDoReads.connections.isEmpty { toDoReads.connections = [] }
        let widgets = SharedContainer.widgetMetrics()
        let reads = projects.map { project in
            ProjectRead(
                project: project, metrics: MetricsInUse.forProject(project, widgets: widgets),
                previous: cache.snapshots[project.id], kept: cache.reviews[project.id] ?? []
            )
        }
        // Mutating a nested value invalidates every cache observer, even when pruning removes nothing.
        let personal = personalConnections
        var readings = cache.readings
        if readings.prune(projects: self.projects, connections: personal) { cache.readings = readings }
        return provider.refreshBatch(reads, personal: personal, readings: readings, now: Date())
    }

    /// Every cell of 待你处理 this refresh reads starts showing it: reviews when a project here answers them, numbers of
    /// the connections the batch reads.
    private func beginToDoReads(_ projects: [Project], batch: RefreshBatch) {
        let reviews = projects.contains(where: \.answersReviews)
        heldReviews = [:]
        if reviews {
            for todo in allToDos { if case .reviews = todo.kind { heldReviews[todo.id] = todo } }
        }
        toDoReads = ToDoReads(
            reviews: reviews,
            connections: batch.accountConnections.union(batch.cardConnections.values.joined())
        )
    }

    /// The card at `index` landed: the numbers its read carried, and once the last project that answers reviews is in,
    /// the reviews.
    private func landToDoReads(after index: Int, of projects: [Project], batch: RefreshBatch, run: RefreshRun) {
        toDoNumbersLanded(batch.cardConnections[index] ?? [])
        if toDoReads.reviews, !projects.contains(where: { $0.answersReviews && !run.completed.contains($0.id) }) {
            toDoReads.reviews = false
            heldReviews = [:]
        }
    }

    /// Mutating an observed value invalidates its readers even when nothing goes, as on a silent reread.
    private func toDoNumbersLanded(_ connections: some Sequence<UUID>) {
        let left = toDoReads.connections.subtracting(connections)
        if left != toDoReads.connections { toDoReads.connections = left }
    }

    private func endToDoReads() {
        toDoReads = ToDoReads()
        heldReviews = [:]
    }

    /// The connections whose own numbers a refresh reads and 待你处理 shows: demo mode's made-up account there.
    private var personalConnections: [Connection] { settings.demoMode ? DemoWorld.connections : workspace.connections }

    /// Keeps what a read of `project` found, and the settings it learned on the way.
    @discardableResult
    private func land(_ result: RefreshResult, for project: Project) -> ProjectSnapshot {
        guard projects.first(where: { $0.id == project.id })?.reportingTimeZone == project.reportingTimeZone else {
            return cache.snapshots[project.id] ?? result.snapshot
        }
        adoptPostHogSettings(zone: result.posthogTimeZone, currency: result.posthogCurrency, for: project.id)
        adoptSurfaces(result.surfaces, for: project.id)
        guard projects.first(where: { $0.id == project.id })?.reportingTimeZone == project.reportingTimeZone else {
            return result.snapshot
        }
        var result = result
        if let changed = revenueChangedAt[project.id], result.snapshot.fetchedAt < changed {
            // A read started before the source changed must not land the other account's money.
            result.snapshot.discardSales()
        }
        return cache.land(result, for: project)
    }

    /// A pause at the end of a refresh, skipped once a tap has queued the next refresh.
    private func endPause(_ duration: Duration) async {
        guard queuedRefresh == nil else { return }
        let pause = Task<Void, Never> { try? await Task.sleep(for: duration) }
        endWait = pause
        await pause.value
        if !Task.isCancelled { endWait = nil }
    }

    private func untilIdle() async {
        while let activeRefresh { await activeRefresh.wait() }
    }

    /// Reads the store listings of `projects` that are due after the cards:
    /// they are not on 总览, so they neither compete with the cards' reads nor hold up the refresh. Each lands as it
    /// comes; with `marked`, new ratings are marked on the 商店 tab unless another refresh has started since.
    private func readListings(_ projects: [Project], marked: Bool) {
        guard listingsRead == nil else { return }
        let provider = self.provider
        let now = Date()
        let due = projects.filter { $0.hasStore && (cache.listings[$0.id]?.needsRead(for: $0, at: now) ?? true) }
        guard !due.isEmpty else { return }
        let round = markRound
        listingsRead = Task {
            await withTaskGroup(of: (Project, StoreListings).self) { group in
                var next = due.makeIterator()
                @MainActor func submit(_ project: Project) {
                    let previous = cache.listings[project.id]
                    group.addTask { (project, await provider.listings(for: project, previous: previous)) }
                }
                for _ in 0..<RefreshBatch.projectLimit {
                    if let project = next.next() { submit(project) }
                }
                for await (project, listings) in group {
                    guard !Task.isCancelled else { return }
                    let added = cache.land(listings, for: project)
                    // Brought at the next refresh, as it lands after this one's show.
                    if !settings.demoMode {
                        SharedContainer.awards.update { $0.observe(cache.listings[project.id] ?? listings, of: project, refresh: catMemory.refreshes) }
                    }
                    if marked, round == markRound, !added.isEmpty { ratingMarks[project.id] = added }
                    adoptStorefronts(of: project.id)
                    if let project = next.next() { submit(project) }
                }
            }
            guard !Task.isCancelled else { return }
            saveCache()
            listingsRead = nil
        }
    }

    /// Reads the listings of store projects that have none yet, such as right after an update, without a refresh.
    func loadMissingListings() {
        guard !isRefreshing else { return }
        RefreshNetwork().scheduleBackground {
            readListings(projects.filter { $0.hasStore && cache.listings[$0.id] == nil }, marked: false)
        }
    }

    private func playTicks(columns: Int) {
        let round = markRound
        for column in 0..<columns {
            Task {
                try? await Task.sleep(for: .milliseconds(column * 110))
                guard isRefreshing, markRound == round else { return }
                feedback.tick(column: column)
            }
        }
    }

    private func react(_ reaction: CatState.Reaction) {
        cat.reaction = reaction
        cat.reactionToken += 1
        let token = cat.reactionToken
        let round = markRound
        Task {
            try? await Task.sleep(for: Self.reactionStay(reaction))
            if markRound == round, cat.reactionToken == token { cat.reaction = nil }
        }
    }

    /// How long a reaction shows: a sale's two hops, a look left and right (`CatHead`), a slow blink, a yawn, or one
    /// quick beat.
    static func reactionStay(_ reaction: CatState.Reaction) -> Duration {
        switch reaction {
        case .cheer: .milliseconds(1200)
        case .look: .milliseconds(1500)
        case .meet: .milliseconds(1700)
        case .yawn: .seconds(CatLife.yawnLength)
        case .calm, .flat: .milliseconds(1100)
        default: .milliseconds(560)
        }
    }

    /// The cat's last reaction to a refresh: the biggest news wins. Meeting a product is never celebrated, however big
    /// its numbers; late at night, nothing new gets a yawn instead of a look around.
    static func finale(sale: Bool, met: Bool, wentUp: Bool, failed: Bool, nothingNew: Bool, night: Bool) -> CatState.Reaction {
        if sale { return .cheer }
        if met { return .meet }
        if wentUp { return .glee }
        if failed { return .flat }
        if nothingNew { return night ? .yawn : .look }
        return .blink
    }

    /// How long a refresh's last reaction holds the cat out before it goes back in.
    static func finalePause(_ reaction: CatState.Reaction) -> Duration {
        switch reaction {
        case .stare: .milliseconds(450)
        case .cheer: .milliseconds(1250)
        case .look: .milliseconds(1600)
        case .meet: .milliseconds(1800)
        case .yawn: .seconds(CatLife.yawnLength + 0.1)
        case .flat: .milliseconds(1100)
        default: .milliseconds(900)
        }
    }

    /// The cat took the award to bring it (`CatPlay.bring`).
    func awardTaken() { arrivedAward = nil }

    /// Where refreshes are written down: the demo's apart from the person's own.
    var refreshLog: RefreshLog { settings.demoMode ? SharedContainer.demoRefreshLog : SharedContainer.refreshLog }

    var canReplayOverview: Bool { !isRefreshing && !cache.overviewMarks.isEmpty }

    func replayOverview() {
        guard canReplayOverview else { return }
        replayTask?.cancel()
        replayingOverview = true
        overviewMarks = [:]
        replayFade.reset()
        // Give even a still-visible chip a new entrance on successive taps.
        replayTask = Task {
            guard (try? await Task.sleep(for: .milliseconds(160))) != nil else { return }
            overviewMarks = cache.overviewMarks
            replayFade.run()
            Analytics.overviewRefreshReplayed()
        }
    }

    private func clearMarks() {
        markFade.reset()
        markRound += 1
        marks = [:]
        replayTask?.cancel()
        replayTask = nil
        replayingOverview = false
        replayFade.reset()
        overviewMarks = [:]
        refreshMark = nil
        ratingMarks = [:]
        newReviews = []
        newOrders = []
    }

    // MARK: 收入 detail

    /// The 收入 tab's detail of each project (`RevenueDetail`), read while the tab is in front; kept for this launch.
    private(set) var revenueDetails: [UUID: RevenueDetail] = [:]
    /// Why a project's detail could not be read, until it can.
    private(set) var revenueDetailFailures: [UUID: String] = [:]

    /// The projects the 收入 tab shows: those that take revenue, and those linked to RevenueCat for its subscriptions.
    var moneyProjects: [Project] { refreshable.filter { $0.metrics.revenue != .none || $0.revenueCat != nil || $0.stripe != nil } }

    /// Reads the detail of each project whose sales changed since its last read, one project at a time (RevenueCat
    /// allows 25 chart reads a minute), and a RevenueCat project's again once an hour has passed for its
    /// subscriptions. A call during a read waits for it; the read picks up what changed meanwhile.
    func readRevenueDetails(for projectId: UUID? = nil) async {
        await readRevenueDetails(for: projectId) { [self] project, previous in
            try await provider.revenueDetail(for: project, previous: previous)
        }
    }

    typealias ReadDetail = @MainActor (Project, RevenueDetail?) async throws -> RevenueDetail?

    func readRevenueDetails(for projectId: UUID?, read: @escaping ReadDetail) async {
        guard !Task.isCancelled else { return }
        if let projectId {
            guard moneyProjects.contains(where: { $0.id == projectId && !isLocked($0) }) else { return }
            revenueRequests?.insert(projectId)
        } else {
            revenueRequests = nil
        }
        if revenueDetailTask == nil {
            revenueDetailTried = [:]
            let round = revenueDetailRound
            RefreshNetwork().scheduleBackground {
                revenueDetailTask = Task {
                    while round == revenueDetailRound, let (project, key) = nextRevenueDetail(now: Date()) {
                        await readRevenueDetail(project, key: key, round: round, read: read)
                    }
                    if round == revenueDetailRound {
                        revenueDetailTask = nil
                        revenueRequests = []
                    }
                }
            }
        }
        await revenueDetailTask?.value
    }

    private func nextRevenueDetail(now: Date) -> (Project, RevenueDetailKey)? {
        for project in moneyProjects {
            if let revenueRequests, !revenueRequests.contains(project.id) || isLocked(project) { continue }
            let key = RevenueDetailKey(project: project, snapshot: snapshot(project.id), now: now)
            guard revenueDetailTried[project.id] != key else { continue }
            guard let read = revenueDetailRead[project.id] else { return (project, key) }
            if read.key != key || ((project.revenueCat != nil || project.stripe != nil) && now.timeIntervalSince(read.at) >= RevenueDetail.subscriptionsStay) {
                return (project, key)
            }
        }
        return nil
    }

    private func readRevenueDetail(_ project: Project, key: RevenueDetailKey, round: Int, read: ReadDetail) async {
        // Both sales and supplemental subscriptions belong to the connection they were read under.
        let previous = revenueDetailRead[project.id]?.key.source == key.source ? revenueDetails[project.id] : nil
        let revision = workspaceRevision, wasPro = pro.isPro
        func stillRequested() -> Bool {
            guard round == revenueDetailRound else { return false }
            if revision == workspaceRevision, wasPro == pro.isPro { return true }
            if let revenueRequests, !revenueRequests.contains(project.id) || isLocked(project) { return false }
            return moneyProjects.contains { $0.id == project.id && RevenueDetailSource($0) == key.source }
        }
        do {
            let detail = try await read(project, previous)
            guard stillRequested() else { return }
            revenueDetails[project.id] = detail
            revenueDetailRead[project.id] = (key, Date())
            revenueDetailFailures[project.id] = nil
            // Orders a refresh brought are marked with its marks; a first read has nothing new.
            if let previous, let detail, refreshMark != nil {
                let known = Set(previous.days.flatMap(\.sales).map(\.id))
                newOrders.formUnion(detail.days.flatMap(\.sales).map(\.id).filter { !known.contains($0) })
            }
        } catch {
            guard stillRequested() else { return }
            revenueDetailTried[project.id] = key
            revenueDetailFailures[project.id] = describe(error)
        }
    }

    func payers(of order: Order, in project: Project) async throws -> Payer.Lookup? {
        try await provider.payers(of: order, in: project)
    }

    func payerActivity(of order: Order, in project: Project) async throws -> PayerActivity? {
        try await provider.payerActivity(of: order, in: project)
    }

    // MARK: 收入 months

    /// The 收入 tab's months of each project (`RevenueMonths`), read while 12 个月 or 全部 is shown; kept for this launch.
    private(set) var revenueMonths: [UUID: RevenueMonths] = [:]
    /// Why a project's months could not be read, until they can.
    private(set) var revenueMonthsFailures: [UUID: String] = [:]
    /// What each project's months were read (or last tried) for, and when.
    @ObservationIgnored private var revenueMonthsRead: [UUID: (key: RevenueMonthsKey, at: Date)] = [:]
    @ObservationIgnored private var revenueMonthsTask: Task<Void, Never>?

    /// Reads the months of each project that takes revenue, one project at a time (RevenueCat allows 25 chart reads
    /// a minute): again when its source or RevenueCat sales change, or an hour passes (`RevenueMonths.stay`); a failure is retried
    /// after a minute. A call during a read waits for it, then reads what is still due.
    func readRevenueMonths() async {
        if let running = revenueMonthsTask { await running.value }
        guard !Task.isCancelled, revenueMonthsTask == nil else { return }
        let round = revenueDetailRound
        let task = Task { [self] in
            for project in moneyProjects where project.metrics.revenue != .none && !isLocked(project) {
                guard round == revenueDetailRound else { return }
                let now = Date()
                let key = RevenueMonthsKey(project: project, snapshot: snapshot(project.id), now: now)
                if let read = revenueMonthsRead[project.id], read.key.source == key.source {
                    if revenueMonthsFailures[project.id] != nil {
                        if now.timeIntervalSince(read.at) < 60 { continue }
                    } else if read.key == key, let months = revenueMonths[project.id], !months.isDue(at: now) {
                        continue
                    }
                }
                let result: Result<RevenueMonths?, Error>
                do { result = .success(try await provider.revenueMonths(for: project, splits: true)) } catch { result = .failure(error) }
                // Read for a project whose source or mode changed meanwhile: dropped.
                guard round == revenueDetailRound, moneyProjects.contains(where: { $0.id == project.id && RevenueDetailSource($0) == key.source }) else { continue }
                // A later refresh queues its own read. Do not replace the breakdown with an older result.
                guard key == RevenueMonthsKey(project: project, snapshot: snapshot(project.id), now: Date()) else { continue }
                revenueMonthsRead[project.id] = (key, Date())
                switch result {
                case .success(let months):
                    revenueMonths[project.id] = months
                    revenueMonthsFailures[project.id] = nil
                    if let months, !settings.demoMode, cache.snapshots[project.id]?.applyRevenueCatMonths(months, for: project) == true {
                        // The write itself must not trigger another four split requests.
                        revenueMonthsRead[project.id] = (RevenueMonthsKey(project: project, snapshot: snapshot(project.id), now: now), Date())
                        saveCache()
                    }
                case .failure(let error):
                    revenueMonthsFailures[project.id] = describe(error)
                }
            }
        }
        revenueMonthsTask = task
        await task.value
        if revenueMonthsTask == task { revenueMonthsTask = nil }
    }

    private func forgetRevenueDetail(_ id: UUID) {
        revenueMonths[id] = nil
        revenueMonthsFailures[id] = nil
        revenueMonthsRead[id] = nil
        revenueRequests?.remove(id)
        revenueDetailRead[id] = nil
        revenueDetailTried[id] = nil
        revenueDetails[id] = nil
        revenueDetailFailures[id] = nil
    }

    private func forgetRevenueDetails() {
        revenueDetailRound += 1
        revenueDetailTask?.cancel()
        revenueDetailTask = nil
        revenueMonthsTask?.cancel()
        revenueMonthsTask = nil
        revenueMonths = [:]
        revenueMonthsFailures = [:]
        revenueMonthsRead = [:]
        revenueRequests = []
        revenueDetailRead = [:]
        revenueDetailTried = [:]
        revenueDetails = [:]
        revenueDetailFailures = [:]
    }

    // MARK: Failed sources

    /// What failed in the last refresh of each project shown, for the status line and the dot on 项目.
    var sourceProblem: SourceProblem? {
        SourceProblem(projects: refreshable, snapshot: snapshot(_:), muted: settings.mutedSources)
    }

    private func show(_ next: RefreshNotice?) {
        noticeTask?.cancel()
        notice = next
        guard let stay = next?.stay else { return }
        noticeTask = Task {
            try? await Task.sleep(for: stay)
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    func dismissNotice() { show(nil) }

    /// 重试: reads again the projects the note is about, or `projectIds`, and says when their sources answer.
    func retry(_ projectIds: [UUID]? = nil) async {
        guard !isRefreshing else { return }
        let current: SourceProblem? = if case .problem(let problem) = notice { problem } else { nil }
        let ids = projectIds ?? current?.projects ?? []
        let list = projects.filter { ids.contains($0.id) }
        guard !list.isEmpty else { return }
        let tried = projectIds == nil ? current : SourceProblem(projects: list, snapshot: snapshot(_:), muted: settings.mutedSources)
        if let tried { show(.retrying(tried)) }
        await refresh(list, trigger: .retry)
    }

    /// The person's choice to be told, or not, when `platform` fails. A note only about muted sources goes.
    func setReminder(_ on: Bool, for platform: ConnectorID) {
        update { settings in
            if on { settings.mutedSources.remove(platform) } else { settings.mutedSources.insert(platform) }
        }
        if case .problem(let problem) = notice, problem.kind != .offline, problem.connectors.allSatisfy(settings.mutedSources.contains) {
            show(nil)
        }
    }

    /// Refreshes when the app comes to the front, at most once every two minutes.
    func refreshOnOpenIfNeeded() async {
        guard settings.refreshOnOpen, !needsOnboarding else { return }
        if let last = cache.lastRefresh, Date().timeIntervalSince(last) < 120 { return }
        await refreshAll(trigger: .open)
    }

    // MARK: Stores

    /// The person says the product is not on `platform`: the 商店 tab stops offering to connect it.
    func leaveOut(_ platform: ConnectorID, of project: Project) {
        guard var current = projects.first(where: { $0.id == project.id }) else { return }
        current.storesLeftOut.insert(platform)
        save(project: current)
    }

    // MARK: Reviews

    func reply(to review: Review, text: String) async throws {
        guard let project = projects.first(where: { $0.id == review.projectId }) else { return }
        let sample = demo
        try await provider.reply(to: review, text: text, in: project)
        guard sample === demo else { return }
        if var list = cache.reviews[project.id], let index = list.firstIndex(where: { $0.id == review.id }) {
            list[index].reply = ReviewReply(text: text, date: Date(), pending: sample == nil && review.platform == .appStore)
            cache.reviews[project.id] = list
            cache.recount(project.id, at: Date())
            saveCache()
        }
    }

    // MARK: Workspace

    func setReportingZone(_ zone: ReportingZone) {
        guard !settings.demoMode, workspace.reportingZone != zone else { return }
        let before = workspace.projects
        workspace.reportingZone = zone
        saveWorkspace()
        Analytics.reportingZoneChanged(project: false)
        let changed = zip(before, projects).compactMap { old, new in
            old.reportingTimeZone != new.reportingTimeZone ? new : nil
        }
        recountDays(changed)
    }

    /// Discard pre-UTC readings on upgrade before displaying the first card or using a cached tally.
    private func reconcileReportingDays() {
        guard !settings.demoMode else { return }
        let mismatched = cache.discardMismatchedDays(for: workspace.projects)
        if !mismatched.isEmpty { recountDays(mismatched) }
    }

    private func recountDays(_ changed: [Project]) {
        guard !changed.isEmpty else { return }
        for project in changed {
            let id = project.id
            cache.snapshots[id] = nil
            cache.overviewMarks[id] = nil
            overviewMarks[id] = nil
            marks[id] = nil
            boards[id] = nil
            clearTrafficMonth(id)
            if project.revenueConnector == .posthog { forgetRevenueDetail(id) }
        }
        saveCache(immediate: true)
        WidgetCenter.shared.reloadAllTimelines()
        let ids = Set(changed.map(\.id))
        let included = refreshable.filter { ids.contains($0.id) }
        Task { await reread(included) }
    }

    /// Source metadata is updated even under a fixed local zone.
    private func adoptPostHogSettings(zone: String?, currency: String?, for projectId: UUID) {
        guard let index = workspace.projects.firstIndex(where: { $0.id == projectId }), let link = workspace.projects[index].posthog else { return }
        var adopted = link
        if let zone, TimeZone(identifier: zone) != nil { adopted.timeZone = zone }
        if let currency, !currency.isEmpty { adopted.baseCurrency = currency }
        guard adopted != link else { return }
        let old = workspace.projects[index]
        workspace.projects[index].posthog = adopted
        workspace.projects[index].rebaseFirstDay(from: old)
        SharedContainer.workspace.save(workspace)
        if old.reportingTimeZone != workspace.projects[index].reportingTimeZone {
            recountDays([workspace.projects[index]])
        }
    }

    /// The App Store storefronts the daily look found ratings in become the ones its rating and keyless reviews are
    /// read in (`AppStoreLink.countries`). An app nobody rated yet keeps the storefront it was linked in.
    private func adoptStorefronts(of projectId: UUID) {
        guard !settings.demoMode, let listing = cache.listings[projectId]?.appStore, listing.sweptAt != nil, !listing.regions.isEmpty,
              let index = workspace.projects.firstIndex(where: { $0.id == projectId }),
              let link = workspace.projects[index].appStore else { return }
        let countries = listing.regions.map(\.country)
        guard countries != link.countries else { return }
        workspace.projects[index].appStore?.countries = countries
        SharedContainer.workspace.save(workspace)
    }

    /// Keeps the surfaces a refresh found for a project that had none, so it looks only once; the earlier builds'
    /// choices are in them now.
    private func adoptSurfaces(_ surfaces: [ProjectSurface]?, for projectId: UUID) {
        if workspace.adopt(surfaces, for: projectId) { SharedContainer.workspace.save(workspace) }
    }

    func save(project: Project) {
        recorded { keep(project) }
    }

    private func invalidateRevenue(from before: Project, to project: Project) {
        guard RevenueDetailSource(before) != RevenueDetailSource(project) else { return }
        forgetRevenueDetail(project.id)
        let changedCat = (before.metrics.revenue == .revenueCat || project.metrics.revenue == .revenueCat) &&
            (before.metrics.revenue != project.metrics.revenue || before.revenueCat != project.revenueCat)
        guard changedCat || before.stripe != project.stripe || before.stripeRevenueLink != project.stripeRevenueLink else { return }
        boards[project.id] = nil
        guard changedCat || before.stripeRevenueLink != project.stripeRevenueLink else { return }
        revenueChangedAt[project.id] = .now
        cache.snapshots[project.id]?.discardSales()
        saveCache()
    }

    private func keep(_ project: Project) {
        var project = project
        project.keepCardChartsInUse()
        // A sample project changes in memory, for as long as demo mode lasts.
        if settings.demoMode, let index = editableProjects.firstIndex(where: { $0.id == project.id }) {
            invalidateRevenue(from: editableProjects[index], to: project)
            editableProjects[index] = project
            return
        }
        let index = workspace.projects.firstIndex { $0.id == project.id }
        if let index {
            let before = workspace.projects[index]
            invalidateRevenue(from: before, to: project)
            // Google Play reviews are kept across refreshes; another app's are not this one's, nor its listing.
            if let package = before.googlePlay?.packageName, package != project.googlePlay?.packageName {
                cache.forgetStore(.googlePlay, of: project.id)
                saveCache()
            }
            // Another app, or a key that can now read the review state: the listing is read again.
            if let link = before.appStore, link.appId != project.appStore?.appId || link.connectionId != project.appStore?.connectionId {
                cache.listings[project.id]?.appStore = nil
                saveCache()
            }
            workspace.projects[index] = project
        } else {
            workspace.projects.append(project)
        }
        SharedContainer.workspace.save(workspace)
        syncAnalytics()
        Analytics.projectSaved(project, isNew: index == nil, projectCount: workspace.projects.count)
        SharedContainer.removeProjectIcons(project.id, keeping: project.iconVersion)
        if !project.canAutoAdoptIcon {
            iconAdoptionTasks.removeValue(forKey: project.id)?.task.cancel()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Adopts a connected store's icon for a saved project that still has its default monogram (and whose person did
    /// not explicitly clear its picture). Owned here so dismissing the connect sheet never drops the fetch.
    @discardableResult
    func adoptStoreIcon(for projectId: UUID, from source: ProjectIcons.StoreSource, knownURL: URL? = nil, http: HTTPClient = HTTPClient()) -> Task<Void, Never>? {
        guard !settings.demoMode,
              let project = workspace.projects.first(where: { $0.id == projectId }),
              project.canAutoAdoptIcon,
              project.matchesIconSource(source) else { return nil }
        iconAdoptionTasks.removeValue(forKey: projectId)?.task.cancel()
        let token = UUID()
        let task = Task { [weak self] in
            defer {
                if let self, self.iconAdoptionTasks[projectId]?.id == token {
                    self.iconAdoptionTasks[projectId] = nil
                }
            }
            guard let data = await ProjectIcons.fetchStoreIconData(from: source, knownURL: knownURL, http: http),
                  !Task.isCancelled,
                  let self,
                  let current = self.workspace.projects.first(where: { $0.id == projectId }),
                  current.canAutoAdoptIcon,
                  current.matchesIconSource(source),
                  let version = try? await ProjectIcons.save(data: data, for: current) else { return }
            guard !Task.isCancelled,
                  let index = self.workspace.projects.firstIndex(where: { $0.id == projectId }),
                  self.workspace.projects[index].canAutoAdoptIcon,
                  self.workspace.projects[index].matchesIconSource(source) else {
                let keep = self.workspace.projects.first(where: { $0.id == projectId })?.iconVersion
                SharedContainer.removeProjectIcons(projectId, keeping: keep)
                return
            }
            var updated = self.workspace.projects[index]
            updated.iconVersion = version
            self.save(project: updated)
        }
        iconAdoptionTasks[projectId] = (token, task)
        return task
    }

    /// Saves a card layout for `project`, or for every project when `everywhere` (each project's own events stay
    /// on its own card), then reads any number that is now shown but was never read, and `project` again when its
    /// sources or counting changed (`countingChanged`).
    func saveCard(_ layout: CardLayout, for project: Project, everywhere: Bool, dragged: Bool = false, countingChanged: Bool = false, measured: [Metric: Double] = [:]) {
        recorded { keepCard(layout, for: project, everywhere: everywhere, dragged: dragged, countingChanged: countingChanged, measured: measured) }
    }

    private func keepCard(_ layout: CardLayout, for project: Project, everywhere: Bool, dragged: Bool, countingChanged: Bool, measured: [Metric: Double]) {
        var changed: [Project] = []
        var all = editableProjects
        for index in all.indices {
            var target = all[index]
            if target.id == project.id {
                invalidateRevenue(from: target, to: project)
                target = project
                target.card = layout
            } else if everywhere {
                // This project's own events keep their places where the shared layout leaves room, and its numbers
                // the names given them here.
                var card = CardLayout(big: layout.big.filter(\.isShared), rows: layout.rows.map { $0.filter(\.isShared) }, trend: layout.trend, split: layout.split, perSurface: layout.perSurface, names: target.card.names)
                for metric in target.card.metrics where !metric.isShared {
                    if let opening = card.openings.first { card = card.placing(metric, at: opening) }
                }
                target.card = card
            } else {
                continue
            }
            target.keepCardChartsInUse()
            all[index] = target
            changed.append(target)
        }
        editableProjects = all
        saveWorkspace()
        // What the library just read is today's number too: keep it rather than reading it again.
        if !countingChanged, !measured.isEmpty, var snapshot = cache.snapshots[project.id] {
            // Unless the cache was read under other counting, whose numbers the next refresh replaces anyway.
            let current = snapshot.countedAs == project.metrics.inEffect
            snapshot.values.merge(measured.filter { current || !$0.key.followsCounting }) { $1 }
            cache.snapshots[project.id] = snapshot
            saveCache()
        }
        Analytics.cardLayoutSaved(layout, everywhere: everywhere, dragged: dragged)
        WidgetCenter.shared.reloadAllTimelines()
        let unread = changed.filter { target in
            if countingChanged && target.id == project.id { return true }
            let snapshot = cache.snapshots[target.id]
            return target.cardNumbers.contains { snapshot?[$0] == nil }
        }
        if !unread.isEmpty { Task { await reread(unread) } }
    }

    /// Folded placements are independent of the expanded layout, even when applied to all cards.
    func saveFoldedRow(_ ids: [String]?, for id: UUID, everywhere: Bool) {
        var all = editableProjects
        var changed = Set<UUID>()
        for index in all.indices {
            guard all[index].posthog != nil, everywhere || all[index].id == id, all[index].foldedMetricIDs != ids else { continue }
            all[index].foldedMetricIDs = ids
            changed.insert(all[index].id)
        }
        guard !changed.isEmpty else { return }
        editableProjects = all
        saveWorkspace()
        Analytics.foldedRowSaved(everywhere: everywhere)
        let unread = refreshable.filter { project in
            changed.contains(project.id) && project.card.trend && project.foldedMetrics.contains { cache.snapshots[project.id]?[$0] == nil }
        }
        Task { await reread(unread) }
    }

    /// Puts a number from a dashboard chart on `project`'s card (`CardLayout.pinning`) and keeps the chart, so every
    /// refresh reads it again. What the chart shows now is the number until then. False when the card has no room.
    @discardableResult
    func pinNumber(_ number: ChartNumber, chart tile: InsightTile, reading: ChartReading, on project: Project) -> Bool {
        guard var current = projects.first(where: { $0.id == project.id }), let card = layout(current).pinning(number) else { return false }
        current.cardCharts.removeAll { $0.id == tile.id }
        current.cardCharts.append(tile)
        saveCard(card, for: current, everywhere: false, measured: [.chart(number): reading.value])
        if let before = reading.before, cache.snapshots[project.id] != nil {
            cache.snapshots[project.id]?.previous[.chart(number)] = before
            saveCache()
        }
        return true
    }

    /// Has a surface's card row show a dashboard chart's days (`ProjectSurface.chart`), from what the chart shows now
    /// until the next refresh reads it again. A chart has no split by system, so the row's goes.
    func followChart(_ tile: InsightTile, days: [Int], surface id: String, on project: Project) {
        guard var current = projects.first(where: { $0.id == project.id }), let index = current.metrics.surfaces?.firstIndex(where: { $0.id == id }) else { return }
        current.metrics.surfaces?[index].chart = tile.id
        current.metrics.surfaces?[index].splitBySystem = false
        current.cardCharts.removeAll { $0.id == tile.id }
        current.cardCharts.append(tile)
        save(project: current)
        if let row = cache.snapshots[project.id]?.surfaces.firstIndex(where: { $0.id == id && $0.system.isEmpty }) {
            cache.snapshots[project.id]?.surfaces[row].board = days
            saveCache()
        } else {
            Task { await reread([current]) }
        }
    }

    // MARK: Boards and dashboards

    /// Looks once at the dashboards of projects added before Snuffle read them, and counts the way they do when they
    /// say so on purpose. A project whose dashboards cannot be read yet (an account without the new permission) is
    /// looked at again after the next refresh.
    private func followDashboards(_ refreshed: [Project]) {
        guard !settings.demoMode else { return }
        let unchecked = refreshed.filter { $0.posthog != nil && !$0.dashboardChecked }
        guard !unchecked.isEmpty else { return }
        let provider = self.provider
        Task {
            for project in unchecked {
                // `try?` would fold "no counting" into "could not read"; only the second is looked at again.
                let found: DashboardReading.Counting?
                do { found = try await provider.dashboardCounting(for: project) } catch { continue }
                guard let index = workspace.projects.firstIndex(where: { $0.id == project.id }), !workspace.projects[index].dashboardChecked else { continue }
                var current = workspace.projects[index]
                current.dashboardChecked = true
                // Only Snuffle's own counting is replaced: one the person set up stays theirs.
                let follow = found.flatMap { current.metrics.isStandardPeople ? $0 : nil }
                if let follow {
                    current.metrics = follow.applied(to: current.metrics, timeZone: current.zone)
                    Analytics.countingChanged(.dashboard, settings: current.metrics)
                }
                workspace.projects[index] = current
                SharedContainer.workspace.save(workspace)
                guard follow != nil else { continue }
                await refreshRecounted(current)
            }
        }
    }

    /// The project's events that carry money (`DataProvider.revenueEvents`), kept for an hour per PostHog project and
    /// surfaces: the search scans a week of events, and the pages asking for it open often.
    func revenueEvents(for project: Project) async throws -> [RevenueEvent] {
        let key = RevenueEventsKey(project: project)
        if let kept = revenueEventsRead[project.id], kept.key == key, Date().timeIntervalSince(kept.at) < 3_600 { return kept.events }
        let events = try await provider.revenueEvents(for: project)
        revenueEventsRead[project.id] = (key, Date(), events)
        return events
    }

    /// Looks once at the PostHog events of projects added before Snuffle found revenue events (`RevenueEvent.best`),
    /// and counts revenue by the one carrying money while nothing else does. A project whose events cannot be read
    /// is looked at again after the next refresh.
    private func findRevenue(_ refreshed: [Project]) {
        guard !settings.demoMode else { return }
        let unchecked = refreshed.filter { $0.posthog != nil && !$0.revenueChecked }
        guard !unchecked.isEmpty else { return }
        Task {
            for project in unchecked {
                guard let events = try? await revenueEvents(for: project),
                      let index = workspace.projects.firstIndex(where: { $0.id == project.id }), !workspace.projects[index].revenueChecked else { continue }
                var current = workspace.projects[index]
                let counted = current.adoptRevenue(events)
                if counted { forgetRevenueDetail(current.id) }
                workspace.projects[index] = current
                SharedContainer.workspace.save(workspace)
                if counted { await refreshRecounted(current) }
            }
        }
    }

    /// Looks for the PostHog events that record a payment (`PaymentEvent`) of projects not looked at in a week, for 问问
    /// to know every one and where it comes from. A project whose events cannot be read is tried after the next refresh.
    private func findPayments(_ refreshed: [Project]) {
        guard !settings.demoMode else { return }
        let now = Date()
        let due = refreshed.filter { $0.posthog != nil && $0.payments?.isStale(now: now) != false }
        guard !due.isEmpty else { return }
        Task {
            for project in due {
                guard let events = try? await provider.paymentEvents(for: project),
                      let index = workspace.projects.firstIndex(where: { $0.id == project.id }) else { continue }
                workspace.projects[index].payments = PaymentEvents(events: events, checkedAt: now)
                SharedContainer.workspace.save(workspace)
            }
        }
    }

    /// Bumped when `DashboardReading.counting` reads dashboards differently, so projects that follow one read it
    /// again. 2: only a platform-like breakdown names the platform (a version or source breakdown put everyone under
    /// "unknown"), and conditions typed in SQL match the same ones picked in a chart's filters. 3: a dashboard that
    /// counts only part of the product (`reachesEverySurface`: its mobile app alone) is no longer followed, so the
    /// total and the card's rows cover the website and the extension too.
    /// Remove this and `rereadFollowedDashboards` after 2027-03-01, once every install has read its dashboards again.
    private static let dashboardReader = 3
    @ObservationIgnored private var rereadingDashboards = false

    /// Reads the counting of every project that follows a dashboard once more with the current reader, and goes back
    /// to Snuffle's own counting where the dashboard counts only part of the product. Runs once per install; when a
    /// dashboard cannot be read, the next refresh tries again.
    private func rereadFollowedDashboards() {
        let key = "dashboardReader"
        guard !settings.demoMode, !rereadingDashboards, UserDefaults.standard.integer(forKey: key) < Self.dashboardReader else { return }
        let following = workspace.projects.filter { $0.posthog != nil && $0.metrics.dashboard != nil }
        rereadingDashboards = true
        let provider = self.provider
        Task {
            defer { rereadingDashboards = false }
            var unread = false
            for project in following {
                guard let ref = project.metrics.dashboard, let detail = try? await provider.dashboard(ref, for: project) else {
                    unread = true
                    continue
                }
                guard let counting = DashboardReading.counting(detail) else { continue }
                let whole: Bool
                do { whole = try await provider.reachesEverySurface(counting, for: project) } catch {
                    unread = true
                    continue
                }
                // Only a counting still following that dashboard is replaced: the person may have changed it meanwhile.
                guard let index = workspace.projects.firstIndex(where: { $0.id == project.id }), workspace.projects[index].metrics.dashboard == ref else { continue }
                var current = workspace.projects[index]
                current.metrics = whole ? counting.applied(to: current.metrics, timeZone: current.zone) : current.metrics.snuffleDefault
                guard current.metrics != workspace.projects[index].metrics else { continue }
                workspace.projects[index] = current
                SharedContainer.workspace.save(workspace)
                await refreshRecounted(current)
            }
            if !unread { UserDefaults.standard.set(Self.dashboardReader, forKey: key) }
        }
    }

    /// Reads a project again, quietly, after its counting or surface rows changed.
    private func refreshRecounted(_ project: Project) async {
        boards[project.id] = nil
        clearTrafficMonth(project.id)
        await reread([project])
    }

    /// Boards read while the app is open, by project and range, so going back to a project shows it at once.
    private(set) var boards: [UUID: [Int: ProjectBoard]] = [:]

    /// On-demand 30-day traffic curves cached hourly while the app is open, keyed by project id.
    private(set) var trafficMonths: [UUID: TrafficMonth] = [:]
    /// Projects whose 30-day traffic curve is currently being read.
    private(set) var trafficMonthLoading: Set<UUID> = []
    /// Error message when a project's 30-day traffic curve failed to load.
    private(set) var trafficMonthErrors: [UUID: String] = [:]
    @ObservationIgnored private var trafficMonthTasks: [UUID: Task<Void, Never>] = [:]

    /// Reads a project's 30-day traffic curve on demand (Pro), reusing a fresh hourly cache unless `force` is true.
    func loadTrafficMonth(for project: Project, force: Bool = false) {
        guard project.posthog != nil else { return }
        if !force, let cached = trafficMonths[project.id], cached.isFresh(for: project.metrics, at: Date()) {
            trafficMonthErrors[project.id] = nil
            return
        }
        trafficMonthTasks[project.id]?.cancel()
        trafficMonthLoading.insert(project.id)
        trafficMonthErrors[project.id] = nil
        let projectId = project.id
        let activeProvider = provider
        trafficMonthTasks[projectId] = Task { [weak self] in
            defer {
                self?.trafficMonthLoading.remove(projectId)
                self?.trafficMonthTasks[projectId] = nil
            }
            do {
                let month = try await activeProvider.trafficMonth(for: project)
                guard !Task.isCancelled, let self else { return }
                if let month {
                    self.trafficMonths[projectId] = month
                    self.trafficMonthErrors[projectId] = nil
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.trafficMonthErrors[projectId] = describe(error)
            }
        }
    }

    /// Cancels an in-flight 30-day traffic curve read when the person switches back to a local range.
    func cancelTrafficMonth(for projectId: UUID) {
        trafficMonthTasks.removeValue(forKey: projectId)?.cancel()
        trafficMonthLoading.remove(projectId)
    }

    private func clearTrafficMonth(_ projectId: UUID) {
        cancelTrafficMonth(for: projectId)
        trafficMonths[projectId] = nil
        trafficMonthErrors[projectId] = nil
    }

    private func clearAllTrafficMonths() {
        for task in trafficMonthTasks.values { task.cancel() }
        trafficMonthTasks.removeAll()
        trafficMonthLoading.removeAll()
        trafficMonths.removeAll()
        trafficMonthErrors.removeAll()
    }

    /// Reads a project's board for the last `days` days; today's total by platform gives the daily totals.
    func loadBoard(_ project: Project, days: Int) async throws {
        let total = cache.snapshots[project.id].map { Dictionary($0.platforms.map { ($0.name, $0.count) }, uniquingKeysWith: +) }
        let board = try await provider.board(for: project, days: days, total: total?.isEmpty == false ? total : nil)
        guard projects.first(where: { $0.id == project.id })?.reportingTimeZone == project.reportingTimeZone else { return }
        boards[project.id, default: [:]][days] = board
    }

    private struct DashboardNumbersKey: Hashable {
        var projectId: UUID
        var dashboardId: Int
    }

    /// The single numbers on a project's counting dashboard, read at most every five minutes, to set Snuffle's numbers
    /// beside the dashboard's own.
    @ObservationIgnored private var dashboardNumbers: [DashboardNumbersKey: (read: Date, numbers: [DashboardNumber])] = [:]

    func dashboardNumbers(for project: Project) async -> [DashboardNumber] {
        guard let ref = project.metrics.dashboard else { return [] }
        let key = DashboardNumbersKey(projectId: project.id, dashboardId: ref.id)
        if let cached = dashboardNumbers[key], Date().timeIntervalSince(cached.read) < 300 { return cached.numbers }
        guard let detail = try? await provider.dashboard(ref, for: project) else { return [] }
        let tiles = detail.tiles.filter { $0.canDraw && ($0.display == "BoldNumber" || $0.kind == .table) }.prefix(12)
        let provider = self.provider
        let numbers = await withTaskGroup(of: [DashboardNumber].self) { group in
            for tile in tiles {
                group.addTask {
                    guard let result = try? await provider.run(tile, for: project) else { return [] }
                    let found = result.numbers(for: tile)
                    return found.map { DashboardNumber(chart: found.count > 1 ? "\(tile.name) · \($0.name)" : tile.name, value: $0.value, previous: $0.previous) }
                }
            }
            var all: [DashboardNumber] = []
            for await batch in group { all += batch }
            return all
        }
        dashboardNumbers[key] = (Date(), numbers)
        return numbers
    }

    /// Projects whose offer to sign in to PostHog again for its dashboards the person closed, kept on this phone.
    private(set) var dismissedDashboardOffers = Set((UserDefaults.standard.stringArray(forKey: "dismissedDashboardOffers") ?? []).compactMap(UUID.init(uuidString:)))

    func dismissDashboardOffer(for project: Project) {
        dismissedDashboardOffers.insert(project.id)
        UserDefaults.standard.set(dismissedDashboardOffers.map(\.uuidString), forKey: "dismissedDashboardOffers")
    }

    // MARK: Dashboards on a project's page

    /// Each project's PostHog dashboards, listed once while the app is open.
    private(set) var dashboardLists: [UUID: [DashboardSummary]] = [:]
    /// The dashboard each project's page shows; none is its overview. Going back to the project shows it again.
    var openBoards: [UUID: DashboardRef] = [:]
    /// Dashboards read on project pages while the app is open, so going back to one shows it at once.
    @ObservationIgnored private var dashboardRuns: [String: DashboardRun] = [:]

    func dashboardRun(for project: Project, _ ref: DashboardRef) -> DashboardRun {
        let key = "\(project.id)-\(ref.id)"
        if let run = dashboardRuns[key] { return run }
        let run = DashboardRun(ref: ref)
        dashboardRuns[key] = run
        return run
    }

    /// After 问问 changed the project's PostHog: its dashboards listed again and each one open read again. A dashboard
    /// it made joins the page's chips.
    func posthogChanged(_ project: Project, dashboard made: DashboardRef? = nil) async {
        _ = try? await listDashboards(project, again: true)
        if let made, let current = projects.first(where: { $0.id == project.id }), !(shelf(for: current) ?? []).contains(where: { $0.id == made.id }) {
            star(made, true, in: current)
        }
        for (key, run) in dashboardRuns where key.hasPrefix("\(project.id)-") {
            await run.reload(project, provider: provider)
        }
    }

    @discardableResult
    func listDashboards(_ project: Project, again: Bool = false) async throws -> [DashboardSummary] {
        if !again, let known = dashboardLists[project.id] { return known }
        let list = try await provider.dashboards(for: project)
        dashboardLists[project.id] = list
        return list
    }

    /// The dashboards a project's page offers as chips: the starred ones, or until any were starred the ones to start
    /// with (`DashboardShelf.starters`). Dashboards gone from PostHog drop out and renamed ones take their new name once
    /// the list is read; nil while there is nothing to show yet.
    func shelf(for project: Project) -> [DashboardRef]? {
        // As kept now: the page may hold the project from before a change.
        currentShelf(for: projects.first { $0.id == project.id } ?? project)
    }

    private func currentShelf(for project: Project) -> [DashboardRef]? {
        let list = dashboardLists[project.id]
        guard let saved = project.boards else {
            let following = [project.metrics.dashboard].compactMap { $0 } + project.cardCharts.map(\.dashboard)
            return list.map { DashboardShelf.starters($0, following: following) }
        }
        guard let list else { return saved }
        let byId = Dictionary(list.map { ($0.id, $0.ref) }, uniquingKeysWith: { first, _ in first })
        return saved.compactMap { byId[$0.id] }
    }

    /// Adds a dashboard to the chips, at the end, or takes it off.
    func star(_ ref: DashboardRef, _ on: Bool, in project: Project) {
        recorded {
            var refs = shelf(for: project) ?? []
            refs.removeAll { $0.id == ref.id }
            if on { refs.append(ref) }
            guard let index = editableProjects.firstIndex(where: { $0.id == project.id }) else { return }
            editableProjects[index].boards = refs
            saveWorkspace()
            Analytics.dashboardStarred(on, count: refs.count)
        }
    }

    /// Keeps what the card editor, the counting page or project settings changed in a project: its card (on every
    /// project when `everywhere`), its counting, its surfaces and the rest. The project is read again when its
    /// counting, the surfaces its card reads one by one or its sources (`sourcesChanged`) changed; names, pictures and
    /// rows only moved keep their numbers.
    func saveEdits(_ edited: Project, from original: Project, source: Analytics.CountingSource, everywhere: Bool = false, dragged: Bool = false, measured: [Metric: Double] = [:], sourcesChanged: Bool = false) {
        recorded { keepEdits(edited, from: original, source: source, everywhere: everywhere, dragged: dragged, measured: measured, sourcesChanged: sourcesChanged) }
    }

    private func keepEdits(_ edited: Project, from original: Project, source: Analytics.CountingSource, everywhere: Bool, dragged: Bool, measured: [Metric: Double], sourcesChanged: Bool) {
        var project = edited
        project.rebaseFirstDay(from: original)
        let zoneChanged = original.reportingTimeZone != project.reportingTimeZone
        if original.zoneOverride != project.zoneOverride { Analytics.reportingZoneChanged(project: true) }
        project.metrics.surfaces = project.metrics.surfaces?.map(\.tidied)
        let counting = project.metrics.inEffect != original.metrics.inEffect
        // New rows, splits, charts or another number per row are read; rows only moved keep their numbers.
        struct Row: Equatable { var split: Bool, chart: Int? }
        func rows(_ project: Project) -> [String: Row] {
            Dictionary(project.surfaceRows.map { ($0.id, Row(split: $0.splitBySystem, chart: $0.chart)) }, uniquingKeysWith: { first, _ in first })
        }
        let rowsChanged = rows(project) != rows(original) || (!project.surfaceRows.isEmpty && project.card.perSurface != original.card.perSurface)
        let rereads = counting || rowsChanged || sourcesChanged
        var rest = project
        rest.card = original.card
        if rest != original { save(project: project) }
        if zoneChanged { recountDays([project]) }
        if counting {
            boards[project.id] = nil
            clearTrafficMonth(project.id)
            Analytics.countingChanged(source, settings: project.metrics)
        }
        if let surfaces = project.metrics.surfaces, surfaces != original.metrics.surfaces {
            Analytics.surfacesChanged(from: original.metrics.surfaces ?? [], to: surfaces)
        }
        if project.card != original.card || everywhere {
            saveCard(project.card, for: project, everywhere: everywhere, dragged: dragged, countingChanged: rereads, measured: measured)
        } else if rereads && !zoneChanged {
            Task { await reread([project]) }
        }
    }

    func delete(project: Project) {
        forgetRevenueDetail(project.id)
        iconAdoptionTasks.removeValue(forKey: project.id)?.task.cancel()
        workspace.projects.removeAll { $0.id == project.id }
        if folded.remove(project.id) != nil { saveFolds() }
        ensureChangeLogLoaded()
        changeLog.forget(project: project.id)
        Self.changeStore.saveInBackground(changeLog)
        SharedContainer.removeProjectIcons(project.id)
        SharedContainer.refreshLog.forgetInBackground(project: project.id)
        overviewMarks[project.id] = nil
        cache.overviewMarks[project.id] = nil
        revenueChangedAt[project.id] = nil
        cache.snapshots[project.id] = nil
        cache.reviews[project.id] = nil
        cache.listings[project.id] = nil
        boards[project.id] = nil
        clearTrafficMonth(project.id)
        dashboardLists[project.id] = nil
        openBoards[project.id] = nil
        dashboardNumbers = dashboardNumbers.filter { $0.key.projectId != project.id }
        SharedContainer.workspace.save(workspace)
        saveCache()
        WidgetCenter.shared.reloadAllTimelines()
        syncAnalytics()
        Analytics.projectDeleted(project, projectCount: workspace.projects.count)
    }

    /// Saves a new connection, reusing an existing one with the same title on the same service.
    @discardableResult
    func add(connection: Connection, credential: Credential) throws -> Connection {
        var connection = connection
        if let existing = workspace.connections.first(where: { $0.matches(connection) }) {
            connection.id = existing.id
        }
        try credentials.save(credential, for: connection.id)
        workspace.connections.removeAll { $0.id == connection.id }
        workspace.connections.append(connection)
        SharedContainer.workspace.save(workspace)
        return connection
    }

    /// The person's connections by service, in registry order, then as they were added.
    var connections: [Connection] {
        let rank = Dictionary(uniqueKeysWithValues: Connectors.ids.enumerated().map { ($0.element, $0.offset) })
        return workspace.connections.enumerated()
            .sorted { (rank[$0.element.connector] ?? .max, $0.offset) < (rank[$1.element.connector] ?? .max, $1.offset) }
            .map(\.element)
    }

    /// Whether the service turned `connection` away on its last read: for a project that reads through it, or for its
    /// own numbers.
    func needsSignIn(_ connection: Connection) -> Bool {
        let refused = workspace.projects(using: connection.id).contains { project in
            snapshot(project.id)?.failures.contains { $0.connector == connection.connector && $0.kind?.needsSignIn == true } == true
        }
        return refused || cache.readings.failure(of: connection)?.kind?.needsSignIn == true
    }

    /// Removes a connection and every project link that read with it.
    func remove(connection: Connection) {
        try? credentials.delete(connectionId: connection.id)
        workspace.connections.removeAll { $0.id == connection.id }
        for index in workspace.projects.indices {
            let before = workspace.projects[index]
            workspace.projects[index].unlink(connection: connection.id)
            invalidateRevenue(from: before, to: workspace.projects[index])
        }
        SharedContainer.workspace.save(workspace)
        Analytics.accountRemoved(connection.connector)
    }

    // MARK: Settings

    func update(_ change: (inout AppSettings) -> Void) {
        recorded { keep(change) }
    }

    private func keep(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let modeChanged = next.demoMode != settings.demoMode
        if modeChanged, let run = activeRefresh {
            cancel(run)
            if !run.completed.isEmpty { saveCache() }
        }
        settings = next
        feedback.hapticsOn = next.haptics
        feedback.soundOn = next.sound
        SharedContainer.settings.save(next)
        if modeChanged {
            switchMode()
            syncAnalytics()
            Analytics.demoModeChanged(enabled: next.demoMode)
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func switchMode() {
        revenueChangedAt = [:]
        boards = [:]
        clearAllTrafficMonths()
        dashboardLists = [:]
        openBoards = [:]
        dashboardNumbers = [:]
        cat = CatState()
        show(nil)
        clearMarks()
        forgetRevenueDetails()
        // Listings still being read belong to the other mode's cache.
        personalRead?.cancel()
        listingsRead?.cancel()
        listingsRead = nil
        stages = [:]
        // Demo mode starts from the sample arrangement each time.
        demoProjects = nil
        demoToDos = nil
        demoFolded.removeAll()
        demoChangeLog = ChangeLog()
        if settings.demoMode {
            startDemo()
        } else {
            demo = nil
        }
        cache = (settings.demoMode ? SharedContainer.demoCache : SharedContainer.liveCache).load() ?? RefreshCache()
        reconcileReportingDays()
    }

    private func startDemo() {
        #if DEBUG
        // Exercise stopping an in-flight refresh even when accessibility snapshots take several seconds.
        let latency: Duration = ProcessInfo.processInfo.arguments.contains("-slowDemoRefresh") ? .seconds(2) : .milliseconds(350)
        #else
        let latency: Duration = .milliseconds(350)
        #endif
        let saved = SharedContainer.demoWorld.load()
        firstSampleRefresh = saved == nil && !Self.storeShots
        let provider = DemoProvider(world: saved, latency: latency, lateInDay: Self.storeShots, persist: { SharedContainer.demoWorld.save($0) })
        demo = provider
        Task { await seedDemoIfEmpty(provider) }
    }

    /// Fills an empty demo cache (or one saved before metrics had ids, or before the demo had an account of its own)
    /// with today's sample numbers, so the first screen is never a row of dashes and 待你处理 is whole.
    private func seedDemoIfEmpty(_ provider: DemoProvider) async {
        guard settings.demoMode else { return }
        let personal = personalConnections
        let unread = personal.contains { cache.readings.personal[$0.id] == nil }
        let empty = cache.snapshots.isEmpty || cache.snapshots.values.contains(where: \.values.isEmpty)
        guard empty || unread else { return }
        if empty {
            for result in await provider.seed() {
                guard let project = DemoWorld.projects.first(where: { $0.id == result.snapshot.projectId }) else { continue }
                guard demo === provider else { return }
                cache.land(result, for: project)
                let listings = await provider.listings(for: project, previous: nil)
                guard demo === provider else { return }
                cache.land(listings, for: project)
            }
        }
        if unread {
            let reading = await provider.read(NumberPlan(projects: [], personal: personal, store: ReadingStore(), now: Date()))
            guard demo === provider else { return }
            cache.readings.land(reading)
        }
        saveCache()
    }

    func setDemoScenario(_ scenario: DemoWorld.Scenario) async {
        await demo?.setScenario(scenario)
    }

    private func saveCache(immediate: Bool = false) {
        let store = settings.demoMode ? SharedContainer.demoCache : SharedContainer.liveCache
        if immediate { store.save(cache) } else { store.saveInBackground(cache) }
    }

    /// UI tests start in demo mode with a known scenario: `-demo` and `-scenario sale|quiet|failure`.
    private func applyLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        SharedContainer.hidesDemoMarks = Self.storeShots
        if arguments.contains("-resetState") {
            for store in [SharedContainer.liveCache.url, SharedContainer.demoCache.url, SharedContainer.demoWorld.url, SharedContainer.workspace.url, SharedContainer.settings.url, SharedContainer.catMemory.url, SharedContainer.awards.url, SharedContainer.reviewPrompt.url, SharedContainer.refreshLog.directory, SharedContainer.demoRefreshLog.directory] {
                try? FileManager.default.removeItem(at: store)
            }
            folded.removeAll()
            foldedRolling = false
            for key in [Self.foldedRangeKey, Self.foldedKey, InboxPreference.pin, InboxPreference.dot, InboxPreference.seen, InboxPreference.demoSeen] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            UserDefaults.standard.removeObject(forKey: RevenuePeriod.storageKey)
            UserDefaults.standard.removeObject(forKey: "dismissedDashboardOffers")
            UserDefaults.standard.removeObject(forKey: PersonCard.viewKey)
            for key in ShareSheet.Keys.all + [RecapWeekNews.key, ProjectCard.listKey, ScreenshotOffer.Patience.key, CatNudgeCoordinator.defaultStorageKey, CatNudgeCoordinator.legacyStorageKey] { UserDefaults.standard.removeObject(forKey: key) }
            dismissedDashboardOffers = []
            settings = AppSettings()
            workspace = Workspace()
            cache = RefreshCache()
            demo = nil
            Self.changeStore.remove()
            changeLog = ChangeLog()
            changeLogLoaded = true
            catMemory = CatMemory()
        }
        if arguments.contains("-demo") {
            settings.demoMode = true
            settings.refreshOnOpen = false
            // Saved like a normal switch, so the widget shows the same demo numbers.
            SharedContainer.settings.save(settings)
            if demo == nil { startDemo() }
            cache = SharedContainer.demoCache.load() ?? RefreshCache()
        }
        #if DEBUG
        // UI tests of the project pages outside demo mode: the sample projects as the person's own, no accounts, read
        // from the demo world (numbers, boards, dashboards) since there is nothing to sign in to.
        if arguments.contains("-sampleWorkspace") {
            settings.refreshOnOpen = false
            var seeded = DemoWorld.projects
            // `-posthogOnly`: two sample projects without revenue or stores (first with PostHog, second without),
            // for testing the empty 收入 and 商店 onboarding flows.
            if arguments.contains("-posthogOnly") {
                seeded = seeded.prefix(2).enumerated().map { index, item in
                    var copy = item
                    copy.unlink(.revenueCat)
                    copy.unlink(.stripe)
                    copy.unlink(.appStore)
                    copy.unlink(.googlePlay)
                    if index > 0 { copy.unlink(.posthog) }
                    copy.metrics.revenue = .none
                    copy.revenueChecked = true
                    copy.card = CardLayout.standard(for: copy)
                    return copy
                }
            }
            workspace = Workspace(projects: seeded)
            SharedContainer.workspace.save(workspace)
            UserDefaults.standard.removeObject(forKey: "dismissedDashboardOffers")
            dismissedDashboardOffers = []
            if demo == nil {
                demo = DemoProvider(world: SharedContainer.demoWorld.load(), lateInDay: Self.storeShots, persist: { SharedContainer.demoWorld.save($0) })
            }
            // And signed in: one account per service the sample projects read, for the pages that list them.
            if arguments.contains("-sampleConnections") {
                var accounts: [ConnectorID: Connection] = [:]
                for project in workspace.projects.indices {
                    for link in workspace.projects[project].links.indices {
                        let connector = workspace.projects[project].links[link].connector
                        let account = accounts[connector] ?? Connection(connector: connector, title: "Example Studio", subtitle: "")
                        accounts[connector] = account
                        workspace.projects[project].links[link].connectionId = account.id
                    }
                }
                workspace.connections = Array(accounts.values)
                SharedContainer.workspace.save(workspace)
            }
            if arguments.contains("-samplePostHogReconnect"), let project = workspace.projects.first, let link = project.posthog {
                let account = Connection(id: link.connectionId, connector: .posthog, title: "studio@example.com", subtitle: "")
                workspace.connections.append(account)
                let failure = SourceFailure(connector: .posthog, message: "", kind: .unauthorized)
                // Keep the simulated sign-in failure through launch-time reporting day reconciliation.
                let clock = ProjectClock(now: .now, timeZoneIdentifier: project.reportingTimeZone)
                cache.snapshots[project.id] = ProjectSnapshot(projectId: project.id, fetchedAt: clock.now, dayStart: clock.todayStart, failures: [failure])
                if let sourceProblem { show(.problem(sourceProblem)) }
            }
        }
        #endif
        if let index = arguments.firstIndex(of: "-scenario"), index + 1 < arguments.count,
           let scenario = DemoWorld.Scenario(rawValue: arguments[index + 1]) {
            Task { await demo?.setScenario(scenario) }
        }
    }
}

// MARK: Arranging

/// Who makes a change, for 改动记录: the person in a screen, or 问问 in a conversation with its line for it.
struct ChangeAuthor {
    var source: ChangeLog.Entry.Source
    /// The change's id in its conversation, so its card and its entry are one.
    var id: String?
    var summary: String?
    var conversationId: UUID?

    static let person = ChangeAuthor(source: .person)
}

extension AppModel {
    /// 改动记录, newest first: demo mode's own while it lasts.
    var changes: [ChangeLog.Entry] {
        if !settings.demoMode { ensureChangeLogLoaded() }
        return (settings.demoMode ? demoChangeLog : changeLog).entries
    }

    func change(_ id: String) -> ChangeLog.Entry? {
        if !settings.demoMode { ensureChangeLogLoaded() }
        return (settings.demoMode ? demoChangeLog : changeLog).entry(id)
    }

    /// Local edits and undo have the whole layout.
    func arrangement() -> AppState {
        AppState(settings: settings, projects: projects, toDos: toDoLayout, cells: allToDos)
    }

    /// Build Ask's view from the same readable projects as the other tools. An incomplete
    /// project list is never the home order, even in an all-project conversation.
    func askArrangement(projects: [Project], scope: UUID?) -> AppState {
        let access: AppState.Scope = scope != nil ? .project : projects.count == self.projects.count ? .all : .limited
        var shelves: [UUID: [DashboardRef]] = [:]
        var titles: [String: String] = [:]
        for project in projects {
            shelves[project.id] = currentShelf(for: project)
            for metric in Metric.library + project.card.metrics + CardLayout.perSurfaceChoices {
                titles[project.id.uuidString + metric.id] = metric.title(in: project)
            }
        }
        let named = titles
        return AppState(settings: settings, projects: projects, toDos: toDoLayout, cells: access == .all ? allToDos : [],
                        shelves: shelves, scope: access) { metric, project in
            named[project.id.uuidString + metric.id] ?? metric.title
        }
    }

    /// Runs a change and keeps in 改动记录 what it did to the table's fields, by `author`; nil keeps nothing (taking a
    /// change back). A change made inside another is kept with it.
    @discardableResult
    func recorded<T>(by author: ChangeAuthor? = .person, _ body: () -> T) -> T {
        guard !recording else { return body() }
        recording = true
        defer { recording = false }
        let demo = settings.demoMode
        let before = author == nil ? nil : arrangement()
        let result = body()
        // Switching demo mode swaps every project: nothing to compare.
        if let author, let before, demo == settings.demoMode {
            record(AppActions.diff(from: before, to: arrangement()), by: author)
        }
        return result
    }

    private func record(_ edits: [AppEdit], by author: ChangeAuthor) {
        guard !edits.isEmpty else { return }
        for (index, edit) in edits.enumerated() {
            let id = author.id.map { index == 0 ? $0 : "\($0)-\(index)" } ?? UUID().uuidString
            if settings.demoMode {
                demoChangeLog.add(edit, source: author.source, id: id, summary: author.summary, conversationId: author.conversationId)
            } else {
                ensureChangeLogLoaded()
                changeLog.add(edit, source: author.source, id: id, summary: author.summary, conversationId: author.conversationId)
            }
        }
        if !settings.demoMode { Self.changeStore.saveInBackground(changeLog) }
    }

    /// Makes `state`, as 问问's change left it (`AppActions.change`), the app's, and keeps `edit` in 改动记录.
    func apply(_ state: AppState, edit: AppEdit, by author: ChangeAuthor) {
        recorded(by: nil) { arrange(state, part: edit.part, projectId: edit.projectId, source: .ask) }
        record([edit], by: author)
    }

    /// Saves one part of `state` as the screens save it.
    private func arrange(_ state: AppState, part: AppPart, projectId: UUID?, source: Analytics.CountingSource) {
        switch part {
        case .appearance:
            let next = state.settings
            update { $0 = next }
        case .home:
            guard state.scope != .project, state.scope == .limited || reorder(state.projects.map(\.id)) else { return }
            setToDos(state.toDos)
            saveWorkspace()
        case .card, .project, .counting:
            guard let edited = state.project(projectId), let original = projects.first(where: { $0.id == projectId }) else { return }
            saveEdits(edited, from: original, source: source)
        }
    }

    /// Takes back `keys` of a change (every field when nil) that are still as it left them, and marks them in
    /// 改动记录 under `entry`. Returns the keys taken back.
    @discardableResult
    func undo(_ edit: AppEdit, keys: Set<String>? = nil, entry id: String?) -> [String] {
        var state = arrangement()
        let undone = AppActions.undo(edit, keys: keys, in: &state)
        guard !undone.isEmpty else { return [] }
        recorded(by: nil) { arrange(state, part: edit.part, projectId: edit.projectId, source: .undo) }
        if let id { undid(undone, of: id) }
        return undone
    }

    /// Marks fields of an entry taken back.
    func undid(_ keys: [String], of id: String) {
        if settings.demoMode {
            demoChangeLog.undid(keys, of: id)
        } else {
            ensureChangeLogLoaded()
            changeLog.undid(keys, of: id)
            Self.changeStore.saveInBackground(changeLog)
        }
    }
}

/// What a project's revenue events were searched under (`AppModel.revenueEvents`): its PostHog project and surfaces.
private struct RevenueEventsKey: Equatable {
    var posthog: Int?
    var surfaces: [String]?

    init(project: Project) {
        posthog = project.posthog?.projectId
        surfaces = project.metrics.surfaces?.map(\.id)
    }
}

/// The inputs that change the provider's requests or their interpretation. Product and account
/// display names do not matter. The provider can read subscriptions alongside any sales source.
struct RevenueDetailSource: Equatable {
    private struct Account: Equatable {
        let connection: UUID?
        let resource: String

        init(_ link: SourceLink) {
            connection = link.connectionId
            resource = link.resourceId
        }
    }

    private let id: UUID
    private let revenue: MetricSettings.Revenue
    private let revenueCat: Account?
    private let stripe: Account?
    private let currency: String?
    private var posthog: Account?
    fileprivate var timeZone: String?

    init(_ project: Project) {
        id = project.id
        revenue = project.metrics.revenue
        revenueCat = project.link(.revenueCat).map(Account.init)
        stripe = project.stripe.map(Account.init)
        currency = revenue == .stripe ? project.revenueCurrency : nil
        if case .posthogEvent = revenue {
            posthog = project.link(.posthog).map(Account.init)
            timeZone = project.reportingTimeZone
        }
    }
}

/// Refresh the four split charts only while visible and when a refresh actually changed the money or orders.
/// Round monetary values to cents so a different summation order does not invalidate the split charts.
struct RevenueMonthsKey: Equatable {
    let source: RevenueDetailSource
    private let month: String?
    private let sales: [Double?]

    init(project: Project, snapshot: ProjectSnapshot?, now: Date) {
        source = RevenueDetailSource(project)
        let cat = project.metrics.revenue == .revenueCat
        month = cat ? RevenueMonths.key(now, in: .gmt) : nil
        sales = cat ? (Metric.sales + Metric.history).map { metric in
            snapshot?[metric].map { ($0 * 100).rounded() }
        } : []
    }
}

/// Sales totals and day boundaries independently invalidate a read of the same source.
private struct RevenueDetailKey: Equatable {
    var sales: [Double?]
    var days: [String]
    var source: RevenueDetailSource

    init(project: Project, snapshot: ProjectSnapshot?, now: Date) {
        sales = Metric.sales.map { snapshot?[$0] }
        source = RevenueDetailSource(project)
        days = [RevenueCatClient.utcDate(now)]
        if let zone = source.timeZone {
            days.append(ProjectClock(now: now, timeZoneIdentifier: zone).dayKey(now))
        }
    }
}

/// A card on 总览: a project's, or 待你处理.
enum HomeCard: Hashable {
    case toDos
    case project(UUID)
}
