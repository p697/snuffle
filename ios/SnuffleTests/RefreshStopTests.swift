import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class RefreshStopTests: XCTestCase {
    func testStopPreservesOnlyLandedProjectsAndRestartReadsAll() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        await model.refreshAll()
        let projects = model.refreshable
        // Ferry finishes its demo read before Lumen. The visible reveal still follows card order.
        let first = projects[0].id
        let second = projects[1].id
        let before = model.cache
        let completedRounds = model.refreshCountToday

        model.tapRefresh()
        model.tapRefresh()
        XCTAssertEqual(model.cache.overviewMarks, before.overviewMarks)
        XCTAssertEqual(model.notice, .stopped(0))
        XCTAssertFalse(model.isRefreshing)

        model.tapRefresh()
        await waitForLift(first, in: model)
        XCTAssertEqual(projects.filter { model.stage($0.id) == .loading }.map(\.id), [first])
        await model.refreshAll(until: first)
        await waitForLift(second, in: model)
        XCTAssertEqual(projects.filter { model.stage($0.id) == .loading }.map(\.id), [second])
        // The waiting project pull must release as soon as the button stops its run.
        Task { model.tapRefresh() }
        await model.refreshAll(until: second)
        XCTAssertEqual(model.cache.overviewMarks, before.overviewMarks.filter { $0.key != first })
        XCTAssertEqual(model.notice, .stopped(1))
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.stage(second), .rest)
        XCTAssertEqual(model.refreshCountToday, completedRounds)
        XCTAssertEqual(model.lastRefresh, before.lastRefresh)
        XCTAssertNotEqual(model.snapshot(first)?.fetchedAt, before.snapshots[first]?.fetchedAt)
        for project in projects where project.id != first {
            XCTAssertEqual(model.snapshot(project.id), before.snapshots[project.id])
        }
        XCTAssertEqual(SharedContainer.demoCache.load()?.snapshots, model.cache.snapshots)

        let partial = model.cache
        model.tapRefresh()
        XCTAssertNil(model.notice)
        await model.refreshAll(until: first)
        XCTAssertNotEqual(model.snapshot(first)?.fetchedAt, partial.snapshots[first]?.fetchedAt)
        XCTAssertEqual(model.snapshot(second), partial.snapshots[second])
        await model.refreshAll(until: DemoWorld.atlasId)
        XCTAssertFalse(model.canStopRefresh)
        XCTAssertNotEqual(model.snapshot(second)?.fetchedAt, partial.snapshots[second]?.fetchedAt)
        // A tap during the finale queues a new round with the open project first.
        model.tapRefresh(first: second)
        await waitForLift(second, in: model)
        XCTAssertEqual(projects.filter { model.stage($0.id) == .loading }.map(\.id), [second])
        await model.refreshAll()
        XCTAssertEqual(model.refreshCountToday, completedRounds + 2)
    }

    private func waitForLift(_ project: UUID, in model: AppModel) async {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.stage(project) != .loading && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
