import XCTest
@testable import Snuffle

@MainActor
final class TabBarGlyphTests: XCTestCase {
    func testThinkingDotWaveReachesPeakSettlesAndRests() {
        let period = 1.15

        let start = TabBarGlyph.thinkingDot(at: 0, index: 0, reduceMotion: false)
        XCTAssertEqual(start.offsetY, 0, accuracy: 0.001)
        XCTAssertEqual(start.scale, 0.78, accuracy: 0.001)
        XCTAssertEqual(start.opacity, 0.34, accuracy: 0.001)

        let peak = TabBarGlyph.thinkingDot(at: period * 0.25, index: 0, reduceMotion: false)
        XCTAssertEqual(peak.offsetY, -1.7, accuracy: 0.001)
        XCTAssertEqual(peak.scale, 1.14, accuracy: 0.001)
        XCTAssertEqual(peak.opacity, 1.0, accuracy: 0.001)

        let settle = TabBarGlyph.thinkingDot(at: period * 0.45, index: 0, reduceMotion: false)
        XCTAssertEqual(settle.offsetY, 0.2, accuracy: 0.001)
        XCTAssertEqual(settle.scale, 0.92, accuracy: 0.001)
        XCTAssertEqual(settle.opacity, 0.60, accuracy: 0.001)

        let rest = TabBarGlyph.thinkingDot(at: period * 0.80, index: 0, reduceMotion: false)
        XCTAssertEqual(rest.offsetY, 0, accuracy: 0.001)
        XCTAssertEqual(rest.scale, 0.78, accuracy: 0.001)
        XCTAssertEqual(rest.opacity, 0.34, accuracy: 0.001)
    }

    func testThinkingDotsStaggerInOrderAndHandleSmallTime() {
        let period = 1.15
        let dot0 = TabBarGlyph.thinkingDot(at: period * 0.25, index: 0, reduceMotion: false)
        let dot1 = TabBarGlyph.thinkingDot(at: period * 0.25 + 0.16, index: 1, reduceMotion: false)
        let dot2 = TabBarGlyph.thinkingDot(at: period * 0.25 + 0.32, index: 2, reduceMotion: false)

        XCTAssertEqual(dot0.offsetY, dot1.offsetY, accuracy: 0.001)
        XCTAssertEqual(dot1.offsetY, dot2.offsetY, accuracy: 0.001)
        XCTAssertEqual(dot0.opacity, dot2.opacity, accuracy: 0.001)

        // Small times yield negative raw phase for later dots; wrapping keeps them valid.
        let wrapped = TabBarGlyph.thinkingDot(at: 0.05, index: 2, reduceMotion: false)
        XCTAssertGreaterThanOrEqual(wrapped.opacity, 0.34)
        XCTAssertLessThanOrEqual(wrapped.opacity, 1.0)
    }

    func testThinkingDotStaysStillWithReduceMotion() {
        let dots = (0..<3).map { TabBarGlyph.thinkingDot(at: 0.3, index: $0, reduceMotion: true) }
        for dot in dots {
            XCTAssertEqual(dot.offsetY, 0, accuracy: 0.001)
            XCTAssertEqual(dot.scale, 0.95, accuracy: 0.001)
        }
        XCTAssertLessThan(dots[0].opacity, dots[1].opacity)
        XCTAssertLessThan(dots[1].opacity, dots[2].opacity)
        XCTAssertEqual(dots[2].opacity, 1.0, accuracy: 0.001)
    }
}
