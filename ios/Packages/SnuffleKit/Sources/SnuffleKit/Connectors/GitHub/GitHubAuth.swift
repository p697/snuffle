import Foundation

/// Signing in to Snuffle's GitHub App on GitHub's own page, with PKCE, back to the app through snuffle.ai. The token
/// reads only what both the person and the app's installations can reach, with the app's read-only permissions.
///
/// GitHub requires the app's client secret to turn the code into a token, even with PKCE, and to refresh a token got
/// this way. So the secret ships inside the app, put in at build time from the owner's Keychain and never committed
/// (`scripts/ios-secrets.sh`). Anyone can dig it out of the app, which buys them little: codes only come back to
/// snuffle.ai, which opens only this app, and PKCE ties each code to the phone that asked for it. Tokens still never
/// leave the phone. Older connections signed in with a device code, whose tokens refresh without the secret.
public enum GitHubAuth {
    /// Snuffle's GitHub App (github.com/apps/snuffle-ai): its public client id.
    public static let clientId = "Iv23liwlZO366gkJhnVt"
    /// An https redirect on snuffle.ai, back to the app through the webcredentials association, as Linear's. It is
    /// also the app's Setup URL, where GitHub returns after the app is installed or its repositories change.
    public static let callbackHost = "snuffle.ai"
    public static let callbackPath = "/oauth/github"
    public static let redirectURI = "https://\(callbackHost)\(callbackPath)"

    /// Where the person installs the app on their account or an organization and picks its repositories.
    public static let installURL = URL(string: "https://github.com/apps/snuffle-ai/installations/new")!

    /// The client secret this build carries, from Info.plist; nil in a build made without it, which cannot sign in.
    public static var clientSecret: String? {
        (Bundle.main.object(forInfoDictionaryKey: "SnuffleGitHubClientSecret") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func authorizeURL(pkce: PKCE) -> URL {
        URL(string: "https://github.com/login/oauth/authorize")!.appendingQuery([
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
    }

    /// Reads the authorization code from the redirect, rejecting a mismatched or duplicated state.
    public static func code(from callback: URL, pkce: PKCE) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let states = items.filter { $0.name == "state" }
        guard !pkce.state.isEmpty, states.count == 1, states[0].value == pkce.state else {
            throw SourceError.invalidResponse(.github, "callback without code")
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw SourceError.forbidden(.github, error == "access_denied" ? String(localized: "你取消了授权", bundle: .module) : error)
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw SourceError.invalidResponse(.github, "callback without code")
        }
        return code
    }

    public static func exchange(code: String, pkce: PKCE, secret: String, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> OAuthToken {
        let data = try await http.send(form([
            "client_id": clientId,
            "client_secret": secret,
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": pkce.verifier
        ]), connector: .github)
        if let token = try parseToken(data, clientId: clientId, now: now) { return token }
        throw SourceError.forbidden(.github, HTTPClient.detail(from: data))
    }

    /// A fresh token for `current`: user tokens last eight hours, their refresh token six months, and each refresh
    /// replaces both. The secret goes along when the build has it; a device-code token refreshes without it.
    public static func refresh(_ current: OAuthToken, secret: String? = clientSecret, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> OAuthToken {
        guard let refreshToken = current.refreshToken else { throw SourceError.unauthorized(.github) }
        var fields = ["client_id": current.clientId, "grant_type": "refresh_token", "refresh_token": refreshToken]
        fields["client_secret"] = secret
        // GitHub answers a refused refresh (`bad_refresh_token`: past its six months, or revoked) with an error and
        // a 200: the person signs in again.
        guard let token = try parseToken(try await http.send(form(fields), connector: .github), clientId: current.clientId, now: now) else {
            throw SourceError.unauthorized(.github)
        }
        return token
    }

    /// GitHub answers the token endpoint with 200 either way: a token, or an `error` saying why not (nil here).
    static func parseToken(_ data: Data, clientId: String, now: Date) throws -> OAuthToken? {
        struct Response: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let error: String?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.access_token != nil || response.error != nil else {
            throw SourceError.invalidResponse(.github, HTTPClient.detail(from: data))
        }
        return response.access_token.map { access in
            OAuthToken(
                clientId: clientId, accessToken: access, refreshToken: response.refresh_token,
                // A minute early, so a read never starts with a token about to lapse.
                expiresAt: response.expires_in.map { now.addingTimeInterval($0 - 60) }
            )
        }
    }

    private static func form(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://github.com/login/oauth/access_token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = FormBody.encode(fields)
        return request
    }
}
