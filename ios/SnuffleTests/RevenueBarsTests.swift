import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class RevenueBarsTests: XCTestCase {
    func testLeftToRightMapsEdgesAndClamps() {
        XCTAssertEqual(RevenueBars.dayIndex(at: -10, width: 300, count: 30, layoutDirection: .leftToRight), 29)
        XCTAssertEqual(RevenueBars.dayIndex(at: 0, width: 300, count: 30, layoutDirection: .leftToRight), 29)
        XCTAssertEqual(RevenueBars.dayIndex(at: 150, width: 300, count: 30, layoutDirection: .leftToRight), 14)
        XCTAssertEqual(RevenueBars.dayIndex(at: 299.5, width: 300, count: 30, layoutDirection: .leftToRight), 0)
        XCTAssertEqual(RevenueBars.dayIndex(at: 350, width: 300, count: 30, layoutDirection: .leftToRight), 0)
    }

    func testRightToLeftMirrorsMapping() {
        XCTAssertEqual(RevenueBars.dayIndex(at: 0, width: 300, count: 30, layoutDirection: .rightToLeft), 0)
        XCTAssertEqual(RevenueBars.dayIndex(at: 299.5, width: 300, count: 30, layoutDirection: .rightToLeft), 29)
        XCTAssertEqual(RevenueBars.dayIndex(at: -5, width: 300, count: 30, layoutDirection: .rightToLeft), 0)
        XCTAssertEqual(RevenueBars.dayIndex(at: 400, width: 300, count: 30, layoutDirection: .rightToLeft), 29)
    }

    func testEmptyOrZeroWidthReturnsNil() {
        XCTAssertNil(RevenueBars.dayIndex(at: 50, width: 0, count: 30, layoutDirection: .leftToRight))
        XCTAssertNil(RevenueBars.dayIndex(at: 50, width: 300, count: 0, layoutDirection: .leftToRight))
    }
}
