import Foundation

/// The secret part of a connection, in the shape the service hands it out: three shapes cover every service, so a new
/// connector adds no case. Kept in the Keychain under the connection's id (`CredentialStore`), never in the workspace.
public enum Credential: Sendable, Equatable {
    /// Signed in on the service's own page with OAuth.
    case oauth(OAuthToken)
    /// A key or token the person pasted.
    case token(APIToken)
    /// A private key that signs short-lived tokens: App Store Connect's .p8 file.
    case signingKey(SigningKey)
}

public struct OAuthToken: Codable, Sendable, Equatable {
    /// The service's address when it runs more than one, e.g. "https://eu.posthog.com"; nil when it has one.
    public var host: String?
    /// The account and environment bound to a Stripe grant. Absent on earlier credentials.
    public var accountRef: String?
    public var clientId: String
    public var accessToken: String?
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(host: String? = nil, clientId: String, accessToken: String?, refreshToken: String?, expiresAt: Date?) {
        self.host = host
        self.clientId = clientId
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Needs renewing before use: no access token yet, or one past its expiry.
    public func isStale(at now: Date) -> Bool {
        accessToken == nil || expiresAt.map { $0 < now } ?? false
    }
}

public struct APIToken: Codable, Sendable, Equatable {
    /// The service's address when it runs more than one; nil when it has one.
    public var host: String?
    public var value: String

    public init(host: String? = nil, value: String) {
        self.host = host
        self.value = value
    }
}

public struct SigningKey: Codable, Sendable, Equatable {
    public var issuerId: String
    public var keyId: String
    public var privateKeyPEM: String

    public init(issuerId: String, keyId: String, privateKeyPEM: String) {
        self.issuerId = issuerId
        self.keyId = keyId
        self.privateKeyPEM = privateKeyPEM
    }
}

extension Credential: Codable {
    enum CodingKeys: String, CodingKey {
        case oauth, token, signingKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let token = try container.decodeIfPresent(OAuthToken.self, forKey: .oauth) {
            self = .oauth(token)
        } else if let token = try container.decodeIfPresent(APIToken.self, forKey: .token) {
            self = .token(token)
        } else if let key = try container.decodeIfPresent(SigningKey.self, forKey: .signingKey) {
            self = .signingKey(key)
        } else {
            self = try LegacyCredential(from: decoder).credential
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .oauth(let token): try container.encode(token, forKey: .oauth)
        case .token(let token): try container.encode(token, forKey: .token)
        case .signingKey(let key): try container.encode(key, forKey: .signingKey)
        }
    }

    /// Single-pass decode that reports whether the data used the pre-connector legacy shape without a second parse.
    struct Decoded: Decodable {
        let credential: Credential
        let isLegacy: Bool

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let token = try container.decodeIfPresent(OAuthToken.self, forKey: .oauth) {
                credential = .oauth(token)
                isLegacy = false
            } else if let token = try container.decodeIfPresent(APIToken.self, forKey: .token) {
                credential = .token(token)
                isLegacy = false
            } else if let key = try container.decodeIfPresent(SigningKey.self, forKey: .signingKey) {
                credential = .signingKey(key)
                isLegacy = false
            } else {
                credential = try LegacyCredential(from: decoder).credential
                isLegacy = true
            }
        }
    }

    /// Whether `data` holds a credential the way builds before connectors saved it, to be saved again in this shape.
    static func isLegacy(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Decoded.self, from: data).isLegacy) ?? false
    }
}
