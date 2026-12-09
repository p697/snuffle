import Foundation
import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class CatNudgeCoordinatorTests: XCTestCase {
    private let projectId = UUID()
    private let accountId = UUID()

    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "CatNudgeCoordinatorTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func makeContext(
        now: Date = Date(timeIntervalSince1970: 1_765_300_000),
        frequency: AppSettings.CatNudgeFrequency = .natural,
        extraSpike: Bool = false,
        extraTodo: Bool = false
    ) -> CatNudgeEngine.Context {
        let project = Project(
            id: projectId,
            name: "Lumen",
            tint: .ink,
            posthog: PostHogLink(connectionId: accountId, projectId: 1, projectName: "Lumen", timeZone: "UTC"),
            revenueCat: RevenueCatLink(connectionId: accountId, projectId: "proj_1", projectName: "Lumen"),
            metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat)
        )
        var values: [Metric: Double] = [.revenueWeek: 400]
        var previous: [Metric: Double] = [.revenueWeek: 650]
        if extraSpike {
            values[.newWeek] = 180
            previous[.newWeek] = 100
        }
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: values,
            previous: previous
        )
        let todos: [ToDo] = extraTodo ? [
            ToDo(kind: .number(id: LinearConnector.unreadInbox, connection: accountId), title: "收件箱未读", connectors: [.linear], count: 4, new: 2)
        ] : []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return CatNudgeEngine.Context(
            surface: .money,
            projects: [project],
            todos: todos,
            cache: cache,
            now: now,
            calendar: calendar,
            frequency: frequency
        )
    }

    func testGlobalCooldownBlocksBackToBackReopensEvenIfSuppressed() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t0 = Date(timeIntervalSince1970: 1_765_300_000)
        let launch1 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t0 })
        launch1.evaluate(context: makeContext(now: t0, extraSpike: true), blocked: false, delay: .zero)
        XCTAssertEqual(launch1.current?.kind, .revenueDrop)

        // User closes app / switches tab immediately without tapping dismiss.
        launch1.suppress()
        XCTAssertNil(launch1.current)

        // Reopening 5 minutes later with another eligible signal stays quiet (6h global cooldown).
        let fiveMinLater = t0.addingTimeInterval(5 * 60)
        let launch2 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { fiveMinLater })
        launch2.evaluate(context: makeContext(now: fiveMinLater, extraSpike: true), blocked: false, delay: .zero)
        XCTAssertNil(launch2.current)

        // Reopening 7 hours later allows the next eligible signal (the spike; revenue drop is still in 48h topic cooldown).
        let sevenHoursLater = t0.addingTimeInterval(7 * 3600)
        let launch3 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { sevenHoursLater })
        launch3.evaluate(context: makeContext(now: sevenHoursLater, extraSpike: true), blocked: false, delay: .zero)
        XCTAssertEqual(launch3.current?.kind, .metricRise)

        // Reopening 7 more hours later (still within 24h) hits the daily cap of 2 for `.natural`.
        let fourteenHoursLater = t0.addingTimeInterval(14 * 3600)
        let launch4 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { fourteenHoursLater })
        launch4.evaluate(context: makeContext(now: fourteenHoursLater, extraSpike: true, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertNil(launch4.current)
    }

    func testDismissBacksOffAndTapResetsPacing() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t0 = Date(timeIntervalSince1970: 1_765_300_000)
        let c1 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t0 })
        c1.evaluate(context: makeContext(now: t0, extraSpike: true, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertEqual(c1.current?.kind, .revenueDrop)
        c1.dismiss()

        // After 1 dismiss, global cooldown backs off to 12 hours: 8h later stays quiet.
        let t8h = t0.addingTimeInterval(8 * 3600)
        let c2 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t8h })
        c2.evaluate(context: makeContext(now: t8h, extraSpike: true, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertNil(c2.current)

        // 13h later allowed; tapping resets the ignore streak back to 0 (6h global cooldown).
        let t13h = t0.addingTimeInterval(13 * 3600)
        let c3 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t13h })
        c3.evaluate(context: makeContext(now: t13h, extraSpike: true, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertEqual(c3.current?.kind, .linearUnread)
        XCTAssertEqual(c3.tap()?.kind, .linearUnread)

        // After 25h (t0 drops out of the 24h rolling window) and 12h since t13h (>6h reset cooldown), next signal can show.
        let t25h = t0.addingTimeInterval(25 * 3600)
        let c4 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t25h })
        c4.evaluate(context: makeContext(now: t25h, extraSpike: true, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertEqual(c4.current?.kind, .metricRise)
    }

    func testImportantOnlyCapsAtOnePerDayAndTopicCooldownLasts48Hours() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let t0 = Date(timeIntervalSince1970: 1_765_300_000)
        let c1 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t0 })
        c1.evaluate(context: makeContext(now: t0, frequency: .importantOnly, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertEqual(c1.current?.kind, .revenueDrop)
        c1.suppress()

        // 8h later: even though global cooldown (6h) elapsed, `.importantOnly` caps at 1/day.
        let t8h = t0.addingTimeInterval(8 * 3600)
        let c2 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t8h })
        c2.evaluate(context: makeContext(now: t8h, frequency: .importantOnly, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertNil(c2.current)

        // 25h later: revenueDrop is still inside its 48h topic cooldown, so linearUnread wins instead.
        let t25h = t0.addingTimeInterval(25 * 3600)
        let c3 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t25h })
        c3.evaluate(context: makeContext(now: t25h, frequency: .importantOnly, extraTodo: true), blocked: false, delay: .zero)
        XCTAssertEqual(c3.current?.kind, .linearUnread)

        // 50h later (25h after t25h, 50h after t0): revenueDrop cooldown expired and may surface again.
        let t50h = t0.addingTimeInterval(50 * 3600)
        let c4 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { t50h })
        c4.evaluate(context: makeContext(now: t50h, frequency: .importantOnly, extraTodo: false), blocked: false, delay: .zero)
        XCTAssertEqual(c4.current?.kind, .revenueDrop)
    }

    func testLateNightCareRotatesLinesAndUsesOrganic3To5DayCooldown() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let project = Project(id: projectId, name: "Lumen", tint: .ink, links: [])
        func lateNightContext(day: Int) -> (Date, CatNudgeEngine.Context) {
            let dt = calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 1, minute: 15))!
            let ctx = CatNudgeEngine.Context(
                surface: .today, projects: [project], todos: [], cache: RefreshCache(),
                now: dt, calendar: calendar, frequency: .natural
            )
            return (dt, ctx)
        }

        // Night 1 (Dec 10, 01:15): shows variant 0.
        let (d1, ctx1) = lateNightContext(day: 10)
        let c1 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { d1 })
        c1.evaluate(context: ctx1, blocked: false, delay: .zero)
        let firstMessage = c1.current?.message
        XCTAssertEqual(c1.current?.kind, .lateNight)
        XCTAssertEqual(c1.current?.action, .acknowledge)
        XCTAssertEqual(c1.tap()?.action, .acknowledge)

        // Nights 2 & 3 (Dec 11, Dec 12): within minimum 3-day cooldown -> stays quiet!
        for day in [11, 12] {
            let (dt, ctx) = lateNightContext(day: day)
            let c = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { dt })
            c.evaluate(context: ctx, blocked: false, delay: .zero)
            XCTAssertNil(c.current, "Should stay quiet on day \(day) within 3–5 day organic cooldown")
        }

        // Day 6 (Dec 16, >5 days later): allowed again and rotates to a different warm message!
        let (d6, ctx6) = lateNightContext(day: 16)
        let c6 = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { d6 })
        c6.evaluate(context: ctx6, blocked: false, delay: .zero)
        XCTAssertEqual(c6.current?.kind, .lateNight)
        XCTAssertNotEqual(c6.current?.message, firstMessage)
    }
}
