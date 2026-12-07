import UIKit
import XCTest
@testable import Snuffle

@MainActor
final class AskProviderMarkTests: XCTestCase {
    /// Compact SVG arc flags can pass actool and still collapse to a dot in CoreSVG.
    func testBundledProviderMarksFillTheirTiles() throws {
        for provider in AskOwnModel.Provider.allCases where provider != .custom {
            let image = try XCTUnwrap(UIImage(named: "model-" + provider.rawValue))
            let side = 40
            var luminance = [UInt8](repeating: 0, count: side * side)
            try luminance.withUnsafeMutableBytes { pixels in
                let context = try XCTUnwrap(CGContext(data: pixels.baseAddress, width: side, height: side,
                                                      bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                                      bitmapInfo: CGImageAlphaInfo.none.rawValue))
                context.setFillColor(gray: 1, alpha: 1)
                let rect = CGRect(x: 0, y: 0, width: side, height: side)
                context.fill(rect)
                UIGraphicsPushContext(context)
                defer { UIGraphicsPopContext() }
                image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: rect)
            }
            XCTAssertGreaterThan(luminance.filter { $0 < 128 }.count, 150, provider.name)
        }
    }
}
