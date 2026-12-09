import Foundation
@testable import SnuffleKit
import Testing

struct CatNudgeEngineTests {
    private func gmtCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        gmtCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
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

    @Test func revenueDropWinsOnMoneyAndRespectsCooldown() {
        let project = makeProject()
        let now = date(2026, 12, 9, 14)
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: [.revenueWeek: 400, .newWeek: 160],
            previous: [.revenueWeek: 600, .newWeek: 100]
        )
        let ctx = CatNudgeEngine.Context(
            surface: .money,
            projects: [project],
            todos: [],
            cache: cache,
            now: now,
            calendar: gmtCalendar(),
            frequency: .natural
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

        // Cooling down the revenue drop falls back to the spike.
        let second = CatNudgeEngine.best(for: ctx, cooldownKeys: Set([first!.dedupeKey]))
        #expect(second?.kind == .metricRise)
        #expect(second?.important == false)
    }

    @Test func linearUnreadAndGitHubReviewsProduceActionableNudges() {
        let project = makeProject()
        let now = date(2026, 12, 9, 15)
        let cache = RefreshCache(lastRefresh: now)
        let linearId = UUID()
        let githubId = UUID()
        let todos = [
            ToDo(kind: .number(id: LinearConnector.unreadInbox, connection: linearId), title: "收件箱未读", connectors: [.linear], count: 4, new: 2),
            ToDo(kind: .number(id: GitHubConnector.reviewRequests, connection: githubId), title: "等你 review", connectors: [.github], count: 2, new: 0)
        ]

        let ctx = CatNudgeEngine.Context(
            surface: .today,
            projects: [project],
            todos: todos,
            cache: cache,
            now: now,
            calendar: gmtCalendar(),
            frequency: .importantOnly
        )

        let best = CatNudgeEngine.best(for: ctx)
        #expect(best?.kind == .linearUnread)
        #expect(best?.important == true)
        // GitHub with new == 0 is filtered out under importantOnly.
        let all = CatNudgeEngine.candidates(for: ctx)
        #expect(all.map(\.kind) == [.linearUnread])
    }

    @Test func storeTabPrioritizesRecentLowReviews() {
        let project = makeProject()
        let now = date(2026, 12, 9, 16)
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: [.newWeek: 70],
            previous: [.newWeek: 100]
        )
        cache.reviews[project.id] = [
            Review(storeId: "r1", platform: .appStore, projectId: project.id, rating: 1, title: "Crash", body: "Broken", author: "A", createdAt: now.addingTimeInterval(-3600))
        ]

        let ctx = CatNudgeEngine.Context(
            surface: .store,
            projects: [project],
            todos: [],
            cache: cache,
            now: now,
            calendar: gmtCalendar(),
            frequency: .natural
        )

        let best = CatNudgeEngine.best(for: ctx)
        #expect(best?.kind == .lowReviews)
    }

    @Test func dailyRefreshAndLateNightAndOffFrequency() {
        let project = makeProject()
        let morning = date(2026, 12, 9, 8)
        let yesterday = date(2026, 12, 8, 20)
        let staleCache = RefreshCache(lastRefresh: yesterday)

        let morningCtx = CatNudgeEngine.Context(
            surface: .today,
            projects: [project],
            todos: [],
            cache: staleCache,
            now: morning,
            calendar: gmtCalendar(),
            frequency: .natural
        )
        let morningNudge = CatNudgeEngine.best(for: morningCtx)
        #expect(morningNudge?.kind == .dailyRefresh)
        #expect(morningNudge?.action == .refresh)

        // Late night after already refreshing today.
        let night = date(2026, 12, 9, 23)
        let freshCache = RefreshCache(lastRefresh: night.addingTimeInterval(-600))
        let nightCtx = CatNudgeEngine.Context(
            surface: .today,
            projects: [project],
            todos: [],
            cache: freshCache,
            now: night,
            calendar: gmtCalendar(),
            frequency: .natural
        )
        #expect(CatNudgeEngine.best(for: nightCtx)?.kind == .lateNight)

        // Frequency off disables all nudges.
        var offCtx = morningCtx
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
