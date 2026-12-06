import Foundation

/// Stripe Apps requires a developer key for both grants. Only these grants use snuffle.ai.
public struct StripeOAuth: Sendable {
    public static let callbackHost = "snuffle.ai"
    public static let callbackPath = "/oauth/stripe"
    private static let endpoint = URL(string: "https://snuffle.ai/api/v1/stripe/oauth")!

    let clientId: String
    public let live: Bool
    var installParameters: [URLQueryItem] = []

    public static func available(http: HTTPClient = HTTPClient()) async -> Self? {
        struct Configuration: Decodable {
            let clientId: String?
        }
        #if DEBUG
        // External test links can include version-specific parameters. Keep them on the tester's device.
        if let link = ProcessInfo.processInfo.environment["SNUFFLE_STRIPE_SANDBOX_LINK"] {
            guard let url = URLComponents(string: link), url.scheme == "https", url.host == "marketplace.stripe.com",
                  url.path == "/oauth/v2/authorize", let items = url.queryItems,
                  let client = items.first(where: { $0.name == "client_id" })?.value, !client.isEmpty else { return nil }
            let extra = items.filter { !["client_id", "redirect_uri", "state"].contains($0.name) }
            return Self(clientId: client, live: false, installParameters: extra)
        }
        #endif
        let request = URLRequest(url: endpoint, timeoutInterval: 8)
        guard let config = try? await http.decode(Configuration.self, request, connector: .stripe) else { return nil }
        return config.clientId.map { Self(clientId: $0, live: true) }
    }

    public func authorizeURL(state: String) -> URL {
        URL(string: "https://marketplace.stripe.com/oauth/v2/authorize")!.appendingQuery([
            .init(name: "client_id", value: clientId),
            .init(name: "redirect_uri", value: "https://" + Self.callbackHost + Self.callbackPath),
            .init(name: "state", value: state)
        ] + installParameters)
    }

    public func exchange(callback: URL, state: String, http: HTTPClient = HTTPClient()) async throws -> OAuthToken {
        guard let url = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              url.scheme == "https", url.host == Self.callbackHost, url.path == Self.callbackPath,
              url.port == nil, url.user == nil, url.fragment == nil, let items = url.queryItems,
              !state.isEmpty, items.filter({ $0.name == "state" }) == [URLQueryItem(name: "state", value: state)] else {
            throw SourceError.unauthorized(.stripe)
        }
        if let error = items.first(where: { $0.name == "error" }) {
            if error.value == "access_denied" { throw CancellationError() }
            throw SourceError.unauthorized(.stripe)
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, code.hasPrefix("ac_") else {
            throw SourceError.unauthorized(.stripe)
        }
        return try await grant("code", value: code, http: http)
    }

    static func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        guard let account = token.accountRef, let refresh = token.refreshToken else { throw SourceError.unauthorized(.stripe) }
        let auth = Self(clientId: token.clientId, live: account.hasPrefix("live:"))
        let next = try await auth.grant("refresh_token", value: refresh, http: http)
        guard next.accountRef == account else { throw SourceError.unauthorized(.stripe) }
        return next
    }

    private func grant(_ field: String, value: String, http: HTTPClient) async throws -> OAuthToken {
        struct Grant: Decodable {
            let livemode: Bool
            let account, access, refresh: String
        }
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["livemode": live, field: value])
        let started = Date()
        let data = try await http.send(request, connector: .stripe)
        guard let grant = try? JSONDecoder().decode(Grant.self, from: data),
              grant.livemode == live, grant.account.hasPrefix("acct_"), !grant.access.isEmpty, !grant.refresh.isEmpty else {
            throw SourceError.invalidResponse(.stripe, "OAuth")
        }
        var token = OAuthToken(clientId: clientId, accessToken: grant.access, refreshToken: grant.refresh,
                               expiresAt: started.addingTimeInterval(55 * 60))
        token.accountRef = (live ? "live:" : "test:") + grant.account
        return token
    }
}

// Refresh tokens are single use. Serialize rotation across the app and widget, then re-read the
// Keychain inside the lock. A bounded set of empty files holds no credentials. Process exit releases flock.
extension StripeOAuth {
    static func rotate(_ id: UUID, current: Credential, store: any CredentialStore, http: HTTPClient) async throws -> Credential {
        let directory = SharedContainer.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = directory.appendingPathComponent("stripe-\(id.uuid.0 % 64).lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else { throw POSIXError(.EBUSY) }
            try await Task.sleep(for: .milliseconds(150))
        }
        guard let saved = try store.credential(for: id) else { throw SourceError.missingCredential(.stripe) }
        guard saved == current, case .oauth(let token) = saved else { return saved }
        let renewed = Credential.oauth(try await StripeConnector().renew(token, http: http))
        if let keychain = store as? KeychainCredentialStore {
            return try keychain.replaceStripeGrant(saved, with: renewed, for: id)
        }
        guard let latest = try store.credential(for: id) else { throw SourceError.missingCredential(.stripe) }
        guard latest == saved else { return latest }
        try store.save(renewed, for: id)
        return renewed
    }
}
