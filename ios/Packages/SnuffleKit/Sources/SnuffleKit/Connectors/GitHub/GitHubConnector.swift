import Foundation

extension ConnectorID {
    public static let github = ConnectorID(rawValue: "github")
}

/// GitHub: the repositories a product is built in, read through Snuffle's GitHub App with read-only permissions. A
/// product's card can show its open pull requests and issues and today's commits, added up over its repositories; 待你处理
/// shows the pull requests waiting for the person's review and the issues assigned to them, wherever they are.
public struct GitHubConnector: Connector, ReadsNumbers {
    public let id = ConnectorID.github
    public let name = "GitHub"
    public var purpose: String { String(localized: "PR、issue 和提交", bundle: .module) }
    public let wireName = "github"
    public var sendsToModel: String { String(localized: "PR、issue 和提交的数量，不含代码", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-github", scale: 0.62)

    public static let openPullRequests = "github.open_prs"
    public static let openIssues = "github.open_issues"
    public static let commitsToday = "github.commits_today"
    public static let reviewRequests = "github.review_requests"
    public static let assignedIssues = "github.assigned_issues"

    /// Whether the app can sign in to GitHub: once Snuffle's GitHub App is registered (`GitHubAuth.clientId`).
    public static var isAvailable: Bool { !GitHubAuth.clientId.isEmpty }

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await GitHubAuth.refresh(token, http: http)
    }

    public var numbers: [NumberSpec] {
        [
            NumberSpec(
                id: Self.openPullRequests, connector: id, shelf: .code, better: .down,
                title: String(localized: "未合 PR", bundle: .module),
                detail: { String(localized: "GitHub · \(Self.repositories($0)) 还没合并的 PR", bundle: .module) }
            ),
            NumberSpec(
                id: Self.openIssues, connector: id, shelf: .code, better: .down,
                title: String(localized: "未关 issue", bundle: .module),
                detail: { String(localized: "GitHub · \(Self.repositories($0)) 还开着的 issue", bundle: .module) }
            ),
            NumberSpec(
                // More commits is neither good nor bad news.
                id: Self.commitsToday, connector: id, shelf: .code, rise: .ignore,
                title: String(localized: "今日提交", bundle: .module),
                detail: { String(localized: "GitHub · \(Self.repositories($0)) 默认分支今天的提交", bundle: .module) }
            ),
            NumberSpec(
                id: Self.reviewRequests, connector: id, owner: .person, shelf: .code, better: .down,
                title: String(localized: "等你 review", bundle: .module),
                link: URL(string: "https://github.com/pulls/review-requested"),
                detail: { _ in String(localized: "GitHub · 请你 review 还没合并的 PR", bundle: .module) }
            ),
            NumberSpec(
                id: Self.assignedIssues, connector: id, owner: .person, shelf: .code, better: .down,
                title: String(localized: "指派给你", bundle: .module),
                link: URL(string: "https://github.com/issues/assigned"),
                detail: { _ in String(localized: "GitHub · 指派给你还开着的 issue", bundle: .module) }
            )
        ]
    }

    /// "lumen/app、lumen/web": what a project's numbers are added up over.
    static func repositories(_ project: Project) -> String {
        project.links(.github).map(\.name).formatted(.list(type: .and))
    }

    /// A product's open work, the two numbers someone building it checks first.
    public var cardRow: [String] { [Self.openPullRequests, Self.openIssues] }

    public func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues {
        guard let connectionId = request.connectionId else { return NumberValues() }
        return try await context.tokens.withGitHub(connectionId, http: context.http) { client in
            // Today as the phone counts it; a project's own time zone is PostHog's, which GitHub does not know.
            let counts = try await client.counts(
                repositories: request.links.keys.map(\.resourceId), personal: !request.personal.isEmpty,
                since: Calendar.current.startOfDay(for: context.now)
            )
            var values = NumberValues(personal: counts.personal.filter { request.personal.contains($0.key) })
            for (link, wanted) in request.links {
                guard let read = counts.repositories[link.resourceId] else { continue }
                values.links[link.id] = read.filter { wanted.contains($0.key) }
            }
            return values
        }
    }

    /// Made-up counts that stay the same through a day and differ by repository.
    public func demo(_ request: NumberRequest, at now: Date) -> NumberValues {
        let day = Int(now.timeIntervalSince1970 / 86_400)
        func count(_ seed: String, _ range: ClosedRange<Int>) -> Double {
            let hash = (seed + String(day)).utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0x7fff_ffff }
            return Double(range.lowerBound + hash % (range.count))
        }
        var values = NumberValues()
        for (link, wanted) in request.links {
            values.links[link.id] = [
                Self.openPullRequests: Reading(count(link.resourceId + "pr", 2...9)),
                Self.openIssues: Reading(count(link.resourceId + "issue", 8...40)),
                Self.commitsToday: Reading(count(link.resourceId + "commit", 0...12))
            ].filter { wanted.contains($0.key) }
        }
        values.personal = [Self.reviewRequests: Reading(count("review", 1...3)), Self.assignedIssues: Reading(count("assigned", 0...4))]
            .filter { request.personal.contains($0.key) }
        return values
    }
}

extension TokenBroker {
    /// Runs a GitHub call, once more with a renewed token after a 401.
    public nonisolated func withGitHub<T: Sendable>(_ connectionId: UUID, http: HTTPClient, _ body: @Sendable (GitHubClient) async throws -> T) async throws -> T {
        try await using(connectionId, for: .github) { credential in
            guard case .oauth(let token) = credential, let access = token.accessToken else { throw SourceError.missingCredential(.github) }
            return try await body(GitHubClient(http: http, token: access))
        }
    }
}
