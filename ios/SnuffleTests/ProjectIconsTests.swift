import SnuffleKit
import UIKit
import XCTest
@testable import Snuffle

@MainActor
final class ProjectIconsTests: XCTestCase {
    func testConcurrentBadgesShareOneDecodedVersion() async throws {
        let project = Project(name: "Example", tint: .ink)
        let key = ProjectIcons.Key(projectId: project.id, version: 1)
        defer { SharedContainer.removeProjectIcons(project.id) }

        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        try ProjectIcons.write(XCTUnwrap(image.jpegData(compressionQuality: 1)), for: project.id, version: key.version)
        XCTAssertNil(ProjectIcons.cached(key))
        async let first = ProjectIcons.load(key)
        async let second = ProjectIcons.load(key)
        let (one, two) = await (first, second)
        let decoded = try XCTUnwrap(one)
        XCTAssertTrue(decoded === two)
        XCTAssertTrue(decoded === ProjectIcons.cached(key))

        let missing = await ProjectIcons.load(.init(projectId: project.id, version: 2))
        XCTAssertNil(missing)
        let staged = try XCTUnwrap(ProjectIcons.stage(image, for: project))
        XCTAssertEqual(staged.version, key.version)
        let replacement = await ProjectIcons.load(key)
        XCTAssertNotNil(replacement)
        XCTAssertFalse(decoded === replacement)
    }
}
