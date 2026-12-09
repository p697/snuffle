import Foundation
import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class CatNudgeCoordinatorTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "CatNudgeCoordinatorTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    private func makeContext(
        now: Date = Date(timeIntervalSince1970: 1_765_300_000),
        frequency: AppSettings.CatNudgeFrequency = .natural
    ) -> CatNudgeEngine.Context {
        let account = UUID()
        let project = Project(
            name: "Lumen",
            tint: .ink,
            posthog: PostHogLink(connectionId: account, projectId: 1, projectName: "Lumen", timeZone: "UTC"),
            revenueCat: RevenueCatLink(connectionId: account, projectId: "proj_1", projectName: "Lumen"),
            metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat)
        )
        var cache = RefreshCache(lastRefresh: now)
        cache.snapshots[project.id] = ProjectSnapshot(
            projectId: project.id,
            fetchedAt: now,
            dayStart: now,
            values: [.revenueWeek: 400],
            previous: [.revenueWeek: 650]
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return CatNudgeEngine.Context(
            surface: .money,
            projects: [project],
            todos: [],
            cache: cache,
            now: now,
            calendar: calendar,
            frequency: frequency
        )
    }

    func testShowsAtMostOncePerLaunchAndRecordsCooldownOnDismiss() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSince1970: 1_765_300_000)
        let coordinator = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { now })
        let ctx = makeContext(now: now)

        coordinator.evaluate(context: ctx, blocked: false, delay: .zero)
        let shown = coordinator.current
        XCTAssertEqual(shown?.kind, .revenueDrop)
        XCTAssertTrue(coordinator.shownThisLaunch)

        coordinator.dismiss()
        XCTAssertNil(coordinator.current)

        // Same launch never shows a second nudge.
        coordinator.evaluate(context: ctx, blocked: false, delay: .zero)
        XCTAssertNil(coordinator.current)

        // Next cold launch respects 24h cooldown for the dismissed topic.
        let nextLaunch = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { now.addingTimeInterval(3600) })
        nextLaunch.evaluate(context: ctx, blocked: false, delay: .zero)
        XCTAssertNil(nextLaunch.current)

        // After 24h cooldown expires, it may appear again.
        let tomorrow = now.addingTimeInterval(25 * 3600)
        let nextDay = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { tomorrow })
        nextDay.evaluate(context: makeContext(now: tomorrow), blocked: false, delay: .zero)
        XCTAssertEqual(nextDay.current?.kind, .revenueDrop)
    }

    func testBlockedSuppressesAndTapReturnsAction() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let now = Date(timeIntervalSince1970: 1_765_300_000)
        let coordinator = CatNudgeCoordinator(defaults: defaults, storageKey: "test", now: { now })
        let ctx = makeContext(now: now)

        coordinator.evaluate(context: ctx, blocked: true, delay: .zero)
        XCTAssertNil(coordinator.current)
        XCTAssertFalse(coordinator.shownThisLaunch)

        coordinator.evaluate(context: ctx, blocked: false, delay: .zero)
        XCTAssertNotNil(coordinator.current)

        let tapped = coordinator.tap()
        XCTAssertEqual(tapped?.kind, .revenueDrop)
        XCTAssertNil(coordinator.current)
    }
}
