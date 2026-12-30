import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class RefreshStopTests: XCTestCase {
    private typealias Plan = RevealPlan<String>

    private func steps(_ plan: inout Plan, at now: ContinuousClock.Instant) -> ([String], ContinuousClock.Instant?) {
        let (actions, wake) = plan.advance(now: now)
        return (actions.map {
            switch $0 {
            case .lift(let index): "lift \(index)"
            case .land(let index, let value): "land \(index) \(value)"
            }
        }, wake)
    }

    func testRevealKeepsDisplayOrderAndLiftsGoOnlyWithTheirNumbers() {
        let t0 = ContinuousClock.now
        var plan = Plan(count: 3, start: t0)
        XCTAssertEqual(steps(&plan, at: t0).0, ["lift 0"])
        // A later card that is back first waits; the first card's lift stays until its own numbers land.
        plan.arrive("B", at: 1)
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(100)).0, [])
        plan.arrive("A", at: 0)
        let early = steps(&plan, at: t0 + .milliseconds(300))
        XCTAssertEqual(early.0, [])
        XCTAssertEqual(early.1, t0 + .milliseconds(650))
        let first = steps(&plan, at: t0 + .milliseconds(650))
        XCTAssertEqual(first.0, ["land 0 A"])
        XCTAssertEqual(first.1, t0 + .milliseconds(850))
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(850)).0, ["lift 1"])
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(1300)).0, ["land 1 B"])
        // A card lifts on its turn even before its read is back, and lands as soon as it comes.
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(1500)).0, ["lift 2"])
        plan.arrive("C", at: 2)
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(2000)).0, ["land 2 C"])
        XCTAssertTrue(plan.isDone)
    }

    func testHungReadStaysLiftedWhileLaterCardsGoOn() {
        let t0 = ContinuousClock.now
        var plan = Plan(count: 3, start: t0)
        XCTAssertEqual(steps(&plan, at: t0).0, ["lift 0"])
        plan.arrive("B", at: 1)
        plan.arrive("C", at: 2)
        let waiting = steps(&plan, at: t0 + .milliseconds(100))
        XCTAssertEqual(waiting.0, [])
        XCTAssertEqual(waiting.1, t0 + .seconds(5))
        XCTAssertEqual(steps(&plan, at: t0 + .seconds(5)).0, [])
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(5200)).0, ["lift 1"])
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(5650)).0, ["land 1 B"])
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(5850)).0, ["lift 2"])
        plan.arrive("A", at: 0)
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(6000)).0, ["land 0 A"])
        XCTAssertFalse(plan.isDone)
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(6300)).0, ["land 2 C"])
        XCTAssertTrue(plan.isDone)
    }

    func testSlowReadWithNothingBehindItIsNotPassedOver() {
        let t0 = ContinuousClock.now
        var plan = Plan(count: 2, start: t0)
        _ = steps(&plan, at: t0)
        let late = steps(&plan, at: t0 + .seconds(6))
        XCTAssertEqual(late.0, [])
        XCTAssertNil(late.1)
        plan.arrive("A", at: 0)
        XCTAssertEqual(steps(&plan, at: t0 + .seconds(7)).0, ["land 0 A"])
    }

    func testFirstMeetingLandsAfterItsLongerBeat() {
        let t0 = ContinuousClock.now
        var plan = Plan(count: 1, meetings: [0], start: t0)
        _ = steps(&plan, at: t0)
        plan.arrive("A", at: 0)
        let held = steps(&plan, at: t0 + .milliseconds(650))
        XCTAssertEqual(held.0, [])
        XCTAssertEqual(held.1, t0 + .milliseconds(2400))
        XCTAssertEqual(steps(&plan, at: t0 + .milliseconds(2400)).0, ["land 0 A"])
    }

    func testRevealStreamLandsInOrderWhenReadsReturnOutOfOrder() async {
        let (events, input) = AsyncStream.makeStream(of: RefreshBatch.Event.self)
        var timing = RevealPlan<RefreshResult>.Timing(count: 2)
        timing.firstLanding = .milliseconds(5)
        timing.settle = .milliseconds(5)
        timing.lift = .milliseconds(5)
        let stream = RefreshRun.reveals(events, count: 2, timing: timing)
        let snapshot = ProjectSnapshot(projectId: UUID(), fetchedAt: .now, dayStart: .now)
        input.yield(.ready(1, RefreshResult(snapshot: snapshot)))
        input.yield(.ready(0, RefreshResult(snapshot: snapshot)))
        input.finish()
        var order: [String] = []
        for await action in stream {
            switch action {
            case .lift(let index): order.append("lift \(index)")
            case .land(let index, _): order.append("land \(index)")
            }
        }
        XCTAssertEqual(order, ["lift 0", "land 0", "lift 1", "land 1"])
    }

    private func sample(_ distance: CGFloat, width: CGFloat = 400, inset: CGFloat = 60) -> ScrollPull.Sample {
        .init(ScrollGeometry(contentOffset: CGPoint(x: 0, y: -inset - distance),
                             contentSize: CGSize(width: width, height: 1200),
                             contentInsets: EdgeInsets(top: inset, leading: 0, bottom: 0, trailing: 0),
                             containerSize: CGSize(width: width, height: 700)))
    }

    func testPullRequiresReleaseBeyondTheInsetAndResetsBeforeBounce() {
        var pull = ScrollPull()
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

    func testPullIgnoresLayoutChangesAndNonUserScroll() {
        var pull = ScrollPull()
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

    func testPullHandsOffOneRoundAndDoesNotQueueDuringFinale() async {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = true }
        let before = model.refreshCountToday
        model.pull()
        XCTAssertTrue(model.canStopRefresh)
        model.pull()
        await model.refreshAll(until: DemoWorld.atlasId)
        XCTAssertTrue(model.isRefreshing)
        XCTAssertFalse(model.canStopRefresh)
        model.pull()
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

    /// A refresh of the person's own products is kept, whatever came back; the demo's never is.
    func testOnlyLiveRefreshesAreLogged() async throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        // No sources, so nothing is asked of the network.
        let project = Project(name: "Logged", tint: .coral)
        defer {
            model.update { $0.demoMode = false }
            model.delete(project: project)
            model.update { $0.demoMode = previousMode }
        }
        let start = Date().addingTimeInterval(-1)
        func logged() -> [RefreshRecord] {
            SharedContainer.flushWrites()
            return SharedContainer.refreshLog.records(from: start, to: .distantFuture)
        }
        model.update { $0.demoMode = true }
        await model.refreshAll()
        XCTAssertEqual(logged(), [])

        model.update { $0.demoMode = false }
        model.save(project: project)
        await model.refreshAll()
        let record = try XCTUnwrap(logged().last)
        XCTAssertEqual(logged().count, 1)
        XCTAssertEqual(record.place, .app)
        XCTAssertEqual(record.number, SharedContainer.catMemory.load()?.refreshes)
        XCTAssertTrue(record.projects.contains { $0.id == project.id })
    }

    private func waitForLift(_ project: UUID, in model: AppModel) async {
        let deadline = ContinuousClock.now + .seconds(4)
        while model.stage(project) != .loading && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
