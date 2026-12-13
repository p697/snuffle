import SnuffleKit
import XCTest
@testable import Snuffle

/// Verifies `AskStep.marks` and `AskStampPlan` across single-source, multi-source, built-in, own, and failed steps.
@MainActor
final class AskStampTests: XCTestCase {
    func testStepMarksMapBuiltInAndMultiSourceTools() {
        let single = AskStep(id: "1", title: "新增", source: .posthog, kind: .source, done: true)
        XCTAssertEqual(single.marks, [.platform(.posthog)])

        let multiWork = AskStep(id: "2", title: "改动", sources: [.github, .linear], kind: .source, done: true)
        XCTAssertEqual(multiWork.marks, [.platform(.github), .platform(.linear)])

        let multiStores = AskStep(id: "3", title: "评论", sources: [.appStore, .googlePlay], kind: .source, done: true)
        XCTAssertEqual(multiStores.marks, [.platform(.appStore), .platform(.googlePlay)])

        let web = AskStep(id: "4", title: "上网搜", kind: .web, searching: true, done: true)
        XCTAssertEqual(web.marks, [.web])

        let counting = AskStep(id: "5", title: "看口径", kind: .counting, done: true)
        XCTAssertEqual(counting.marks, [.counting])

        let benchmarks = AskStep(id: "6", title: "查行业基准", kind: .benchmarks, done: true)
        XCTAssertEqual(benchmarks.marks, [.benchmarks])

        let task = AskStep(id: "7", title: "建定时任务", kind: .task, own: true, done: true)
        XCTAssertEqual(task.marks, [.task])

        let app = AskStep(id: "8", title: "改 App", kind: .app, own: true, done: true)
        XCTAssertEqual(app.marks, [.app])

        let legacy = AskStep(id: "9", title: "旧记录", done: true)
        XCTAssertEqual(legacy.marks, [.fallback])
    }

    func testMultiSourceRunningStepExpandsToDualPeekBoxTiles() {
        let steps = [
            AskStep(id: "p1", title: "留存", source: .posthog, kind: .source, done: true),
            AskStep(id: "w1", title: "近 14 天的改动", sources: [.github, .linear], kind: .source, done: false)
        ]
        let plan = AskStampPlan.make(steps: steps, stacked: false, looking: true)
        XCTAssertEqual(plan.settled.map(\.mark), [.platform(.posthog)])
        XCTAssertEqual(plan.active.map(\.mark), [.platform(.github), .platform(.linear)])
        XCTAssertEqual(plan.active.map(\.stepId), ["w1", "w1"])
        XCTAssertEqual(plan.hidden, 0)
    }

    func testStageKeepsThreeNewestActiveMarksAndCountsOverflow() {
        var steps = (0..<4).map { AskStep(id: String($0), title: "read", source: .posthog, done: true) }
        steps.append(AskStep(id: "5", title: "work", sources: [.github, .linear]))
        steps.append(AskStep(id: "6", title: "sales", sources: [.posthog, .revenueCat]))
        let plan = AskStampPlan.make(steps: steps, stacked: false, looking: true)
        XCTAssertEqual(plan.active.map(\.mark), [.platform(.linear), .platform(.posthog), .platform(.revenueCat)])
        XCTAssertEqual(plan.settled.map(\.stepId), ["2", "3"])
        XCTAssertEqual(plan.hidden, 3)
        XCTAssertTrue(AskStampPlan.make(steps: steps, stacked: true, looking: false).active.isEmpty)
    }

    func testOwnStepsHostPeekingCatWhileRunningButStayOutOfSettledStamps() {
        let running = [
            AskStep(id: "p1", title: "新增", source: .posthog, kind: .source, done: true),
            AskStep(id: "t1", title: "建定时任务", kind: .task, own: true, done: false)
        ]
        let livePlan = AskStampPlan.make(steps: running, stacked: false, looking: true)
        XCTAssertEqual(livePlan.settled.map(\.mark), [.platform(.posthog)])
        XCTAssertEqual(livePlan.active.map(\.mark), [.task])

        let finished = [
            AskStep(id: "p1", title: "新增", source: .posthog, kind: .source, done: true),
            AskStep(id: "t1", title: "建定时任务", kind: .task, own: true, done: true)
        ]
        let stackedPlan = AskStampPlan.make(steps: finished, stacked: true, looking: false)
        XCTAssertEqual(stackedPlan.settled.map(\.mark), [.platform(.posthog)])
        XCTAssertTrue(stackedPlan.active.isEmpty)
    }

    func testStackedPlanDeduplicatesExpandedSourcesAndPreservesFailure() {
        let failure = SourceFailure(connector: .linear, message: "timeout")
        let steps = [
            AskStep(id: "p1", title: "留存", source: .posthog, kind: .source, done: true),
            AskStep(id: "p2", title: "版本", source: .posthog, kind: .source, done: true),
            AskStep(id: "w1", title: "改动", sources: [.github, .linear], kind: .source, done: true),
            AskStep(id: "l1", title: "Issues", source: .linear, kind: .source, failure: failure, done: true),
            AskStep(id: "c1", title: "看口径", kind: .counting, done: true)
        ]
        let plan = AskStampPlan.make(steps: steps, stacked: true, looking: false)
        XCTAssertEqual(plan.settled.map(\.mark), [.platform(.posthog), .platform(.github), .platform(.linear), .counting])
        XCTAssertEqual(plan.settled.map(\.failed), [false, false, true, false])
        XCTAssertEqual(plan.hidden, 0)
    }
}
