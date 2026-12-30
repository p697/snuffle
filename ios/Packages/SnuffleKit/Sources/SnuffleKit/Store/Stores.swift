import Foundation
import Synchronization

/// The person's projects and connections (no secrets).
public struct Workspace: Codable, Sendable, Equatable {
    public var reportingZone: ReportingZone = .utc {
        didSet {
            guard reportingZone != oldValue else { return }
            projects = projects.map { $0.inheriting(reportingZone) }
        }
    }
    public var projects: [Project] {
        didSet {
            for index in projects.indices where projects[index].workspaceZone != reportingZone {
                projects[index].workspaceZone = reportingZone
            }
        }
    }
    public var connections: [Connection]
    /// 待你处理 on 总览: where it sits among the projects and what it holds.
    public var toDos: ToDoLayout

    public init(projects: [Project] = [], connections: [Connection] = [], toDos: ToDoLayout = ToDoLayout()) {
        self.projects = projects.map { $0.inheriting(.utc) }
        self.connections = connections
        self.toDos = toDos
    }

    enum CodingKeys: String, CodingKey { case projects, connections, accounts, toDos, reportingZone }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decode([Project].self, forKey: .projects)
        // Workspaces saved before connectors kept accounts (`LegacyAccount`).
        connections = try container.decodeIfPresent([Connection].self, forKey: .connections)
            ?? (try container.decodeIfPresent([LegacyAccount].self, forKey: .accounts) ?? []).map(\.connection)
        toDos = try container.decodeIfPresent(ToDoLayout.self, forKey: .toDos) ?? ToDoLayout()
        let savedZone = try? container.decode(ReportingZone.self, forKey: .reportingZone)
        reportingZone = savedZone ?? .utc
        for index in projects.indices {
            // Before this preference existed, saved start dates were midnight on the source calendar.
            if savedZone == nil {
                projects[index].workspaceZone = .postHog
                projects[index] = projects[index].inheriting(.utc)
            } else {
                projects[index].workspaceZone = reportingZone
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reportingZone, forKey: .reportingZone)
        try container.encode(projects, forKey: .projects)
        try container.encode(connections, forKey: .connections)
        try container.encode(toDos, forKey: .toDos)
    }

    public func connection(_ id: UUID) -> Connection? { connections.first { $0.id == id } }

    /// Keeps the surfaces a refresh found (`RefreshResult.surfaces`) for a project that had none yet, so they are
    /// looked for once. Returns whether anything changed.
    @discardableResult
    public mutating func adopt(_ surfaces: [ProjectSurface]?, for projectId: UUID) -> Bool {
        guard let surfaces, let index = projects.firstIndex(where: { $0.id == projectId }),
              projects[index].metrics.surfaces == nil else { return false }
        projects[index].metrics.surfaces = surfaces
        projects[index].metrics.excludedSurfaces = nil
        return true
    }

    /// Projects that would lose a source if this connection were removed.
    public func projects(using connectionId: UUID) -> [Project] {
        projects.filter { $0.connectionIds.contains(connectionId) }
    }

    /// The saved project a new one looks like a second copy of: the only one going by the same name that reads none
    /// of the new one's sources, so the two can be put together. Names count when one holds the other and the shorter
    /// has at least four letters, so "Isaac Codex" matches "com.isaaccodex.app" but "App" matches nothing.
    public func sameProduct(as project: Project) -> Project? {
        let names = project.knownNames.map(Project.comparable).filter { $0.count >= 4 }
        guard !names.isEmpty else { return nil }
        let sources = Set(project.connectors)
        let matches = projects.filter { saved in
            guard saved.id != project.id, sources.isDisjoint(with: saved.connectors) else { return false }
            return saved.knownNames.map(Project.comparable).filter { $0.count >= 4 }.contains { known in
                names.contains { $0.contains(known) || known.contains($0) }
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The saved project that already reads this PostHog project, RevenueCat project, App Store app or Google Play app.
    public func project(reading connector: ConnectorID, id: String) -> Project? {
        projects.first { $0.linkId(connector) == id }
    }

    /// Another saved project reading the same source as `project` on `platform`, so its numbers count twice. Linking
    /// prevents it; links from before that check stay until the person changes one.
    public func project(sharing connector: ConnectorID, with project: Project) -> Project? {
        guard let id = project.linkId(connector) else { return nil }
        return projects.first { $0.id != project.id && $0.linkId(connector) == id }
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public enum Theme: String, Codable, CaseIterable, Sendable { case system, light, dark }
    public enum Accent: String, Codable, CaseIterable, Sendable { case lemon, mint, peach, lilac }
    public enum CatNudgeFrequency: String, Codable, CaseIterable, Sendable {
        case natural
        case importantOnly = "important_only"
        case off
    }

    public var demoMode: Bool
    public var theme: Theme
    public var accent: Accent
    public var haptics: Bool
    public var sound: Bool
    /// Off by default: a refresh is something the person does with the button. On, opening the app refreshes.
    public var refreshOnOpen: Bool
    /// Sources the person asked not to be told about when they fail: the numbers read from them are still marked.
    public var mutedSources: Set<ConnectorID>
    /// The cat's breed, coat, eye colours and accessories, shared with widgets and share cards.
    public var catLook: CatLook
    /// How often the cat peeks up with proactive contextual questions.
    public var catNudges: CatNudgeFrequency

    public init(
        demoMode: Bool = false,
        theme: Theme = .system,
        accent: Accent = .lemon,
        haptics: Bool = true,
        sound: Bool = false,
        refreshOnOpen: Bool = false,
        mutedSources: Set<ConnectorID> = [],
        catLook: CatLook = .standard,
        catNudges: CatNudgeFrequency = .natural
    ) {
        self.demoMode = demoMode
        self.theme = theme
        self.accent = accent
        self.haptics = haptics
        self.sound = sound
        self.refreshOnOpen = refreshOnOpen
        self.mutedSources = mutedSources
        self.catLook = catLook
        self.catNudges = catNudges
    }

    enum CodingKeys: String, CodingKey {
        case demoMode, theme, accent, haptics, sound, mutedSources, catLook, catNudges
        /// A new key: the setting used to be on by default and was saved either way, so the old `refreshOnOpen` cannot
        /// tell a choice from the old default. Every install starts from manual again.
        case refreshOnOpen = "autoRefreshOnOpen"
    }

    /// Every key is optional, so a setting added later never resets the others saved before it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = AppSettings()
        demoMode = try container.decodeIfPresent(Bool.self, forKey: .demoMode) ?? standard.demoMode
        theme = (try? container.decodeIfPresent(Theme.self, forKey: .theme)) ?? standard.theme
        accent = (try? container.decodeIfPresent(Accent.self, forKey: .accent)) ?? standard.accent
        haptics = try container.decodeIfPresent(Bool.self, forKey: .haptics) ?? standard.haptics
        sound = try container.decodeIfPresent(Bool.self, forKey: .sound) ?? standard.sound
        refreshOnOpen = try container.decodeIfPresent(Bool.self, forKey: .refreshOnOpen) ?? standard.refreshOnOpen
        mutedSources = Set(try container.decodeIfPresent([String].self, forKey: .mutedSources)?.map(ConnectorID.init(rawValue:)) ?? [])
        catLook = (try? container.decodeIfPresent(CatLook.self, forKey: .catLook)) ?? standard.catLook
        catNudges = (try? container.decodeIfPresent(CatNudgeFrequency.self, forKey: .catNudges)) ?? standard.catNudges
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(demoMode, forKey: .demoMode)
        try container.encode(theme, forKey: .theme)
        try container.encode(accent, forKey: .accent)
        try container.encode(haptics, forKey: .haptics)
        try container.encode(sound, forKey: .sound)
        try container.encode(refreshOnOpen, forKey: .refreshOnOpen)
        try container.encode(mutedSources.map(\.rawValue).sorted(), forKey: .mutedSources)
        try container.encode(catLook, forKey: .catLook)
        try container.encode(catNudges, forKey: .catNudges)
    }
}

/// The numbers a refresh reads for a project: its card, the four on its board and the widgets on screen. Anything
/// else costs a query nobody looks at.
public enum MetricsInUse {
    /// The board's four people numbers, read with the card so opening a project needs no wait.
    public static let board: [Metric] = [.totalUsers, .activeToday, .activeWeek, .newWeek]
    /// RevenueCat's subscription overview on the 收入 tab: one hourly request with the other hourly numbers.
    public static let subscriptions: [Metric] = [.mrr, .activeSubscriptions, .activeTrials, .revenueLast28Days]

    public static func forProject(_ project: Project, widgets: Set<Metric>) -> Set<Metric> {
        let rows = project.surfaceRows.isEmpty ? [] : [project.card.perSurface]
        return Set(project.cardNumbers + rows + board + subscriptions + (project.metrics.revenue == .stripe ? Metric.sales : []) + widgets).filter { $0.isAvailable(in: project) }
    }
}

/// What the last refreshes produced, so the app opens with numbers already on screen and the widget can draw them.
public struct RefreshCache: Codable, Sendable, Equatable {
    public var snapshots: [UUID: ProjectSnapshot]
    public var reviews: [UUID: [Review]]
    /// What each project's stores show besides reviews (`StoreListing`).
    public var listings: [UUID: StoreListings]
    public var refreshDay: Date?
    public var refreshCountToday: Int
    /// Only the last completed round, keyed by project. An older cache has nothing to replay.
    public var overviewMarks: [UUID: SnapshotChange] = [:]
    public var lastRefresh: Date?
    /// The reviews kept the last time the 商店 tab was open (`Review.id`), so its dot only tells about new ones.
    public var seenReviews: Set<String>
    /// The numbers connectors read, by link and by connection (`ReadingStore`).
    public var readings: ReadingStore
    /// Reviews the person chose not to answer (不用回), by `Review.id`: they stop waiting for a reply. Forgotten once
    /// the review is no longer kept.
    public var setAside: Set<String>

    public init(snapshots: [UUID: ProjectSnapshot] = [:], reviews: [UUID: [Review]] = [:], listings: [UUID: StoreListings] = [:], refreshDay: Date? = nil, refreshCountToday: Int = 0, lastRefresh: Date? = nil, seenReviews: Set<String> = [], readings: ReadingStore = ReadingStore(), setAside: Set<String> = []) {
        self.snapshots = snapshots
        self.reviews = reviews
        self.listings = listings
        self.refreshDay = refreshDay
        self.refreshCountToday = refreshCountToday
        self.lastRefresh = lastRefresh
        self.seenReviews = seenReviews
        self.readings = readings
        self.setAside = setAside
    }

    enum CodingKeys: String, CodingKey {
        case snapshots, reviews, listings, refreshDay, refreshCountToday, lastRefresh, seenReviews, readings, setAside, overviewMarks
    }

    /// Caches saved before listings or seen reviews were kept have none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        snapshots = try container.decode([UUID: ProjectSnapshot].self, forKey: .snapshots)
        reviews = try container.decode([UUID: [Review]].self, forKey: .reviews)
        listings = (try? container.decodeIfPresent([UUID: StoreListings].self, forKey: .listings)) ?? [:]
        refreshDay = try container.decodeIfPresent(Date.self, forKey: .refreshDay)
        refreshCountToday = try container.decode(Int.self, forKey: .refreshCountToday)
        overviewMarks = (try? container.decode([UUID: SnapshotChange].self, forKey: .overviewMarks)) ?? [:]
        lastRefresh = try container.decodeIfPresent(Date.self, forKey: .lastRefresh)
        seenReviews = (try? container.decodeIfPresent(Set<String>.self, forKey: .seenReviews)) ?? []
        readings = (try? container.decodeIfPresent(ReadingStore.self, forKey: .readings)) ?? ReadingStore()
        setAside = (try? container.decodeIfPresent(Set<String>.self, forKey: .setAside)) ?? []
    }

    // MARK: Reviews waiting for a reply

    /// Whether `review` waits for the person's reply (待回复): recent, unanswered, answerable
    /// (`Review.isRecentlyUnanswered`), and not set aside.
    public func waitsForReply(_ review: Review, at now: Date) -> Bool {
        review.isRecentlyUnanswered(at: now) && !setAside.contains(review.id)
    }

    /// `project`'s reviews waiting for a reply.
    public func waitingForReply(_ projectId: UUID, at now: Date) -> [Review] {
        (reviews[projectId] ?? []).filter { waitsForReply($0, at: now) }
    }

    /// Stops `review` waiting for a reply, or (`aside` false) has it wait again.
    public mutating func setAside(_ review: Review, _ aside: Bool = true, at now: Date = Date()) {
        if aside { setAside.insert(review.id) } else { setAside.remove(review.id) }
        recount(review.projectId, at: now)
    }

    /// Brings `project`'s count to answer on its card in line with its reviews, after one was answered or set aside.
    public mutating func recount(_ projectId: UUID, at now: Date) {
        guard snapshots[projectId]?[.reviewsToAnswer] != nil else { return }
        let count = waitingForReply(projectId, at: now).count
        snapshots[projectId]?[.reviewsToAnswer] = Double(count)
    }

    /// Whether a review waiting for a reply came in since the 商店 tab was last open. One left unanswered on purpose
    /// stops counting once it has been seen.
    public func hasUnseenReviews(at now: Date) -> Bool {
        reviews.values.contains { $0.contains { waitsForReply($0, at: now) && !seenReviews.contains($0.id) } }
    }

    /// Takes every review kept as seen, forgetting those no longer kept. Returns whether anything changed.
    @discardableResult
    public mutating func markReviewsSeen() -> Bool {
        let kept = Set(reviews.values.joined().map(\.id))
        guard kept != seenReviews else { return false }
        seenReviews = kept
        return true
    }

    /// Keeps the listings read for `project`, dropping those of stores it no longer connects, and returns how many new
    /// ratings each store has since the last read.
    @discardableResult
    public mutating func land(_ read: StoreListings, for project: Project) -> [ConnectorID: Int] {
        var kept = read
        if project.appStore == nil { kept.appStore = nil }
        if project.googlePlay == nil { kept.googlePlay = nil }
        let added = kept.newRatings(since: listings[project.id])
        listings[project.id] = kept == StoreListings() ? nil : kept
        return added
    }

    /// Keeps what a refresh of `project` read, and returns its snapshot as kept: its connector numbers come from the
    /// readings kept (`ReadingStore`), gaps are filled from the last one (`ProjectSnapshot.fillingGaps`), and the count
    /// to answer covers every review kept that waits for a reply. Each store that answered
    /// replaces its own reviews, except Google Play, which only returns the last week's: those are added to the ones
    /// read before (an edited or looked-up review replaces its old self, a deleted one goes), newest
    /// `GooglePlayClient.reviewLimit` kept. A store that
    /// failed keeps its last reviews; one no longer connected loses them.
    @discardableResult
    public mutating func land(_ result: RefreshResult, for project: Project) -> ProjectSnapshot {
        if let numbers = result.numbers { readings.land(numbers) }
        var read = result.snapshot
        read.take(readings, result.numbers, for: project)
        var snapshot = read.fillingGaps(from: snapshots[project.id])
        let connected = Set([project.appStore != nil ? ConnectorID.appStore : nil, project.googlePlay != nil ? .googlePlay : nil].compactMap { $0 })
        var byStore = Dictionary(grouping: (reviews[project.id] ?? []).filter { connected.contains($0.platform) }, by: \.platform)
        for (platform, read) in result.reviews where connected.contains(platform) {
            guard platform == .googlePlay else {
                byStore[platform] = read
                continue
            }
            let ids = Set(read.map(\.storeId)).union(result.deletedReviews)
            let kept = read + (byStore[platform] ?? []).filter { !ids.contains($0.storeId) }
            byStore[platform] = Array(kept.sorted { $0.createdAt > $1.createdAt }.prefix(GooglePlayClient.reviewLimit))
        }
        let list = byStore.values.flatMap { $0 }
        reviews[project.id] = list.isEmpty ? nil : list
        if !setAside.isEmpty { setAside.formIntersection(reviews.values.joined().map(\.id)) }
        if !result.reviews.isEmpty { snapshot[.reviewsToAnswer] = Double(list.filter { waitsForReply($0, at: snapshot.fetchedAt) }.count) }
        snapshot.readAt = Self.readAt(snapshot, before: snapshots[project.id], connectors: project.connectors)
        overviewMarks[project.id] = nil
        snapshots[project.id] = snapshot
        return snapshot
    }

    /// Each source's last read without a failure: this one for the sources that answered, the one before for those
    /// that failed. A cache from before these were kept gives the last refresh in which the source did not fail.
    static func readAt(_ snapshot: ProjectSnapshot, before: ProjectSnapshot?, connectors: [ConnectorID]) -> [ConnectorID: Date] {
        var readAt: [ConnectorID: Date] = [:]
        for connector in connectors {
            guard snapshot.failures.contains(where: { $0.connector == connector }) else {
                readAt[connector] = snapshot.fetchedAt
                continue
            }
            readAt[connector] = before?.readAt[connector]
                ?? before.flatMap { $0.failures.contains { $0.connector == connector } ? nil : $0.fetchedAt }
        }
        return readAt
    }

    /// Drops what was read from one store of a project, when the project is linked to another app there.
    public mutating func forgetStore(_ platform: ConnectorID, of projectId: UUID) {
        reviews[projectId]?.removeAll { $0.platform == platform }
        listings[projectId]?[platform] = nil
    }

    /// Counts a finished refresh, starting the count over on a new local day.
    public mutating func recordRefresh(at date: Date, overviewMarks: [UUID: SnapshotChange] = [:], calendar: Calendar = .current) {
        let day = calendar.startOfDay(for: date)
        if refreshDay != day {
            refreshDay = day
            refreshCountToday = 0
        }
        refreshCountToday += 1
        self.overviewMarks = overviewMarks
        lastRefresh = date
    }
}

enum FileStoreIO {
    static let encoder = JSONEncoder()
    static let decoder = JSONDecoder()
    static let createdDirectories = Mutex<Set<URL>>([])
    static let queue = DispatchQueue(label: "ai.snuffle.filestore", qos: .utility)
    static let pending = Mutex<[URL: @Sendable () -> Void]>([:])

    static func ensureDirectory(for url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let known = createdDirectories.withLock { $0.contains(folder) }
        guard !known else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        createdDirectories.withLock { _ = $0.insert(folder) }
    }

    static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        do {
            try ensureDirectory(for: url)
            try data.write(to: url, options: options)
        } catch {
            // Directory may have been cleared in tests or by the system: recreate once and retry.
            let folder = url.deletingLastPathComponent()
            createdDirectories.withLock { _ = $0.remove(folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            createdDirectories.withLock { _ = $0.insert(folder) }
            try data.write(to: url, options: options)
        }
    }

    static func enqueue(url: URL, write: @escaping @Sendable () -> Void) {
        let shouldSchedule = pending.withLock { map -> Bool in
            let first = map[url] == nil
            map[url] = write
            return first
        }
        guard shouldSchedule else { return }
        queue.async {
            while let next = pending.withLock({ $0.removeValue(forKey: url) }) {
                next()
            }
        }
    }

    static func flush() {
        queue.sync {}
    }
}

/// Small JSON files in the shared app group container. Writes are atomic so the widget never reads half a file.
public struct FileStore<Value: Codable & Sendable>: Sendable {
    public var url: URL

    public init(directory: URL, name: String) {
        url = directory.appending(path: name)
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? FileStoreIO.decoder.decode(Value.self, from: data)
    }

    public func save(_ value: Value) {
        do {
            let data = try FileStoreIO.encoder.encode(value)
            try FileStoreIO.write(data, to: url)
        } catch {
            assertionFailure("Could not save \(url.lastPathComponent): \(error)")
        }
    }

    /// Encodes and writes on a serial utility queue, coalescing rapid updates for the same file so the main thread
    /// never blocks during animations.
    public func saveInBackground(_ value: Value) {
        let store = self
        FileStoreIO.enqueue(url: url) {
            store.save(value)
        }
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Where the app and the widget find each other's files and secrets.
public enum SharedContainer {
    public static let appGroup = "group.ai.snuffle.app"
    public static let keychainGroupSuffix = "ai.snuffle.shared"

    public static let directory: URL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        ?? URL.applicationSupportDirectory.appending(path: "Snuffle")

    private nonisolated(unsafe) static let defaults = UserDefaults(suiteName: appGroup)

    public static let workspace = FileStore<Workspace>(directory: directory, name: "workspace.json")
    public static let settings = FileStore<AppSettings>(directory: directory, name: "settings.json")
    public static let liveCache = FileStore<RefreshCache>(directory: directory, name: "cache-live.json")
    public static let demoCache = FileStore<RefreshCache>(directory: directory, name: "cache-demo.json")
    public static let demoWorld = FileStore<DemoWorld>(directory: directory, name: "demo-world.json")
    public static let catMemory = FileStore<CatMemory>(directory: directory, name: "cat-memory.json")
    /// The cat's awards and what it has seen of each product to give the next (`AwardBook`).
    public static let awards = FileStore<AwardBook>(directory: directory, name: "awards.json")
    /// Every refresh of the person's own numbers, as they saw it (`RefreshRecord`).
    public static let refreshLog = RefreshLog(directory: directory.appending(path: "refresh-log"))
    /// The demo's refreshes, kept apart so its made-up numbers never mix with the person's own.
    public static let demoRefreshLog = RefreshLog(directory: directory.appending(path: "refresh-log-demo"))
    /// When Snuffle last asked for an App Store rating and the refresh streak toward the next (`ReviewPrompt`).
    public static let reviewPrompt = FileStore<ReviewPrompt>(directory: directory, name: "review-prompt.json")

    /// Waits for any queued background `FileStore.saveInBackground` writes to finish (e.g. when backgrounding).
    public static func flushWrites() {
        FileStoreIO.flush()
    }

    /// Set by debug builds launched with `-storeShots`: the app and the widgets drop demo mode's "示例" marks, so
    /// App Store screenshots can use the made-up demo products. Release builds never set it.
    public static var hidesDemoMarks: Bool {
        get { defaults?.bool(forKey: "hidesDemoMarks") ?? false }
        set { defaults?.set(newValue, forKey: "hidesDemoMarks") }
    }

    /// The metrics placed widgets show, recorded by the widget each time it draws, so the app reads them too.
    /// Entries older than a day belong to widgets that were removed (a placed widget redraws at least hourly).
    public static func widgetMetrics(now: Date = .now) -> Set<Metric> {
        let seen = defaults?.dictionary(forKey: "widgetMetrics") as? [String: Date] ?? [:]
        return Set(seen.compactMap { id, date in now.timeIntervalSince(date) < 86_400 ? Metric(id: id) : nil })
    }

    public static func recordWidgetMetrics(_ metrics: [Metric], now: Date = .now) {
        var seen = (defaults?.dictionary(forKey: "widgetMetrics") as? [String: Date] ?? [:]).filter { now.timeIntervalSince($0.value) < 86_400 }
        for metric in metrics { seen[metric.id] = now }
        defaults?.set(seen, forKey: "widgetMetrics")
    }

    /// A project's picture. The version is in the name, so an edit that is cancelled never replaces the saved one.
    public static func projectIcon(_ projectId: UUID, version: Int) -> URL {
        directory.appending(path: "icons/\(projectId.uuidString)-\(version).jpg")
    }

    /// Deletes a project's pictures except `keep` (all of them when nil).
    public static func removeProjectIcons(_ projectId: UUID, keeping keep: Int? = nil) {
        let folder = directory.appending(path: "icons")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path())) ?? []
        for name in names where name.hasPrefix(projectId.uuidString + "-") && name != keep.map({ "\(projectId.uuidString)-\($0).jpg" }) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }
}
