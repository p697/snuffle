import SnuffleKit
import SwiftUI
import XCTest
@testable import Snuffle

@MainActor
final class DashboardRunTests: XCTestCase {
    func testCachedChartStaysReadyUntilItsRefreshLands() async throws {
        let project = DemoWorld.projects[0]
        let ref = DashboardRef(id: 101, name: "Product health")
        let run = DashboardRun(ref: ref)
        let provider = DemoProvider(world: nil, latency: .milliseconds(500)) { _ in }
        await run.load(project, provider: provider)
        let tile = try XCTUnwrap(run.tiles.first { $0.kind == .retention })
        let cached = try XCTUnwrap(run.results[tile.id]?.fetchedAt)
        XCTAssertEqual(run.state(of: tile), .ready)

        let refresh = Task { await run.need(tile, project: project, provider: provider) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !run.running.contains(tile.id), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(run.running.contains(tile.id))
        XCTAssertEqual(run.state(of: tile), .ready)
        await refresh.value
        XCTAssertGreaterThan(try XCTUnwrap(run.results[tile.id]?.fetchedAt), cached)
        XCTAssertEqual(run.state(of: tile), .ready)
    }

    func testStartingAnUncachedChartDoesNotResizeItsRow() {
        let title = "Weekly retention for returning installations by platform and country"
        for width in [288, 370, 400] as [CGFloat] {
            let proposal = CGSize(width: width, height: .greatestFiniteMagnitude)
            let host = UIHostingController(rootView: PendingCard(name: title, computing: false))
            let waiting = host.sizeThatFits(in: proposal)
            host.rootView = PendingCard(name: title, computing: true)
            XCTAssertGreaterThan(waiting.height, 0)
            XCTAssertEqual(host.sizeThatFits(in: proposal).height, waiting.height, accuracy: 0.5)
        }
    }
}
