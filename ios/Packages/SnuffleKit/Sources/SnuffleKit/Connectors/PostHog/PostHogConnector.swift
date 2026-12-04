import Foundation

extension ConnectorID {
    public static let posthog = ConnectorID(rawValue: "posthog")
}

/// PostHog: people, activity and events, counted the way the project's `MetricSettings` say.
public struct PostHogConnector: Connector {
    public let id = ConnectorID.posthog
    public let name = "PostHog"
    public var purpose: String { String(localized: "用户数、活跃和新增", bundle: .module) }
    public let wireName = "posthog"
    public var sendsToModel: String { String(localized: "人数和事件次数的汇总，不含任何一个用户", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-posthog", scale: 0.74)

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await PostHogOAuth.refresh(token, http: http)
    }

    /// The card's dashboard charts and the dashboards on the project's page went with it.
    public func unbound(_ project: inout Project) {
        project.cardCharts = []
        project.boards = nil
    }
}

/// The PostHog project a project reads.
public struct PostHogLink: Hashable, Sendable {
    public var connectionId: UUID
    public var projectId: Int
    public var projectName: String
    /// IANA identifier from the PostHog project; "today" starts at midnight here.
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
        switch try await fresh(connectionId, for: .posthog, force: force) {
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
