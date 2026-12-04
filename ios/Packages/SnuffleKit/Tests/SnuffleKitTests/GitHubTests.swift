import Foundation
import Testing
@testable import SnuffleKit

/// GitHub's device sign-in and its one-request read, from GitHub's answers as documented and as read from a real
/// account.
struct GitHubTests {
    private let now = ISO8601.parse("2026-12-04T09:00:00Z")!

    @Test func deviceCodeAndEveryPollAnswer() throws {
        let code = try GitHubAuth.parseDeviceCode(Data(#"{"device_code":"3584d83530557fdd1f46af8289938c8ef79f9dc5","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#.utf8), now: now)
        #expect(code.userCode == "WDJB-MJHT" && code.verificationURL.absoluteString == "https://github.com/login/device")
        #expect(code.expiresAt == now.addingTimeInterval(900) && code.interval == 5)

        func poll(_ json: String) throws -> GitHubAuth.Poll { try GitHubAuth.parsePoll(Data(json.utf8), clientId: "Iv1.x", now: now) }
        #expect(try poll(#"{"error":"authorization_pending"}"#) == .pending)
        #expect(try poll(#"{"error":"slow_down","interval":10}"#) == .slowDown)
        #expect(try poll(#"{"error":"access_denied"}"#) == .denied)
        #expect(try poll(#"{"error":"expired_token"}"#) == .expired)
        #expect(throws: SourceError.self) { try poll(#"{"error":"device_flow_disabled","error_description":"Device Flow must be explicitly enabled"}"#) }

        let token = try poll(#"{"access_token":"ghu_a","expires_in":28800,"refresh_token":"ghr_b","refresh_token_expires_in":15897600,"token_type":"bearer","scope":""}"#)
        #expect(token == .token(OAuthToken(clientId: "Iv1.x", accessToken: "ghu_a", refreshToken: "ghr_b", expiresAt: now.addingTimeInterval(28_740))),
                "kept a minute short of its eight hours")
    }

    @Test func oneRequestReadsEveryRepositoryAndThePerson() throws {
        #expect(!GitHubClient.countsQuery(personal: false).contains("search("))
        let query = GitHubClient.countsQuery(personal: true)
        #expect(query.contains("review-requested:@me") && query.contains("assignee:@me") && query.contains("archived:false"))

        let data = Data(#"""
        {"data":{"nodes":[
          {"id":"R_app","pullRequests":{"totalCount":4},"issues":{"totalCount":12},"defaultBranchRef":{"target":{"history":{"totalCount":7}}}},
          {"id":"R_empty","pullRequests":{"totalCount":0},"issues":{"totalCount":1},"defaultBranchRef":null},
          null],
          "reviews":{"issueCount":2},"assigned":{"issueCount":1}},
         "errors":[{"type":"NOT_FOUND","path":["nodes",2],"message":"Could not resolve to a node with the global id of 'R_gone'"}]}
        """#.utf8)
        let counts = try GitHubClient.parseCounts(data)
        #expect(counts.repositories["R_app"] == [GitHubConnector.openPullRequests: Reading(4), GitHubConnector.openIssues: Reading(12), GitHubConnector.commitsToday: Reading(7)])
        #expect(counts.repositories["R_empty"]?[GitHubConnector.commitsToday] == Reading(0), "no default branch yet: nothing committed")
        #expect(counts.repositories.count == 2, "a repository GitHub no longer shows is left out, keeping its last numbers")
        #expect(counts.personal == [GitHubConnector.reviewRequests: Reading(2), GitHubConnector.assignedIssues: Reading(1)])

        #expect(throws: SourceError.self) {
            try GitHubClient.parseCounts(Data(#"{"data":null,"errors":[{"message":"Something went wrong"}]}"#.utf8))
        }
    }

    @Test func numbersBelongToTheProductOrThePerson() {
        let github = GitHubConnector()
        #expect(github.numbers.allSatisfy { $0.id.hasPrefix("github.") }, "ids are kept in card layouts: prefixed by the connector")
        var project = Project(name: "Lumen", tint: .ink)
        project.links = [
            SourceLink(connector: .github, connectionId: UUID(), resourceId: "R_app", name: "lumen/app"),
            SourceLink(connector: .github, connectionId: UUID(), resourceId: "R_web", name: "lumen/web")
        ]
        let product = github.numbers.filter { $0.isRead(in: project) }.map(\.id)
        #expect(product == [GitHubConnector.openPullRequests, GitHubConnector.openIssues, GitHubConnector.commitsToday])
        #expect(github.numbers.first?.detail(in: project).contains("lumen/app") == true)
        #expect(!github.numbers.filter { $0.owner == .product }.contains { $0.isRead(in: Project(name: "Atlas", tint: .ink)) },
                "a project with no repository reads none")

        let request = NumberRequest(connector: .github, connectionId: UUID(), links: [project.links[0]: [GitHubConnector.openIssues]], personal: [GitHubConnector.reviewRequests])
        let demo = github.demo(request, at: now)
        #expect(demo == github.demo(request, at: now.addingTimeInterval(3_600)), "the same all day")
        #expect(demo.links["github:R_app"]?.keys.sorted() == [GitHubConnector.openIssues] && demo.personal.keys.sorted() == [GitHubConnector.reviewRequests])
    }

    @Test func connectorNumbersJoinTheCard() {
        let row = GitHubConnector().cardRow.map(Metric.reading)
        var card = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek, .newWeek]])
        card.add(row)
        #expect(card.rows.last == row, "a row of their own while there is room")
        card.add(row)
        #expect(card.rows.count == 2, "nothing twice")

        var full = CardLayout(big: [.totalUsers], rows: [[.activeToday, .activeWeek], [.newWeek]])
        full.add(row)
        #expect(full.rows == [[.activeToday, .activeWeek], [.newWeek] + row], "or at the end of the last row")
        var crowded = CardLayout(big: [.totalUsers], rows: [[.activeToday], [.activeWeek, .newWeek, .activeMonth]])
        crowded.add(row)
        #expect(crowded.metrics.allSatisfy { !row.contains($0) }, "and nowhere when the card is full")
    }
}
