import Foundation

/// Authorization code flow against PostHog. The client is described by a metadata document on snuffle.ai, so PostHog
/// registers it on first use with no secret involved.
public enum PostHogOAuth {
    public static let clientId = "https://snuffle.ai/oauth/posthog-client.json"
    /// An https redirect on the client document's domain. It returns to the app through the webcredentials association
    /// in snuffle.ai/.well-known/apple-app-site-association, which PostHog's app verification asks for.
    public static let callbackHost = "snuffle.ai"
    public static let callbackPath = "/oauth/posthog"
    public static let redirectURI = "https://\(callbackHost)\(callbackPath)"
    /// Reading, and what 问问 changes when asked (`PostHogChangeTools`): charts, dashboards, annotations and the
    /// project's settings.
    public static let scopes = [
        "user:read", "organization:read", "project:read", "query:read", "dashboard:read", "insight:read",
        "dashboard:write", "insight:write", "annotation:read", "annotation:write", "project:write",
        "cohort:read", "action:read", "feature_flag:read", "experiment:read", "survey:read", "person:read", "session_recording:read"
    ]

    // PostHog query endpoints return this structured authentication error as HTTP 403.
    static func authenticationFailed(_ data: Data) -> Bool {
        let error = JSONValue.parse(data)
        return error?["type"]?.string == "authentication_error" && error?["code"]?.string == "authentication_failed"
    }

    public enum Region: String, CaseIterable, Sendable, Identifiable {
        case us, eu
        public var id: String { rawValue }
        public var host: URL { URL(string: rawValue == "us" ? "https://us.posthog.com" : "https://eu.posthog.com")! }
        public var label: String { rawValue == "us" ? String(localized: "美国区", bundle: .module) : String(localized: "欧洲区", bundle: .module) }
    }

    public static func authorizeURL(region: Region, pkce: PKCE) -> URL {
        region.host.appending(path: "oauth/authorize/").appendingQuery([
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state)
        ])
    }

    /// Reads the authorization code from the redirect, rejecting a mismatched or duplicated state.
    public static func code(from callback: URL, pkce: PKCE) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let states = items.filter { $0.name == "state" }
        guard !pkce.state.isEmpty, states.count == 1, states[0].value == pkce.state else {
            throw SourceError.invalidResponse(.posthog, "callback without code")
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw SourceError.forbidden(.posthog, error == "access_denied" ? String(localized: "你取消了授权", bundle: .module) : error)
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw SourceError.invalidResponse(.posthog, "callback without code")
        }
        return code
    }

    public static func exchange(code: String, pkce: PKCE, region: Region, http: HTTPClient = HTTPClient()) async throws -> OAuthToken {
        try await token(host: region.host, form: [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientId,
            "redirect_uri": redirectURI,
            "code_verifier": pkce.verifier
        ], refreshFallback: nil, http: http)
    }

    public static func refresh(_ current: OAuthToken, http: HTTPClient = HTTPClient()) async throws -> OAuthToken {
        guard let refreshToken = current.refreshToken else { throw SourceError.unauthorized(.posthog) }
        guard let host = current.host.flatMap(URL.init(string:)) else { throw SourceError.unauthorized(.posthog) }
        return try await token(host: host, form: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": current.clientId
        ], refreshFallback: refreshToken, http: http)
    }

    private static func token(host: URL, form: [String: String], refreshFallback: String?, http: HTTPClient) async throws -> OAuthToken {
        struct Response: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Double?
        }
        var request = URLRequest(url: host.appending(path: "oauth/token/"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormBody.encode(form)
        let response: Response = try await http.decode(Response.self, request, connector: .posthog)
        return OAuthToken(
            host: host.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
            clientId: form["client_id"] ?? clientId,
            accessToken: response.access_token,
            refreshToken: response.refresh_token ?? refreshFallback,
            expiresAt: response.expires_in.map { Date().addingTimeInterval($0 - 60) }
        )
    }
}

