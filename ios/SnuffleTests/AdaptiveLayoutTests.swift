import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class AdaptiveLayoutTests: XCTestCase {
    func testPaywallFitsBothInnerDisplayWidths() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let ask = AskStore(model: model)
        for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let wide = size.width > size.height
            let metrics = AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular, windowSize: size,
                safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: wide ? 84 : 0),
                verticalToolbarEdge: wide ? .trailing : nil, hingePartiallyOpen: wide
            )
            let wall = PaywallView(reason: .projects).environment(model).environment(ask)
                .environment(\.adaptive, metrics)
            let proposal = CGSize(width: metrics.contentWidth, height: size.height)
            let fit = UIHostingController(rootView: wall).sizeThatFits(in: proposal)
            XCTAssertLessThanOrEqual(fit.width, proposal.width.rounded(.up))
            XCTAssertEqual(fit.height, proposal.height, accuracy: 1)
        }
    }

    func testFoldedRowAndReportingPickerFitInnerDisplays() throws {
        let project = DemoWorld.projects[0]
        let snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now,
                                       values: [.newUsers: 123, .activeToday: 10243, .revenue: 5900])
        for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let wide = size.width > size.height
            let metrics = AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular, windowSize: size,
                safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: wide ? 84 : 0),
                verticalToolbarEdge: wide ? .trailing : nil, hingePartiallyOpen: wide
            )
            let width = metrics.overlayWidth ?? metrics.contentWidth
            let proposal = CGSize(width: width, height: size.height)
            let row = FoldedRowEditor(project: project, snapshot: snapshot, multiple: true, ids: .constant(nil), everywhere: .constant(false))
                .padding(16).environment(\.adaptive, metrics)
            let fit = UIHostingController(rootView: row).sizeThatFits(in: proposal)
            XCTAssertLessThanOrEqual(fit.width, width.rounded(.up))
            XCTAssertGreaterThan(fit.height, 100)
            let picker = ReportingZonePicker(selection: .utc, inherited: .postHog) { _ in }
                .environment(\.adaptive, metrics)
            let pickerFit = UIHostingController(rootView: picker).sizeThatFits(in: proposal)
            XCTAssertLessThanOrEqual(pickerFit.width, width.rounded(.up))
            XCTAssertGreaterThan(pickerFit.height, 200)
        }
    }

    func testMemoryFitsBothInnerDisplayWidths() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let previous = model.settings.demoMode
        defer { model.update { $0.demoMode = previous } }
        model.update { $0.demoMode = true }
        let ask = AskStore(model: model)
        let project = try XCTUnwrap(model.projects.first)
        let text = "Activation means completing a first project, even if the person started it the previous day."
        XCTAssertTrue(ask.memory.save(text, projectId: project.id))
        let note = try XCTUnwrap(ask.memory.notes.last)
        defer { ask.memory.delete(note.id) }
        var portraitHeight: CGFloat?
        for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let wide = size.width > size.height
            let metrics = AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular, windowSize: size,
                safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: wide ? 84 : 0),
                verticalToolbarEdge: wide ? .trailing : nil, hingePartiallyOpen: wide
            )
            let width = metrics.overlayWidth ?? metrics.contentWidth
            let editor = ScrollViewReader { reader in
                MemoryEditor(reader: reader)
                    .padding(16)
                    .readableWidth(active: true)
            }
            .environment(ask)
            .environment(\.adaptive, metrics)
            let host = UIHostingController(rootView: editor)
            let fitted = host.sizeThatFits(in: CGSize(width: width, height: size.height))
            XCTAssertLessThanOrEqual(fitted.width, width.rounded(.up))
            XCTAssertGreaterThan(fitted.height, 200)
            if let portraitHeight {
                XCTAssertGreaterThanOrEqual(fitted.height, portraitHeight, "The narrower editor must allow the note to wrap")
            } else {
                portraitHeight = fitted.height
            }
        }
    }

    func testAskToolStageFitsInnerPanesAndCompactWidths() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let ask = AskStore(model: model)
        let director = CatDirector()
        var turn = AskTurn(question: "Compare")
        turn.steps = (0..<6).map { AskStep(id: String($0), title: "Read", source: .posthog, done: true) }
        turn.steps.append(AskStep(id: "active", title: "Neue Nutzer und Umsätze vergleichen",
                                  detail: "PostHog · Linear · RevenueCat", sources: [.posthog, .linear, .revenueCat]))
        for size in [CGSize(width: 320, height: 568), CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let wide = size.width > size.height
            let metrics = AdaptiveMetrics.resolve(
                horizontalSizeClass: size.width < 600 ? .compact : .regular, verticalSizeClass: .regular, windowSize: size,
                safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: wide ? 84 : 0),
                verticalToolbarEdge: wide ? .trailing : nil, hingePartiallyOpen: wide
            )
            let width = min(AdaptiveMetrics.readableMaxWidth, metrics.overlayWidth ?? metrics.contentWidth) - 40
            let line = AskStatusLine(turn: turn, live: true, open: .constant(false))
                .environment(ask).environment(model).environment(director).environment(\.adaptive, metrics)
            let fit = UIHostingController(rootView: line).sizeThatFits(in: CGSize(width: width, height: size.height))
            XCTAssertLessThanOrEqual(fit.width, width.rounded(.up))
            XCTAssertTrue((75...110).contains(fit.height), "The stage reserves its height even in flight: \(fit)")
        }
    }

    func testAskComparisonsWrapInsideTwoColumnRows() throws {
        let card = AskCard(label: "A", value: 3268, previous: 2897,
                           previousLabel: "Nov 23, 2025 – Nov 29, 2025", source: "context")
        let folded = AdaptiveMetrics(chrome: .verticalRail(.trailing), contentWidth: 867, isRegularWidth: true,
                                     isPartiallyFolded: true, verticalRailWidth: 84)
        let pane = try XCTUnwrap(folded.overlayWidth)
        var wideHeight: CGFloat?
        let widths: [(String, CGFloat)] = [("portrait", AdaptiveMetrics.readableMaxWidth), ("folded", pane - 40), ("outer", 382 - 40)]
        for (name, width) in widths {
            let renderer = ImageRenderer(content: AskCardRow(numbers: [1, 2], card: { _ in card }))
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertLessThanOrEqual(image.size.width, width.rounded(.up))
            if let wideHeight {
                XCTAssertGreaterThan(image.size.height, wideHeight, "A narrow comparison must wrap, not truncate")
            } else {
                wideHeight = image.size.height
            }
            let preview = XCTAttachment(image: image)
            preview.name = "ask-comparisons-\(name)"
            preview.lifetime = .keepAlways
            add(preview)
        }
    }

    func testOverviewFitsBothInnerDisplayWidths() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        var random = SplitMix64(seed: 7)
        let demo = DemoWorld.make(now: .now, random: &random)
        let project = try XCTUnwrap(DemoWorld.projects.first)
        let snapshot = try XCTUnwrap(demo.snapshot(for: project))
        for size in [CGSize(width: 669, height: 951), CGSize(width: 951, height: 669)] {
            let wide = size.width > size.height
            let metrics = AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular, windowSize: size,
                safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: wide ? 84 : 0),
                verticalToolbarEdge: wide ? .trailing : nil, hingePartiallyOpen: false
            )
            let width = (metrics.usesDualPane ? metrics.leadingPaneWidth : metrics.contentWidth) - 32
            let card = ProjectCard(project: project, preview: snapshot)
                .environment(model)
                .environment(\.adaptive, metrics)
            let renderer = ImageRenderer(content: card)
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertLessThanOrEqual(image.size.width, width.rounded(.up))
            XCTAssertGreaterThan(image.size.height, 200)
            let preview = XCTAttachment(image: image)
            preview.name = wide ? "overview-inner-dual-pane" : "overview-inner-portrait"
            preview.lifetime = .keepAlways
            add(preview)
        }
    }

    func testDeskOnlyOpensForStableTabletopAndKeepsTheCatOffTheButtonUntilRefresh() {
        var metrics = AdaptiveMetrics(contentWidth: 669, sceneHeight: 951, isRegularWidth: true, isPartiallyFolded: true)
        XCTAssertFalse(metrics.usesDesk)
        XCTAssertFalse(AdaptiveMetrics.deskAngle(degrees: nil, wasActive: true))
        XCTAssertFalse(AdaptiveMetrics.deskAngle(degrees: 145, wasActive: false))
        XCTAssertTrue(AdaptiveMetrics.deskAngle(degrees: 145, wasActive: true))
        XCTAssertFalse(AdaptiveMetrics.deskAngle(degrees: 155, wasActive: true))
        XCTAssertTrue(AdaptiveMetrics.deskAngle(degrees: 134, wasActive: false))
        XCTAssertFalse(AdaptiveMetrics.deskAngle(degrees: 40, wasActive: true))
        metrics.nearDeskAngle = AdaptiveMetrics.deskAngle(degrees: 90, wasActive: false)
        XCTAssertTrue(metrics.usesDesk)
        metrics.isPartiallyFolded = false
        XCTAssertFalse(metrics.usesDesk)
        metrics.isPartiallyFolded = true
        metrics.isRegularWidth = false
        XCTAssertFalse(metrics.usesDesk)
        metrics.isRegularWidth = true
        metrics.contentWidth = 869
        metrics.sceneHeight = 669
        XCTAssertFalse(metrics.usesDesk)
        XCTAssertEqual(CatDirector.seat(for: CatInputs(atDesk: true)), .desk)
        XCTAssertEqual(CatDirector.seat(for: CatInputs(refreshing: true, atDesk: true)), .home)
        XCTAssertEqual(CatDirector.seat(for: CatInputs(landedShown: true, atDesk: true)), .landed)
    }

    func testDeskKeepsBaselineDropsDuplicateReadsAndResetsAtDayOrMetricChange() {
        let day = Date(timeIntervalSince1970: 1_000)
        var history = DeskHistory()
        var snapshot = ProjectSnapshot(projectId: UUID(), fetchedAt: day, dayStart: day)
        history.record(snapshot, metric: .totalUsers, currency: "USD", traffic: nil)
        XCTAssertTrue(history.readings.isEmpty)
        for i in 0...100 {
            snapshot.fetchedAt = day.addingTimeInterval(Double(i))
            snapshot.values[.totalUsers] = Double(i)
            history.record(snapshot, metric: .totalUsers, currency: "USD", traffic: nil)
        }
        history.record(snapshot, metric: .totalUsers, currency: "USD", traffic: nil)
        XCTAssertEqual(history.readings.count, DeskHistory.limit)
        XCTAssertEqual(history.readings.first?.value, 0)
        XCTAssertEqual(history.readings[1].value, 54)
        XCTAssertEqual(history.readings.last?.value, 100)
        snapshot.dayStart = day.addingTimeInterval(86_400)
        snapshot.fetchedAt = snapshot.dayStart
        history.record(snapshot, metric: .totalUsers, currency: "USD", traffic: nil)
        XCTAssertEqual(history.readings.count, 1)
        snapshot.values[.revenue] = 45
        history.record(snapshot, metric: .revenue, currency: "USD", traffic: nil)
        XCTAssertEqual(history.readings.map(\.value), [45])
        snapshot.values[.revenue] = 40
        history.record(snapshot, metric: .revenue, currency: "EUR", traffic: nil)
        XCTAssertEqual(history.readings.map(\.value), [40])
    }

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

    func testOverviewOnlySharesTheTallStatusCornerOnOpenPortraitDisplays() throws {
        func resolve(_ top: CGFloat, partial: Bool = false, rail: HorizontalEdge? = nil) -> AdaptiveMetrics {
            AdaptiveMetrics.resolve(
                horizontalSizeClass: .regular, verticalSizeClass: .regular,
                windowSize: CGSize(width: 669, height: 951),
                safeAreaInsets: EdgeInsets(top: top, leading: 0, bottom: 20, trailing: 0),
                verticalToolbarEdge: rail, hingePartiallyOpen: partial
            )
        }

        let row = try XCTUnwrap(resolve(82).overviewStatusRow)
        XCTAssertEqual(row.top + 22, 48, accuracy: 1)
        XCTAssertGreaterThanOrEqual(row.clearance, 124)
        XCTAssertNil(resolve(24).overviewStatusRow)
        XCTAssertNil(resolve(82, partial: true).overviewStatusRow)
        XCTAssertNil(resolve(82, rail: .leading).overviewStatusRow)
        XCTAssertNil(resolve(82, rail: .trailing).overviewStatusRow)
        XCTAssertNil(AdaptiveMetrics(topInset: 82).overviewStatusRow)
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
