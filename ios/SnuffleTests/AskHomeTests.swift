import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

/// What 问问's home says over its input, and what a conversation's icon shows.
@MainActor
final class AskHomeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRemovedScopeBlocksNewQuestionsFollowUpsAndRetriedTaskRuns() async throws {
        let defaults = UserDefaults.standard
        let previousConsent = defaults.object(forKey: "askConsent")
        defer { defaults.set(previousConsent, forKey: "askConsent") }
        defaults.set(true, forKey: "askConsent")
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previousMode = model.settings.demoMode
        defer { model.update { $0.demoMode = previousMode } }
        model.update { $0.demoMode = false }
        let ask = AskStore(model: model)
        let removed = UUID()
        let count = ask.all.count
        XCTAssertNil(ask.ask("Draft", about: removed, from: .typed))
        XCTAssertEqual(ask.projectIssue?.code, "project_removed")
        XCTAssertEqual(ask.all.count, count)
        XCTAssertNil(ask.waiting)

        let task = ScheduledTask(kind: .ask, schedule: .morning, projects: [removed], text: "Scheduled question")
        let run = try XCTUnwrap(ask.ask(for: task))
        defer { ask.delete(run.conversation) }
        func checkFailure() async {
            let deadline = ContinuousClock.now + .seconds(5)
            while ask.conversation(run.conversation)?.turns.last?.isRunning == true && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            let turn = ask.conversation(run.conversation)?.turns.last
            XCTAssertEqual(turn?.status, .failed)
            XCTAssertEqual(turn?.failure?.code, "project_removed")
            XCTAssertEqual(turn?.steps.count, 0)
        }
        await checkFailure()
        ask.retry(run.turn)
        await checkFailure()
        XCTAssertNil(ask.ask("Follow up", about: nil, in: run.conversation, from: .followUp))
        XCTAssertEqual(ask.conversation(run.conversation)?.turns.count, 1)
    }

    func testTheLineTakesTheFirstThatHolds() {
        XCTAssertEqual(AskHomeLine.pick(firstVisit: true, stale: true), .firstVisit)
        XCTAssertEqual(AskHomeLine.pick(firstVisit: false, stale: true), .stale)
        XCTAssertEqual(AskHomeLine.pick(firstVisit: false, stale: false), .ready)
    }

    func testNumbersAreStaleAfterHalfADayUnlessBeingRead() {
        let hour: TimeInterval = 3600
        XCTAssertFalse(AskHomeLine.stale(last: now - 11 * hour, refreshing: false, projects: true, now: now))
        XCTAssertTrue(AskHomeLine.stale(last: now - 13 * hour, refreshing: false, projects: true, now: now))
        XCTAssertTrue(AskHomeLine.stale(last: nil, refreshing: false, projects: true, now: now), "never read")
        XCTAssertFalse(AskHomeLine.stale(last: nil, refreshing: true, projects: true, now: now), "being read now")
        XCTAssertFalse(AskHomeLine.stale(last: nil, refreshing: false, projects: false, now: now), "nothing to read")
    }

    private let a = UUID(), b = UUID(), c = UUID()

    private func step(_ project: UUID?, own: Bool? = nil) -> AskStep {
        AskStep(id: UUID().uuidString, title: "", projectId: project, own: own)
    }

    private func conversation(_ turns: [AskTurn], project: UUID? = nil, task: UUID? = nil) -> AskConversation {
        AskConversation(projectId: project, demo: false, taskId: task, turns: turns)
    }

    func testTheSubjectIsTheProjectsItsAnswersRead() {
        let turns = [
            AskTurn(question: "", steps: [step(a), step(b)]),
            AskTurn(question: "", steps: [step(b), step(c), step(c)]),
        ]
        let all: Set = [a, b, c]
        XCTAssertEqual(conversation(turns).subject(existing: all), .projects([b, c]), "the two read most")
        XCTAssertEqual(conversation(turns).subject(existing: [a, c]), .projects([c, a]), "a project since deleted")
        XCTAssertEqual(conversation([AskTurn(question: "", steps: [step(a), step(b)])]).subject(existing: all),
                       .projects([a, b]), "a tie goes to the one read first")
    }

    func testTaskThenPhotoComeBeforeWhatWasRead() {
        let task = UUID()
        let read = AskTurn(question: "", steps: [step(a)])
        let photo = AskTurn(question: "", photoCount: 1)
        XCTAssertEqual(conversation([read, photo], task: task).subject(existing: [a]), .task(task))
        XCTAssertEqual(conversation([read, photo]).subject(existing: [a]), .photo(photo.id))
    }

    func testNothingReadFallsBackToItsProjectThenAChat() {
        let kept = AskTurn(question: "", steps: [step(a, own: true), step(nil)])
        XCTAssertEqual(conversation([kept], project: b).subject(existing: [a, b]), .projects([b]), "a task or note kept reads nothing")
        XCTAssertEqual(conversation([kept], project: c).subject(existing: [a, b]), .chat, "its project was deleted")
        XCTAssertEqual(conversation([AskTurn(question: "")]).subject(existing: [a]), .chat)
    }

    func testHomeSlotFollowsCardHeightAtRestAndHoldsOtherwise() {
        // Follows the card while resting on the home (including growing for attachments and shrinking back).
        let tall = AskHomeSlot.height(current: 52, cardHeight: 229, centered: true, focused: false, keyboardShown: false, dictating: false)
        XCTAssertEqual(tall, 229)

        // Holds its height when cleared in a conversation, while focused, under the keyboard, or while dictating.
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 52, centered: false, focused: false, keyboardShown: false, dictating: false), 229)
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 52, centered: true, focused: true, keyboardShown: false, dictating: false), 229)
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 52, centered: true, focused: false, keyboardShown: true, dictating: false), 229)
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 52, centered: true, focused: false, keyboardShown: false, dictating: true), 229)
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 0, centered: true, focused: false, keyboardShown: false, dictating: false), 229)

        // Re-syncs to the resting card height as soon as all resting conditions hold again.
        XCTAssertEqual(AskHomeSlot.height(current: tall, cardHeight: 52, centered: true, focused: false, keyboardShown: false, dictating: false), 52)
    }

    func testKeyboardDismissOnlyBeginsOnVerticalDownwardPan() {
        XCTAssertTrue(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: 0, y: 120)))
        XCTAssertTrue(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: 40, y: 120)))
        XCTAssertTrue(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: -40, y: 120)))
        XCTAssertFalse(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: 0, y: -120)), "upward scroll")
        XCTAssertFalse(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: 0, y: 0)))
        XCTAssertFalse(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: 200, y: 150)), "mostly horizontal")
        XCTAssertFalse(AskKeyboardDismiss.shouldBegin(velocity: CGPoint(x: -200, y: 150)), "mostly horizontal")
    }

    func testKeyboardDismissTriggersOnSteadyDragOrQuickFlick() {
        // Steady downward drag past the distance threshold.
        XCTAssertTrue(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 4, y: 18), velocity: CGPoint(x: 0, y: 60)))
        XCTAssertFalse(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 4, y: 17), velocity: CGPoint(x: 0, y: 60)))
        XCTAssertFalse(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 22, y: 20), velocity: CGPoint(x: 80, y: 60)), "diagonal sideways")

        // Quick short downward flick.
        XCTAssertTrue(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 2, y: 10), velocity: CGPoint(x: 0, y: 400)))
        XCTAssertFalse(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 2, y: 6), velocity: CGPoint(x: 0, y: 500)), "too short")
        XCTAssertFalse(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 2, y: 10), velocity: CGPoint(x: 350, y: 400)), "sideways flick")
        XCTAssertFalse(AskKeyboardDismiss.shouldDismiss(translation: CGPoint(x: 0, y: -30), velocity: CGPoint(x: 0, y: -400)), "upward")
    }

    func testAppOpenTrackerIgnoresTransientInactiveOverlays() {
        var tracker = AppOpenTracker()
        // Initial launch counts once even if SwiftUI reports `.inactive` first.
        XCTAssertFalse(tracker.record(.inactive))
        XCTAssertTrue(tracker.record(.active))
        XCTAssertFalse(tracker.record(.active))

        // StoreKit, Face ID, permission prompts and OAuth sheets bounce `.inactive -> .active`.
        XCTAssertFalse(tracker.record(.inactive))
        XCTAssertFalse(tracker.record(.active))

        // Only returning from `.background` arms the next `.active`.
        XCTAssertFalse(tracker.record(.inactive))
        XCTAssertFalse(tracker.record(.background))
        XCTAssertFalse(tracker.record(.inactive))
        XCTAssertTrue(tracker.record(.active))
        XCTAssertFalse(tracker.record(.inactive))
        XCTAssertFalse(tracker.record(.active))
    }
}
