import Foundation

/// What a store shows about an app besides its reviews: the rating, how the stars split, the current release and, on
/// Google Play, installs and Android vitals. A refresh reads the cheap parts at most hourly and the store pages at most
/// every `pageInterval` (`LiveProvider.listings`); a part that fails keeps what was read before.
public struct StoreListing: Codable, Sendable, Equatable {
    /// Average stars across every storefront, weighted by their counts; nil before the first rating. Always nil on
    /// Google Play, which shows each country its own average and never one for the whole store.
    public var rating: Double?
    /// Everyone who rated, in every storefront; on Google Play once Google shows a rating anywhere.
    public var ratingCount: Int?
    /// How many ratings gave one to five stars, one star first, added up across storefronts; nil until every
    /// storefront's page was read, and on Google Play.
    public var stars: [Int]?
    /// The rating per storefront. On the App Store, each one with ratings, most first. On Google Play, each country
    /// whose page shows a rating (enough of its own people rated), in the order they were looked for: the phone's
    /// country first, so the first one is the rating its owner sees in the store.
    public var regions: [RegionRating]
    public var version: String?
    /// Public iOS storefront evidence. A ratings refresh can succeed without returning a version.
    public var versionReadAt: Date?
    public var versionCountry: String?
    /// When the current version came out (App Store) or the listing last changed (Google Play).
    public var updated: Date?
    /// Google Play's install band as its page writes it: "1K+".
    public var installs: String?
    /// App Store with a key: where the newest version is in review.
    public var releaseReadAt: Date?
    public var release: AppRelease?
    /// Google Play's Android vitals over the last 28 days, as fractions (`Metric.crashRate`).
    public var crashRate: Double?
    public var anrRate: Double?
    /// When the cheap parts were last read, and the store pages.
    public var readAt: Date?
    public var pagesReadAt: Date?
    /// When every storefront was last looked at for ratings (`sweepInterval`), not only the ones known to have some.
    public var sweptAt: Date?

    public init(
        rating: Double? = nil, ratingCount: Int? = nil, stars: [Int]? = nil, regions: [RegionRating] = [],
        version: String? = nil, updated: Date? = nil, installs: String? = nil, release: AppRelease? = nil, releaseReadAt: Date? = nil,
        crashRate: Double? = nil, anrRate: Double? = nil, readAt: Date? = nil, pagesReadAt: Date? = nil, sweptAt: Date? = nil
    ) {
        self.rating = rating
        self.ratingCount = ratingCount
        self.stars = stars
        self.regions = regions
        self.version = version
        self.updated = updated
        self.installs = installs
        self.releaseReadAt = releaseReadAt
        self.release = release
        self.crashRate = crashRate
        self.anrRate = anrRate
        self.readAt = readAt
        self.pagesReadAt = pagesReadAt
        self.sweptAt = sweptAt
    }

    /// The App Store's lookups and the review state are small: read at most hourly, like the other hourly numbers.
    public static let readInterval: TimeInterval = Metric.hourlyInterval
    /// Store pages are large (about 70 KB for an App Store storefront, 180 KB for Google Play) and change slowly.
    public static let pageInterval: TimeInterval = 6 * 3600

    public func needsRead(at now: Date) -> Bool {
        readAt.map { now.timeIntervalSince($0) >= Self.readInterval || $0 > now } ?? true
    }

    func hasFreshVersion(at now: Date) -> Bool {
        version != nil && versionReadAt.map { (0..<Self.readInterval).contains(now.timeIntervalSince($0)) } == true
    }

    public func needsPages(at now: Date) -> Bool {
        pagesReadAt.map { now.timeIntervalSince($0) >= Self.pageInterval || $0 > now } ?? true
    }

    /// Ratings start in new places slowly: the App Store's 180 storefronts (small lookups) are all looked at daily,
    /// Google Play's candidate countries (large pages, `GooglePlayRegions`) every three days.
    public static func sweepInterval(_ platform: ConnectorID) -> TimeInterval {
        platform == .googlePlay ? 3 * 86400 : 86400
    }

    public func needsSweep(_ platform: ConnectorID, at now: Date) -> Bool {
        sweptAt.map { now.timeIntervalSince($0) >= Self.sweepInterval(platform) || $0 > now } ?? true
    }

    /// The storefront's rating, if it has one.
    public func region(_ country: String) -> RegionRating? {
        regions.first { $0.country == country }
    }

    /// The App Store listing that the lookups of `apps` (storefront: app) give on their own.
    public init(apps: [String: PublicApp], at now: Date) {
        self.init()
        take(apps, at: now)
    }

    /// The App Store's lookups of `apps` (storefront: app) taken in: the storefronts with ratings, keeping the stars
    /// read before while their count holds, the total, and the version as the storefront with most ratings sells it.
    mutating func take(_ apps: [String: PublicApp], at now: Date) {
        let kept = Dictionary(regions.map { ($0.country, $0) }, uniquingKeysWith: { a, _ in a })
        regions = apps.filter { $0.value.ratingCount > 0 }
            .map { country, app in
                var region = RegionRating(country: country, rating: app.rating, count: app.ratingCount)
                if let old = kept[country] { (region.stars, region.starsCount) = (old.stars, old.starsCount) }
                return region
            }
            .sorted { ($0.count ?? 0) != ($1.count ?? 0) ? ($0.count ?? 0) > ($1.count ?? 0) : $0.country < $1.country }
            .prefix(AppStoreLink.maxCountries)
            .map { $0 }
        rating = PublicAppStoreClient.average(regions.compactMap { apps[$0.country] })
        ratingCount = regions.compactMap(\.count).reduce(0, +)
        stars = Self.summed(regions.map(\.stars))
        let country = regions.first?.country ?? (apps["us"] != nil ? "us" : apps.keys.min())
        if let country, let current = apps[country], let value = current.version, !value.isEmpty {
            if value != version || country != versionCountry { updated = nil }
            version = value
            versionCountry = country
            versionReadAt = now
            updated = current.released ?? updated
        }
        readAt = now
    }

    /// Ratings with each count of stars added up across storefronts; nil when any storefront's split is unknown.
    static func summed(_ splits: [[Int]?]) -> [Int]? {
        var total = [0, 0, 0, 0, 0]
        for split in splits {
            guard let split, split.count == 5 else { return nil }
            for index in 0..<5 { total[index] += split[index] }
        }
        return total
    }
}

/// One storefront's rating.
public struct RegionRating: Codable, Sendable, Equatable, Identifiable {
    /// The storefront, an ISO alpha-2 code in lower case.
    public var country: String
    public var rating: Double?
    /// How many rated there; nil on Google Play, whose pages only give the store's total.
    public var count: Int?
    /// One star first, like `StoreListing.stars`. On Google Play, the country's shares scaled to the store's total, as
    /// its page gives them: only the proportions mean something.
    public var stars: [Int]?
    /// The App Store's `count` when `stars` was read: the page is read again only once it changed.
    public var starsCount: Int?

    public var id: String { country }

    public init(country: String, rating: Double?, count: Int?, stars: [Int]? = nil, starsCount: Int? = nil) {
        self.country = country
        self.rating = rating
        self.count = count
        self.stars = stars
        self.starsCount = starsCount
    }

    /// Whether the App Store page should be read for a newer split.
    var needsStars: Bool { stars == nil || starsCount != count }
}

/// What a store's rating card shows, for every region or for one: the 商店 tab's cards and an answer's ratings chart.
public struct ShownRating: Codable, Sendable, Hashable {
    public var rating: Double?
    /// How many rated; on Google Play always the whole store's.
    public var count: Int?
    public var stars: [Int]?
    /// Google Play's rating is one country's even for every region: which one (lowercase alpha-2).
    public var country: String?

    public init(rating: Double? = nil, count: Int? = nil, stars: [Int]? = nil, country: String? = nil) {
        self.rating = rating
        self.count = count
        self.stars = stars
        self.country = country
    }

    /// The listing's rating in `region` (lowercase alpha-2), or in every region when nil.
    public init(_ listing: StoreListing?, platform: ConnectorID, region: String?) {
        guard let listing else { return }
        if platform == .googlePlay {
            let shown = region.map { listing.region($0) } ?? listing.regions.first
            (rating, stars, count) = (shown?.rating, shown?.stars, listing.ratingCount)
            country = region == nil ? shown?.country : nil
        } else if let region {
            let shown = listing.region(region)
            (rating, count, stars) = (shown?.rating, shown?.count, shown?.stars)
        } else {
            (rating, count, stars) = (listing.rating, listing.ratingCount, listing.stars)
        }
    }
}

/// The newest App Store version and where it is in Apple's review.
public struct AppRelease: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case preparing, waiting, inReview, rejected, pendingRelease, processing, live, withdrawn
    }

    public var version: String
    public var state: State

    public init(version: String, state: State) {
        self.version = version
        self.state = state
    }

    /// App Store Connect's `appVersionState`, or the older `appStoreState`; nil for one that says nothing current.
    public static func state(_ value: String) -> State? {
        switch value {
        case "PREPARE_FOR_SUBMISSION", "DEVELOPER_REMOVED_FROM_SALE", "METADATA_REJECTED_FIXED": .preparing
        case "WAITING_FOR_REVIEW", "READY_FOR_REVIEW": .waiting
        case "IN_REVIEW": .inReview
        case "REJECTED", "METADATA_REJECTED", "INVALID_BINARY": .rejected
        case "PENDING_DEVELOPER_RELEASE", "PENDING_APPLE_RELEASE", "PENDING_CONTRACT": .pendingRelease
        case "ACCEPTED", "PROCESSING_FOR_DISTRIBUTION", "PROCESSING_FOR_APP_STORE", "WAITING_FOR_EXPORT_COMPLIANCE": .processing
        case "READY_FOR_DISTRIBUTION", "READY_FOR_SALE", "PREORDER_READY_FOR_SALE": .live
        case "DEVELOPER_REJECTED": .withdrawn
        default: nil
        }
    }
}

/// A project's two store listings, kept with its reviews in `RefreshCache`.
public struct StoreListings: Codable, Sendable, Equatable {
    public var appStore: StoreListing?
    public var googlePlay: StoreListing?

    public init(appStore: StoreListing? = nil, googlePlay: StoreListing? = nil) {
        self.appStore = appStore
        self.googlePlay = googlePlay
    }

    public subscript(platform: ConnectorID) -> StoreListing? {
        get {
            switch platform {
            case .appStore: appStore
            case .googlePlay: googlePlay
            default: nil
            }
        }
        set {
            switch platform {
            case .appStore: appStore = newValue
            case .googlePlay: googlePlay = newValue
            default: break
            }
        }
    }

    /// Whether any listing is due a read at `now`.
    public func needsRead(for project: Project, at now: Date) -> Bool {
        if project.appStore != nil, appStore?.needsRead(at: now) ?? true { return true }
        if project.googlePlay != nil, googlePlay?.needsPages(at: now) ?? true { return true }
        return false
    }

    /// New ratings since `before`, per store: what a refresh marks "+N".
    public func newRatings(since before: StoreListings?) -> [ConnectorID: Int] {
        var found: [ConnectorID: Int] = [:]
        for platform in [ConnectorID.appStore, .googlePlay] {
            guard let now = self[platform]?.ratingCount, let then = before?[platform]?.ratingCount, now > then else { continue }
            found[platform] = now - then
        }
        return found
    }
}
