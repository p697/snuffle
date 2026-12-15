import XCTest
@testable import Snuffle

/// A refresh's marks fade where they show, a short while after that place was seen, not on one clock for all.
@MainActor
final class MarkFadeTests: XCTestCase {
    private let card = MarkSpot.project(UUID())
    private let lower = MarkSpot.project(UUID())

    private func fade() -> MarkFade { MarkFade(glance: .milliseconds(100), stay: .milliseconds(150)) }

    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testNothingCountsWhileTheRefreshReveals() async {
        let fade = fade()
        fade.spot(card, onScreen: true)
        await wait(400)
        XCTAssertFalse(fade.isFaded(card))
        fade.run()
        await wait(400)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testASpotNotScrolledToKeepsItsMarks() async {
        let fade = fade()
        fade.spot(card, onScreen: true)
        fade.run()
        await wait(400)
        XCTAssertTrue(fade.isFaded(card))
        XCTAssertFalse(fade.isFaded(lower))
        fade.spot(lower, onScreen: true)
        await wait(400)
        XCTAssertTrue(fade.isFaded(lower))
    }

    func testFlickedPastIsNotSeen() async {
        let fade = fade()
        fade.run()
        fade.spot(card, onScreen: true)
        await wait(30)
        fade.spot(card, onScreen: false)
        await wait(400)
        XCTAssertFalse(fade.isFaded(card))
    }

    func testOnceSeenItFadesEvenScrolledAway() async {
        let fade = fade()
        fade.run()
        fade.spot(card, onScreen: true)
        await wait(160)
        fade.spot(card, onScreen: false)
        await wait(80)
        XCTAssertFalse(fade.isFaded(card), "stays its time after being seen")
        await wait(250)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testASpotStaysOnScreenWhileAnyOfItsViewsDoes() async {
        let fade = fade()
        fade.run()
        fade.spot(card, onScreen: true)
        fade.spot(card, onScreen: true)
        fade.spot(card, onScreen: false)
        await wait(400)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testTheNextRefreshBringsMarksBackAndCountsAfresh() async {
        let fade = fade()
        fade.spot(card, onScreen: true)
        fade.run()
        await wait(400)
        XCTAssertTrue(fade.isFaded(card))
        fade.reset()
        XCTAssertFalse(fade.isFaded(card))
        await wait(400)
        XCTAssertFalse(fade.isFaded(card), "waits for the new refresh's cards")
        fade.run()
        await wait(400)
        XCTAssertTrue(fade.isFaded(card), "still on screen, so it counts again")
    }

    func testResetNearFadeDeadlineNeverFadesNextRefresh() async {
        let fast = MarkFade(glance: .milliseconds(20), stay: .milliseconds(30))
        for _ in 0..<8 {
            fast.spot(card, onScreen: true)
            fast.run()
            await wait(48)
            fast.reset()
            await wait(80)
            XCTAssertFalse(fast.isFaded(card), "stale fade task from previous refresh must not fade the next refresh")
            fast.spot(card, onScreen: false)
        }
    }
}
