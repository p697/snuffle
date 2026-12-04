import Foundation

// How builds before connectors (December 2026) saved accounts, links and credentials. Each is read once and saved
// again in today's shape: the workspace on the app's next save, a credential as soon as it is read
// (`KeychainCredentialStore`). Delete this file once those builds are out of use.

/// A credential in the shape of the old closed enum, one case per service.
struct LegacyCredential: Decodable {
    var credential: Credential

    private enum Keys: String, CodingKey { case posthogOAuth, posthogPersonalKey, revenueCat, appStoreConnect, googleOAuth }
    private enum Wrapped: String, CodingKey { case value = "_0" }
    private enum Fields: String, CodingKey { case host, key, secretKey }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if container.contains(.posthogOAuth) {
            let token = try container.nestedContainer(keyedBy: Wrapped.self, forKey: .posthogOAuth).decode(OAuthToken.self, forKey: .value)
            credential = .oauth(token)
        } else if container.contains(.googleOAuth) {
            let token = try container.nestedContainer(keyedBy: Wrapped.self, forKey: .googleOAuth).decode(OAuthToken.self, forKey: .value)
            credential = .oauth(token)
        } else if container.contains(.posthogPersonalKey) {
            let fields = try container.nestedContainer(keyedBy: Fields.self, forKey: .posthogPersonalKey)
            credential = .token(APIToken(host: try fields.decode(String.self, forKey: .host), value: try fields.decode(String.self, forKey: .key)))
        } else if container.contains(.revenueCat) {
            let fields = try container.nestedContainer(keyedBy: Fields.self, forKey: .revenueCat)
            credential = .token(APIToken(value: try fields.decode(String.self, forKey: .secretKey)))
        } else {
            credential = .signingKey(try container.decode(SigningKey.self, forKey: .appStoreConnect))
        }
    }
}

/// An account as the workspace saved it, under `accounts`.
struct LegacyAccount: Decodable {
    var id: UUID
    var platform: ConnectorID
    var title: String
    var subtitle: String
    var createdAt: Date

    var connection: Connection {
        Connection(id: id, connector: platform, title: title, subtitle: subtitle, createdAt: createdAt)
    }
}

/// A project's four links, one field per service, as saved before connectors.
struct LegacyLinks: Decodable {
    struct PostHog: Decodable {
        var accountId: UUID
        var projectId: Int
        var projectName: String
        var timeZone: String
        var baseCurrency: String?
    }

    struct RevenueCat: Decodable {
        var accountId: UUID
        var projectId: String
        var projectName: String
    }

    struct AppStore: Decodable {
        var accountId: UUID?
        var appId: String
        var appName: String
        var bundleId: String
        var countries: [String]?
    }

    struct GooglePlay: Decodable {
        var accountId: UUID
        var packageName: String
    }

    var posthog: PostHog?
    var revenueCat: RevenueCat?
    var appStore: AppStore?
    var googlePlay: GooglePlay?

    var links: [SourceLink] {
        [
            posthog.map { PostHogLink(connectionId: $0.accountId, projectId: $0.projectId, projectName: $0.projectName, timeZone: $0.timeZone, baseCurrency: $0.baseCurrency).sourceLink },
            revenueCat.map { RevenueCatLink(connectionId: $0.accountId, projectId: $0.projectId, projectName: $0.projectName).sourceLink },
            appStore.map { AppStoreLink(connectionId: $0.accountId, appId: $0.appId, appName: $0.appName, bundleId: $0.bundleId, countries: $0.countries ?? []).sourceLink },
            googlePlay.map { GooglePlayLink(connectionId: $0.accountId, packageName: $0.packageName).sourceLink }
        ].compactMap { $0 }
    }
}
