import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testReportConclusionsStayClearWithoutLosingTheJumpForLongerReads() {
        let jump = AskTranscript.Geometry.wantsJump
        XCTAssertFalse(jump(80, 520, false))
        XCTAssertTrue(jump(81, 520, false))
        XCTAssertFalse(jump(152, 450, true))
        XCTAssertFalse(jump(260, 520, true))
        XCTAssertTrue(jump(261, 520, true))
        XCTAssertTrue(jump(152, 240, true))
        XCTAssertFalse(jump(80, 120, true))
    }

    func testAnOpenReportSurvivesPaneChangesWithoutGrowingWithHistory() {
        var reading = AskAnswerReading()
        let first = UUID()
        reading.open(first)
        reading.open(first)
        for _ in 1..<AskTranscript.page { reading.open(UUID()) }
        XCTAssertTrue(reading.page(first).expanded)
        let retry = UUID()
        XCTAssertFalse(reading.page(retry).expanded)
        reading.open(retry)
        XCTAssertTrue(reading.page(retry).expanded)
        XCTAssertFalse(reading.page(first).expanded)
    }

    func testSelectionsSurvivePaneChangesButDoNotCrossRetriesOrDisplaceARecentRead() {
        var reading = AskAnswerReading()
        let first = UUID(), second = UUID()
        var page = reading.page(first)
        page.selections["sales"] = AskChartSelection(otherBaseline: true)
        page.selections["trend"] = AskChartSelection(expanded: true, row: 2, date: "2026-12-01")
        reading.remember(page)
        reading.open(second)
        for _ in 2..<AskTranscript.page { reading.open(UUID()) }
        reading.open(first)
        let retry = UUID()
        reading.open(retry)
        XCTAssertTrue(reading.page(first).expanded)
        XCTAssertEqual(reading.page(first).selections, page.selections)
        XCTAssertTrue(reading.page(retry).selections.isEmpty)
        XCTAssertFalse(reading.page(second).expanded)
    }

    func testTheJumpArrowYieldsToAnOverlappingReportButtonOnly() {
        let viewport = CGRect(x: -20, y: -490, width: 380, height: 620)
        let large = CGSize(width: 250, height: 44)
        XCTAssertTrue(AskReportOverlap.overlaps(button: large, viewport: viewport, inset: 70))
        XCTAssertFalse(AskReportOverlap.overlaps(button: large, viewport: viewport, inset: 0))
        XCTAssertFalse(AskReportOverlap.overlaps(button: CGSize(width: 120, height: 44), viewport: viewport, inset: 70))
        XCTAssertFalse(AskReportOverlap.overlaps(button: large, viewport: nil, inset: 70))
    }

    private func study() -> AskTurn {
        let points = ["2026-11-09", "2026-11-10", "2026-11-11"].map { AskVisual.Point(label: $0, value: 20) }
        let step = AskStep(id: "a", title: "Signups", source: .posthog, projectId: UUID(), query: "SELECT 20",
                           visual: AskVisual(kind: .trend, points: points), name: "r1", done: true, readAt: now)
        let next = AskStep(id: "b", title: "Revenue", source: .posthog, projectId: step.projectId, query: "SELECT 10",
                           name: "r2", done: true, readAt: now)
        return AskTurn(question: "How did the launch go?", askedAt: now.addingTimeInterval(-6), steps: [step, next])
    }

    func testSummaryPreservesTheOriginalConditionsAndEvidence() {
        let opening = "About 20[1] signups a day.\n\nOnly complete days on iOS count.\n[[chart1]]"
        let whole = opening + "\n\nBreakdown\n- West\n- East\n[[chart2]]"
        var turn = study()
        turn.status = .done
        turn.answer = AskAnswer(answer: whole, charts: ["a", "b"])
        XCTAssertNil(turn.reportSummary)
        turn.answer?.summaryParagraphs = 2
        XCTAssertEqual(turn.reportSummary, opening)
        turn.memoryRejected = true
        XCTAssertNil(turn.reportSummary)
        turn.memoryRejected = nil
        XCTAssertEqual(turn.reportSummary, opening)
        XCTAssertEqual(turn.answer?.answer, whole)
        XCTAssertEqual(turn.answer?.charts, ["a", "b"])
        turn.steps[0].visual?.partialLast = true
        XCTAssertNil(turn.reportSummary)
        turn.steps[0].visual?.partialLast = false
        turn.steps[1].done = false
        XCTAssertNil(turn.reportSummary)
        turn.steps[1].done = true
        turn.status = .running
        XCTAssertNil(turn.reportSummary)
    }

    func testInvalidMarkersShortReportsAndHeadingsRemainWhole() {
        let long = "One.\nTwo.\nThree.\nFour."
        for count in [-1, 0, 3] { XCTAssertNil(AskParagraphs.summary(long, paragraphs: count)) }
        for text in ["Summary:\n- A\n- B", "- One\n- Two\n- Three", "# Heading\nDetails\nMore", "Only.\nOne more."] {
            XCTAssertNil(AskParagraphs.summary(text, paragraphs: 1))
        }
        XCTAssertEqual(AskParagraphs.summary("[[chart1]]\nOne.\n[[chart2]]\nTwo.\nThree.", paragraphs: 1),
                       "[[chart1]]\nOne.\n[[chart2]]")
    }

    func testProgressRequiresASlowLiveQuestionAndACompleteContiguousReading() {
        let ready = study()
        XCTAssertEqual(AskProgress.read(ready, now: now)?.days, 3)
        func rejected(_ edit: (inout AskTurn) -> Void) {
            var turn = ready
            edit(&turn)
            XCTAssertNil(AskProgress.read(turn, now: now))
        }
        rejected { $0.status = .stopped }
        rejected { $0.askedAt = now.addingTimeInterval(-1) }
        rejected { $0.fromTask = true }
        rejected { $0.steps.removeLast() }
        rejected { $0.steps[1].own = true }
        rejected { $0.steps[0].done = false }
        rejected { $0.steps[0].readAt = now.addingTimeInterval(-10) }
        rejected { $0.steps[0].projectId = nil }
        rejected { $0.steps[0].query = nil }
        rejected { $0.steps[0].visual?.partialLast = true }
        rejected { $0.steps[0].visual?.points[1].label = "2026-11-12" }
        rejected { $0.steps[0].visual?.points[0].label = "2026-10-40" }
        rejected { $0.steps[0].visual?.points[0].value = .nan }
        rejected { $0.steps[0].visual?.money = true }
        XCTAssertNil(AskProgress.read(ready, now: now.addingTimeInterval(181)))
    }
}
