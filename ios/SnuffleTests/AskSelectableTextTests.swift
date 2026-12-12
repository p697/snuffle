@testable import Snuffle
import SnuffleKit
import SwiftUI
import UIKit
import XCTest

@MainActor
final class AskSelectableTextTests: XCTestCase {
    override func tearDown() {
        AskTextSelection.shared.clear()
        super.tearDown()
    }

    func testInlineNumbersHavePaddedTargetsAndTheNearerReferenceWins() throws {
        let view = SelectableTextView(frame: CGRect(x: 0, y: 0, width: 240, height: 80), textContainer: nil)
        let text = AskAttributedText.prose(AskParagraphs.blocks("Users 7[1], 8[2]", arrivals: []), cards: 2, layoutDirection: .leftToRight)
        view.setContent(text, maxLines: 0, highlightColor: .yellow, semantic: .forceLeftToRight)
        view.layoutIfNeeded()
        func point(_ number: String) throws -> CGPoint {
            let start = (text.string as NSString).range(of: number).location
            let begin = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: start))
            let end = try XCTUnwrap(view.position(from: begin, offset: 1))
            let rect = view.firstRect(for: try XCTUnwrap(view.textRange(from: begin, to: end)))
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        let first = try point("7")
        XCTAssertEqual(view.citedCard(at: CGPoint(x: first.x - 18, y: first.y)), 1)
        XCTAssertEqual(view.citedCard(at: try point("8")), 2)
        XCTAssertNil(view.citedCard(at: CGPoint(x: 210, y: first.y)))
    }

    func testProseAttributedTextCombinesLeadBulletsAndCitations() {
        let blocks = AskParagraphs.blocks("7 日新增涨了 12%[1]。\n- 第一条：收入 $1,234[2]\n- 第二条：无卡片引用 99[3]\n最后一段总结。", arrivals: [])
        let attributed = AskAttributedText.prose(blocks, cards: 2, layoutDirection: .leftToRight)
        let string = attributed.string

        XCTAssertTrue(string.contains("7 日新增涨了 12%。"))
        XCTAssertTrue(string.contains("•\t第一条：收入 $1,234"))
        XCTAssertTrue(string.contains("•\t第二条：无卡片引用 99"))
        XCTAssertTrue(string.contains("最后一段总结。"))

        // Cited number with card <= cards has both highlight and tappable card id.
        let range1 = (string as NSString).range(of: "12%")
        XCTAssertEqual(attributed.attribute(.askCiteHighlight, at: range1.location, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(attributed.attribute(.askCiteCard, at: range1.location, effectiveRange: nil) as? Int, 1)

        let range2 = (string as NSString).range(of: "$1,234")
        XCTAssertEqual(attributed.attribute(.askCiteHighlight, at: range2.location, effectiveRange: nil) as? Bool, true)
        XCTAssertEqual(attributed.attribute(.askCiteCard, at: range2.location, effectiveRange: nil) as? Int, 2)

        // Cited number beyond cards count is highlighted but not tappable.
        let range3 = (string as NSString).range(of: "99")
        XCTAssertEqual(attributed.attribute(.askCiteHighlight, at: range3.location, effectiveRange: nil) as? Bool, true)
        XCTAssertNil(attributed.attribute(.askCiteCard, at: range3.location, effectiveRange: nil))

        // Bullet paragraph carries 18 pt hanging indent and tab stop.
        let bulletRange = (string as NSString).range(of: "•\t第一条")
        let style = attributed.attribute(.paragraphStyle, at: bulletRange.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.headIndent, 18)
        XCTAssertEqual(style?.firstLineHeadIndent, 0)
        XCTAssertEqual(style?.tabStops.first?.location, 18)
    }

    func testProseAttributedTextRespectsRightToLeftWritingDirection() {
        let blocks = AskParagraphs.blocks("ملخص سريع\n- النقطة الأولى", arrivals: [])
        let attributed = AskAttributedText.prose(blocks, cards: 0, layoutDirection: .rightToLeft)
        let style = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.baseWritingDirection, .rightToLeft)
    }

    func testSelectionManagerKeepsAtMostOneActiveViewAndClearsSelection() {
        let first = SelectableTextView()
        first.setContent(AskAttributedText.question("First bubble", layoutDirection: .leftToRight),
                         maxLines: 0, highlightColor: .clear, semantic: .forceLeftToRight)
        first.selectedRange = NSRange(location: 0, length: 5)
        AskTextSelection.shared.register(first)
        XCTAssertTrue(AskTextSelection.shared.active === first)

        let second = SelectableTextView()
        second.setContent(AskAttributedText.question("Second answer", layoutDirection: .leftToRight),
                          maxLines: 0, highlightColor: .clear, semantic: .forceLeftToRight)
        second.selectedRange = NSRange(location: 0, length: 6)
        AskTextSelection.shared.register(second)

        XCTAssertTrue(AskTextSelection.shared.active === second)
        XCTAssertEqual(first.selectedRange.length, 0, "registering a new selection clears the previous one")

        AskTextSelection.shared.clear()
        XCTAssertNil(AskTextSelection.shared.active)
        XCTAssertEqual(second.selectedRange.length, 0)
    }

    func testQuestionSizingHugsShortTextAndRespectsFoldedLineLimit() {
        let short = SelectableTextView()
        short.setContent(AskAttributedText.question("你好", layoutDirection: .leftToRight),
                         maxLines: 6, highlightColor: .clear, semantic: .forceLeftToRight)
        let shortSize = short.sizeThatFits(CGSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertLessThan(shortSize.width, 80, "short user bubble hugs its text instead of spanning full width")
        XCTAssertGreaterThan(shortSize.height, 14)

        let shortArabic = SelectableTextView()
        shortArabic.setContent(AskAttributedText.question("مرحبا", layoutDirection: .rightToLeft),
                               maxLines: 6, highlightColor: .clear, semantic: .forceRightToLeft)
        let arabicSize = shortArabic.sizeThatFits(CGSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertLessThan(arabicSize.width, 120, "short RTL user bubble hugs its text too")

        let longText = String(repeating: "新增用户为什么下降了？是商店排名掉了，还是投放停了？", count: 8)
        let folded = SelectableTextView()
        folded.setContent(AskAttributedText.question(longText, layoutDirection: .leftToRight),
                          maxLines: 6, highlightColor: .clear, semantic: .forceLeftToRight)
        let foldedHeight = folded.sizeThatFits(CGSize(width: 240, height: CGFloat.greatestFiniteMagnitude)).height
        let fullHeight = AskAttributedText.questionHeight(longText, width: 240, layoutDirection: .leftToRight)
        XCTAssertGreaterThan(fullHeight, foldedHeight + 40)
    }
}
