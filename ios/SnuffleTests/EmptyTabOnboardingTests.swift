import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class EmptyTabOnboardingTests: XCTestCase {
    private func project(_ name: String) -> Project {
        Project(name: name, tint: .ink)
    }

    func testResolvePrefersExplicitPickThenRecentThenFirst() {
        let first = project("Lumen")
        let second = project("Ferry")
        let projects = [first, second]

        XCTAssertEqual(EmptyTabTarget.resolve(picked: second.id, recent: first.id, in: projects)?.id, second.id)
        XCTAssertEqual(EmptyTabTarget.resolve(picked: nil, recent: second.id, in: projects)?.id, second.id)
        XCTAssertEqual(EmptyTabTarget.resolve(picked: nil, recent: nil, in: projects)?.id, first.id)
        XCTAssertEqual(EmptyTabTarget.resolve(picked: UUID(), recent: second.id, in: projects)?.id, second.id)
        XCTAssertEqual(EmptyTabTarget.resolve(picked: UUID(), recent: UUID(), in: projects)?.id, first.id)
        XCTAssertNil(EmptyTabTarget.resolve(picked: nil, recent: nil, in: []))
    }
}
