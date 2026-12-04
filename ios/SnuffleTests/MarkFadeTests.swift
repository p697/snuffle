import XCTest
@testable import Snuffle

/// A refresh's marks fade where they show once that place has been on screen long enough, not on one clock for all.
@MainActor
final class MarkFadeTests: XCTestCase {
    private let card = MarkSpot.project(UUID())
    private let lower = MarkSpot.project(UUID())

    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testNothingCountsWhileTheRefreshReveals() async {
        let fade = MarkFade(stay: .milliseconds(100))
        fade.spot(card, onScreen: true)
        await wait(250)
        XCTAssertFalse(fade.isFaded(card))
        fade.run()
        await wait(250)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testASpotNotScrolledToKeepsItsMarks() async {
        let fade = MarkFade(stay: .milliseconds(100))
        fade.spot(card, onScreen: true)
        fade.run()
        await wait(250)
        XCTAssertTrue(fade.isFaded(card))
        XCTAssertFalse(fade.isFaded(lower))
        fade.spot(lower, onScreen: true)
        await wait(250)
        XCTAssertTrue(fade.isFaded(lower))
    }

    func testOnlyTimeOnScreenCounts() async {
        let fade = MarkFade(stay: .milliseconds(300))
        fade.run()
        fade.spot(card, onScreen: true)
        await wait(150)
        fade.spot(card, onScreen: false)
        await wait(400)
        XCTAssertFalse(fade.isFaded(card), "paused off screen")
        fade.spot(card, onScreen: true)
        await wait(80)
        XCTAssertFalse(fade.isFaded(card), "the time seen before still needs topping up")
        await wait(250)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testASpotStaysOnScreenWhileAnyOfItsViewsDoes() async {
        let fade = MarkFade(stay: .milliseconds(150))
        fade.run()
        fade.spot(card, onScreen: true)
        fade.spot(card, onScreen: true)
        fade.spot(card, onScreen: false)
        await wait(350)
        XCTAssertTrue(fade.isFaded(card))
    }

    func testTheNextRefreshBringsMarksBackAndCountsAfresh() async {
        let fade = MarkFade(stay: .milliseconds(100))
        fade.spot(card, onScreen: true)
        fade.run()
        await wait(250)
        XCTAssertTrue(fade.isFaded(card))
        fade.reset()
        XCTAssertFalse(fade.isFaded(card))
        await wait(250)
        XCTAssertFalse(fade.isFaded(card), "waits for the new refresh's cards")
        fade.run()
        await wait(250)
        XCTAssertTrue(fade.isFaded(card), "still on screen, so it counts again")
    }
}
