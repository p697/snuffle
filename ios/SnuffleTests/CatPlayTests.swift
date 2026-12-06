import SnuffleKit
import XCTest
@testable import Snuffle

/// Holding the refresh button plays with the cat; a tap still refreshes.
@MainActor
final class CatPlayTests: XCTestCase {
    private let button = CGRect(x: 150, y: 700, width: 92, height: 92)
    private var middle: CGPoint { CGPoint(x: button.midX, y: button.midY) }

    private func play() -> (CatPlay, CatDirector) {
        let play = CatPlay()
        let director = CatDirector()
        play.bind(model: AppModel(credentials: MemoryCredentialStore(), pro: ProStore()), director: director)
        play.button = button
        return (play, director)
    }

    private func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Waits for `condition`, polling, so a busy simulator does not fail a timed step.
    private func until(_ timeout: Double = 5, _ condition: () -> Bool) async {
        let end = Date.now.addingTimeInterval(timeout)
        while !condition(), Date.now < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testATapStillRefreshes() async {
        let (play, _) = play()
        play.touch(middle, free: true)
        await wait(0.2)
        play.released()
        XCTAssertTrue(play.takeTap())
        XCTAssertEqual(play.phase, .idle)
        XCTAssertNil(play.cat)
    }

    func testAHoldPastThePeekDoesNotRefresh() async {
        let (play, _) = play()
        play.touch(middle, free: true)
        await until { play.phase == .peek }
        XCTAssertEqual(play.phase, .peek)
        XCTAssertEqual(play.cat?.peeking, true)
        play.released()
        XCTAssertFalse(play.takeTap())
        XCTAssertEqual(play.phase, .after)
        XCTAssertEqual(play.cat?.reaction, .puzzled)
        // The next tap refreshes again.
        play.touch(middle, free: true)
        play.released()
        XCTAssertTrue(play.takeTap())
    }

    func testPettingFillsTheHeartAndLettingGoDrainsIt() async {
        let (play, _) = play()
        play.touch(middle, free: true)
        await until { play.phase == .pet }
        XCTAssertEqual(play.phase, .pet)
        XCTAssertEqual(play.cat?.petted, true)
        XCTAssertEqual(play.heart, 1)
        play.released()
        XCTAssertEqual(play.cat?.reaction, .calm)
        await until { play.heart == nil }
        XCTAssertNil(play.heart)
    }

    func testABusyCatOrASlideOffLeavesThePressAlone() async {
        let (play, _) = play()
        play.touch(middle, free: false)
        await wait(CatPlay.peekAt + 0.15)
        XCTAssertEqual(play.phase, .idle)
        play.released()
        XCTAssertTrue(play.takeTap())

        play.touch(middle, free: true)
        play.touch(CGPoint(x: middle.x, y: middle.y - 120), free: true)
        await wait(CatPlay.peekAt + 0.15)
        XCTAssertEqual(play.phase, .idle)
        play.released()
        XCTAssertTrue(play.takeTap())
    }

    func testTheDotIsChasedAndTheCatComesHome() async {
        let (play, director) = play()
        play.touch(middle, free: true)
        await until { play.phase == .peek }
        let finger = CGPoint(x: 80, y: 400)
        play.touch(finger, free: true)
        XCTAssertEqual(play.phase, .chase)
        XCTAssertEqual(play.dot, CGPoint(x: finger.x, y: finger.y - CatPlay.dotLift))
        XCTAssertFalse(director.playing)
        // Still for a moment: it pounces.
        await until { director.playing }
        XCTAssertFalse(director.sitting(at: .home))
        XCTAssertNotNil(play.chaser)
        await until { play.chaser?.move == .sit }
        XCTAssertEqual(play.chaser?.move, .sit)
        play.released()
        XCTAssertFalse(play.takeTap())
        XCTAssertNil(play.dot)
        XCTAssertEqual(play.chaser?.state.reaction, .look)
        await until { play.chaser == nil }
        XCTAssertNil(play.chaser)
        XCTAssertFalse(director.playing)
        XCTAssertTrue(director.sitting(at: .home))
        XCTAssertEqual(play.phase, .idle)
    }

    func testOnlyTheHoldsOwnLiftIsSwallowed() async {
        let (play, _) = play()
        play.touch(middle, free: true)
        await until { play.phase == .peek }
        play.touch(CGPoint(x: 80, y: 400), free: true)
        play.released()
        // A quick tap's action can come before its drag begins: the last hold no longer counts.
        await wait(0.4)
        XCTAssertTrue(play.takeTap())
    }

    func testAbortPutsTheCatBackAtOnce() async {
        let (play, director) = play()
        play.touch(middle, free: true)
        await until { play.phase == .peek }
        play.touch(CGPoint(x: 80, y: 400), free: true)
        await until { director.playing }
        XCTAssertTrue(director.playing)
        play.abort()
        XCTAssertNil(play.chaser)
        XCTAssertNil(play.dot)
        XCTAssertFalse(director.playing)
        XCTAssertEqual(play.phase, .idle)
    }

    func testPawsKneadInTurn() {
        let step = CatPaws.kneadStep
        let first = CatPaws.press(at: step * 0.5)
        XCTAssertEqual(first.left, 1, accuracy: 0.001)
        XCTAssertEqual(first.right, 0)
        let second = CatPaws.press(at: step * 1.5)
        XCTAssertEqual(second.left, 0)
        XCTAssertEqual(second.right, 1, accuracy: 0.001)
    }

    func testItSitsWithItsPawsOnTheDot() {
        let dot = CGPoint(x: 120, y: 300)
        let paws = CatPlay.pawsCenter(of: CatPlay.perch(on: dot))
        XCTAssertEqual(paws.x, dot.x, accuracy: 0.001)
        XCTAssertEqual(paws.y, dot.y, accuracy: 0.001)
    }

    func testEachGiftOpensWhereItsNewsIs() {
        XCTAssertEqual(CatPlayLayer.tab(for: .milestone(1_000)), .today)
        XCTAssertEqual(CatPlayLayer.tab(for: .ahead(3)), .today)
        XCTAssertEqual(CatPlayLayer.tab(for: .orders(2, 10)), .money)
        XCTAssertEqual(CatPlayLayer.tab(for: .review("Nice")), .store)
    }
}
