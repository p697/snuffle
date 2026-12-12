import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class AskExplorationTests: XCTestCase {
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
