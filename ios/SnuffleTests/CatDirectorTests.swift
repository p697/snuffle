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

    func testSeats() {
        XCTAssertEqual(seat { _ in }, .home)
        XCTAssertEqual(seat { $0.askInFront = true; $0.consentShown = true }, .consent)
        XCTAssertEqual(seat { $0.consentShown = true }, .home, "the card is on a tab not in front")
        XCTAssertEqual(seat { $0.askInFront = true; $0.typingInAsk = true }, .composer)
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn }, .answer(turn))
        XCTAssertEqual(seat { $0.askInFront = true; $0.typingInAsk = true; $0.answering = turn }, .answer(turn), "typing while it answers")
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn; $0.answerInView = false }, .home, "scrolled away from the answer")
        XCTAssertEqual(seat { $0.answering = turn; $0.thinking = true }, .home, "answering out of sight: it thinks at home")
        XCTAssertEqual(seat { $0.askInFront = true; $0.answering = turn; $0.refreshing = true }, .home, "a refresh calls it home")
        XCTAssertEqual(seat { $0.landedShown = true }, .landed)
        XCTAssertEqual(seat { $0.landedShown = true; $0.refreshing = true }, .home)
        XCTAssertEqual(seat { $0.askInFront = true; $0.stayingWith = turn }, .answer(turn))
        XCTAssertEqual(seat { $0.stayingWith = turn }, .home)
    }

    /// Done while it sat beside the answer, it stays there until the person does something else.
    func testStaysWithTheAnswerItWatched() {
        let director = CatDirector()
        var inputs = CatInputs(askInFront: true, answering: turn, thinking: true, newest: turn)
        director.update(inputs)
        XCTAssertEqual(director.target, .answer(turn))

        inputs.answering = nil
        inputs.thinking = false
        director.update(inputs)
        XCTAssertEqual(director.target, .answer(turn))

        inputs.typingInAsk = true
        director.update(inputs)
        XCTAssertEqual(director.target, .composer)
        inputs.typingInAsk = false
        director.update(inputs)
        XCTAssertEqual(director.target, .home, "typing ends the stay")
    }

    func testLeavingAskOrAnotherConversationEndsTheStay() {
        let director = CatDirector()
        var inputs = CatInputs(askInFront: true, answering: turn, newest: turn)
        director.update(inputs)
        inputs.answering = nil
        director.update(inputs)
        XCTAssertEqual(director.target, .answer(turn))

        inputs.askInFront = false
        director.update(inputs)
        inputs.askInFront = true
        director.update(inputs)
        XCTAssertEqual(director.target, .home, "back on 问问 it does not return")

        director.stay(with: turn)
        director.update(inputs)
        XCTAssertEqual(director.target, .answer(turn), "opened from 「回答好了」")
        inputs.newest = other
        director.update(inputs)
        XCTAssertEqual(director.target, .home)
    }

    /// Opened at its bottom, the answer's line is far above: the cat stays home until it is scrolled to.
    func testStaysHomeWhileTheLineIsOutOfView() {
        let director = CatDirector()
        director.stay(with: turn)
        director.update(CatInputs(askInFront: true, newest: turn))
        XCTAssertEqual(director.target, .answer(turn))
        director.answerSeen(turn, false, first: true)
        XCTAssertEqual(director.target, .home)
        director.answerSeen(turn, true, first: true)
        XCTAssertEqual(director.target, .answer(turn))
        director.answerSeen(other, false, first: true)
        XCTAssertEqual(director.target, .answer(turn), "another answer's line")
    }

    /// Left with its line scrolled away, the conversation is still that way when 「回答好了」 opens it.
    func testALineLeftOutOfViewStaysOut() {
        let director = CatDirector()
        var inputs = CatInputs(askInFront: true, answering: turn, newest: turn)
        director.update(inputs)
        director.answerSeen(turn, false, first: true)
        XCTAssertEqual(director.target, .home)
        inputs.askInFront = false
        director.update(inputs)
        inputs.answering = nil
        inputs.landedShown = true
        director.update(inputs)
        XCTAssertEqual(director.target, .landed)

        director.stay(with: turn)
        inputs.askInFront = true
        inputs.landedShown = false
        director.update(inputs)
        XCTAssertEqual(director.target, .home)
        director.answerSeen(turn, true, first: true)
        XCTAssertEqual(director.target, .answer(turn), "scrolled up to it")
    }

    /// An answer that failed before it looked at anything has no line to sit beside.
    func testNoStayWithoutALine() {
        let director = CatDirector()
        var inputs = CatInputs(askInFront: true, answering: turn, newest: turn)
        director.update(inputs)
        inputs.answering = nil
        inputs.newest = nil
        director.update(inputs)
        XCTAssertEqual(director.target, .home)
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
}
