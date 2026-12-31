import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class SampleAnalysisTests: XCTestCase {
    func testLocalQuestionsFollowTheWorld() throws {
        var random = SystemRandomNumberGenerator()
        var world = DemoWorld.make(now: .now, random: &random)
        world.books[2].newUsers = 99999
        for topic in SampleAnalysis.allCases {
            let (answer, steps) = topic.result(world, scope: nil)
            XCTAssertEqual(answer.charts, steps.map(\.id))
            for question in answer.followUps {
                XCTAssertNotNil(SampleAnalysis.match(question, scope: nil))
            }
        }
        let comparison = SampleAnalysis.users.result(world, scope: nil)
        XCTAssertEqual(comparison.1.first?.visual?.points.first?.value, 99999)
        let revenue = SampleAnalysis.revenue.result(world, scope: nil)
        XCTAssertEqual(revenue.1.first?.visual?.points.count, 7)
        XCTAssertEqual(revenue.0.cards.first?.value, world.revenueDetail(for: DemoWorld.projects[0])?.days[1].revenue)
        XCTAssertNotNil(SampleAnalysis.review.result(world, scope: nil).0.reviews.first?.reply)
    }

    func testSampleToolsHaveNoPrivateInputsOrActions() async throws {
        var random = SystemRandomNumberGenerator()
        var world = DemoWorld.make(now: .now, random: &random)
        world.reviews[0].reply = ReviewReply(text: "private-draft", date: .now, pending: false)
        let inputs = SampleInputs(world: world, scope: DemoWorld.lumenId)
        XCTAssertEqual(inputs.projects.map(\.id), [DemoWorld.lumenId])
        XCTAssertFalse(inputs.tools.isEmpty)
        XCTAssertFalse(inputs.tools.contains { $0.isPhone || $0.isSearch || $0.isChange || AppTools.handles($0.name) })
        XCTAssertFalse(inputs.context.contains("private-draft"))
        let snapshot = await inputs.provider.current
        XCTAssertTrue(snapshot.reviews.allSatisfy { $0.reply == nil })
    }
}
