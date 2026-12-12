import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskExplorationTests: XCTestCase {
    func testChartLeavesCheckedValuesInTheTextAndOnlyAddsAnOtherwiseMissingComparison() {
        var current = AskCard(label: "Users", value: 38, source: "posthog", callId: "a")
        var other = AskCard(label: "Orders", value: 27, previous: 32, source: "posthog", callId: "b", previousCallId: "c")
        let legacy = AskCard(label: "Legacy", value: 9, source: "posthog")
        current.field = "total.current"
        other.field = "total.orders"
        other.previousField = "total.orders"
        var answer = AskAnswer(answer: "38[1], 27[2], 9[3]", cards: [current, other, legacy], charts: ["a"])
        XCTAssertEqual(AskCitations(answer).inline, [1])
        XCTAssertEqual(AskCitations(answer).comparisons, [2])
        XCTAssertTrue(AskCitations(answer, assistive: true).inline.isEmpty)
        XCTAssertTrue(AskCitations(answer, assistive: true).comparisons.isEmpty)
        answer.answer = "38[1], 27[2] down from 32, 9[3]"
        XCTAssertEqual(AskCitations(answer).inline, [1, 2])
        XCTAssertTrue(AskCitations(answer).comparisons.isEmpty)
        answer.charts = []
        XCTAssertTrue(AskCitations(answer).inline.isEmpty)
    }

    func testPairedReadKeepsBothOriginalChartsInTheSameOrderAndNeverAttachesJustOne() throws {
        let sample = AskPanelFixture.conversation("days", demo: true, project: UUID())
        let stored = try JSONEncoder().encode(sample)
        var turn = try XCTUnwrap(JSONDecoder().decode(AskConversation.self, from: stored).turns.first)
        let view = try XCTUnwrap(turn.exploration(for: "a"))
        let snapshots = turn.chartAttachments(view)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.map(\.chart), turn.steps.prefix(2).map(\.visual))
        XCTAssertEqual(snapshots.map(\.query), turn.steps.prefix(2).map(\.query))
        XCTAssertTrue(snapshots.allSatisfy { $0.originTurn == turn.id })
        XCTAssertNil(turn.exploration(for: "b"))
        XCTAssertNotNil(view.detail)
        turn.steps.removeLast()
        XCTAssertNil(turn.exploration(for: "a")?.detail)
        XCTAssertEqual(turn.chartAttachments(view), snapshots)
        turn.steps.removeLast()
        XCTAssertNil(turn.exploration(for: "a"))
        XCTAssertTrue(turn.chartAttachments(view).isEmpty)
    }

    func testPagingThroughOldAnswersKeepsPairedChartsAndTheirOriginalIdentity() throws {
        let turn = try XCTUnwrap(AskPanelFixture.conversation("days", demo: true, project: UUID()).turns.first)
        let turns = (0..<(2 * AskThread.maxHistory + 2)).map { _ in
            var copy = turn
            copy.id = UUID()
            return copy
        }
        let recent = AskChartPage(turns)
        XCTAssertTrue(recent.hasEarlier)
        XCTAssertEqual(recent.items.count, AskThread.maxHistory * 2)
        XCTAssertEqual(recent.items.first?.originTurn, turns.last?.id)
        XCTAssertEqual(recent.items[1].query, turn.steps[1].query)
        let middle = AskChartPage(turns, offset: recent.offset + 1)
        XCTAssertTrue(middle.hasEarlier)
        XCTAssertEqual(middle.items.count, recent.items.count)
        let oldest = AskChartPage(turns, offset: middle.offset + 1)
        XCTAssertFalse(oldest.hasEarlier)
        XCTAssertEqual(oldest.items.count, 4)
        XCTAssertEqual(oldest.items.last?.originTurn, turns.first?.id)
        XCTAssertEqual(AskChartPage(turns, offset: oldest.offset - 1).items, middle.items)
        XCTAssertEqual(Set((recent.items + middle.items + oldest.items).map(\.id)).count, turns.count * 2)
    }

    func testOnlyTheCurrentAnswerProjectsTheOriginalStep() throws {
        let turn = try XCTUnwrap(AskPanelFixture.conversation("change", demo: true, project: UUID()).turns.first)
        let view = try XCTUnwrap(turn.exploration(for: "a"))
        XCTAssertEqual(view.panel.style, .change)
        XCTAssertEqual(turn.chartAttachments(view).count, 1)
        var another = turn
        another.answer = .init(answer: "[[chart1]]", charts: ["a"])
        XCTAssertNil(another.exploration(for: "a"))
        XCTAssertEqual(another.chartAttachment("a"), turn.chartAttachment("a"))
    }
}
