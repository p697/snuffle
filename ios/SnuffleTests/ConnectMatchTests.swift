import SnuffleKit
import XCTest
@testable import Snuffle

/// Which candidate the connect flow links without asking.
@MainActor
final class ConnectMatchTests: XCTestCase {
    private func session(name: String) -> ConnectSession {
        ConnectSession(project: Project(name: name, tint: .ink), isNewProject: name.isEmpty)
    }

    private func pick(_ names: [String], for project: String) -> String? {
        session(name: project).obvious(names) { [$0] }
    }

    func testTheOnlyCandidateIsLinkedWhenNothingIsKnownYet() {
        XCTAssertEqual(pick(["Clawket"], for: ""), "Clawket")
    }

    /// A RevenueCat key reads one project: another product's key must not link that product silently.
    func testALoneCandidateWithAnotherNameIsAskedAbout() {
        XCTAssertNil(pick(["Clawket"], for: "Isaac Codex"))
    }

    func testNamesMatchIgnoringCaseSpacesAndPunctuation() {
        XCTAssertEqual(pick(["Clawket", "com.example.isaaccodex"], for: "Isaac Codex"), "com.example.isaaccodex")
        XCTAssertEqual(pick(["Clawket"], for: "clawket"), "Clawket")
    }

    func testSeveralMatchesAreAskedAbout() {
        XCTAssertNil(pick(["Isaac Codex", "Isaac Codex Lite"], for: "Isaac"))
    }

    func testRepositoriesAreTickedByNameOrElseByOrganization() {
        func likely(_ names: [String], for project: String) -> [String] {
            session(name: project).likelyRepositories(names.map { GitHubClient.Repository(id: $0, fullName: $0) }).map(\.fullName)
        }
        XCTAssertEqual(likely(["acme/lumen-ios", "acme/lumen-web", "acme/tools"], for: "Lumen"), ["acme/lumen-ios", "acme/lumen-web"])
        XCTAssertEqual(likely(["lumen/ios", "lumen/web", "acme/tools"], for: "Lumen"), ["lumen/ios", "lumen/web"])
        XCTAssertEqual(likely(["acme/tools"], for: "Lumen"), [])
        XCTAssertEqual(likely(["acme/tools"], for: ""), ["acme/tools"], "a new product from its only repository")
        XCTAssertEqual(likely(["acme/a", "acme/b"], for: ""), [])
    }

    func testTeamsAreTickedByNameOrElseByWorkspace() {
        func likely(_ names: [String], workspace: String, for project: String) -> [String] {
            session(name: project).likelyTeams(names.map { LinearClient.Team(id: $0, key: String($0.prefix(3)).uppercased(), name: $0) }, workspace: workspace).map(\.name)
        }
        XCTAssertEqual(likely(["Lumen iOS", "Lumen Web", "Tools"], workspace: "Acme", for: "Lumen"), ["Lumen iOS", "Lumen Web"])
        XCTAssertEqual(likely(["Mobile", "Web"], workspace: "Lumen", for: "Lumen"), ["Mobile", "Web"], "a workspace named like the product is all its")
        XCTAssertEqual(likely(["Mobile", "Web"], workspace: "Acme", for: "Lumen"), [])
        XCTAssertEqual(likely(["Engineering"], workspace: "Acme", for: "Lumen"), ["Engineering"], "the workspace was picked for this product")
        XCTAssertEqual(likely(["Mobile", "Web"], workspace: "Acme", for: ""), [])
        XCTAssertEqual(likely(["Clarity", "Ops"], workspace: "Acme", for: "Clawket"), [], "not by key: CLA is in Clawket")
    }
}
