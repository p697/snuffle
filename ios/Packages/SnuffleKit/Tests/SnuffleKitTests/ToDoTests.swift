import Foundation
import Testing
@testable import SnuffleKit

/// 待你处理 (`ToDos`) and the reviews that wait for a reply.
struct ToDoTests {
    private let now = ISO8601.parse("2026-12-04T09:00:00Z")!
    private let day: TimeInterval = 86_400

    private func review(_ id: String, _ project: Project, daysAgo: Double = 1, replied: Bool = false, platform: ConnectorID = .googlePlay, keyless: Bool? = nil) -> Review {
        Review(storeId: id, platform: platform, projectId: project.id, rating: 4, body: id, createdAt: now.addingTimeInterval(-daysAgo * day),
               reply: replied ? ReviewReply(text: "Thanks", date: now, pending: false) : nil, keyless: keyless)
    }

    private func land(_ reviews: [Review], for project: Project, in cache: inout RefreshCache) {
        let byStore = Dictionary(grouping: reviews, by: \.platform)
        cache.land(RefreshResult(snapshot: ProjectSnapshot(projectId: project.id, fetchedAt: now, dayStart: now), reviews: byStore), for: project)
    }

    @Test func onlyWhatThePersonCanActOnCounts() {
        var analytics = Project(name: "Atlas", tint: .ink)
        analytics.posthog = PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Atlas", timeZone: "UTC")
        var keyless = Project(name: "Lumen", tint: .ink)
        keyless.appStore = AppStoreLink(connectionId: nil, appId: "1", appName: "Lumen", bundleId: "b", countries: ["us"])
        var cache = RefreshCache()
        land([review("a1", keyless, platform: .appStore, keyless: true)], for: keyless, in: &cache)
        #expect(ToDos.list(projects: [analytics, keyless], connections: [], cache: cache, now: now).isEmpty,
                "analytics never wait for anyone; reviews read without a key cannot be answered")

        keyless.appStore?.connectionId = UUID()
        let todos = ToDos.list(projects: [analytics, keyless], connections: [], cache: cache, now: now)
        #expect(todos.map(\.kind) == [.reviews(project: nil)] && todos[0].connectors == [.appStore])
        #expect(todos[0].isDone, "with a key, the card can say there is nothing left")
    }

    @Test func reviewsWaitWhileRecentUnansweredAndNotSetAside() throws {
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "com.atlas"))
        var cache = RefreshCache()
        land([
            review("fresh", atlas), review("week", atlas, daysAgo: 7), review("old", atlas, daysAgo: 31),
            review("answered", atlas, replied: true), review("skipped", atlas, daysAgo: 2)
        ], for: atlas, in: &cache)
        #expect(cache.snapshots[atlas.id]?[.reviewsToAnswer] == 3, "an answer a month late rarely reaches anyone")

        let skipped = try #require(cache.reviews[atlas.id]?.first { $0.storeId == "skipped" })
        cache.setAside(skipped, at: now)
        #expect(cache.waitingForReply(atlas.id, at: now).map(\.storeId).sorted() == ["fresh", "week"])
        #expect(cache.snapshots[atlas.id]?[.reviewsToAnswer] == 2, "the card's count follows at once")
        var todo = try #require(ToDos.list(projects: [atlas], connections: [], cache: cache, now: now).first)
        #expect(todo.count == 2 && todo.new == 2 && todo.connectors == [.googlePlay])

        #expect(todo.arrival == now.addingTimeInterval(-day))

        // Looked at on the 商店 tab: still waiting, no longer new.
        cache.markReviewsSeen()
        todo = try #require(ToDos.list(projects: [atlas], connections: [], cache: cache, now: now).first)
        #expect(todo.count == 2 && todo.new == 0)
        #expect(todo.arrival == nil)

        // Set aside by mistake: back it comes.
        cache.setAside(skipped, false, at: now)
        #expect(cache.waitingForReply(atlas.id, at: now).count == 3)
        cache.setAside(skipped, at: now)

        // Forgotten once no store keeps the review: the App Store's newest replace what it read before, while Google
        // Play's past week adds to them.
        var lumen = Project(name: "Lumen", tint: .ink)
        lumen.appStore = AppStoreLink(connectionId: UUID(), appId: "1", appName: "Lumen", bundleId: "b")
        land([review("a1", lumen, platform: .appStore)], for: lumen, in: &cache)
        cache.setAside(try #require(cache.reviews[lumen.id]?.first), at: now)
        land([review("a2", lumen, platform: .appStore)], for: lumen, in: &cache)
        #expect(cache.setAside == [skipped.id])

        // Kept across saves; caches from before have nothing set aside.
        let decoded = try JSONDecoder().decode(RefreshCache.self, from: JSONEncoder().encode(cache))
        #expect(decoded.setAside == [skipped.id])
        let old = #"{"snapshots":[],"reviews":[],"refreshCountToday":0}"#
        #expect(try JSONDecoder().decode(RefreshCache.self, from: Data(old.utf8)).setAside.isEmpty)
    }

    @Test func reviewsAddUpAcrossProjectsAndStores() throws {
        let atlas = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "com.atlas"))
        var lumen = Project(name: "Lumen", tint: .ink)
        lumen.appStore = AppStoreLink(connectionId: UUID(), appId: "1", appName: "Lumen", bundleId: "b")
        let locked = Project(name: "Ferry", tint: .ink, googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "com.ferry"))
        var cache = RefreshCache()
        land([review("g1", atlas)], for: atlas, in: &cache)
        land([review("a1", lumen, platform: .appStore), review("a2", lumen, platform: .appStore)], for: lumen, in: &cache)
        land([review("f1", locked)], for: locked, in: &cache)
        // The locked project is not refreshed, so it is not passed in.
        let all = ToDos.list(projects: [atlas, lumen], connections: [], cache: cache, now: now)
        let todo = try #require(all.first)
        #expect(todo.count == 3 && todo.connectors == [.appStore, .googlePlay])
        #expect(todo.text == Format.number(3))

        // Each project's own reviews can go on the card instead, named after it; they start under 可以加.
        #expect(all.dropFirst().map(\.kind) == [.reviews(project: atlas.id), .reviews(project: lumen.id)])
        #expect(all.dropFirst().map(\.count) == [1, 2] && all.dropFirst().map(\.source) == ["Atlas", "Lumen"])
        #expect(all[2].connectors == [.appStore])
        let (card, more) = ToDoLayout().arrange(all)
        #expect(card.map(\.id) == ["reviews"] && more.count == 2)
        // With one project there is nothing to split.
        #expect(ToDos.list(projects: [atlas], connections: [], cache: cache, now: now).count == 1)
    }

    @Test func thePersonDecidesWhatTheCardHoldsAndInWhatOrder() throws {
        let a = ToDo(kind: .reviews(project: nil), title: "待回复评论", connectors: [.googlePlay], count: 2)
        let b = ToDo(kind: .number(id: "github.review", connection: UUID()), title: "等你 review", connectors: [.github], count: 0)
        let c = ToDo(kind: .number(id: "linear.inbox", connection: UUID()), title: "收件箱未读", source: "YouMind", connectors: [.linear], count: 1)
        let split = ToDo(kind: .reviews(project: UUID()), title: "待回复评论", source: "Atlas", connectors: [.googlePlay], count: 1, standard: false)
        let all = [a, split, b, c]
        var layout = ToDoLayout()
        #expect(layout.arrange(all).card.map(\.id) == [a.id, b.id, c.id], "standard order; a done cell keeps its place")
        #expect(layout.arrange(all).more.map(\.id) == [split.id])

        layout.reorder([c, a, b])
        layout.show(b, false, after: [c, a, b])
        layout.show(split, true, after: [c, a])
        #expect(layout.arrange(all).card.map(\.id) == [c.id, a.id, split.id])
        #expect(layout.arrange(all).more.map(\.id) == [b.id])
        // A cell that shows up later (a new connection) joins at the end.
        let d = ToDo(kind: .number(id: "github.assigned", connection: UUID()), title: "指派给你", connectors: [.github], count: 4)
        #expect(layout.arrange(all + [d]).card.last?.id == d.id)
        // Taken off and put back: it goes back to standard and to the end.
        layout.show(b, true, after: [c, a, split])
        #expect(layout.shown[b.id] == nil && layout.arrange(all).card.last?.id == b.id)

        // A name replaces the title and says whose it is by itself; empty or standard goes back.
        layout.rename(c, to: "  YM 未读 ", standard: c.title)
        let named = try #require(layout.arrange(all).card.first)
        #expect(named.title == "YM 未读" && named.source == nil)
        layout.rename(c, to: "", standard: c.title)
        #expect(layout.names.isEmpty)

        // Shown while something waits; kept with every cell ticked when it does not fold.
        let clear = [b]
        #expect(layout.shows([a, b]) && !layout.shows(clear) && !layout.shows([]))
        layout.foldsWhenClear = false
        #expect(layout.shows(clear))
        layout.hidden = true
        #expect(!layout.shows([a, b]))

        // Kept across saves; workspaces from before have the standard card.
        let decoded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(Workspace(toDos: layout)))
        #expect(decoded.toDos == layout)
        #expect(try JSONDecoder().decode(Workspace.self, from: Data(#"{"projects":[],"connections":[]}"#.utf8)).toDos == ToDoLayout())
        #expect(try JSONDecoder().decode(ToDoLayout.self, from: Data(#"{"hidden":true}"#.utf8)) == ToDoLayout(hidden: true))
    }

    @Test func theCardSitsAmongTheProjects() {
        var layout = ToDoLayout()
        #expect(layout.index(among: 3) == 0)
        layout.place(at: 2, among: 3)
        #expect(layout.index(among: 3) == 2 && layout.index(among: 1) == 1, "fewer projects: under them all")
        layout.place(at: 3, among: 3)
        #expect(layout.slot == ToDoLayout.bottom && layout.index(among: 5) == 5, "put last, it stays under projects added later")
    }

    @Test func aCellNeverHasMoreNewThanWait() {
        let todos = [
            ToDo(kind: .reviews(project: nil), title: "r", connectors: [.appStore], count: 0),
            ToDo(kind: .number(id: "x", connection: UUID()), title: "x", connectors: [.googlePlay], count: 3, new: 9)
        ]
        #expect(todos[1].new == 3, "never more new than waiting")
        #expect(todos[0].isDone && todos[0].text == Format.number(0))
    }

    /// A number whose connection failed keeps the one before and says so, with when that was read.
    @Test func aFailingConnectionMarksItsCells() async throws {
        let provider = DemoProvider(world: nil, latency: .zero, persist: { _ in })
        var cache = RefreshCache()
        let read = await provider.read(NumberPlan(projects: [], personal: DemoWorld.connections, store: ReadingStore(), now: now))
        cache.readings.land(read)
        let fresh = ToDos.list(projects: [], connections: DemoWorld.connections, cache: cache, now: now)
        #expect(!fresh.isEmpty && fresh.allSatisfy { $0.failure == nil && $0.readAt == read.at })

        let failure = SourceFailure(connector: .linear, message: "401", kind: .unauthorized)
        let request = try #require(read.outcomes.first?.request)
        cache.readings.land(NumberResults(at: now.addingTimeInterval(60), outcomes: [.init(request: request, failure: failure)]))
        let failed = ToDos.list(projects: [], connections: DemoWorld.connections, cache: cache, now: now)
        #expect(failed.map(\.count) == fresh.map(\.count), "the numbers before stay")
        #expect(failed.allSatisfy { $0.failure == failure && $0.readAt == read.at })
    }

    /// Demo mode's card is a typical person's: the stores' reviews beside their own Linear issues and inbox.
    @Test func theDemoCardHoldsReviewsAndTheAccountsOwnNumbers() async {
        let provider = DemoProvider(world: nil, latency: .zero, persist: { _ in })
        var cache = RefreshCache()
        for result in await provider.seed() {
            guard let project = DemoWorld.projects.first(where: { $0.id == result.snapshot.projectId }) else { continue }
            cache.land(result, for: project)
        }
        cache.readings.land(await provider.read(NumberPlan(projects: [], personal: DemoWorld.connections, store: ReadingStore(), now: now)))
        let todos = ToDos.list(projects: DemoWorld.projects, connections: DemoWorld.connections, cache: cache, now: Date())
        let card = ToDoLayout().arrange(todos).card
        #expect(card.map(\.connectors) == [[.appStore, .googlePlay], [.linear], [.linear]], "\(card.map(\.id))")
        #expect(card.allSatisfy { $0.link == nil || $0.kind == .reviews(project: nil) }, "the made-up workspace has no pages to open")
    }
}
