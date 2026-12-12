import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class AdaptiveLayoutTests: XCTestCase {
    func testStandardSlabIPhoneUsesBottomBar() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 402, height: 874),
            safeAreaInsets: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            verticalToolbarEdge: nil,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .bottomBar)
        XCTAssertEqual(metrics.contentWidth, 402, accuracy: 0.5)
        XCTAssertFalse(metrics.isRegularWidth)
        XCTAssertFalse(metrics.usesDualPane)
        XCTAssertFalse(metrics.usesWideSingleColumn)
        XCTAssertFalse(metrics.isShortHeight)
        XCTAssertFalse(metrics.usesSideRail)
        XCTAssertFalse(metrics.hasHorizontalSafeAreaStrip)
        XCTAssertEqual(metrics.paneTopPadding, 8)
        XCTAssertEqual(metrics.paneGap, 0)
    }

    func testDuoOuterDisplayUsesTrailingVerticalRailFromEnvironmentTrait() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 84),
            verticalToolbarEdge: .trailing,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .verticalRail(.trailing))
        XCTAssertEqual(metrics.verticalRailWidth, 84, accuracy: 0.5)
        XCTAssertEqual(metrics.contentWidth, 382, accuracy: 0.5)
        XCTAssertTrue(metrics.usesSideRail)
        XCTAssertTrue(metrics.hasHorizontalSafeAreaStrip)
        XCTAssertTrue(metrics.isShortHeight)
        XCTAssertEqual(metrics.paneTopPadding, 14)
        XCTAssertFalse(metrics.isRegularWidth)
        XCTAssertFalse(metrics.usesDualPane)
        XCTAssertFalse(metrics.usesWideSingleColumn)
    }

    func testRailControlsAlignWithStatusWithoutTakingWidthFromContent() {
        for edge in [HorizontalEdge.leading, .trailing] {
            for inset: CGFloat in [82, 84, 96, 110] {
                let metrics = AdaptiveMetrics.resolve(
                    horizontalSizeClass: .compact, verticalSizeClass: .regular,
                    windowSize: CGSize(width: 466, height: 678),
                    safeAreaInsets: EdgeInsets(top: 0, leading: edge == .leading ? inset : 0, bottom: 0, trailing: edge == .trailing ? inset : 0),
                    verticalToolbarEdge: edge, hingePartiallyOpen: false
                )
                let center = metrics.railControlsWidth / 2
                XCTAssertEqual(center, max(48, inset / 2))
                XCTAssertGreaterThanOrEqual(center - AdaptiveMetrics.railCapsuleWidth / 2, 14)
                XCTAssertLessThanOrEqual(center + AdaptiveMetrics.railCapsuleWidth / 2, inset)
                XCTAssertEqual(metrics.contentWidth, 466 - inset)
            }
        }
        XCTAssertEqual(AdaptiveMetrics().railControlsWidth, 0)
    }

    func testDuoOuterDisplayFallsBackToAsymmetricSafeAreaInset() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 84),
            verticalToolbarEdge: nil,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .verticalRail(.trailing))
        XCTAssertEqual(metrics.verticalRailWidth, 84, accuracy: 0.5)
        XCTAssertTrue(metrics.isShortHeight)
    }

    func testDuoOuterDisplayLeadingEdgeForRTL() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 466, height: 678),
            safeAreaInsets: EdgeInsets(top: 12, leading: 84, bottom: 20, trailing: 0),
            verticalToolbarEdge: .leading,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .verticalRail(.leading))
        XCTAssertEqual(metrics.verticalRailWidth, 84, accuracy: 0.5)
        XCTAssertEqual(metrics.contentWidth, 382, accuracy: 0.5)
        XCTAssertTrue(metrics.usesSideRail)
    }

    func testDuoInnerLandscapeUsesUnifiedTrailingVerticalRailAndDualPane() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 951, height: 669),
            safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 80),
            verticalToolbarEdge: .trailing,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .verticalRail(.trailing))
        XCTAssertEqual(metrics.verticalRailWidth, AdaptiveMetrics.defaultVerticalRailWidth, accuracy: 0.5)
        XCTAssertEqual(metrics.contentWidth, 951 - AdaptiveMetrics.defaultVerticalRailWidth, accuracy: 0.5)
        XCTAssertTrue(metrics.isRegularWidth)
        XCTAssertTrue(metrics.usesDualPane)
        XCTAssertFalse(metrics.usesWideSingleColumn)
        XCTAssertTrue(metrics.isShortHeight)
        XCTAssertTrue(metrics.usesSideRail)
        XCTAssertTrue(metrics.hasHorizontalSafeAreaStrip)
        XCTAssertEqual(metrics.paneTopPadding, 14)
        XCTAssertEqual(metrics.paneGap, 0)
    }

    func testFlatDisplaySplitsAvailableWidthAndPrioritizesConversationOnEitherSide() {
        for edge in [HorizontalEdge.leading, .trailing] {
            for rail: CGFloat in [82, 96] {
                let metrics = AdaptiveMetrics.resolve(
                    horizontalSizeClass: .regular, verticalSizeClass: .regular,
                    windowSize: CGSize(width: 951, height: 669),
                    safeAreaInsets: EdgeInsets(top: 12, leading: edge == .leading ? rail : 0,
                                              bottom: 20, trailing: edge == .trailing ? rail : 0),
                    verticalToolbarEdge: edge, hingePartiallyOpen: false
                )
                let available = 951 - rail - 1
                XCTAssertEqual(metrics.leadingPaneWidth, available / 2)
                XCTAssertEqual(metrics.overlayWidth, metrics.leadingPaneWidth)
                XCTAssertLessThan(metrics.historyWidth, metrics.suggestionsWidth)
                XCTAssertLessThan(metrics.suggestionsWidth, metrics.leadingPaneWidth)
                XCTAssertGreaterThanOrEqual(available - metrics.historyWidth, 560)
            }
        }
    }

    func testDuoInnerLandscapePartiallyFoldedWidensHingeGap() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 951, height: 669),
            safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: 80),
            verticalToolbarEdge: .trailing,
            hingePartiallyOpen: true
        )

        XCTAssertEqual(metrics.chrome, .verticalRail(.trailing))
        XCTAssertTrue(metrics.usesDualPane)
        XCTAssertTrue(metrics.isPartiallyFolded)
        XCTAssertEqual(metrics.paneGap, 24)
        XCTAssertEqual(metrics.leadingPaneWidth + (metrics.paneGap + 1) / 2, 951 / 2.0)
        XCTAssertEqual(metrics.overlayWidth, 381)
        XCTAssertEqual(metrics.historyWidth, metrics.leadingPaneWidth)
        XCTAssertEqual(metrics.suggestionsWidth, metrics.leadingPaneWidth)
        XCTAssertEqual(metrics.overlayAlignment, .trailing)
        var mirrored = metrics
        mirrored.chrome = .verticalRail(.leading)
        XCTAssertEqual(mirrored.overlayWidth, metrics.overlayWidth)
        XCTAssertEqual(mirrored.overlayAlignment, .leading)
        XCTAssertEqual(mirrored.leadingPaneWidth + mirrored.verticalRailWidth + (mirrored.paneGap + 1) / 2, 951 / 2.0)
    }

    func testDuoInnerPortraitUsesBottomBarAndFullWidthSingleColumn() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 669, height: 951),
            safeAreaInsets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            verticalToolbarEdge: nil,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .bottomBar)
        XCTAssertEqual(metrics.contentWidth, 669, accuracy: 0.5)
        XCTAssertTrue(metrics.isRegularWidth)
        XCTAssertFalse(metrics.usesDualPane)
        XCTAssertTrue(metrics.usesWideSingleColumn)
        XCTAssertFalse(metrics.isShortHeight)
        XCTAssertFalse(metrics.usesSideRail)
        XCTAssertEqual(metrics.paneTopPadding, 14)
    }

    func testPartialToFlatToPortraitRestoresBottomChromeAndClearsTheGap() {
        func layout(landscape: Bool, folded: Bool) -> AdaptiveMetrics {
            AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular,
                windowSize: landscape ? CGSize(width: 951, height: 669) : CGSize(width: 669, height: 951),
                safeAreaInsets: EdgeInsets(top: 12, leading: 0, bottom: 20, trailing: landscape ? 84 : 0),
                verticalToolbarEdge: landscape ? .trailing : nil,
                hingePartiallyOpen: folded
            )
        }
        let partial = layout(landscape: true, folded: true)
        let flat = layout(landscape: true, folded: false)
        let portrait = layout(landscape: false, folded: false)
        XCTAssertEqual(partial.chrome, flat.chrome)
        XCTAssertGreaterThan(partial.historyWidth, flat.historyWidth)
        XCTAssertEqual(flat.paneGap, 0)
        XCTAssertEqual(portrait.chrome, .bottomBar)
        XCTAssertFalse(portrait.usesDualPane)
        XCTAssertEqual(portrait.verticalRailWidth, 0)
        XCTAssertNil(portrait.overlayWidth)
    }

    func testSplitViewHalfScreenFallsBackToBottomBar() {
        let metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular,
            windowSize: CGSize(width: 465, height: 669),
            safeAreaInsets: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            verticalToolbarEdge: nil,
            hingePartiallyOpen: false
        )

        XCTAssertEqual(metrics.chrome, .bottomBar)
        XCTAssertFalse(metrics.isRegularWidth)
        XCTAssertFalse(metrics.usesDualPane)
        XCTAssertFalse(metrics.usesSideRail)
        XCTAssertTrue(metrics.isShortHeight)
    }

    func testToDoCardColumnsExpandOnWideCanvas() {
        XCTAssertEqual(ToDoCard.columns(for: 1, wide: false), 1)
        XCTAssertEqual(ToDoCard.columns(for: 4, wide: false), 2)
        XCTAssertEqual(ToDoCard.columns(for: 4, wide: true), 4)
        XCTAssertEqual(ToDoCard.columns(for: 5, wide: true), 3)
        XCTAssertEqual(ToDoCard.columns(for: 6, wide: true), 3)
    }
}
