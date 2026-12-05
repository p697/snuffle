import UIKit
import XCTest
@testable import Snuffle

@MainActor
final class RefreshArrowTests: XCTestCase {
    func testProgressKeepsOneSpinAndStopRemovesItImmediately() throws {
        let arrow = RefreshArrowView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        arrow.layoutIfNeeded()
        let head = try XCTUnwrap(arrow.layer.sublayers?.first as? CAShapeLayer)
        let arc = try XCTUnwrap(head.sublayers?.first as? CAShapeLayer)

        for _ in 0..<3 {
            arrow.update(progress: 0, spinning: true)
            XCTAssertEqual(arc.strokeStart, 275.0 / 315, accuracy: 0.001)
            arrow.update(progress: 0.5, spinning: true)
            XCTAssertEqual(arc.strokeStart, 137.5 / 315, accuracy: 0.001)
            XCTAssertEqual(head.animationKeys(), ["spin"])
            XCTAssertEqual(head.animation(forKey: "spin")?.duration, 0.8)

            arrow.update(progress: nil, spinning: false)
            XCTAssertNil(head.animation(forKey: "spin"))
            XCTAssertTrue(CATransform3DIsIdentity(head.transform))
            XCTAssertEqual(arc.strokeStart, 0)
        }
    }
}
