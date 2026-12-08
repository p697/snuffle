import Foundation
import SnuffleKit

/// `--live=<file>`: real projects read through the app's own provider instead of the demo, for questions about what
/// actually happened. The file names each project's sources; keys come from the environment, never the file:
///
///     {"projects": [{"name": "Clawket", "github": ["p697/clawket"], "revenueCat": "RC_CLAWKET",
///       "posthog": {"host": "https://us.posthog.com", "project": 1234, "key": "POSTHOG_CLAWKET"}}]}
///
/// GitHub reads with `GITHUB_TOKEN` (`gh auth token`); `revenueCat` and `posthog.key` name the variables holding that
/// project's secret key or personal API key (`query:read` is enough). PostHog's time zone is read from the project
/// when the key may, else `posthog.timeZone`, else UTC. Keep the file and the results out of the repository: they name real products and hold their numbers.
struct LiveSetup: Decodable {
    struct Source: Decodable {
        var name: String
        var github: [String]?
        var revenueCat: String?
        var stripe: String?
        var posthog: PostHog?
    }

    struct PostHog: Decodable {
        var host: String
        var project: Int
        var key: String
        var timeZone: String?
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
            if let variable = source.stripe {
                guard let key = environment[variable], StripeClient.accepts(key) else { throw EvalError("\(source.name): Stripe needs a restricted key in \(variable).") }
                let account = try await StripeClient(key: key, http: http).verify()
                let connection = UUID()
                credentials[connection] = .token(APIToken(value: key))
                links.append(account.link(connectionId: connection, sandbox: StripeClient.isSandboxKey(key)))
            }
            if let posthog = source.posthog {
                guard let key = environment[posthog.key], let host = URL(string: posthog.host) else {
                    throw EvalError("\(source.name): PostHog needs \(posthog.key) and a host.")
                }
                let account = UUID()
                credentials[account] = .token(APIToken(host: posthog.host, value: key))
                let client = PostHogClient(host: host, http: http) { key }
                let zone = (try? await client.settings(projectId: posthog.project))?.timeZone ?? posthog.timeZone ?? "UTC"
                links.append(PostHogLink(connectionId: account, projectId: posthog.project, projectName: source.name, timeZone: zone).sourceLink)
            }
            // As connecting RevenueCat in the app does, its daily total counts as the revenue.
            var metrics = MetricSettings.standard
            if source.revenueCat != nil { metrics.revenue = .revenueCat }
            else if source.stripe != nil { metrics.revenue = .stripe }
            projects.append(Project(name: source.name, tint: .ink, links: links, metrics: metrics))
        }
        let provider = LiveProvider(tokens: TokenBroker(store: MemoryCredentialStore(credentials), http: http), http: http)
        // As the app's first refresh does, PostHog's surfaces (web, extension, each app SDK) are found before counting,
        // an event carrying money counts as revenue while no billing source does (`Project.adoptRevenue`), and the payment
        // events are found (`AppModel.findPayments`).
        for index in projects.indices where projects[index].posthog != nil {
            let found = try await provider.surfaces(for: projects[index], detecting: true).surfaces
            if !found.isEmpty { projects[index].metrics.surfaces = found }
            // A large project's scan can time out; the app looks again after the next refresh, so try a few times.
            for attempt in 1...3 {
                do {
                    projects[index].adoptRevenue(try await provider.revenueEvents(for: projects[index]))
                    break
                } catch where attempt < 3 {}
            }
            projects[index].payments = PaymentEvents(events: try await provider.paymentEvents(for: projects[index]), checkedAt: Date())
        }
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
