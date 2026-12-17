import XCTest
@testable import Snuffle

final class AskCatActTests: XCTestCase {
    func testSeedPicksOneActAndTheEncoreIsAnother() {
        let acts = (UInt8.min...UInt8.max).map(AskCatAct.opening(seed:))
        XCTAssertEqual(Set(acts), Set(AskCatAct.allCases))
        XCTAssertGreaterThan(acts.filter { $0 == .fish }.count, 128)
        for act in AskCatAct.allCases { XCTAssertNotEqual(act.encore, act) }
    }

    func testFishingByBeatsStaysOnStage() {
        for hooked in 0...3 {
            for swimming in 0...2 {
                for reel in [nil] + stride(from: 0.3, through: 2.4, by: 0.05).map(Optional.some) {
                    // The line is empty once its catch has left the water.
                    let line = (reel ?? 0) < AskCatAct.landing ? hooked : 0
                    let frame = AskCatAct.fishing(reel: reel, idle: (reel ?? 0) * 3, hooked: line, swimming: swimming)
                    XCTAssertEqual(frame.tiles.count, line + swimming)
                    XCTAssertNotNil(frame.hook)
                    XCTAssertNotNil(frame.rodTip)
                    for tile in frame.tiles {
                        XCTAssertGreaterThanOrEqual(tile.center.x - tile.size / 2, 0)
                        XCTAssertLessThanOrEqual(tile.center.x + tile.size / 2, 196)
                        XCTAssertTrue((0...136).contains(tile.center.y))
                    }
                }
            }
        }
        // Up and out of the water by the landing, back in it while waiting.
        XCTAssertLessThan(AskCatAct.fishing(reel: AskCatAct.landing - 0.05, idle: 0, hooked: 1, swimming: 0).tiles[0].center.y, 65)
        XCTAssertGreaterThan(AskCatAct.fishing(reel: nil, idle: 1, hooked: 1, swimming: 0).tiles[0].center.y, 100)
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
