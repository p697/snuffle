import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class CategoryAxisTests: XCTestCase {
    func testAWeekLabelsEveryDay() {
        let labels = (20...26).map { "11/\($0)" }
        let ticks = CategoryAxis.ticks(labels, plotWidth: 300, fontSize: 11) { $0 }
        XCTAssertEqual(Set(ticks.keys), Set(labels))
    }

    func testDenseLabelsFitIncludingBothEnds() {
        for width in [240.0, 300, 338, 700] as [CGFloat] {
            for size in [11.0, 17, 28] as [CGFloat] {
                for count in Array(1...32) + [87, 92, 365, 1000] {
                    let labels = (0..<count).map(String.init)
                    let ticks = CategoryAxis.ticks(labels, plotWidth: width, fontSize: size) {
                        $0 == labels.last ? "Heute" : Int($0)!.isMultiple(of: 2) ? "11/30" : "12/1"
                    }
                    XCTAssertNotNil(ticks[labels.first!])
                    XCTAssertNotNil(ticks[labels.last!])
                    var right: CGFloat = -8
                    for (index, key) in labels.enumerated() {
                        guard let tick = ticks[key] else { continue }
                        let length = ceil((tick.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size)]).width)
                        let center = (CGFloat(index) + 0.5) * width / CGFloat(count)
                        let start = center - tick.anchor.x * length
                        XCTAssertGreaterThanOrEqual(start - right, 7.99)
                        right = start + length
                        XCTAssertLessThanOrEqual(right, width + 0.01)
                    }
                }
            }
        }
    }

    func testNothingToLabel() {
        XCTAssertTrue(CategoryAxis.ticks([], plotWidth: 300, fontSize: 11) { $0 }.isEmpty)
        XCTAssertTrue(CategoryAxis.ticks(["a"], plotWidth: 0, fontSize: 11) { $0 }.isEmpty)
    }
}
