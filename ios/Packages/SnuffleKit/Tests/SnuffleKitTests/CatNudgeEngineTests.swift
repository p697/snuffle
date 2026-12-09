import Foundation
@testable import SnuffleKit
import Testing

struct CatNudgeEngineTests {
    private func gmtCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        gmtCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func makeProject(name: String = "Lumen") -> Project {
        let account = UUID()
        return Project(
            name: name,
            tint: .ink,
            posthog: PostHogLink(connectionId: account, projectId: 1, projectName: name, timeZone: "UTC"),
            revenueCat: RevenueCatLink(connectionId: account, projectId: "proj_1", projectName: name),
            appStore: AppStoreLink(connectionId: account, appId: "123456", appName: name, bundleId: "com.example.lumen"),
            metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat)
        )
    }

    @Test func revenueDropWinsOnMoneyAndSmallMovesStayQuiet() {
        let project = makeProject()
        let now = date(2026, 12, 9, 14)

        // Small fluctuations (<25% drop, <40% rise) should stay completely silent.
        var quietCache = RefreshCache(lastRefresh: now)
        quietCache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: [.revenueWeek: 480, .newWeek: 130],
            previous: [.revenueWeek: 600, .newWeek: 100]
        )
        let quietCtx = CatNudgeEngine.Context(
            surface: .money, projects: [project], todos: [], cache: quietCache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: quietCtx) == nil)

        // Significant drop (>=25%) and standout rise (>=40%) both qualify.
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: [.revenueWeek: 400, .newWeek: 150],
            previous: [.revenueWeek: 600, .newWeek: 100]
        )
        let ctx = CatNudgeEngine.Context(
            surface: .money, projects: [project], todos: [], cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )

        let first = CatNudgeEngine.best(for: ctx)
        #expect(first?.kind == .revenueDrop)
        #expect(first?.important == true)
        #expect(first?.mood == .concerned)
        if case .ask(_, let projectId) = first?.action {
            #expect(projectId == project.id)
        } else {
            Issue.record("Expected ask action for revenue drop")
        }

        // Cooling down the revenue drop falls back to the >=40% spike.
        let second = CatNudgeEngine.best(for: ctx, cooldownKeys: Set([first!.dedupeKey]))
        #expect(second?.kind == .metricRise)
        #expect(second?.important == false)
    }

    @Test func staleWorkItemsStayQuietWhileNewOrLargeBacklogsTrigger() {
        let project = makeProject()
        let now = date(2026, 12, 9, 15)
        let cache = RefreshCache(lastRefresh: now)
        let linearId = UUID()
        let githubId = UUID()

        // 1 stale Linear unread and 2 stale GitHub PRs with no new arrivals stay quiet.
        let staleTodos = [
            ToDo(kind: .number(id: LinearConnector.unreadInbox, connection: linearId), title: "收件箱未读", connectors: [.linear], count: 1, new: 0),
            ToDo(kind: .number(id: GitHubConnector.reviewRequests, connection: githubId), title: "等你 review", connectors: [.github], count: 2, new: 0)
        ]
        let staleCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: staleTodos, cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: staleCtx) == nil)

        // Newly arrived Linear unread triggers under both `.natural` and `.importantOnly`;
        // >=3 backlog without new delta only triggers under `.natural`.
        let activeTodos = [
            ToDo(kind: .number(id: LinearConnector.unreadInbox, connection: linearId), title: "收件箱未读", connectors: [.linear], count: 4, new: 2),
            ToDo(kind: .number(id: GitHubConnector.reviewRequests, connection: githubId), title: "等你 review", connectors: [.github], count: 3, new: 0)
        ]
        let importantCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: activeTodos, cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .importantOnly
        )
        #expect(CatNudgeEngine.candidates(for: importantCtx).map(\.kind) == [.linearUnread])

        let naturalCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: activeTodos, cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.candidates(for: naturalCtx).map(\.kind) == [.linearUnread, .githubReviews])
    }

    @Test func onlyFreshUnseenUnansweredLowReviewsTrigger() {
        let project = makeProject()
        let now = date(2026, 12, 9, 16)
        let freshUnseen = Review(storeId: "r1", platform: .appStore, projectId: project.id, rating: 1, title: "Crash", body: "Broken", author: "A", createdAt: now.addingTimeInterval(-3600))
        let alreadyReplied = Review(storeId: "r2", platform: .appStore, projectId: project.id, rating: 1, title: "Fixed", body: "Broken", author: "B", createdAt: now.addingTimeInterval(-3600), reply: ReviewReply(text: "Sorry!", date: now, pending: false))
        let tooOld = Review(storeId: "r3", platform: .appStore, projectId: project.id, rating: 1, title: "Old", body: "Old", author: "C", createdAt: now.addingTimeInterval(-5 * 86_400))

        // Replied and >3-day-old reviews should not nudge.
        var filteredCache = RefreshCache(lastRefresh: now)
        filteredCache.reviews[project.id] = [alreadyReplied, tooOld]
        let filteredCtx = CatNudgeEngine.Context(
            surface: .store, projects: [project], todos: [], cache: filteredCache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: filteredCtx) == nil)

        // Fresh unseen unanswered review wins on Store tab.
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id, fetchedAt: now, dayStart: now,
            values: [.newWeek: 60], previous: [.newWeek: 100]
        )
        cache.reviews[project.id] = [freshUnseen]
        let ctx = CatNudgeEngine.Context(
            surface: .store, projects: [project], todos: [], cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: ctx)?.kind == .lowReviews)

        // Once seen on the Store tab, it stops nudging.
        cache.seenReviews.insert(freshUnseen.id)
        let seenCtx = CatNudgeEngine.Context(
            surface: .store, projects: [project], todos: [], cache: cache,
            now: now, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: seenCtx)?.kind == .metricDrop)
    }

    @Test func ordinaryDayStaysQuietAndAfterMidnightRotatesWarmCare() {
        let project = makeProject()
        let morning = date(2026, 12, 9, 9, 0)
        let yesterday = date(2026, 12, 8, 20, 0)

        // Stale cache on an ordinary morning stays quiet.
        let morningCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: [], cache: RefreshCache(lastRefresh: yesterday),
            now: morning, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: morningCtx) == nil)

        // 23:45 is before midnight and stays quiet.
        let beforeMidnight = date(2026, 12, 9, 23, 45)
        let preCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: [], cache: RefreshCache(lastRefresh: yesterday),
            now: beforeMidnight, calendar: gmtCalendar(), frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: preCtx) == nil)

        // 00:30 after midnight triggers warm care even without having refreshed after midnight, rotating lines.
        let afterMidnight = date(2026, 12, 10, 0, 30)
        var messages: Set<String> = []
        for idx in 0..<CatNudgeEngine.lateNightVariantCount {
            let nightCtx = CatNudgeEngine.Context(
                surface: .today, projects: [project], todos: [], cache: RefreshCache(lastRefresh: yesterday),
                now: afterMidnight, calendar: gmtCalendar(), frequency: .natural, lateNightIndex: idx
            )
            let nudge = CatNudgeEngine.best(for: nightCtx)
            #expect(nudge?.kind == .lateNight)
            #expect(nudge?.mood == .warm)
            #expect(nudge?.action == .acknowledge)
            #expect(nudge?.important == false)
            if let message = nudge?.message { messages.insert(message) }
        }
        #expect(messages.count == CatNudgeEngine.lateNightVariantCount)

        // Both `.importantOnly` and `.off` keep late-night warm care quiet.
        let importantCtx = CatNudgeEngine.Context(
            surface: .today, projects: [project], todos: [], cache: RefreshCache(lastRefresh: yesterday),
            now: afterMidnight, calendar: gmtCalendar(), frequency: .importantOnly
        )
        #expect(CatNudgeEngine.best(for: importantCtx) == nil)

        var offCtx = importantCtx
        offCtx.frequency = .off
        #expect(CatNudgeEngine.best(for: offCtx) == nil)
    }

    @Test func appSettingsCatNudgesDefaultsAndRoundTrips() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.catNudges == .natural)

        var custom = AppSettings()
        custom.catNudges = .importantOnly
        let data = try JSONEncoder().encode(custom)
        let restored = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(restored.catNudges == .importantOnly)
    }
}
