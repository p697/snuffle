import XCTest
@testable import Snuffle

/// The cat's own little acts: each ends where it began, so nothing is left askew when the clock stops.
@MainActor
final class CatLifeTests: XCTestCase {
    private let acts: [CatLife.Act] = [.blink, .doubleBlink, .flick(-1), .flick(1), .glance(-1), .glance(1), .tilt, .perk, .notice, .nod, .flinch, .poke, .purr, .wake, .react]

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

    /// A yawn lifts the head far enough to show its whole mouth over the edge it rests on, and ends at rest.
    func testAYawnShowsOverTheEdgeAndEndsAtRest() {
        let widest = CatLife.yawn(0.7)
        XCTAssertEqual(widest.mouth, 1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(CatGeometry.mouth(open: 1).maxY - widest.lift, CatGeometry.Rim.out, "the open mouth clears the rim")
        let end = CatLife.yawn(CatLife.yawnLength)
        XCTAssertEqual(end.mouth, 0, accuracy: 0.001)
        XCTAssertEqual(end.lift, 0, accuracy: 0.001)
        XCTAssertEqual(end.lid, 0, accuracy: 0.001)
        XCTAssertEqual(end.leftEar, 0, accuracy: 0.001)
    }

    /// Meeting a product: it looks up at the card, then blinks slowly, and never hops.
    func testMeetingLooksUpAndBlinksSlowly() {
        XCTAssertLessThan(CatLife.reaction(.meet, at: 0.4)?.look?.y ?? 0, 0, "up at the cards")
        XCTAssertEqual(CatLife.reaction(.meet, at: 0.4)?.lid ?? 1, 0, accuracy: 0.001, "eyes open as it looks")
        XCTAssertEqual(CatLife.reaction(.meet, at: 0.95)?.lid ?? 0, 1, accuracy: 0.001, "then the slow blink")
        XCTAssertEqual(CatLife.reaction(.meet, at: 1.6)?.lid ?? 1, 0, accuracy: 0.001)
        XCTAssertLessThan(CatLife.reaction(.flat, at: 1)?.look?.y ?? 0, 0, "a failure: it looks up at the card")
    }

    /// A refresh ends on its biggest news: a sale over meeting a product, meeting over numbers going up.
    func testTheRefreshEndsOnItsBiggestNews() {
        func finale(sale: Bool = false, met: Bool = false, up: Bool = false, failed: Bool = false, quiet: Bool = false, night: Bool = false) -> CatState.Reaction {
            AppModel.finale(sale: sale, met: met, wentUp: up, failed: failed, nothingNew: quiet, night: night)
        }
        XCTAssertEqual(finale(sale: true, met: true, up: true), .cheer)
        XCTAssertEqual(finale(met: true, up: true), .meet, "a first read is never celebrated")
        XCTAssertEqual(finale(up: true, failed: true), .glee)
        XCTAssertEqual(finale(failed: true, quiet: true), .flat)
        XCTAssertEqual(finale(quiet: true), .look)
        XCTAssertEqual(finale(quiet: true, night: true), .yawn)
        XCTAssertEqual(finale(sale: true, night: true), .cheer, "a sale still gets its hops at night")
        XCTAssertEqual(finale(), .blink)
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

    func testRummagingScansDivesAndAlternatesDualBoxes() {
        var dipped = false
        for t in stride(from: 0.0, to: 4.5, by: 0.05) {
            let single = CatLife.rummaging(at: t, dual: false)
            XCTAssertLessThanOrEqual(abs(single.look?.x ?? 0), 1.001)
            XCTAssertGreaterThan(single.look?.y ?? 0, 0, "looks down into the box")
            if single.lift < -15 { dipped = true }
        }
        XCTAssertTrue(dipped, "periodically dips deeper behind the box rim")

        var lookedLeft = false, lookedRight = false
        for t in stride(from: 0.0, to: 3.0, by: 0.05) {
            let dual = CatLife.rummaging(at: t, dual: true)
            let x = dual.look?.x ?? 0
            XCTAssertLessThanOrEqual(abs(x), 1.001)
            if x < -0.6 {
                lookedLeft = true
                XCTAssertLessThan(dual.leftEar, 0, "left ear perks toward the left box")
            }
            if x > 0.6 {
                lookedRight = true
                XCTAssertLessThan(dual.rightEar, 0, "right ear perks toward the right box")
            }
        }
        XCTAssertTrue(lookedLeft && lookedRight, "dual workbench scans both boxes")
    }
}
