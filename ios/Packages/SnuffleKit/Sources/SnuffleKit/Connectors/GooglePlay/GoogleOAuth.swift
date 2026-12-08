import Foundation

/// Google sign-in for the Play Developer API with an iOS OAuth client (public, no secret).
public enum GoogleOAuth {
    public static let scope = "https://www.googleapis.com/auth/androidpublisher"
    /// Read-only Play Console reporting; Snuffle uses it only to list the apps the account can open.
    public static let appsScope = "https://www.googleapis.com/auth/playdeveloperreporting"

    /// The redirect Google expects for an iOS client: the reversed client id as a scheme.
    public static func callbackScheme(clientId: String) -> String {
        clientId.split(separator: ".").reversed().joined(separator: ".")
    }

    public static func redirectURI(clientId: String) -> String {
        callbackScheme(clientId: clientId) + ":/oauth/google"
    }

    public static func authorizeURL(clientId: String, pkce: PKCE) -> URL {
        URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!.appendingQuery([
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI(clientId: clientId)),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email \(scope) \(appsScope)"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "access_type", value: "offline"),
            // select_account shows Google's account chooser even when Safari is signed in, so another account can be added.
            URLQueryItem(name: "prompt", value: "select_account consent")
        ])
    }

    public static func code(from callback: URL, pkce: PKCE) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let states = items.filter { $0.name == "state" }
        guard !pkce.state.isEmpty, states.count == 1, states[0].value == pkce.state else {
            throw SourceError.invalidResponse(.googlePlay, "callback without code")
        }
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw SourceError.forbidden(.googlePlay, error == "access_denied" ? String(localized: "你取消了授权", bundle: .module) : error)
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw SourceError.invalidResponse(.googlePlay, "callback without code")
        }
        return code
    }

    /// Exchanges the code; also returns the signed-in email from the ID token for the account's title.
    public static func exchange(code: String, pkce: PKCE, clientId: String, http: HTTPClient = HTTPClient()) async throws -> (OAuthToken, email: String?) {
        let response = try await token(form: [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": clientId,
            "redirect_uri": redirectURI(clientId: clientId),
            "code_verifier": pkce.verifier
        ], http: http)
        guard let refresh = response.refresh_token else {
            throw SourceError.invalidResponse(.googlePlay, String(localized: "Google 没有返回长期授权，请重试", bundle: .module))
        }
        let token = OAuthToken(clientId: clientId, accessToken: response.access_token, refreshToken: refresh, expiresAt: Date().addingTimeInterval(response.expires_in - 60))
        return (token, response.id_token.flatMap(email(fromIDToken:)))
    }

    public static func refresh(_ current: OAuthToken, http: HTTPClient = HTTPClient()) async throws -> OAuthToken {
        guard let refreshToken = current.refreshToken else { throw SourceError.unauthorized(.googlePlay) }
        let response = try await token(form: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": current.clientId
        ], http: http)
        return OAuthToken(clientId: current.clientId, accessToken: response.access_token, refreshToken: response.refresh_token ?? refreshToken, expiresAt: Date().addingTimeInterval(response.expires_in - 60))
    }

    struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double
        let id_token: String?
    }

    private static func token(form: [String: String], http: HTTPClient) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormBody.encode(form)
        return try await http.decode(TokenResponse.self, request, connector: .googlePlay)
    }

    /// The ID token arrived directly from Google over TLS, so its payload is read without verifying the signature.
    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["email"] as? String
    }
}

