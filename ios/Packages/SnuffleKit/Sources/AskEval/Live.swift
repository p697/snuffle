import Foundation
import SnuffleKit

/// `--live=<file>`: real projects read through the app's own provider instead of the demo, for questions about what
/// actually happened. The file names each project's sources; keys come from the environment, never the file:
///
///     {"projects": [{"name": "Clawket", "github": ["p697/clawket"], "revenueCat": "RC_CLAWKET"}]}
///
/// GitHub reads with `GITHUB_TOKEN` (`gh auth token`); `revenueCat` names the variable holding that project's secret
/// key. Keep the file and the results out of the repository: they name real products and hold their numbers.
struct LiveSetup: Decodable {
    struct Source: Decodable {
        var name: String
        var github: [String]?
        var revenueCat: String?
    }

    var projects: [Source]

    func make(environment: [String: String]) async throws -> (projects: [Project], provider: LiveProvider) {
        let http = HTTPClient()
        let github = UUID()
        var credentials: [UUID: Credential] = [:]
        var projects: [Project] = []
        for source in self.projects {
            var links: [SourceLink] = []
            if let repositories = source.github, !repositories.isEmpty {
                guard let token = environment["GITHUB_TOKEN"] else { throw EvalError("\(source.name): GitHub needs GITHUB_TOKEN.") }
                credentials[github] = .oauth(OAuthToken(clientId: "askeval", accessToken: token, refreshToken: nil, expiresAt: nil))
                for name in repositories {
                    links.append(SourceLink(connector: .github, connectionId: github, resourceId: try await Self.nodeId(name, token: token), name: name))
                }
            }
            if let variable = source.revenueCat {
                guard let key = environment[variable] else { throw EvalError("\(source.name): RevenueCat needs \(variable).") }
                guard let project = try await RevenueCatClient(secretKey: key, http: http).projects().first else {
                    throw EvalError("\(source.name): the RevenueCat key reads no project.")
                }
                let account = UUID()
                credentials[account] = .token(APIToken(value: key))
                links.append(RevenueCatLink(connectionId: account, projectId: project.id, projectName: project.name).sourceLink)
            }
            // As connecting RevenueCat in the app does, its daily total counts as the revenue.
            var metrics = MetricSettings.standard
            if source.revenueCat != nil { metrics.revenue = .revenueCat }
            projects.append(Project(name: source.name, tint: .ink, links: links, metrics: metrics))
        }
        let provider = LiveProvider(tokens: TokenBroker(store: MemoryCredentialStore(credentials), http: http), http: http)
        return (projects, provider)
    }

    /// A repository's GraphQL id, which links keep.
    static func nodeId(_ name: String, token: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(name)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let id = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["node_id"] as? String else {
            throw EvalError("GitHub has no repository \(name) for this token.")
        }
        return id
    }
}
