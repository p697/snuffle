import Observation
import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskStreamTests: XCTestCase {
    func testStopAndInterruptionIncludeTheLastUnpaintedCharacters() {
        let stream = AskStream()
        let task = Task {}
        stream.task = task
        stream.append("First ")
        stream.flush()
        stream.append("🐾")
        XCTAssertEqual(stream.visible, "First ")
        XCTAssertEqual(stream.close(cancel: true), "First 🐾")
        XCTAssertTrue(task.isCancelled)
        XCTAssertNil(stream.task)

        let retry = AskStream()
        retry.append("New")
        XCTAssertEqual(retry.close(), "New")
        XCTAssertEqual(stream.snapshot, "First 🐾")
    }

    func testNewCallDropsEarlierTextAndOnlyItsOwnObserverUpdates() async throws {
        let first = AskStream(), second = AskStream()
        second.append("Other")
        second.flush()
        withObservationTracking {
            _ = second.visible
        } onChange: {
            XCTFail("A different running reply was invalidated")
        }
        first.append("Earlier")
        first.flush()
        first.append(" pending")
        first.restart()
        XCTAssertEqual(first.snapshot, "")
        first.append("Final")
        first.append(" reply")
        let deadline = ContinuousClock.now + .seconds(2)
        while first.visible.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(first.visible, "Final reply")
        XCTAssertEqual(second.snapshot, "Other")
    }

    func testSavedDraftsKeepTheirTurnsAndLeaveTheLiveHistoryUntouched() throws {
        let old = AskTurn(question: "Old", status: .done)
        let paused = AskTurn(question: "Stopped", status: .stopped, draft: "Stopped here")
        let a = AskTurn(question: "A"), b = AskTurn(question: "B")
        let history = [AskConversation(demo: false, turns: [old, a, paused]),
                       AskConversation(demo: false, turns: [b])]
        let saved = AskConversation.recording(history, drafts: [
            .init(conversation: 1, turn: 0, id: b.id, text: "Second"),
            .init(conversation: 0, turn: 1, id: a.id, text: "First"),
            .init(conversation: 0, turn: 2, id: paused.id, text: "Stale"),
            .init(conversation: 0, turn: 0, id: old.id, text: "Also stale"),
            .init(conversation: 0, turn: 1, id: UUID(), text: "Replaced")
        ])
        let loaded = try JSONDecoder().decode([AskConversation].self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(loaded[0].turns.map(\.draft), ["", "First", "Stopped here"])
        XCTAssertEqual(loaded[1].turns.last?.draft, "Second")
        XCTAssertEqual(history[0].turns[1].draft, "")
        XCTAssertEqual(history[1].turns[0].draft, "")
        let moved = AskConversation.recording([history[1]], drafts: [
            .init(conversation: 0, turn: 0, id: a.id, text: "Deleted"),
            .init(conversation: 1, turn: 0, id: b.id, text: "Old position"),
            .init(conversation: 0, turn: 1, id: b.id, text: "Trimmed")
        ])
        XCTAssertEqual(moved, [history[1]])
    }

    func testTaskRetentionKeepsPendingRunsWhenANewerOneFinishesFirst() {
        let slow = AskTurn(question: "A"), recent = AskTurn(question: "C")
        let done = AskTurn(question: "B", status: .done)
        let next = AskTurn(question: "D")
        var task = AskConversation(demo: false, taskId: UUID(), turns: [slow, done, recent, next])
        XCTAssertEqual(task.trimTaskRuns(to: 2), [done.id])
        XCTAssertEqual(task.turns.map(\.id), [slow.id, recent.id, next.id])
        task.turns[1].status = .done
        let saved = AskConversation.recording([task], drafts: [
            .init(conversation: 0, turn: 1, id: recent.id, text: "Ended"),
            .init(conversation: 0, turn: 2, id: next.id, text: "Next"),
            .init(conversation: 0, turn: 0, id: slow.id, text: "Slow")
        ])
        XCTAssertEqual(saved[0].turns.map(\.draft), ["Slow", "", "Next"])
        task.turns[0].status = .stopped
        XCTAssertEqual(task.trimTaskRuns(to: 2), [slow.id])
        XCTAssertEqual(task.turns.map(\.id), [recent.id, next.id])
        var ordinary = AskConversation(demo: true, turns: [done, recent, next])
        XCTAssertTrue(ordinary.trimTaskRuns(to: 2).isEmpty)
    }
}
