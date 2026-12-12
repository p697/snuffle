import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class RefreshStopTests: XCTestCase {
    func testRevealGraceProtectsOrderWithoutBlockingReadyCards() {
        var queue = RevealQueue<String>(count: 5)
        XCTAssertTrue(queue.insert("B", at: 1).isEmpty)
        XCTAssertEqual(queue.insert("A", at: 0).map { $0.1 }, ["A", "B"])
        XCTAssertTrue(queue.insert("E", at: 4).isEmpty)
        XCTAssertTrue(queue.insert("D", at: 3).isEmpty)
        XCTAssertEqual(queue.release().map { $0.1 }, ["D", "E"])
        XCTAssertEqual(queue.insert("C", at: 2).map { $0.1 }, ["C"])
        XCTAssertTrue(queue.release().isEmpty)
    }

    func testSlowFirstReadDoesNotBlockTheSecondOrRequireAnotherEvent() async {
        let (events, input) = AsyncStream.makeStream(of: RefreshBatch.Event.self)
        let stream = RefreshRun.reveals(events, count: 2, grace: .milliseconds(20))
        let snapshot = ProjectSnapshot(projectId: UUID(), fetchedAt: .now, dayStart: .now)
        let second = expectation(description: "Second card revealed before the first completes")
        let consumer = Task {
            var indexes: [Int] = []
            for await (index, _) in stream {
                indexes.append(index)
                if index == 1 { second.fulfill() }
            }
            return indexes
        }
        input.yield(.ready(1, RefreshResult(snapshot: snapshot)))
        await fulfillment(of: [second], timeout: 2)
        input.yield(.ready(0, RefreshResult(snapshot: snapshot)))
        input.finish()
        let order = await consumer.value
        XCTAssertEqual(order, [1, 0])
    }

    private func sample(_ distance: CGFloat, width: CGFloat = 400, inset: CGFloat = 60) -> OverviewPull.Sample {
        .init(ScrollGeometry(contentOffset: CGPoint(x: 0, y: -inset - distance),
                             contentSize: CGSize(width: width, height: 1200),
                             contentInsets: EdgeInsets(top: inset, leading: 0, bottom: 0, trailing: 0),
                             containerSize: CGSize(width: width, height: 700)))
    }

    func testOverviewPullRequiresReleaseBeyondTheInsetAndResetsBeforeBounce() {
        var pull = OverviewPull()
        XCTAssertFalse(pull.transition(to: .interacting, at: sample(0)))
        pull.move(to: sample(48))
        XCTAssertEqual(pull.hint, .pulling)
        pull.move(to: sample(90))
        XCTAssertEqual(pull.hint, .armed)
        XCTAssertFalse(pull.transition(to: .decelerating, at: sample(20)))
        XCTAssertEqual(pull.hint, .hidden)

        XCTAssertFalse(pull.transition(to: .interacting, at: sample(0)))
        XCTAssertTrue(pull.transition(to: .decelerating, at: sample(80)))
        pull.move(to: sample(75))
        XCTAssertEqual(pull.hint, .hidden)
        XCTAssertFalse(pull.transition(to: .idle, at: sample(75)))
    }

    func testOverviewPullIgnoresLayoutChangesAndNonUserScroll() {
        var pull = OverviewPull()
        XCTAssertFalse(pull.transition(to: .animating, at: sample(100)))
        XCTAssertFalse(pull.transition(to: .idle, at: sample(100)))
        XCTAssertFalse(pull.transition(to: .interacting, at: sample(0)))
        pull.move(to: sample(90))
        pull.move(to: sample(90, width: 670))
        XCTAssertEqual(pull.hint, .hidden)
        XCTAssertFalse(pull.transition(to: .idle, at: sample(90)))
        XCTAssertFalse(pull.transition(to: .interacting, at: sample(0)))
        XCTAssertFalse(pull.transition(to: .decelerating, at: sample(90, inset: 0)))
    }

    func testOverviewPullHandsOffOneRoundAndDoesNotQueueDuringFinale() async {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let before = model.refreshCountToday
        model.pullOverview()
        XCTAssertTrue(model.canStopRefresh)
        model.pullOverview()
        await model.refreshAll(until: DemoWorld.atlasId)
        XCTAssertTrue(model.isRefreshing)
        XCTAssertFalse(model.canStopRefresh)
        model.pullOverview()
        let deadline = ContinuousClock.now + .seconds(6)
        while model.isRefreshing && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.refreshCountToday, before + 1)
    }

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
