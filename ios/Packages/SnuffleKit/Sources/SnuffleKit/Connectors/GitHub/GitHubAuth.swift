import Foundation

/// Signing in to Snuffle's GitHub App with a device code: the phone shows a code, the person enters it on
/// github.com/login/device, and the phone polls for the token. Neither getting the token nor renewing it needs a client
/// secret when the device flow issued it, so nothing secret ships in the app. The token reads only what both the person
/// and the app's installations can reach, with the app's read-only permissions.
public enum GitHubAuth {
    /// The GitHub App's public client id and its slug on github.com. Empty until the app is registered, which keeps
    /// GitHub out of the app (`GitHubConnector.isAvailable`).
    public static let clientId = ""
    public static let appSlug = ""

    /// Where the person installs the app on their account or an organization and picks its repositories.
    public static var installURL: URL? {
        appSlug.isEmpty ? nil : URL(string: "https://github.com/apps/\(appSlug)/installations/new")
    }

    /// What the person enters on GitHub, and how long the phone may wait for it.
    public struct DeviceCode: Sendable, Equatable {
        public var deviceCode: String
        public var userCode: String
        public var verificationURL: URL
        public var expiresAt: Date
        /// How long to wait between polls; GitHub asks for longer with `slow_down`.
        public var interval: TimeInterval
    }

    /// One poll's answer.
    public enum Poll: Sendable, Equatable {
        case pending
        /// Polling too fast: wait this much longer each time.
        case slowDown
        case token(OAuthToken)
        case denied
        case expired
    }

    public static func deviceCode(clientId: String = clientId, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> DeviceCode {
        let data = try await http.send(form("https://github.com/login/device/code", ["client_id": clientId]), connector: .github)
        return try parseDeviceCode(data, now: now)
    }

    public static func poll(_ code: DeviceCode, clientId: String = clientId, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> Poll {
        let data = try await http.send(form("https://github.com/login/oauth/access_token", [
            "client_id": clientId,
            "device_code": code.deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
        ]), connector: .github)
        return try parsePoll(data, clientId: clientId, now: now)
    }

    /// A fresh token for `current`: user tokens last eight hours, their refresh token six months, and each refresh
    /// replaces both.
    public static func refresh(_ current: OAuthToken, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> OAuthToken {
        guard let refreshToken = current.refreshToken else { throw SourceError.unauthorized(.github) }
        let data = try await http.send(form("https://github.com/login/oauth/access_token", [
            "client_id": current.clientId,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]), connector: .github)
        switch try parsePoll(data, clientId: current.clientId, now: now) {
        case .token(let token): return token
        // A refresh token past its six months, or revoked: the person signs in again.
        default: throw SourceError.unauthorized(.github)
        }
    }

    static func parseDeviceCode(_ data: Data, now: Date) throws -> DeviceCode {
        struct Response: Decodable {
            let device_code: String
            let user_code: String
            let verification_uri: String
            let expires_in: Double
            let interval: Double?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), let url = URL(string: response.verification_uri) else {
            throw SourceError.invalidResponse(.github, HTTPClient.detail(from: data))
        }
        return DeviceCode(
            deviceCode: response.device_code, userCode: response.user_code, verificationURL: url,
            expiresAt: now.addingTimeInterval(response.expires_in), interval: response.interval ?? 5
        )
    }

    /// GitHub answers a poll with 200 either way: a token, or an `error` saying why not yet.
    static func parsePoll(_ data: Data, clientId: String, now: Date) throws -> Poll {
        struct Response: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let error: String?
            let error_description: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw SourceError.invalidResponse(.github, HTTPClient.detail(from: data))
        }
        if let access = response.access_token {
            return .token(OAuthToken(
                clientId: clientId, accessToken: access, refreshToken: response.refresh_token,
                // A minute early, so a read never starts with a token about to lapse.
                expiresAt: response.expires_in.map { now.addingTimeInterval($0 - 60) }
            ))
        }
        switch response.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "access_denied": return .denied
        case "expired_token", "token_expired": return .expired
        default: throw SourceError.forbidden(.github, response.error_description ?? response.error ?? "no token")
        }
    }

    private static func form(_ url: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = FormBody.encode(fields)
        return request
    }
}
