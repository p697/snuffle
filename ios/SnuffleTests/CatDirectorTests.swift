import XCTest
@testable import Snuffle

/// The one cat goes where the person is: the newest thing they started, then whatever is still going, else home.
@MainActor
final class CatDirectorTests: XCTestCase {
    private let turn = UUID()
    private let other = UUID()

    private func seat(_ change: (inout CatInputs) -> Void) -> CatSeat {
        var inputs = CatInputs()
        change(&inputs)
        return CatDirector.seat(for: inputs)
    }

    func testVoiceTakesTheComposerImmediatelyWithoutStageOrKeyboard() {
        for reduced in [false, true] {
            let director = CatDirector()
            director.reduceMotion = reduced
            var inputs = CatInputs(askInFront: true, dictatingInAsk: true, refreshing: true,
                                   answering: turn, thinking: true, landedShown: true)
            director.update(inputs)
            for typing in [false, true, false] {
                inputs.typingInAsk = typing
                director.update(inputs)
                director.answerSeen(turn, false, first: true)
                XCTAssertTrue(director.sitting(at: .composer))
                XCTAssertFalse(director.sitting(at: .home))
                XCTAssertFalse(director.faded)
                XCTAssertNil(director.ducked)
            }
            inputs.dictatingInAsk = false
            director.update(inputs)
            XCTAssertEqual(director.target, .home, "refresh resumes after dictation")
        }
    }

    func testVoicePreemptsFlightAndIgnoresObsoleteLandingAndAnswer() async throws {
        let director = CatDirector()
        director.onStage = [.home, .answer(turn), .composer]
        var inputs = CatInputs(askInFront: true, answering: turn, thinking: true)
        director.update(inputs)
        for _ in 0..<100 where director.flight == nil { try await Task.sleep(for: .milliseconds(10)) }
        let old = try XCTUnwrap(director.flight)
        inputs.dictatingInAsk = true
        director.update(inputs)
        director.landed(old.id, direction: 1)
        director.answered(.cheer)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertNil(director.flight)
        XCTAssertNil(director.reaction)
        XCTAssertTrue(director.sitting(at: .composer))
    }

    func testVoicePreemptsKeyboardSwapWithTheSameTarget() async throws {
        let director = CatDirector()
        director.update(CatInputs(askInFront: true, typingInAsk: true))
        XCTAssertEqual(director.target, .composer)
        director.update(CatInputs(askInFront: true, dictatingInAsk: true))
        XCTAssertTrue(director.sitting(at: .composer))
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertFalse(director.faded)
        XCTAssertNil(director.ducked)
        XCTAssertTrue(director.sitting(at: .composer))
        director.update(CatInputs(askInFront: true, typingInAsk: true))
        XCTAssertTrue(director.sitting(at: .composer), "stopping to edit keeps the same seat")
    }

    func testSeats() {
        XCTAssertEqual(seat { _ in }, .home)
        XCTAssertEqual(seat { $0.askInFront = true; $0.typingInAsk = true }, .composer)
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn }, .answer(turn))
        XCTAssertEqual(seat { $0.askInFront = true; $0.typingInAsk = true; $0.answering = turn }, .answer(turn), "typing while it answers")
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn; $0.answerInView = false }, .home, "scrolled away from the answer")
        XCTAssertEqual(seat { $0.answering = turn; $0.thinking = true }, .home, "answering out of sight: it thinks at home")
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn; $0.refreshing = true }, .home, "a refresh calls it home")
        XCTAssertEqual(seat { $0.landedShown = true }, .landed)
        XCTAssertEqual(seat { $0.landedShown = true; $0.refreshing = true }, .home)
        XCTAssertEqual(seat { $0.askInFront = true; $0.askHome = true }, .composer, "问问's home: it sits on the input")
        XCTAssertEqual(seat { $0.askInFront = true; $0.askHome = true; $0.answering = turn }, .composer,
                       "an answer running elsewhere is not on the home")
        XCTAssertEqual(seat { $0.askInFront = true; $0.askHome = true; $0.refreshing = true }, .home, "a refresh calls it home")
    }

    func testFinishedAnswerStaysAtHomeAsItsLineScrolls() {
        let director = CatDirector()
        director.update(CatInputs(askInFront: true, answering: turn))
        XCTAssertEqual(director.target, .answer(turn))

        director.update(CatInputs(askInFront: true))
        XCTAssertEqual(director.target, .home)
        for visible in [false, true] {
            director.answerSeen(turn, visible, first: true)
            XCTAssertEqual(director.target, .home)
        }

        director.update(CatInputs(askInFront: true, answering: other))
        director.answerSeen(turn, false, first: true)
        XCTAssertEqual(director.target, .answer(other))
    }

    /// A question just asked is laid out below the screen and scrolled up to: the cat goes straight to its line, not
    /// home first. Left out of view, its line counts as gone like any other.
    func testANewQuestionsLineIsOnItsWay() async throws {
        let director = CatDirector()
        director.onStage = [.home, .composer, .answer(turn)]
        director.update(CatInputs(askInFront: true, typingInAsk: true))
        director.update(CatInputs(askInFront: true, answering: turn))
        director.answerSeen(turn, false, first: true)
        XCTAssertEqual(director.target, .answer(turn), "below the screen as it is sent")
        director.answerSeen(turn, true)
        try await Task.sleep(for: .seconds(1.1))
        XCTAssertEqual(director.target, .answer(turn), "scrolled up to it")
        director.answerSeen(turn, false)
        try await Task.sleep(for: .seconds(1.1))
        XCTAssertEqual(director.target, .home, "scrolled away")
    }

    /// An answer completed away from 问问 still gets the banner. Opening it returns the cat home.
    func testOpeningTheFinishedAnswerFromTheBannerReturnsHome() async throws {
        let director = CatDirector()
        var inputs = CatInputs(askInFront: true, answering: turn)
        director.update(inputs)
        director.answerSeen(turn, false, first: true)
        try await Task.sleep(for: .seconds(1.1))
        XCTAssertEqual(director.target, .home)
        inputs.askInFront = false
        director.update(inputs)
        inputs.answering = nil
        inputs.landedShown = true
        director.update(inputs)
        XCTAssertEqual(director.target, .landed)

        inputs.askInFront = true
        inputs.landedShown = false
        director.update(inputs)
        XCTAssertEqual(director.target, .home)
        director.answerSeen(turn, true, first: true)
        XCTAssertEqual(director.target, .home, "scrolling back to the finished answer")
    }

    private func sendFromComposer(keyboard: Bool, reduceMotion: Bool = false) -> CatDirector {
        let director = CatDirector()
        director.onStage = [.home, .composer, .answer(turn)]
        director.keyboardPresented = keyboard
        director.reduceMotion = reduceMotion
        director.update(CatInputs(askInFront: true, dictatingInAsk: true))
        director.update(CatInputs(askInFront: true, answering: turn))
        return director
    }

    func testComposerDepartureWaitsForKeyboardAndCurrentTurnInEitherOrder() async throws {
        for keyboardFirst in [false, true] {
            let director = sendFromComposer(keyboard: true)
            if keyboardFirst {
                director.keyboardPresented = false
                director.answerPinned(other, true)
            } else {
                director.answerPinned(turn, true)
                director.answerPinned(other, false)
            }
            try await Task.sleep(for: .milliseconds(70))
            XCTAssertTrue(director.sitting(at: .composer))
            director.keyboardPresented = false
            director.answerPinned(turn, true)
            for _ in 0..<15 where director.flight == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(director.flight?.to, .answer(turn))
        }
    }

    func testComposerDepartureNeedsNoDelayForAPinnedTurnWithoutKeyboard() async throws {
        let director = sendFromComposer(keyboard: false)
        director.answerPinned(turn, true)
        for _ in 0..<15 where director.flight == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(director.flight?.from, .composer)
    }

    func testReduceMotionKeepsItsImmediateFade() async throws {
        let director = sendFromComposer(keyboard: true, reduceMotion: true)
        for _ in 0..<20 where !director.faded { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(director.faded)
        XCTAssertNil(director.flight)
    }

    func testUnpinnedAnswerFadesAndLeavingCancelsPendingDeparture() async throws {
        let interrupted = sendFromComposer(keyboard: true)
        interrupted.update(CatInputs())
        interrupted.keyboardPresented = false
        interrupted.answerPinned(turn, true)

        let waiting = sendFromComposer(keyboard: false)
        for _ in 0..<60 where !waiting.sitting(at: .answer(turn)) {
            XCTAssertNil(waiting.flight)
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(waiting.sitting(at: .answer(turn)))
        XCTAssertTrue(interrupted.sitting(at: .home))
        XCTAssertNil(interrupted.flight)
    }

    /// The keys rise over the button and fall back over it: the cat changes between the button and the input by
    /// ducking behind one and coming up behind the other, never in the air where the keys would cover it.
    func testButtonAndInputSwapWithoutALeap() async throws {
        let director = CatDirector()
        director.onStage = [.home, .composer]
        func settle(at seat: CatSeat) async throws {
            for _ in 0..<40 {
                XCTAssertNil(director.flight)
                if director.seat == seat, director.ducked == nil { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("not settled at \(seat)")
        }
        director.update(CatInputs(askInFront: true, typingInAsk: true))
        try await settle(at: .composer)
        director.update(CatInputs(askInFront: true))
        try await settle(at: .home)
    }

    /// It takes an answer in where it sits, once settled; the face goes with that seat only.
    func testItReactsWhereItSits() async throws {
        let director = CatDirector()
        director.answered(nil)
        XCTAssertNil(director.reaction, "not before it settles")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(director.reaction, .concerned, "a failed question")
        XCTAssertEqual(director.face(CatState(out: true), at: .home).reaction, .concerned)
        XCTAssertNil(director.face(CatState(out: true), at: .composer).reaction)
        XCTAssertTrue(director.homeState(CatState()).out, "it comes up to show it")
        XCTAssertNil(director.homeState(CatState(out: true, sniffing: true)).reaction, "a refresh has the cat")
    }

    /// Jumping to 「回答好了」, it reacts once the bar has caught it, not in the air.
    func testItReactsAfterJumpingToTheBar() async throws {
        let director = CatDirector()
        director.onStage = [.home, .landed]
        director.update(CatInputs(landedShown: true))
        director.answered(.glad)
        try await Task.sleep(for: .milliseconds(500))
        let flight = try XCTUnwrap(director.flight)
        XCTAssertNil(director.reaction, "not in the air")
        director.landed(flight.id, direction: 0)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(director.reaction, .glee)
        XCTAssertEqual(director.face(CatState(out: true), at: .landed).reaction, .glee)
    }

    /// A reaction waits while the running answer is off screen.
    func testItReactsWhereItCanBeSeen() async throws {
        let director = try await besideTheAnswer()
        director.answerSeen(turn, false)
        director.answered(.glad)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(director.reaction, "not beside a line that has gone")
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(director.seat, .home)
        XCTAssertEqual(director.reaction, .glee)
    }

    /// A reaction begun beside the line just before it scrolled away goes with the cat.
    func testAReactionGoesWithTheCat() async throws {
        let director = try await besideTheAnswer()
        director.answered(.concerned)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(director.face(CatState(out: true), at: .answer(turn)).reaction, .concerned)
        director.answerSeen(turn, false)
        XCTAssertNil(director.reaction)
        try await Task.sleep(for: .milliseconds(1800))
        XCTAssertEqual(director.seat, .home)
        XCTAssertEqual(director.reaction, .concerned)
    }

    /// Seat the cat beside a running answer without waiting for the stage to land a jump.
    private func besideTheAnswer() async throws -> CatDirector {
        let director = CatDirector()
        director.onStage = [.home, .answer(turn)]
        director.reduceMotion = true
        director.update(CatInputs(askInFront: true, answering: turn))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(director.seat, .answer(turn))
        return director
    }

    func testFinishedAnswerReactsOnTheButton() async throws {
        let director = try await besideTheAnswer()
        director.update(CatInputs(askInFront: true))
        director.answered(.glad)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(director.sitting(at: .home))
        XCTAssertEqual(director.face(CatState(out: true), at: .home).reaction, .glee)
    }

    /// Untouched for a while it dozes off; any touch, or anything the app does, wakes it.
    func testItDozesAndWakes() async throws {
        let director = CatDirector()
        director.dozeAfter = 0.1
        director.touched()
        XCTAssertFalse(director.dozing)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(director.dozing)
        director.touched()
        XCTAssertFalse(director.dozing)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(director.dozing)
        director.update(CatInputs(refreshing: true))
        XCTAssertFalse(director.dozing)
        director.sceneActive(false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(director.dozing, "nothing counts in the background")
    }

    /// Only one seat draws the cat at a time, and none at home while the paywall plays it.
    func testOneSeatDraws() {
        let director = CatDirector()
        XCTAssertTrue(director.sitting(at: .home))
        XCTAssertFalse(director.sitting(at: .composer))
        director.panelOpened()
        XCTAssertFalse(director.sitting(at: .home))
        director.panelClosed()
        XCTAssertTrue(director.sitting(at: .home))
    }

    /// An answer's status line opens room as the cat launches toward it and releases room as soon as it launches away,
    /// while keeping its stage perch active throughout flight (including a mid-air turnaround).
    func testAnswerRoomTracksFlightTakeoffAndTurnaround() async throws {
        let answerSeat = CatSeat.answer(turn)
        let director = sendFromComposer(keyboard: true)
        XCTAssertTrue(director.expected(at: answerSeat), "perch stays reported while waiting to jump")
        XCTAssertFalse(director.holdsRoom(at: answerSeat), "no blank gap before the cat starts jumping")
        XCTAssertFalse(director.launching(from: answerSeat))

        director.keyboardPresented = false
        director.answerPinned(turn, true)
        for _ in 0..<20 where director.flight == nil { try await Task.sleep(for: .milliseconds(10)) }
        let inbound = try XCTUnwrap(director.flight)
        XCTAssertEqual(inbound.to, answerSeat)
        XCTAssertTrue(director.holdsRoom(at: answerSeat), "row opens as the cat arcs in")
        XCTAssertFalse(director.launching(from: answerSeat))

        director.landed(inbound.id, direction: 0)
        XCTAssertTrue(director.holdsRoom(at: answerSeat))
        XCTAssertFalse(director.launching(from: answerSeat))

        director.update(CatInputs(askInFront: true))
        for _ in 0..<20 where director.flight == nil { try await Task.sleep(for: .milliseconds(10)) }
        let outbound = try XCTUnwrap(director.flight)
        XCTAssertEqual(outbound.from, answerSeat)
        XCTAssertEqual(outbound.to, .home)
        XCTAssertTrue(director.expected(at: answerSeat), "perch stays valid while in flight")
        XCTAssertFalse(director.holdsRoom(at: answerSeat), "row begins closing once the cat launches away")
        XCTAssertTrue(director.launching(from: answerSeat), "row waits out the takeoff crouch before sliding")

        // Turning around in the air reopens room for the cat before it lands back on the answer.
        director.update(CatInputs(askInFront: true, answering: turn))
        XCTAssertTrue(director.holdsRoom(at: answerSeat))
        XCTAssertFalse(director.launching(from: answerSeat))
    }

    /// With Reduce Motion (fade across), room stays open while fading out and closes once the seat moves.
    func testAnswerRoomTracksFadeAcross() async throws {
        let answerSeat = CatSeat.answer(turn)
        let director = try await besideTheAnswer()
        XCTAssertTrue(director.holdsRoom(at: answerSeat))
        XCTAssertFalse(director.launching(from: answerSeat))

        director.update(CatInputs(askInFront: true))
        for _ in 0..<20 where !director.faded { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(director.holdsRoom(at: answerSeat), "room holds while the cat fades out")
        XCTAssertFalse(director.launching(from: answerSeat))

        for _ in 0..<40 where director.seat != .home { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(director.holdsRoom(at: answerSeat), "room closes once faded away")
    }

    /// The arc starts and ends on the perches and rises above both.
    func testJumpArc() {
        let start = CatPerch(chin: CGPoint(x: 200, y: 700), width: 72)
        let end = CatPerch(chin: CGPoint(x: 60, y: 300), width: 26)
        let jump = CatJump(start: start, end: end)
        XCTAssertEqual(jump.frame(at: 0, to: end).chin, start.chin)
        let landed = jump.frame(at: jump.total, to: end)
        XCTAssertEqual(landed.chin.x, end.chin.x, accuracy: 0.001)
        XCTAssertEqual(landed.chin.y, end.chin.y, accuracy: 0.001)
        XCTAssertEqual(landed.width, end.width, accuracy: 0.001)
        let top = stride(from: 0, through: jump.total, by: 0.01).map { jump.frame(at: $0, to: end).chin.y }.min()!
        XCTAssertLessThan(top, end.chin.y)
        XCTAssertLessThanOrEqual(jump.duration, 0.78)
    }

    func testHomeStatePeeksUpForActiveNudge() {
        let director = CatDirector()
        XCTAssertFalse(director.homeState(CatState()).out)

        director.nudgeMood = .curious
        let curious = director.homeState(CatState())
        XCTAssertTrue(curious.out)
        XCTAssertNotNil(curious.gaze)
        XCTAssertFalse(curious.watching)
        XCTAssertTrue(curious.listening)

        director.nudgeMood = .concerned
        let concerned = director.homeState(CatState())
        XCTAssertTrue(concerned.out)
        XCTAssertNotNil(concerned.gaze)
        XCTAssertFalse(concerned.watching)
        XCTAssertFalse(concerned.listening)
        XCTAssertFalse(concerned.sleepy)

        director.nudgeMood = .warm
        let warm = director.homeState(CatState())
        XCTAssertTrue(warm.out)
        XCTAssertTrue(warm.sleepy)
        XCTAssertNotNil(warm.gaze)

        director.nudgeMood = nil
        XCTAssertFalse(director.homeState(CatState()).out)

        director.acknowledgeWarmly()
        XCTAssertEqual(director.reaction, .calm)
    }
}
