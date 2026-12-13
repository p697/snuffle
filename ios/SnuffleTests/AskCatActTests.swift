import XCTest
@testable import Snuffle

final class AskCatActTests: XCTestCase {
    func testSeedIsStableAndTheEncoreIsDifferent() {
        for count in 1...3 {
            let opening = UInt8.min...UInt8.max
            let acts = opening.map { AskCatAct.pick(seed: $0, count: count, elapsed: 0) }
            XCTAssertEqual(Set(acts), Set(AskCatAct.allCases))
            XCTAssertGreaterThan(acts.filter { $0 == (count == 1 ? .fish : .juggle) }.count, 128)
            for seed in opening {
                let act = acts[Int(seed)]
                XCTAssertEqual(act, AskCatAct.pick(seed: seed, count: count, elapsed: 7.19))
                XCTAssertNotEqual(act, AskCatAct.pick(seed: seed, count: count, elapsed: AskCatAct.intermission))
            }
        }
    }

    func testStageBoundsAndTileIdentityAcrossEveryBeat() {
        for act in AskCatAct.allCases {
            for count in 1...3 {
                for tick in 0...216 {
                    let frame = act.frame(at: Double(tick) / 30, count: count)
                    XCTAssertEqual(frame.tiles.count, count)
                    XCTAssertEqual(frame.paws.count, 2)
                    XCTAssertTrue(frame.tiles.indices.contains(frame.catchIndex))
                    XCTAssertTrue((32...164).contains(frame.head.x) && (35...116).contains(frame.head.y))
                    for prop in frame.paws + frame.tiles {
                        XCTAssertTrue((0...196).contains(prop.center.x))
                        XCTAssertTrue((0...136).contains(prop.center.y))
                        XCTAssertTrue(prop.angle.isFinite)
                    }
                    for tile in frame.tiles {
                        XCTAssertGreaterThanOrEqual(tile.center.x, tile.size / 2)
                        XCTAssertLessThanOrEqual(tile.center.x + tile.size / 2, 196)
                        XCTAssertGreaterThanOrEqual(tile.center.y, tile.size / 2)
                        if act != .fish { XCTAssertLessThanOrEqual(tile.center.y + tile.size / 2, 136) }
                    }
                }
            }
        }
    }

    func testJugglingPawsCatchEveryLanding() {
        for count in 1...3 {
            for tick in 0..<216 {
                let frame = AskCatAct.juggle.frame(at: Double(tick) / 30, count: count)
                for tile in frame.tiles where tile.center.y >= 86 {
                    let paw = frame.paws[tile.center.x < 98 ? 0 : 1]
                    XCTAssertEqual(tile.center.x, paw.center.x, accuracy: 1)
                    XCTAssertEqual(tile.center.y + tile.size / 2, paw.center.y, accuracy: 2)
                }
            }
        }
    }

    func testHookCyclesThroughOnlyTheRunningTools() {
        for count in 1...3 {
            for i in 0..<3 {
                let frame = AskCatAct.fish.frame(at: Double(i) * 2.4 + 1.3, count: count)
                XCTAssertEqual(frame.catchIndex, i % count)
                XCTAssertLessThan(frame.tiles[frame.catchIndex].center.y, 65)
                XCTAssertNotNil(frame.rodTip)
            }
        }
    }
}
