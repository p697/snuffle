import Foundation

/// Signing in to Linear with PKCE: Snuffle's Linear app is public, so neither the code exchange nor a refresh needs a
/// client secret, and nothing secret ships in the app. A token reads one workspace, the one picked on Linear's consent
/// page, with read-only access. It lasts a day; each refresh replaces it and its refresh token.
public enum LinearAuth {
    /// Snuffle's Linear OAuth app: its public client id.
    public static let clientId = "4ad489a1db85674f625d97219c70a480"
    /// An https redirect on snuffle.ai, back to the app through the webcredentials association, as PostHog's.
    public static let callbackHost = "snuffle.ai"
    public static let callbackPath = "/oauth/linear"
    public static let redirectURI = "https://\(callbackHost)\(callbackPath)"

    /// Always shows Linear's consent page, where the person picks the workspace, rather than going straight back
    /// with the last one.
    public static func authorizeURL(pkce: PKCE) -> URL {
        URL(string: "https://linear.app/oauth/authorize")!.appendingQuery([
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "read"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "consent")
        ])
    }

    /// Reads the authorization code from the redirect, rejecting a mismatched or duplicated state.
    public static func code(from callback: URL, pkce: PKCE) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let states = items.filter { $0.name == "state" }
        guard !pkce.state.isEmpty, states.count == 1, states[0].value == pkce.state else {
            throw SourceError.invalidResponse(.linear, "callback without code")
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw SourceError.forbidden(.linear, error == "access_denied" ? String(localized: "你取消了授权", bundle: .module) : error)
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw SourceError.invalidResponse(.linear, "callback without code")
        }
        return code
    }

    public static func exchange(code: String, pkce: PKCE, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> OAuthToken {
        try await token([
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientId,
            "redirect_uri": redirectURI,
            "code_verifier": pkce.verifier
        ], http: http, now: now)
    }

    public static func refresh(_ current: OAuthToken, http: HTTPClient = HTTPClient(), now: Date = Date()) async throws -> OAuthToken {
        guard let refreshToken = current.refreshToken else { throw SourceError.unauthorized(.linear) }
        do {
            return try await token(["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": current.clientId], http: http, now: now)
        } catch SourceError.http(_, 400, _) {
            // invalid_grant: the refresh token expired or the person revoked the app. They sign in again.
            throw SourceError.unauthorized(.linear)
        }
    }

    private static func token(_ form: [String: String], http: HTTPClient, now: Date) async throws -> OAuthToken {
        var request = URLRequest(url: URL(string: "https://api.linear.app/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormBody.encode(form)
        return try parseToken(try await http.send(request, connector: .linear), clientId: form["client_id"] ?? clientId, now: now)
    }

    static func parseToken(_ data: Data, clientId: String, now: Date) throws -> OAuthToken {
        struct Response: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Double?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw SourceError.invalidResponse(.linear, HTTPClient.detail(from: data))
        }
        return OAuthToken(
            clientId: clientId, accessToken: response.access_token, refreshToken: response.refresh_token,
            // A minute early, so a read never starts with a token about to lapse.
            expiresAt: response.expires_in.map { now.addingTimeInterval($0 - 60) }
        )
    }
}
