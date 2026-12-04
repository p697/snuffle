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
        #expect(todos.map(\.kind) == [.reviews] && todos[0].connectors == [.appStore])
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

        // Looked at on the 商店 tab: still waiting, no longer new.
        cache.markReviewsSeen()
        todo = try #require(ToDos.list(projects: [atlas], connections: [], cache: cache, now: now).first)
        #expect(todo.count == 2 && todo.new == 0)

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
        let todo = try #require(ToDos.list(projects: [atlas, lumen], connections: [], cache: cache, now: now).first)
        #expect(todo.count == 3 && todo.connectors == [.appStore, .googlePlay])
        #expect(todo.text == Format.number(3))
    }

    @Test func aCellNeverHasMoreNewThanWait() {
        let todos = [
            ToDo(kind: .reviews, title: "r", connectors: [.appStore], count: 0),
            ToDo(kind: .number(id: "x", connection: UUID()), title: "x", connectors: [.googlePlay], count: 3, new: 9)
        ]
        #expect(todos[1].new == 3, "never more new than waiting")
        #expect(todos[0].isDone && todos[0].text == Format.number(0))
    }
}
