import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class FoldedRangeTests: XCTestCase {
    func testRollingReadingNeverBorrowsCalendarNumbers() throws {
        var project = DemoWorld.projects[0]
        var snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now,
                                       values: [.activeToday: 3, .totalUsers: 200, .newUsers: 2, .activeWeek: 100])
        func read(_ metric: Metric) -> RollingReading? {
            RollingReading(metric, project: project, snapshot: snapshot)
        }
        XCTAssertEqual(read(.activeToday)?.text, "–")
        XCTAssertNil(read(.activeWeek))
        snapshot.traffic = TrafficSnapshot(hourStart: .now, hoursToday: 2, rollingDay: RollingDay(
            active: RollingPair(50, previous: 40), newUsers: RollingPair(11, previous: 0), firstUsers: 17
        ))
        project.card.names[Metric.activeToday.id] = "UV"
        XCTAssertEqual(read(.activeToday)?.title, "UV")
        XCTAssertEqual(read(.activeToday)?.text, Format.number(50))
        XCTAssertEqual(read(.activeToday)?.reference, Metric.change(50, from: 40))
        XCTAssertEqual(read(.newUsers)?.reference?.tone, .muted)
        XCTAssertEqual(read(.totalUsers)?.text, Format.number(200))
        XCTAssertTrue(try XCTUnwrap(read(.totalUsers)?.reference?.text).contains(Format.delta(users: 17)))
    }
}
