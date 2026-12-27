import Foundation
import Synchronization

extension ConnectorID {
    public static let posthog = ConnectorID(rawValue: "posthog")
}

/// PostHog: people, activity and events, counted the way the project's `MetricSettings` say.
public struct PostHogConnector: Connector {
    public let id = ConnectorID.posthog
    public let name = "PostHog"
    public var purpose: String { String(localized: "用户数、活跃和新增", bundle: .module) }
    public let wireName = "posthog"
    public var sendsToModel: String { String(localized: "你问到的数字、图表和看板；问题需要时也有单个用户的事件", bundle: .module) }
    public var writes: String? { String(localized: "按你的话建图表、看板和注释；改动或删除已有的、改项目设置，先问你", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-posthog", scale: 0.74)

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await PostHogOAuth.refresh(token, http: http)
    }

    /// The card's dashboard charts and the dashboards on the project's page went with it.
    public func unbound(_ project: inout Project) {
        project.cardCharts = []
        project.boards = nil
        project.payments = nil
    }
}

/// The PostHog project a project reads.
public struct PostHogLink: Hashable, Sendable {
    public var connectionId: UUID
    public var projectId: Int
    public var projectName: String
    /// Original IANA identifier from PostHog, independent of the local reporting preference.
    public var timeZone: String
    /// The PostHog project's base currency ("USD"), which its revenue charts count in; read with each refresh.
    public var baseCurrency: String?

    public init(connectionId: UUID, projectId: Int, projectName: String, timeZone: String, baseCurrency: String? = nil) {
        self.connectionId = connectionId
        self.projectId = projectId
        self.projectName = projectName
        self.timeZone = timeZone
        self.baseCurrency = baseCurrency
    }

    init?(_ link: SourceLink) {
        guard let connectionId = link.connectionId, let projectId = Int(link.resourceId) else { return nil }
        self.init(
            connectionId: connectionId, projectId: projectId, projectName: link.name,
            timeZone: link.details["timeZone"]?.string ?? "UTC", baseCurrency: link.details["baseCurrency"]?.string
        )
    }

    public var sourceLink: SourceLink {
        var details: [String: JSONValue] = ["timeZone": .string(timeZone)]
        if let baseCurrency { details["baseCurrency"] = .string(baseCurrency) }
        return SourceLink(connector: .posthog, connectionId: connectionId, resourceId: String(projectId), name: projectName, details: details)
    }
}

extension Project {
    public var posthog: PostHogLink? {
        get { link(.posthog).flatMap(PostHogLink.init) }
        set { setLink(.posthog, newValue?.sourceLink) }
    }
}

extension TokenBroker {
    /// PostHog's address and a bearer token for it: the OAuth access token, or the personal key.
    public func posthogToken(_ connectionId: UUID, force: Bool = false) async throws -> (host: URL, token: String) {
        try await fresh(connectionId, for: .posthog, force: force).posthogAccess()
    }

    public func posthogClient(_ connectionId: UUID, http: HTTPClient = HTTPClient()) async throws -> PostHogClient {
        let grant = try await fresh(connectionId, for: .posthog)
        let (host, access) = try grant.posthogAccess()
        guard case .oauth = grant else { return PostHogClient(host: host, http: http) { access } }

        let cached = Mutex(access)
        var client = PostHogClient(host: host, http: http) { cached.withLock { $0 } }
        client.renewAccess = { rejected in
            let next = try await self.renewPostHogAccess(connectionId, rejected: rejected, host: host)
            cached.withLock { $0 = next }
            return next
        }
        return client
    }

    private func renewPostHogAccess(_ id: UUID, rejected: String, host: URL) async throws -> String {
        let current = try credential(id, for: .posthog)
        guard case .oauth = current else { throw SourceError.unauthorized(.posthog) }
        let access = try current.posthogAccess()
        guard access.host == host else { throw SourceError.unauthorized(.posthog) }
        // Another query may already have renewed the token that this one presented.
        if "Bearer \(access.token)" != rejected { return access.token }
        let renewed = try await fresh(id, for: .posthog, force: true)
        guard case .oauth = renewed else { throw SourceError.unauthorized(.posthog) }
        let next = try renewed.posthogAccess()
        guard next.host == host else { throw SourceError.unauthorized(.posthog) }
        return next.token
    }
}

private extension Credential {
    func posthogAccess() throws -> (host: URL, token: String) {
        switch self {
        case .oauth(let token):
            guard let host = token.host.flatMap(URL.init(string:)), let access = token.accessToken else { break }
            return (host, access)
        case .token(let key):
            guard let host = key.host.flatMap(URL.init(string:)) else { break }
            return (host, key.value)
        case .signingKey:
            break
        }
        throw SourceError.missingCredential(.posthog)
    }
}
