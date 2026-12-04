import Foundation

/// Linear's GraphQL API through the person's OAuth token, which reads one workspace. Linear's lists carry no total, so
/// a number is counted in pages of 250 ids, up to `LinearConnector.cap`: a round of requests reads the next page of
/// every number still going, so most refreshes are one request and the largest teams' at most ten rounds.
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
        try await Self.counts(wanted, since: since) { try await query($0, variables: $1) }
    }

    /// Reads a page of every count, then the next page of those that go on, until each list ends or reaches the
    /// cap. A count whose later page fails is left out rather than shown short.
    static func counts(_ wanted: [Count], since: Date, run: (String, [String: Any]) async throws -> JSONValue) async throws -> Counts {
        var tally: [Int: Int] = [:]
        var cursors: [Int: String] = [:]
        var gone = Set<String>()
        var going = Array(wanted.indices)
        for _ in 0..<(LinearConnector.cap / pageSize) where !going.isEmpty {
            var next: [Int] = []
            for chunk in stride(from: 0, to: going.count, by: perRequest).map({ Array(going[$0..<min($0 + perRequest, going.count)]) }) {
                let (text, variables) = countsQuery(chunk.map { wanted[$0] }, after: chunk.map { cursors[$0] }, since: since)
                let data = try await run(text, variables)
                if let known = data["known"]?["nodes"]?.items {
                    let shown = Set(known.compactMap { $0["id"]?.string })
                    for case .team(let team, _) in chunk.map({ wanted[$0] }) where !shown.contains(team) { gone.insert(team) }
                }
                for (position, index) in chunk.enumerated() {
                    guard let page = Self.page(data["c\(position)"], of: wanted[index]) else {
                        tally[index] = nil
                        continue
                    }
                    tally[index, default: 0] += page.ids
                    if let cursor = page.next {
                        cursors[index] = cursor
                        next.append(index)
                    }
                }
            }
            going = next
        }

        var counts = Counts()
        for (index, count) in tally.sorted(by: { $0.key < $1.key }) {
            switch wanted[index] {
            case .team(let team, let number) where !gone.contains(team):
                counts.teams[team, default: [:]][number] = Reading(Double(count))
            case .person(let number):
                counts.personal[number] = Reading(Double(count))
            case .team:
                break
            }
        }
        return counts
    }

    /// Linear's largest page.
    static let pageSize = 250
    /// About 280 points of query complexity a page, against Linear's 10,000 a request.
    static let perRequest = 24

    /// One alias per count (`c0`, `c1`…), each the page after its cursor in `after`, if any. A first round also asks
    /// for `known`: the teams the workspace still shows, so a team that is gone keeps its last numbers rather than
    /// reading zero.
    static func countsQuery(_ wanted: [Count], after: [String?] = [], since: Date) -> (String, [String: Any]) {
        var teams: [String] = []
        for case .team(let team, _) in wanted where !teams.contains(team) { teams.append(team) }
        func variable(_ team: String) -> String { "$t\(teams.firstIndex(of: team)!)" }
        func cursor(_ index: Int) -> String? { index < after.count ? after[index] : nil }
        func page(_ index: Int, _ arguments: String) -> String {
            "(first: \(pageSize)\(cursor(index) == nil ? "" : ", after: $a\(index)"), \(arguments)) { nodes { id } pageInfo { hasNextPage endCursor } }"
        }

        var fields: [String] = []
        if !teams.isEmpty, after.allSatisfy({ $0 == nil }) {
            fields.append("known: teams(first: \(pageSize), filter: { id: { in: [\(teams.map(variable).joined(separator: ", "))] } }) { nodes { id } }")
        }
        for (index, count) in wanted.enumerated() {
            switch count {
            case .team(let team, let number):
                fields.append("c\(index): issues" + page(index, "filter: { team: { id: { eq: \(variable(team)) } }, \(filter(number)) }"))
            case .person(let number) where number == LinearConnector.unreadInbox:
                fields.append("c\(index): inboxNotifications" + page(index, "unreadOnly: true"))
            case .person(let number):
                fields.append("c\(index): viewer { assignedIssues" + page(index, "filter: { \(filter(number)) }") + " }")
            }
        }
        // GraphQL turns away a variable that is declared and not used.
        let done = wanted.contains { if case .team(_, LinearConnector.doneWeek) = $0 { true } else { false } }
        var declared = (done ? ["$since: DateTimeOrDuration!"] : []) + teams.indices.map { "$t\($0): ID!" }
        var variables: [String: Any] = done ? ["since": ISO8601DateFormatter().string(from: since)] : [:]
        for (index, team) in teams.enumerated() { variables["t\(index)"] = team }
        for index in wanted.indices {
            guard let cursor = cursor(index) else { continue }
            declared.append("$a\(index): String")
            variables["a\(index)"] = cursor
        }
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

    /// A count's page: how many ids it holds, and the cursor of the next when there is one.
    static func page(_ alias: JSONValue?, of count: Count) -> (ids: Int, next: String?)? {
        guard var page = alias else { return nil }
        if case .person(let number) = count, number != LinearConnector.unreadInbox { page = page["assignedIssues"] ?? .null }
        guard let nodes = page["nodes"]?.items else { return nil }
        let more = page["pageInfo"]?["hasNextPage"] == .bool(true)
        return (nodes.count, more ? page["pageInfo"]?["endCursor"]?.string : nil)
    }

    /// Runs `text` and returns its `data`. Linear answers a bad token with 401; other errors come back beside what
    /// could be read, and only a request with no data at all fails.
    func query(_ text: String, variables: [String: Any] = [:]) async throws -> JSONValue {
        var request = authorized(URLRequest(url: URL(string: "https://api.linear.app/graphql")!))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": text, "variables": variables])
        return try Self.data(from: try await http.send(request, connector: .linear))
    }

    /// `request` with the person's token: the API, and the uploads (pictures in issues), which are private.
    func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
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
