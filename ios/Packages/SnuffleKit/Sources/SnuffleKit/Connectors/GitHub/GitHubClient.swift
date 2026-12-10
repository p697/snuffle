import Foundation

/// GitHub through the person's user token: the repositories the app was installed on, and every number a refresh shows
/// in one GraphQL request, however many repositories and projects there are (GraphQL allows 5,000 points an hour; this
/// costs one).
public struct GitHubClient: Sendable {
    let http: HTTPClient
    let token: String

    public init(http: HTTPClient = HTTPClient(), token: String) {
        self.http = http
        self.token = token
    }

    /// A repository a project can read, by the id GraphQL gives it, which stays the same when it is renamed or moved.
    public struct Repository: Sendable, Hashable, Identifiable {
        public var id: String
        /// "owner/name", as GitHub writes it now.
        public var fullName: String
        public var isPrivate: Bool
        public var pushedAt: Date?

        public init(id: String, fullName: String, isPrivate: Bool = false, pushedAt: Date? = nil) {
            self.id = id
            self.fullName = fullName
            self.isPrivate = isPrivate
            self.pushedAt = pushedAt
        }

        /// The account or organization it belongs to.
        public var owner: String { fullName.split(separator: "/").first.map(String.init) ?? "" }
        /// The part after the owner.
        public var name: String { fullName.split(separator: "/").last.map(String.init) ?? fullName }

        /// `repositories` narrowed to `owner` and to names holding every word of `query`, letters and digits only, so
        /// "lumen ios" finds lumen-ios; those in `first` lead, each part keeping its order.
        public static func narrow(_ repositories: [Repository], query: String, owner: String?, first: Set<String>) -> [Repository] {
            let words = query.split(whereSeparator: \.isWhitespace).map { Project.comparable(String($0)) }.filter { !$0.isEmpty }
            let matching = repositories.filter { repository in
                if let owner, repository.owner != owner { return false }
                let name = Project.comparable(repository.fullName)
                return words.allSatisfy(name.contains)
            }
            return matching.filter { first.contains($0.id) } + matching.filter { !first.contains($0.id) }
        }
    }

    /// One read of everything: each repository's counts by its id (missing when GitHub no longer shows it), and the
    /// person's own when asked.
    public struct Counts: Sendable, Equatable {
        public var repositories: [String: [String: Reading]] = [:]
        public var personal: [String: Reading] = [:]
    }

    /// The person's login, the connection's name.
    public func login() async throws -> String {
        struct User: Decodable { let login: String }
        return try await http.decode(User.self, rest("user"), connector: .github).login
    }

    /// Every repository the token reaches through the app's installations, most recently pushed first. Empty until
    /// the person installs the app somewhere (`GitHubAuth.installURL`).
    public func repositories() async throws -> [Repository] {
        struct Installations: Decodable {
            struct Installation: Decodable { let id: Int }
            let installations: [Installation]
        }
        struct Page: Decodable, Sendable {
            struct Repo: Decodable, Sendable {
                let node_id: String
                let full_name: String
                let `private`: Bool
                let pushed_at: String?
            }
            let total_count: Int
            let repositories: [Repo]
        }
        let installations = try await http.decode(Installations.self, rest("user/installations", ["per_page": "100"]), connector: .github).installations
        @Sendable func page(_ installation: Int, _ number: Int) async throws -> Page {
            try await http.decode(Page.self, rest("user/installations/\(installation)/repositories", ["per_page": "100", "page": String(number)]), connector: .github)
        }
        // Every installation's first page at once, then the pages each still has (a hundred a page, ten pages at
        // most: more than anyone picks from a phone), so hundreds of repositories read in two round trips, eight
        // requests at a time.
        let firsts = try await Self.concurrently(installations.map(\.id)) { (installation: $0, page: try await page($0, 1)) }
        let later = firsts.flatMap { first in
            (1..<min(10, (first.page.total_count + 99) / 100)).map { (installation: first.installation, number: $0 + 1) }
        }
        let more = try await Self.concurrently(later) { try await page($0.installation, $0.number) }
        let repositories = (firsts.map(\.page) + more).flatMap(\.repositories).map {
            Repository(id: $0.node_id, fullName: $0.full_name, isPrivate: $0.private, pushedAt: $0.pushed_at.flatMap(ISO8601.parse))
        }
        var seen = Set<String>()
        return repositories.filter { seen.insert($0.id).inserted }
            .sorted { ($0.pushedAt ?? .distantPast, $1.fullName) > ($1.pushedAt ?? .distantPast, $0.fullName) }
    }

    /// `work` on every item, `width` at a time, in no particular order.
    static func concurrently<Item: Sendable, Result: Sendable>(_ items: [Item], width: Int = 8, _ work: @escaping @Sendable (Item) async throws -> Result) async throws -> [Result] {
        var results: [Result] = []
        for start in stride(from: 0, to: items.count, by: width) {
            results += try await withThrowingTaskGroup(of: Result.self) { group in
                for item in items[start..<min(start + width, items.count)] { group.addTask { try await work(item) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
        }
        return results
    }

    /// The counts of `repositories` (GraphQL ids), commits since `since` on each default branch, and, when `personal`,
    /// the pull requests waiting for the person's review and the issues assigned to them, across every repository
    /// the token reaches.
    public func counts(repositories: [String], personal: Bool, since: Date) async throws -> Counts {
        let request = try graphqlRequest(Self.countsQuery(personal: personal), variables: ["ids": repositories, "since": ISO8601DateFormatter().string(from: since)])
        return try Self.parseCounts(try await http.send(request, connector: .github))
    }

    static func countsQuery(personal: Bool) -> String {
        var query = """
        query($ids: [ID!]!, $since: GitTimestamp!) {
          nodes(ids: $ids) {
            ... on Repository {
              id
              pullRequests(states: OPEN) { totalCount }
              issues(states: OPEN) { totalCount }
              defaultBranchRef { target { ... on Commit { history(since: $since) { totalCount } } } }
            }
          }
        """
        if personal {
            query += """

              reviews: search(type: ISSUE, query: "is:pr is:open review-requested:@me archived:false", first: 0) { issueCount }
              assigned: search(type: ISSUE, query: "is:issue is:open assignee:@me archived:false", first: 0) { issueCount }
            """
        }
        return query + "\n}"
    }

    /// A repository GitHub no longer shows is left out.
    static func parseCounts(_ data: Data) throws -> Counts {
        let body = try Self.data(from: data)
        var counts = Counts()
        for node in body["nodes"]?.items ?? [] {
            guard let id = node["id"]?.string else { continue }
            var readings: [String: Reading] = [:]
            if let open = node["pullRequests"]?["totalCount"]?.double { readings[GitHubConnector.openPullRequests] = Reading(open) }
            if let open = node["issues"]?["totalCount"]?.double { readings[GitHubConnector.openIssues] = Reading(open) }
            // An empty repository has no default branch, so no commits to count.
            readings[GitHubConnector.commitsToday] = Reading(node["defaultBranchRef"]?["target"]?["history"]?["totalCount"]?.double ?? 0)
            counts.repositories[id] = readings
        }
        if let reviews = body["reviews"]?["issueCount"]?.double { counts.personal[GitHubConnector.reviewRequests] = Reading(reviews) }
        if let assigned = body["assigned"]?["issueCount"]?.double { counts.personal[GitHubConnector.assignedIssues] = Reading(assigned) }
        return counts
    }

    /// Runs a GraphQL query and returns its `data`.
    func graphql(_ query: String, variables: [String: Any] = [:]) async throws -> JSONValue {
        try Self.data(from: try await http.send(try graphqlRequest(query, variables: variables), connector: .github))
    }

    private func graphqlRequest(_ query: String, variables: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        request.httpMethod = "POST"
        request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return request
    }

    /// A response's `data`. A node GitHub no longer shows (deleted, or taken off the installation) comes back null with
    /// a NOT_FOUND or FORBIDDEN error beside the rest, so only a response with no data at all fails.
    static func data(from body: Data) throws -> JSONValue {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            throw SourceError.invalidResponse(.github, HTTPClient.detail(from: body))
        }
        guard let data = object["data"], data != .null else {
            if object["errors"]?.items?.contains(where: { $0["type"]?.string == "RATE_LIMITED" }) == true {
                throw SourceError.rateLimited(.github)
            }
            throw SourceError.http(.github, 200, object["errors"]?.items?.first?["message"]?.string ?? HTTPClient.detail(from: body))
        }
        return data
    }

    func rest(_ path: String, _ query: [String: String] = [:]) -> URLRequest {
        let url = URL(string: "https://api.github.com/\(path)")!.appendingQuery(query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }
}
