import Foundation

extension ConnectorID {
    public static let appStore = ConnectorID(rawValue: "appStore")
}

/// The App Store: ratings and reviews, public without a key; with an App Store Connect key, replies and release state.
public struct AppStoreConnector: Connector, ReadsNumbers {
    public let id = ConnectorID.appStore
    public let name = "App Store"
    public var purpose: String { String(localized: "评分和评论", bundle: .module) }
    public let wireName = "app_store"
    public var sendsToModel: String { String(localized: "评分、评论原文和版本审核状态，不含评论作者", bundle: .module) }
    public var writes: String? { String(localized: "回复评论", bundle: .module) }
    public let logo = ConnectorLogo(asset: "logo-appstore", isSquare: true)

    public static let ratingId = "app_store_rating"

    public init() {}

    /// The average rating in the app's storefronts (`AppStoreLink.countries`), weighted by how many ratings each has.
    /// Public, so it needs no key.
    public var numbers: [NumberSpec] {
        [
            NumberSpec(
                id: Self.ratingId, connector: id, shelf: .store, unit: .rating, hourly: true, rise: .ignore,
                title: String(localized: "App Store 评分", bundle: .module),
                detail: { project in
                    let count = project.appStore?.countries.count ?? 0
                    return count > 1
                        ? String(localized: "\(count) 个地区的平均分，按评分数加权 · 每小时更新", bundle: .module)
                        : String(localized: "App Store 平均分 · 每小时更新", bundle: .module)
                },
                reads: { $0.appStore?.countries.isEmpty == false }
            )
        ]
    }

    public func read(_ request: NumberRequest, context: NumberContext) async throws -> NumberValues {
        let client = PublicAppStoreClient(http: context.http)
        return try await request.eachLink { link, _ in
            let app = AppStoreLink(link)
            guard !app.countries.isEmpty, let rating = try await client.rating(appId: app.appId, countries: app.countries) else { return [:] }
            return [Self.ratingId: Reading(rating)]
        }
    }

    public func demo(_ request: NumberRequest, at now: Date) -> NumberValues {
        var values = NumberValues()
        for link in request.links.keys {
            guard let regions = DemoWorld.appStoreRegions[link.resourceId] else { continue }
            values.links[link.id] = DemoWorld.rating(regions).map { [Self.ratingId: Reading($0)] } ?? [:]
        }
        return values
    }
}

/// An App Store app, read with an App Store Connect key (`connectionId`: the newest reviews with their replies, and
/// replying) or without one (the public App Store's newest reviews in `countries`, which carry no replies).
public struct AppStoreLink: Hashable, Sendable {
    public var connectionId: UUID?
    public var appId: String
    public var appName: String
    public var bundleId: String
    /// Storefronts (lowercase ISO 3166 alpha-2) the app has ratings in, most first, at most `maxCountries`: the rating
    /// is read in them and, without a key, the reviews in the first `PublicAppStoreClient.reviewCountries`. Found by
    /// looking the app up in every storefront when it is linked and once a day after (`StoreListing.sweptAt`); the one
    /// storefront that sells it while nobody rated it yet; empty while it is on none.
    public var countries: [String]

    /// Past the storefronts with the most ratings, the rest add too little to move the average to be read each hour.
    public static let maxCountries = 50

    public init(connectionId: UUID?, appId: String, appName: String, bundleId: String, countries: [String] = []) {
        self.connectionId = connectionId
        self.appId = appId
        self.appName = appName
        self.bundleId = bundleId
        self.countries = Array(countries.prefix(Self.maxCountries))
    }

    init(_ link: SourceLink) {
        let countries = link.details["countries"].flatMap { value -> [String]? in
            guard case .array(let list) = value else { return nil }
            return list.compactMap(\.string)
        }
        self.init(
            connectionId: link.connectionId, appId: link.resourceId, appName: link.name,
            bundleId: link.details["bundleId"]?.string ?? "", countries: countries ?? []
        )
    }

    public var sourceLink: SourceLink {
        SourceLink(
            connector: .appStore, connectionId: connectionId, resourceId: appId, name: appName,
            details: ["bundleId": .string(bundleId), "countries": .array(countries.map(JSONValue.string))]
        )
    }

    public var hasKey: Bool { connectionId != nil }
}

extension Project {
    public var appStore: AppStoreLink? {
        get { link(.appStore).map(AppStoreLink.init) }
        set { setLink(.appStore, newValue?.sourceLink) }
    }
}

extension TokenBroker {
    public func appStoreToken(_ connectionId: UUID) throws -> AppStoreConnectToken {
        guard case .signingKey(let key) = try credential(connectionId, for: .appStore) else { throw SourceError.missingCredential(.appStore) }
        return try AppStoreConnectToken(issuerId: key.issuerId, keyId: key.keyId, privateKeyPEM: key.privateKeyPEM)
    }
}
