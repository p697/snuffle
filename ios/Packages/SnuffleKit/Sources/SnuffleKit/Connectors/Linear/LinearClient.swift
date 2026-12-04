import Foundation

/// Linear's GraphQL API through the person's OAuth token, which reads one workspace. Linear's lists carry no total, so
/// a number is the length of one page of ids, at most 250 (`LinearConnector.cap`), and every number of a refresh goes
/// in one request, a few for many teams.
public struct LinearClient: Sendable {
    let http: HTTPClient
    let token: String

    public init(http: HTTPClient = HTTPClient(), token: String) {
        self.http = http
        self.token = token
    }

    /// Who signed in, and the workspace the token reads: the connection's name.
    public struct Account: Sendable, Equatable {
        public var workspace: String
        public var person: String
        /// The workspace's pages: linear.app/<its url key>/.
        public var home: URL
    }

    /// A team a project can read, by its id, which stays the same when it is renamed or its key changes.
    public struct Team: Sendable, Hashable, Identifiable {
        public var id: String
        /// "ENG": the prefix of its issues' identifiers.
        public var key: String
        public var name: String

        public init(id: String, key: String, name: String) {
            self.id = id
            self.key = key
            self.name = name
        }
    }

    /// One read: each team's counts by its id (missing when the workspace no longer shows it), and the person's.
    public struct Counts: Sendable, Equatable {
        public var teams: [String: [String: Reading]] = [:]
        public var personal: [String: Reading] = [:]
    }

    public func account() async throws -> Account {
        let data = try await query("query { viewer { name email } organization { name urlKey } }")
        guard let viewer = data["viewer"], let workspace = data["organization"]?["name"]?.string,
              let key = data["organization"]?["urlKey"]?.string, let home = URL(string: "https://linear.app/\(key)/") else {
            throw SourceError.invalidResponse(.linear, "no viewer")
        }
        return Account(workspace: workspace, person: viewer["email"]?.string ?? viewer["name"]?.string ?? "", home: home)
    }

    /// The workspace's teams the person can see, by name.
    public func teams() async throws -> [Team] {
        let data = try await query("query { teams(first: 250) { nodes { id key name } } }")
        return (data["teams"]?["nodes"]?.items ?? []).compactMap { node in
            guard let id = node["id"]?.string, let key = node["key"]?.string, let name = node["name"]?.string else { return nil }
            return Team(id: id, key: key, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What is counted: a team's issues by state or completion, or the person's.
    enum Count: Hashable {
        case team(String, number: String)
        case person(number: String)
    }

    /// `wanted`'s counts, issues completed since `since` for the "done" one.
    func counts(_ wanted: [Count], since: Date) async throws -> Counts {
        var counts = Counts()
        // About 275 points of query complexity each, against Linear's 10,000 a request.
        for chunk in stride(from: 0, to: wanted.count, by: Self.perRequest).map({ Array(wanted[$0..<min($0 + Self.perRequest, wanted.count)]) }) {
            let (text, variables) = Self.countsQuery(chunk, since: since)
            let data = try await query(text, variables: variables)
            Self.parseCounts(data, chunk, into: &counts)
        }
        return counts
    }

    static let perRequest = 24

    /// One alias per count (`c0`, `c1`…), and `known`: the teams asked about that the workspace still shows, so a team
    /// that is gone keeps its last numbers rather than reading zero.
    static func countsQuery(_ wanted: [Count], since: Date) -> (String, [String: Any]) {
        var teams: [String] = []
        for case .team(let team, _) in wanted where !teams.contains(team) { teams.append(team) }
        func variable(_ team: String) -> String { "$t\(teams.firstIndex(of: team)!)" }
        func page(_ filter: String) -> String { "(first: 250, filter: { \(filter) }) { nodes { id } }" }

        var fields: [String] = []
        if !teams.isEmpty {
            fields.append("known: teams" + page("id: { in: [\(teams.map(variable).joined(separator: ", "))] }"))
        }
        for (index, count) in wanted.enumerated() {
            switch count {
            case .team(let team, let number):
                fields.append("c\(index): issues" + page("team: { id: { eq: \(variable(team)) } }, " + filter(number)))
            case .person(let number) where number == LinearConnector.unreadInbox:
                fields.append("c\(index): inboxNotifications(first: 250, unreadOnly: true) { nodes { id } }")
            case .person(let number):
                fields.append("c\(index): viewer { assignedIssues" + page(filter(number)) + " }")
            }
        }
        // GraphQL turns away a variable that is declared and not used.
        let done = wanted.contains { if case .team(_, LinearConnector.doneWeek) = $0 { true } else { false } }
        let declared = (done ? ["$since: DateTimeOrDuration!"] : []) + teams.indices.map { "$t\($0): ID!" }
        var variables: [String: Any] = done ? ["since": ISO8601DateFormatter().string(from: since)] : [:]
        for (index, team) in teams.enumerated() { variables["t\(index)"] = team }
        return ((declared.isEmpty ? "query" : "query(\(declared.joined(separator: ", ")))") + " {\n  " + fields.joined(separator: "\n  ") + "\n}", variables)
    }

    /// The issues a number counts. "Open" is what is on someone's plate: triaged, planned or started, not the backlog
    /// a team may never get to.
    static func filter(_ number: String) -> String {
        switch number {
        case LinearConnector.inProgress: #"state: { type: { eq: "started" } }"#
        case LinearConnector.doneWeek: "completedAt: { gte: $since }"
        default: #"state: { type: { in: ["triage", "unstarted", "started"] } }"#
        }
    }

    static func parseCounts(_ data: JSONValue, _ wanted: [Count], into counts: inout Counts) {
        let known = data["known"].map { Set(($0["nodes"]?.items ?? []).compactMap { $0["id"]?.string }) }
        for (index, count) in wanted.enumerated() {
            guard var page = data["c\(index)"] else { continue }
            if case .person(let number) = count, number != LinearConnector.unreadInbox { page = page["assignedIssues"] ?? .null }
            guard let nodes = page["nodes"]?.items else { continue }
            let reading = Reading(Double(nodes.count))
            switch count {
            case .team(let team, let number):
                if known?.contains(team) == false { continue }
                counts.teams[team, default: [:]][number] = reading
            case .person(let number):
                counts.personal[number] = reading
            }
        }
    }

    /// Runs `text` and returns its `data`. Linear answers a bad token with 401; other errors come back beside what
    /// could be read, and only a request with no data at all fails.
    func query(_ text: String, variables: [String: Any] = [:]) async throws -> JSONValue {
        var request = URLRequest(url: URL(string: "https://api.linear.app/graphql")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": text, "variables": variables])
        return try Self.data(from: try await http.send(request, connector: .linear))
    }

    static func data(from body: Data) throws -> JSONValue {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            throw SourceError.invalidResponse(.linear, HTTPClient.detail(from: body))
        }
        guard let data = object["data"], data != .null else {
            let first = object["errors"]?.items?.first
            if first?["extensions"]?["code"]?.string == "RATELIMITED" { throw SourceError.rateLimited(.linear) }
            throw SourceError.http(.linear, 200, first?["message"]?.string ?? HTTPClient.detail(from: body))
        }
        return data
    }
}
