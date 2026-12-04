import Foundation

extension ConnectorID {
    public static let googlePlay = ConnectorID(rawValue: "googlePlay")
}

/// Google Play: reviews and replies, Android vitals, and the public listing's ratings.
public struct GooglePlayConnector: Connector, ReadsNumbers {
    public let id = ConnectorID.googlePlay
    public let name = "Google Play"
    public var purpose: String { String(localized: "安卓评论和回复", bundle: .module) }
    public let wireName = "google_play"
    public var sendsToModel: String { String(localized: "评分、崩溃率和评论原文，不含作者", bundle: .module) }
    public var writes: String? { String(localized: "回复评论", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-googleplay", scale: 0.56)

    public static let crashRateId = "crash_rate"
    public static let anrRateId = "anr_rate"

    public init() {}

    public func renew(_ token: OAuthToken, http: HTTPClient) async throws -> OAuthToken {
        try await GoogleOAuth.refresh(token, http: http)
    }

    /// Android vitals as Play Console shows them: the share of people who met a crash, or an ANR (the app not
    /// responding), while using the app, over the last 28 days Google has posted. Google posts them once a day, and
    /// past its bad behavior threshold Play may show the app to fewer people and warn on its listing.
    public var numbers: [NumberSpec] {
        [
            NumberSpec(
                id: Self.crashRateId, connector: id, shelf: .store, unit: .rate, better: .down, hourly: true, reference: .threshold, threshold: 0.0109, rise: .ignore,
                title: String(localized: "崩溃率", bundle: .module),
                detail: { _ in String(localized: "Google Play · 近 28 天使用时遇到崩溃的人占比", bundle: .module) }
            ),
            NumberSpec(
                id: Self.anrRateId, connector: id, shelf: .store, unit: .rate, better: .down, hourly: true, reference: .threshold, threshold: 0.0047, rise: .ignore,
                title: String(localized: "ANR 率", bundle: .module),
                detail: { _ in String(localized: "Google Play · 近 28 天使用时遇到无响应的人占比", bundle: .module) }
            )
        ]
    }

    public func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues {
        guard let connectionId = request.connectionId else { return NumberValues() }
        return try await context.tokens.withGoogle(connectionId, http: context.http) { client in
            try await request.eachLink { link, wanted in
                let rates = try await client.vitals(packageName: link.resourceId, metrics: Set(wanted.map(Metric.reading)))
                return Dictionary(uniqueKeysWithValues: rates.map { ($0.key.id, Reading($0.value)) })
            }
        }
    }

    public func demo(_ request: NumberRequest, at now: Date) -> NumberValues {
        var values = NumberValues()
        for (link, wanted) in request.links {
            guard let vitals = DemoWorld.vitals[link.resourceId] else { continue }
            values.links[link.id] = [Self.crashRateId: Reading(vitals.crash), Self.anrRateId: Reading(vitals.anr)].filter { wanted.contains($0.key) }
        }
        return values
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
    /// Runs a Google Play call, once more with a renewed token after a 401.
    public nonisolated func withGoogle<T: Sendable>(_ connectionId: UUID, http: HTTPClient, _ body: @Sendable (GooglePlayClient) async throws -> T) async throws -> T {
        try await using(connectionId, for: .googlePlay) { credential in
            guard case .oauth(let token) = credential, let access = token.accessToken else { throw SourceError.missingCredential(.googlePlay) }
            return try await body(GooglePlayClient(http: http) { access })
        }
    }
}
