import Foundation
import Testing
@testable import SnuffleKit

/// Linear's PKCE sign-in and its counted read, from Linear's answers as documented and as read from a real workspace.
struct LinearTests {
    private let now = ISO8601.parse("2026-12-04T09:00:00Z")!

    @Test func signInAsksForConsentAndReadsTheCallback() throws {
        let pkce = PKCE(verifier: "verifier", state: "state")
        let items = URLComponents(url: LinearAuth.authorizeURL(pkce: pkce), resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["scope"] == "read" && query["prompt"] == "consent", "read-only, and the person picks the workspace each time")
        #expect(query["redirect_uri"] == "https://snuffle.ai/oauth/linear" && query["code_challenge_method"] == "S256")

        #expect(try LinearAuth.code(from: URL(string: "https://snuffle.ai/oauth/linear?code=abc&state=state")!, pkce: pkce) == "abc")
        #expect(throws: SourceError.self) { try LinearAuth.code(from: URL(string: "https://snuffle.ai/oauth/linear?code=abc&state=other")!, pkce: pkce) }
        #expect(throws: SourceError.self) { try LinearAuth.code(from: URL(string: "https://snuffle.ai/oauth/linear?error=access_denied&state=state")!, pkce: pkce) }

        let token = try LinearAuth.parseToken(Data(#"{"access_token":"lin_oauth_a","token_type":"Bearer","expires_in":86399,"scope":"read","refresh_token":"lin_refresh_b"}"#.utf8), clientId: "client", now: now)
        #expect(token == OAuthToken(clientId: "client", accessToken: "lin_oauth_a", refreshToken: "lin_refresh_b", expiresAt: now.addingTimeInterval(86_339)),
                "kept a minute short of its day")
    }

    @Test func oneRequestCountsEveryTeamAndThePerson() throws {
        let wanted: [LinearClient.Count] = [
            .team("T1", number: LinearConnector.openIssues), .team("T1", number: LinearConnector.doneWeek),
            .team("T2", number: LinearConnector.openIssues), .person(number: LinearConnector.assignedIssues),
            .person(number: LinearConnector.unreadInbox)
        ]
        let (query, variables) = LinearClient.countsQuery(wanted, since: now)
        #expect(query.hasPrefix("query($since: DateTimeOrDuration!, $t0: ID!, $t1: ID!) {"))
        #expect(variables["t0"] as? String == "T1" && variables["t1"] as? String == "T2" && variables["since"] as? String == "2026-12-04T09:00:00Z")
        #expect(query.contains(#"c0: issues(first: 250, filter: { team: { id: { eq: $t0 } }, state: { type: { in: ["triage", "unstarted", "started"] } } })"#))
        #expect(query.contains("c1: issues(first: 250, filter: { team: { id: { eq: $t0 } }, completedAt: { gte: $since } })"))
        #expect(query.contains("c3: viewer { assignedIssues(first: 250") && query.contains("c4: inboxNotifications(first: 250, unreadOnly: true)"))

        let open = LinearClient.countsQuery([.team("T1", number: LinearConnector.openIssues)], since: now)
        #expect(!open.0.contains("$since") && open.1["since"] == nil, "GraphQL turns away a declared variable that goes unused")
        #expect(LinearClient.countsQuery([.person(number: LinearConnector.unreadInbox)], since: now).0.hasPrefix("query {"))

        let ids = { (count: Int) in (0..<count).map { #"{"id":"i\#($0)"}"# }.joined(separator: ",") }
        let data = try LinearClient.data(from: Data(#"""
        {"data":{"known":{"nodes":[{"id":"T1"}]},
          "c0":{"nodes":[\#(ids(3))]},"c1":{"nodes":[\#(ids(250))]},"c2":{"nodes":[]},
          "c3":{"assignedIssues":{"nodes":[\#(ids(2))]}},"c4":{"nodes":[\#(ids(1))]}}}
        """#.utf8))
        var counts = LinearClient.Counts()
        LinearClient.parseCounts(data, wanted, into: &counts)
        #expect(counts.teams == ["T1": [LinearConnector.openIssues: Reading(3), LinearConnector.doneWeek: Reading(250)]],
                "a team the workspace no longer shows is left out, keeping its last numbers")
        #expect(counts.personal == [LinearConnector.assignedIssues: Reading(2), LinearConnector.unreadInbox: Reading(1)])

        #expect(throws: SourceError.self) {
            try LinearClient.data(from: Data(#"{"data":null,"errors":[{"message":"Something went wrong"}]}"#.utf8))
        }
    }

    @Test func manyTeamsSplitIntoRequestsLinearAccepts() {
        let wanted = (0..<30).map { LinearClient.Count.team("T\($0)", number: LinearConnector.openIssues) }
        let first = LinearClient.countsQuery(Array(wanted.prefix(LinearClient.perRequest)), since: now).0
        // Each count is one page of 250 ids, about 275 points, against Linear's 10,000 a request.
        #expect(first.components(separatedBy: "first: 250").count - 1 == LinearClient.perRequest + 1 && LinearClient.perRequest * 275 < 10_000)
    }

    @Test func numbersBelongToTheProductOrThePerson() {
        let linear = LinearConnector()
        #expect(linear.numbers.allSatisfy { $0.id.hasPrefix("linear.") && $0.cap == 250 }, "ids are kept in card layouts: prefixed by the connector")
        var project = Project(name: "Lumen", tint: .ink)
        project.links = [SourceLink(connector: .linear, connectionId: UUID(), resourceId: "T1", name: "Mobile")]
        #expect(linear.numbers.filter { $0.isRead(in: project) }.map(\.id) == [LinearConnector.openIssues, LinearConnector.inProgress, LinearConnector.doneWeek])
        #expect(linear.numbers.first?.detail(in: project).contains("Mobile") == true)
        let workspace = Connection(connector: .linear, title: "Lumen", subtitle: "", home: URL(string: "https://linear.app/lumen/"))
        #expect(linear.numbers.filter { $0.owner == .person }.compactMap { $0.link(for: workspace)?.absoluteString }
                == ["https://linear.app/lumen/my-issues/assigned", "https://linear.app/lumen/inbox"], "待你处理 opens each in its workspace")
        #expect(linear.numbers[4].link(for: Connection(connector: .linear, title: "Old", subtitle: "")) == nil)
        #expect(GitHubConnector().numbers[3].link(for: workspace)?.absoluteString == "https://github.com/pulls/review-requested", "an absolute link stays")
        #expect(linear.numbers[0].format(250) == "250+")

        let request = NumberRequest(connector: .linear, connectionId: UUID(), links: [project.links[0]: [LinearConnector.doneWeek]], personal: [LinearConnector.unreadInbox])
        let demo = linear.demo(request, at: now)
        #expect(demo == linear.demo(request, at: now.addingTimeInterval(3_600)), "the same all day")
        #expect(demo.links["linear:T1"]?.keys.sorted() == [LinearConnector.doneWeek] && demo.personal.keys.sorted() == [LinearConnector.unreadInbox])
    }
}
