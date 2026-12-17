import XCTest
@testable import Snuffle

/// The turn's show plays one act while the agent thinks and looks things up in turns, and lands every lookup.
final class AskCatShowTests: XCTestCase {
    /// Lookups as they start and come back, and when the words start: the three timelines of the design board.
    private struct Trace {
        var tools: [(id: String, start: Double, end: Double)]
        var words: Double
    }

    private let traces: [String: Trace] = [
        "multi": Trace(tools: [("1", 2.2, 3.5), ("2", 5.3, 7.5), ("3", 5.3, 7.5), ("4", 9.0, 9.9), ("5", 12.4, 13.6)], words: 15.8),
        "short": Trace(tools: [("1", 1.6, 2.4)], words: 3.8),
        "long": Trace(tools: [("1", 2.0, 3.1), ("2", 5.0, 6.4), ("3", 8.2, 9.0), ("4", 11.0, 12.1), ("5", 14.3, 15.0),
                              ("6", 17.5, 19.6), ("7", 17.5, 19.6), ("8", 22.4, 23.0), ("9", 26.0, 27.3), ("10", 29.0, 29.8)],
                      words: 31.6)
    ]

    /// Plays `trace` as the status line would see it, the show starting at the first lookup.
    private func play(_ trace: Trace, seed: UInt8, each: (Double, AskCatShow) -> Void) {
        let origin = trace.tools[0].start
        var show = AskCatShow(seed: seed, start: Date(timeIntervalSinceReferenceDate: origin))
        var t = origin
        while t < trace.words {
            let tiles = trace.tools.filter { $0.start <= t }.map { (id: $0.id, done: $0.end <= t) }
            show.record(tiles, at: t - origin)
            each(t - origin, show)
            t += 1.0 / 30
        }
    }

    func testOneActUntilTheWordsAndEveryLookupLands() throws {
        for seed: UInt8 in [0, 160, 210, 240] {
            for (name, trace) in traces {
                var acts: [AskCatAct] = []
                var landed: Set<String> = []
                play(trace, seed: seed) { t, show in
                    let scene = show.scene(at: t)
                    if acts.last != scene.act { acts.append(scene.act) }
                    XCTAssertTrue(landed.isSubset(of: scene.landed), "\(name): nothing leaves the stamps")
                    landed = scene.landed
                    XCTAssertFalse(scene.props.isEmpty && scene.act != .fish, "\(name): an act never stands empty-handed")
                    XCTAssertLessThanOrEqual(scene.hooked, min(3, scene.props.count))
                    if scene.act == .fish {
                        XCTAssertTrue(Set(scene.props).isDisjoint(with: scene.landed), "\(name): a landed fish left the water")
                    }
                }
                let encore = trace.words - trace.tools[0].start > AskCatShow.encoreAfter + 1
                XCTAssertEqual(acts.count, encore ? 2 : 1, "\(name) seed \(seed): \(acts)")
                XCTAssertEqual(acts.first, AskCatAct.opening(seed: seed))
                // Everything back a cast before the words is among the stamps by then.
                let due = trace.tools.filter { $0.end < trace.words - AskCatShow.cast - 0.1 }.map(\.id)
                XCTAssertTrue(Set(due).isSubset(of: landed), "\(name) seed \(seed): \(Set(due).subtracting(landed))")
            }
        }
    }

    func testFishingLandsEachCatchOnItsOwnCastOrTogether() throws {
        let trace = try XCTUnwrap(traces["multi"])
        var casts = 0
        var reel: Double?
        var landedAt: [String: Double] = [:]
        play(trace, seed: 0) { t, show in
            let scene = show.scene(at: t)
            if let next = scene.reel, reel == nil || next < reel! { casts += 1 }
            reel = scene.reel
            for id in scene.landed where landedAt[id] == nil { landedAt[id] = t }
        }
        // 1, then 2 and 3 back together on one line, then 4 and 5.
        XCTAssertEqual(casts, 4)
        let origin = trace.tools[0].start
        for tool in trace.tools {
            let landed = try XCTUnwrap(landedAt[tool.id], tool.id)
            XCTAssertGreaterThan(landed + origin, tool.end, "lands only after it came back")
            XCTAssertLessThanOrEqual(landed + origin, tool.end + AskCatShow.cast + 0.1)
        }
        XCTAssertEqual(landedAt["2"], landedAt["3"])
    }

    func testThinksBetweenLookupsWithoutChangingAct() throws {
        let trace = try XCTUnwrap(traces["multi"])
        var thoughts = 0
        var was = false
        play(trace, seed: 0) { t, show in
            let scene = show.scene(at: t)
            XCTAssertEqual(scene.act, .fish)
            if scene.thinking, !was { thoughts += 1 }
            was = scene.thinking
        }
        // Casting fills most gaps; it thinks with the rod still out where nothing is under way or being landed.
        XCTAssertGreaterThanOrEqual(thoughts, 2)
    }

    func testOpenedAgainMidAnswerLandsWhatWasBack() {
        var show = AskCatShow(seed: 0, start: .now)
        show.record([("a", true), ("b", true), ("c", false)], at: 0)
        let scene = show.scene(at: 0)
        XCTAssertEqual(scene.landed, ["a", "b"])
        XCTAssertEqual(scene.props, ["c"])
        XCTAssertGreaterThan(show.scene(at: 10).clock, 9, "the show runs from now")
        XCTAssertEqual(show.scene(at: 10).act, .fish, "no encore from lookups before the show")
    }

    func testLampSceneReachesTheCordAtTheClick() {
        for off in [true, false] {
            let start = AskLampScene.frame(at: 0, off: off)
            XCTAssertLessThan(start.bulb.y, -150, "it drops in from out of sight")
            let pull = AskLampScene.frame(at: AskLampCue.click - 0.05, off: off)
            XCTAssertEqual(pull.cat.paws[1].center.x, pull.bead.x, accuracy: 3)
            XCTAssertEqual(pull.cat.paws[1].center.y, pull.bead.y + 6, accuracy: 3)
            XCTAssertEqual(AskLampScene.frame(at: AskLampCue.click - 0.01, off: off).lit, off, "lit before the click only to go out")
            XCTAssertEqual(AskLampScene.frame(at: AskLampCue.click + 0.6, off: off).lit, !off)
            XCTAssertLessThan(AskLampScene.frame(at: AskLampCue.end, off: off).bulb.y, -150, "and is gone by the end")
            for tick in 0...87 {
                let frame = AskLampScene.frame(at: Double(tick) / 30, off: off)
                XCTAssertTrue(frame.bulb.x.isFinite && frame.bulb.y.isFinite && frame.glow.isFinite)
                XCTAssertTrue((0...196).contains(frame.cat.head.x) && (35...116).contains(frame.cat.head.y))
            }
        }
    }
}
