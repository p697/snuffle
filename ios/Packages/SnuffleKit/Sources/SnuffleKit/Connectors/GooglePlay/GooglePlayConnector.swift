import Foundation

extension ConnectorID {
    public static let googlePlay = ConnectorID(rawValue: "googlePlay")
}

/// Google Play: reviews and replies, Android vitals, and the public listing's ratings.
public struct GooglePlayConnector: Connector {
    public let id = ConnectorID.googlePlay
    public let name = "Google Play"
    public var purpose: String { String(localized: "安卓评论和回复", bundle: .module) }
    public let wireName = "google_play"
    public let logo = ConnectorLogo(asset: "logo-googleplay", scale: 0.56)

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await GoogleOAuth.refresh(token, http: http)
    }
}

/// The Google Play app a project reads, by its package name.
public struct GooglePlayLink: Hashable, Sendable {
    public var connectionId: UUID
    public var packageName: String

    public init(connectionId: UUID, packageName: String) {
        self.connectionId = connectionId
        self.packageName = packageName
    }

    init?(_ link: SourceLink) {
        guard let connectionId = link.connectionId else { return nil }
        self.init(connectionId: connectionId, packageName: link.resourceId)
    }

    public var sourceLink: SourceLink {
        SourceLink(connector: .googlePlay, connectionId: connectionId, resourceId: packageName, name: packageName)
    }
}

extension Project {
    public var googlePlay: GooglePlayLink? {
        get { link(.googlePlay).flatMap(GooglePlayLink.init) }
        set { setLink(.googlePlay, newValue?.sourceLink) }
    }
}

extension TokenBroker {
    public func googleToken(_ connectionId: UUID, force: Bool = false) async throws -> String {
        guard case .oauth(let token) = try await fresh(connectionId, for: .googlePlay, force: force), let access = token.accessToken else {
            throw SourceError.missingCredential(.googlePlay)
        }
        return access
    }
}
