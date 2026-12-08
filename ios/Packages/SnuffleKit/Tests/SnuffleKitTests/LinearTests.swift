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
        #expect(throws: SourceError.self) { try LinearAuth.code(from: URL(string: "https://snuffle.ai/oauth/linear?code=abc&state=state&state=other")!, pkce: pkce) }
        #expect(throws: SourceError.self) { try LinearAuth.code(from: URL(string: "https://snuffle.ai/oauth/linear?code=abc&code=def&state=state")!, pkce: pkce) }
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
        #expect(query.hasPrefix("query($since: DateTimeOrDuration!, $t0: ID!, $t1: ID!) {") && query.contains("known: teams("))
        #expect(variables["t0"] as? String == "T1" && variables["t1"] as? String == "T2" && variables["since"] as? String == "2026-12-04T09:00:00Z")
        #expect(query.contains(#"c0: issues(first: 250, filter: { team: { id: { eq: $t0 } }, state: { type: { in: ["triage", "unstarted", "started"] } } }) { nodes { id } pageInfo { hasNextPage endCursor } }"#))
        #expect(query.contains("c1: issues(first: 250, filter: { team: { id: { eq: $t0 } }, completedAt: { gte: $since } })"))
        #expect(query.contains("c3: viewer { assignedIssues(first: 250") && query.contains("c4: inboxNotifications(first: 250, unreadOnly: true)"))

        let open = LinearClient.countsQuery([.team("T1", number: LinearConnector.openIssues)], since: now)
        #expect(!open.0.contains("$since") && open.1["since"] == nil, "GraphQL turns away a declared variable that goes unused")
        #expect(LinearClient.countsQuery([.person(number: LinearConnector.unreadInbox)], since: now).0.hasPrefix("query {"))

        let next = LinearClient.countsQuery([.team("T1", number: LinearConnector.openIssues), .person(number: LinearConnector.unreadInbox)], after: ["x", nil], since: now)
        #expect(next.0.hasPrefix("query($t0: ID!, $a0: String) {") && next.1["a0"] as? String == "x" && !next.0.contains("known"))
        #expect(next.0.contains("c0: issues(first: 250, after: $a0, filter:") && next.0.contains("c1: inboxNotifications(first: 250, unreadOnly: true)"))

        #expect(throws: SourceError.self) {
            try LinearClient.data(from: Data(#"{"data":null,"errors":[{"message":"Something went wrong"}]}"#.utf8))
        }
    }

    @Test func countsPageOnUntilTheListEndsOrTheCap() async throws {
        let wanted: [LinearClient.Count] = [
            .team("T1", number: LinearConnector.openIssues), .team("T1", number: LinearConnector.doneWeek),
            .team("T2", number: LinearConnector.openIssues), .person(number: LinearConnector.assignedIssues),
            .person(number: LinearConnector.unreadInbox)
        ]
        // T1's open issues run to 2,600 and its done ones to 800, whose third page fails; T2 is gone; the person has 2
        // and 1. A cursor is "<count>:<ids so far>"; a first round's aliases are the counts in order.
        let sizes = [0: 2_600, 1: 800, 2: 0, 3: 2, 4: 1]
        let requests = Requests()
        let counts = try await LinearClient.counts(wanted, since: now) { text, variables in
            await requests.add(text)
            var fields = text.contains("known") ? [#""known":{"nodes":[{"id":"T1"}]}"#] : []
            for alias in wanted.indices where text.contains("c\(alias):") {
                let cursor = (variables["a\(alias)"] as? String)?.split(separator: ":").compactMap { Int($0) }
                let (index, read) = cursor.map { ($0[0], $0[1]) } ?? (alias, 0)
                if index == 1, read == 500 { continue }
                let ids = min(LinearClient.pageSize, sizes[index]! - read)
                let nodes = Array(repeating: #"{"id":"i"}"#, count: ids).joined(separator: ",")
                let page = #"{"nodes":[\#(nodes)],"pageInfo":{"hasNextPage":\#(read + ids < sizes[index]!),"endCursor":"\#(index):\#(read + ids)"}}"#
                fields.append(#""c\#(alias)":"# + (index == 3 ? #"{"assignedIssues":\#(page)}"# : page))
            }
            return try LinearClient.data(from: Data(#"{"data":{\#(fields.joined(separator: ","))}}"#.utf8))
        }
        #expect(counts.teams == ["T1": [LinearConnector.openIssues: Reading(2_500)]],
                "stops at the cap; a count whose later page failed is left out; a team that is gone keeps its last numbers")
        #expect(counts.personal == [LinearConnector.assignedIssues: Reading(2), LinearConnector.unreadInbox: Reading(1)])
        #expect(LinearConnector().numbers[0].format(2_500) == "2,500+")
        let sent = await requests.all
        #expect(sent.count == 10 && sent.dropFirst().allSatisfy { !$0.contains("known") }, "one request a round, ten rounds at most")
    }

    @Test func manyTeamsSplitIntoRequestsLinearAccepts() {
        let wanted = (0..<30).map { LinearClient.Count.team("T\($0)", number: LinearConnector.openIssues) }
        let first = LinearClient.countsQuery(Array(wanted.prefix(LinearClient.perRequest)), since: now).0
        // Each count is a page of 250 ids, about 280 points, against Linear's 10,000 a request.
        #expect(first.components(separatedBy: "first: 250").count - 1 == LinearClient.perRequest + 1 && (LinearClient.perRequest + 1) * 280 < 10_000)
    }

    @Test func numbersBelongToTheProductOrThePerson() {
        let linear = LinearConnector()
        #expect(linear.numbers.allSatisfy { $0.id.hasPrefix("linear.") && $0.cap == LinearConnector.cap }, "ids are kept in card layouts: prefixed by the connector")
        var project = Project(name: "Lumen", tint: .ink)
        project.links = [SourceLink(connector: .linear, connectionId: UUID(), resourceId: "T1", name: "Mobile")]
        #expect(linear.numbers.filter { $0.isRead(in: project) }.map(\.id) == [LinearConnector.openIssues, LinearConnector.inProgress, LinearConnector.doneWeek])
        #expect(linear.numbers.first?.detail(in: project).contains("Mobile") == true)
        let workspace = Connection(connector: .linear, title: "Lumen", subtitle: "", home: URL(string: "https://linear.app/lumen/"))
        #expect(linear.numbers.filter { $0.owner == .person }.compactMap { $0.link(for: workspace)?.absoluteString }
                == ["https://linear.app/lumen/my-issues/assigned", "https://linear.app/lumen/inbox"], "待你处理 opens each in its workspace")
        #expect(linear.numbers[4].link(for: Connection(connector: .linear, title: "Old", subtitle: "")) == nil)
        #expect(GitHubConnector().numbers[3].link(for: workspace)?.absoluteString == "https://github.com/pulls/review-requested", "an absolute link stays")

        let request = NumberRequest(connector: .linear, connectionId: UUID(), links: [project.links[0]: [LinearConnector.doneWeek]], personal: [LinearConnector.unreadInbox])
        let demo = linear.demo(request, at: now)
        #expect(demo == linear.demo(request, at: now.addingTimeInterval(3_600)), "the same all day")
        #expect(demo.links["linear:T1"]?.keys.sorted() == [LinearConnector.doneWeek] && demo.personal.keys.sorted() == [LinearConnector.unreadInbox])
    }
}

private actor Requests {
    var all: [String] = []
    func add(_ text: String) { all.append(text) }
}
