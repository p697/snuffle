import XCTest
@testable import Snuffle

/// The cat's own little acts: each ends where it began, so nothing is left askew when the clock stops.
@MainActor
final class CatLifeTests: XCTestCase {
    private let acts: [CatLife.Act] = [.blink, .doubleBlink, .flick(-1), .flick(1), .glance(-1), .glance(1), .tilt, .perk, .notice, .poke, .purr, .wake, .react]

    func testEveryActEndsAtRest() {
        for act in acts {
            let end = CatLife.move(act, at: act.duration)
            XCTAssertEqual(end.lid, 0, accuracy: 0.001, "\(act)")
            XCTAssertEqual(end.leftEar, 0, accuracy: 0.001, "\(act)")
            XCTAssertEqual(end.rightEar, 0, accuracy: 0.001, "\(act)")
            XCTAssertEqual(end.tilt, 0, accuracy: 0.001, "\(act)")
            XCTAssertEqual(end.look?.x ?? 0, 0, accuracy: 0.001, "\(act)")
            XCTAssertFalse(end.happy, "\(act)")
        }
    }

    func testBlinksShutAndOpen() {
        XCTAssertEqual(CatLife.move(.blink, at: 0.07).lid, 1, accuracy: 0.001)
        XCTAssertEqual(CatLife.move(.doubleBlink, at: 0.31).lid, 1, accuracy: 0.001, "the second blink")
        XCTAssertEqual(CatLife.move(.doze, at: CatLife.Act.doze.duration).lid, 1, accuracy: 0.001)
        XCTAssertEqual(CatLife.move(.wake, at: CatLife.Act.wake.duration).lid, 0, accuracy: 0.001)
        XCTAssertEqual(CatLife.reaction(.calm, at: 0.5)?.lid ?? 0, 1, accuracy: 0.001, "a slow blink holds shut")
        XCTAssertEqual(CatLife.reaction(.calm, at: 1.1)?.lid ?? 1, 0, accuracy: 0.001)
        XCTAssertGreaterThan(CatLife.reaction(.concerned, at: 2)?.leftEar ?? 0, 0, "ears back while concerned")
        XCTAssertNil(CatLife.reaction(.glee, at: 0), "glee and cheer hop instead")
    }

    /// Its eyes follow the caret from the field's start toward itself as the line fills.
    func testTheCaretIsFollowed() {
        let empty = CatLife.caret(after: "")
        let some = CatLife.caret(after: "Why did revenue drop")
        let wrapped = CatLife.caret(after: "Why did revenue drop\nok")
        XCTAssertEqual(empty.x, -1)
        XCTAssertGreaterThan(some.x, empty.x)
        XCTAssertLessThan(wrapped.x, some.x, "a new line starts over")
        XCTAssertGreaterThan(empty.y, 0, "down at the field")
    }

    func testIdleActsAndGlancesStayInRange() {
        for roll in stride(from: 0.0, to: 1, by: 0.05) {
            XCTAssertNotEqual(CatLife.Act.idle(roll), .react)
        }
        for t in stride(from: 0.0, to: 6.4, by: 0.05) {
            let reading = CatLife.reading(at: t)
            XCTAssertLessThanOrEqual(abs(reading.x), 1)
            if let glance = CatLife.watching(at: t) { XCTAssertGreaterThan(glance.x, 0, "toward 问问, right of the button") }
        }
    }
}
