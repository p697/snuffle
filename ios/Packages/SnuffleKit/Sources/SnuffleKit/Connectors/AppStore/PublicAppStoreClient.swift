import Foundation

/// An app as one storefront of the public App Store lists it.
public struct PublicApp: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var bundleId: String
    public var developer: String?
    public var icon: URL?
    /// The storefront's average rating; nil before the first one.
    public var rating: Double?
    public var ratingCount: Int
    /// The version on sale and when it came out.
    public var version: String?
    public var released: Date?

    public init(id: String, name: String, bundleId: String, developer: String? = nil, icon: URL? = nil, rating: Double? = nil, ratingCount: Int = 0, version: String? = nil, released: Date? = nil) {
        self.id = id
        self.name = name
        self.bundleId = bundleId
        self.developer = developer
        self.icon = icon
        self.rating = rating
        self.ratingCount = ratingCount
        self.version = version
        self.released = released
    }
}

/// The public App Store, read without any key: finding an app, its rating in a storefront, and the newest reviews
/// written there. These are Apple's search and lookup API and its customer reviews feed: public and long-lived, but
/// the feed is undocumented and both are rate-limited, so requests go out `width` at a time. A lookup is small and
/// Apple lets it be cached for hours, so the same storefront asked twice in that time is not asked again.
public struct PublicAppStoreClient: Sendable {
    public static let base = URL(string: "https://itunes.apple.com/")!
    /// Lookups in flight at once. Store pages are larger and turned away sooner (`pageWidth`).
    static let width = 6
    /// apps.apple.com answers 429 after about 20 pages six at a time; one or two at a time it keeps answering.
    static let pageWidth = 2
    /// Storefronts whose newest reviews are read without a key: the ones with most ratings.
    public static let reviewCountries = 10

    public var http: HTTPClient

    public init(http: HTTPClient = HTTPClient()) {
        self.http = http
    }

    /// The apps for what the person typed. A name is searched in the phone's storefront (`home`) and the US one
    /// together, since many apps are not sold everywhere (AI apps often not in mainland China, where a search still
    /// lists look-alikes); names containing it come first. An App Store link is looked up in the storefront it names
    /// first, then like an app id typed on its own: in `home`, then the US.
    public func find(_ text: String, home: String) async throws -> [PublicApp] {
        let stores = Self.unique([home, "us"])
        if let id = Self.appId(in: text) {
            for country in Self.unique([Self.storefront(in: text)].compactMap { $0 } + stores) {
                if let app = try await lookup(appId: id, country: country) { return [app] }
            }
            return []
        }
        let results = await withTaskGroup(of: (Int, Result<[PublicApp], Error>).self) { group in
            for (index, country) in stores.enumerated() {
                group.addTask {
                    do { return (index, .success(try await search(text, country: country))) } catch { return (index, .failure(error)) }
                }
            }
            var results: [(Int, Result<[PublicApp], Error>)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let lists = results.compactMap { try? $0.get() }
        // Only when every storefront failed is there nothing to show.
        if lists.isEmpty, case .failure(let error)? = results.first { throw error }
        return Self.merge(lists, term: text)
    }

    /// Up to 25 apps matching `term` in `country`'s storefront, as Apple ranks them.
    func search(_ term: String, country: String) async throws -> [PublicApp] {
        let data = try await send(Self.base.appending(path: "search").appendingQuery([
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "25")
        ]))
        return try PublicAppStoreParsing.apps(data)
    }

    /// The app in `country`'s storefront; nil when it is not sold there.
    public func lookup(appId: String, country: String) async throws -> PublicApp? {
        let data = try await send(Self.base.appending(path: "lookup").appendingQuery([
            URLQueryItem(name: "id", value: appId),
            URLQueryItem(name: "country", value: country)
        ]))
        return try PublicAppStoreParsing.apps(data).first
    }

    /// The app's store icon URL, checking `countries` first and falling back to `home` and the US storefront.
    public func iconURL(appId: String, countries: [String] = [], home: String = "us") async -> URL? {
        for country in Self.unique(countries + [home, "us"]) {
            if let icon = try? await lookup(appId: appId, country: country)?.icon {
                return icon
            }
        }
        return nil
    }

    /// The newest reviews written in each of `countries` (up to 50 each, a request each), read together. One country
    /// that fails fails them all, so the reviews kept from the last read are never replaced by a part of them.
    public func reviews(appId: String, countries: [String], projectId: UUID) async throws -> [Review] {
        try await withThrowingTaskGroup(of: [Review].self) { group in
            for country in countries {
                group.addTask {
                    guard let url = Self.reviewsFeed(appId: appId, country: country) else { return [] }
                    return try PublicAppStoreParsing.reviews(try await send(url), country: country, projectId: projectId)
                }
            }
            var all: [Review] = []
            for try await part in group { all += part }
            var seen = Set<String>()
            return all.filter { seen.insert($0.storeId).inserted }.sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// The average rating across `countries`, weighted by how many ratings each has; nil before the first.
    public func rating(appId: String, countries: [String]) async throws -> Double? {
        Self.average(Array(try await storefronts(appId: appId, countries: countries).values))
    }

    /// The app as each of `countries` sells it; one storefront that fails fails them all, so an average is never
    /// taken over part of them. A storefront that does not sell it is left out.
    public func storefronts(appId: String, countries: [String]) async throws -> [String: PublicApp] {
        var apps: [String: PublicApp] = [:]
        for (country, result) in await Self.each(countries, { try await lookup(appId: appId, country: $0) }) {
            if let app = try result.get() { apps[country] = app }
        }
        return apps
    }

    /// The app in every storefront, about 180 lookups taking half a minute, the largest markets first so the first
    /// few already hold most ratings. `progress` gets the storefronts found so far after each lookup. Storefronts
    /// that fail are left out; nil when so many fail (offline, or turned away) that what was found says little.
    public func sweep(appId: String, progress: (@Sendable ([String: PublicApp]) async -> Void)? = nil) async -> [String: PublicApp]? {
        let report = progress.map { progress in { @Sendable (done: [(String, Result<PublicApp?, Error>)]) in await progress(Self.found(done)) } }
        let results = await Self.each(Self.sweepOrder, progress: report) { try await lookup(appId: appId, country: $0) }
        let failed = results.filter { if case .failure = $0.1 { true } else { false } }.count
        guard failed * 4 < results.count else { return nil }
        return Self.found(results)
    }

    /// Every storefront, the markets with most App Store ratings first.
    static let sweepOrder: [String] = {
        let largest = ["us", "cn", "jp", "gb", "de", "fr", "kr", "ca", "au", "tw", "hk", "br", "in", "ru", "it", "es", "mx", "nl", "tr", "sa"]
            .filter(Territory.storefronts.contains)
        return largest + Territory.storefronts.filter { !largest.contains($0) }
    }()

    private static func found(_ results: [(String, Result<PublicApp?, Error>)]) -> [String: PublicApp] {
        var apps: [String: PublicApp] = [:]
        for case let (country, .success(app?)) in results { apps[country] = app }
        return apps
    }

    /// Where to read a newly linked app (`AppStoreLink.countries`): every storefront with ratings, most first; with
    /// none yet, the one storefront of `home`, the US or any other that sells it; none when no storefront does or
    /// the look failed. `progress` is the sweep's.
    public func storefronts(appId: String, home: String, progress: (@Sendable ([String: PublicApp]) async -> Void)? = nil) async -> [String] {
        guard let apps = await sweep(appId: appId, progress: progress) else { return [] }
        var listing = StoreListing()
        listing.take(apps, at: Date())
        if !listing.regions.isEmpty { return listing.regions.map(\.country) }
        return [[home, "us"].first { apps[$0] != nil } ?? apps.keys.sorted().first].compactMap { $0 }
    }

    /// `body` for each of `items`, `width` at a time, in their order; `progress` gets the results so far after each.
    static func each<T: Sendable>(
        _ items: [String], width: Int = width, progress: (@Sendable ([(String, Result<T, Error>)]) async -> Void)? = nil,
        _ body: @escaping @Sendable (String) async throws -> T
    ) async -> [(String, Result<T, Error>)] {
        await withTaskGroup(of: (Int, Result<T, Error>).self) { group in
            var results: [(Int, Result<T, Error>)] = []
            func take(_ done: (Int, Result<T, Error>)) async {
                results.append(done)
                if let progress { await progress(results.map { (items[$0.0], $0.1) }) }
            }
            for (index, item) in items.enumerated() {
                if index >= width, let done = await group.next() { await take(done) }
                group.addTask {
                    do { return (index, .success(try await body(item))) } catch { return (index, .failure(error)) }
                }
            }
            for await done in group { await take(done) }
            return results.sorted { $0.0 < $1.0 }.map { (items[$0.0], $0.1) }
        }
    }

    /// The phone's storefront when the App Store has one, otherwise the US.
    public static func home(region: String?) -> String {
        let own = region?.lowercased()
        return own.flatMap { Territory.storefronts.contains($0) ? $0 : nil } ?? "us"
    }

    /// Each storefront's results in turn, each app once (as the first storefront lists it), at most 25; the ones whose
    /// name contains `term` first.
    static func merge(_ lists: [[PublicApp]], term: String) -> [PublicApp] {
        var seen = Set<String>()
        let all = lists.joined().filter { seen.insert($0.id).inserted }
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = { (app: PublicApp) in app.name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        return Array((all.filter(named) + all.filter { !named($0) }).prefix(25))
    }

    /// The id in an App Store link ("apps.apple.com/cn/app/name/id1234567890") or typed on its own.
    static func appId(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 6, trimmed.allSatisfy(\.isASCIIDigit) { return trimmed }
        guard trimmed.contains("apple.com"), let match = trimmed.firstMatch(of: #/\/id(\d{6,})/#) else { return nil }
        return String(match.1)
    }

    /// The storefront an App Store link names ("apps.apple.com/jp/app/…"), if any.
    static func storefront(in text: String) -> String? {
        guard let match = text.firstMatch(of: #/(?:apps|itunes)\.apple\.com\/([a-zA-Z]{2})\//#) else { return nil }
        let code = match.1.lowercased()
        return Territory.storefronts.contains(code) ? code : nil
    }

    private static func unique(_ codes: [String]) -> [String] {
        var seen = Set<String>()
        return codes.filter { seen.insert($0).inserted }
    }

    static func reviewsFeed(appId: String, country: String) -> URL? {
        guard appId.allSatisfy(\.isASCIIDigit), country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return URL(string: "\(country.lowercased())/rss/customerreviews/page=1/id=\(appId)/sortby=mostrecent/json", relativeTo: base)
    }

    static func average(_ apps: [PublicApp]) -> Double? {
        let rated = apps.compactMap { app in app.rating.map { (rating: $0, count: Double(app.ratingCount)) } }.filter { $0.count > 0 }
        let count = rated.map(\.count).reduce(0, +)
        return count > 0 ? rated.map { $0.rating * $0.count }.reduce(0, +) / count : nil
    }

    /// Apple turns too many requests away with a 403 here: nothing to sign in to, so it counts as rate limiting.
    private func send(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        do {
            return try await http.send(request, connector: .appStore)
        } catch SourceError.forbidden(.appStore, _), SourceError.unauthorized(.appStore) {
            throw SourceError.rateLimited(.appStore)
        }
    }
}

public enum PublicAppStoreParsing {
    /// Search and lookup results that are iPhone and iPad apps.
    public static func apps(_ data: Data) throws -> [PublicApp] {
        struct Page: Decodable {
            struct Item: Decodable {
                let wrapperType: String?
                let trackId: Int?
                let trackName: String?
                let bundleId: String?
                let artistName: String?
                let artworkUrl100: String?
                let artworkUrl512: String?
                let averageUserRating: Double?
                let userRatingCount: Int?
                let version: String?
                let currentVersionReleaseDate: String?
            }
            let results: [Item]
        }
        let page: Page
        do {
            page = try JSONDecoder().decode(Page.self, from: data)
        } catch {
            throw SourceError.invalidResponse(.appStore, "search")
        }
        return page.results.compactMap { item in
            guard item.wrapperType == "software", let id = item.trackId, let name = item.trackName, let bundleId = item.bundleId else { return nil }
            let count = item.userRatingCount ?? 0
            return PublicApp(
                id: String(id),
                name: name,
                bundleId: bundleId,
                developer: item.artistName,
                icon: (item.artworkUrl512 ?? item.artworkUrl100).flatMap(URL.init(string:)),
                rating: count > 0 ? item.averageUserRating : nil,
                ratingCount: count,
                version: item.version,
                released: item.currentVersionReleaseDate.flatMap(ISO8601.parse)
            )
        }
    }

    /// The customer reviews feed of one storefront. Its `entry` is a list, a single object when there is one review,
    /// and missing when there are none.
    public static func reviews(_ data: Data, country: String, projectId: UUID) throws -> [Review] {
        struct Label: Decodable { let label: String }
        struct Entry: Decodable {
            struct Author: Decodable { let name: Label? }
            let id: Label?
            let title: Label?
            let content: Label?
            let author: Author?
            let updated: Label?
            let rating: Label?
            let version: Label?
            enum CodingKeys: String, CodingKey {
                case id, title, content, author, updated
                case rating = "im:rating"
                case version = "im:version"
            }
        }
        struct Entries: Decodable {
            let items: [Entry]
            init(from decoder: Decoder) throws {
                if let list = try? [Entry](from: decoder) { items = list } else { items = [try Entry(from: decoder)] }
            }
        }
        struct Feed: Decodable {
            struct Body: Decodable { let entry: Entries? }
            let feed: Body
        }
        let feed: Feed
        do {
            feed = try JSONDecoder().decode(Feed.self, from: data)
        } catch {
            throw SourceError.invalidResponse(.appStore, "reviews")
        }
        let territory = Territory.alpha3(fromAlpha2: country)
        return (feed.feed.entry?.items ?? []).compactMap { entry in
            guard let id = entry.id?.label, let rating = entry.rating.flatMap({ Int($0.label) }),
                  let date = entry.updated.flatMap({ ISO8601.parse($0.label) }) else { return nil }
            return Review(
                storeId: id,
                platform: .appStore,
                projectId: projectId,
                rating: rating,
                title: entry.title?.label,
                body: entry.content?.label ?? "",
                author: entry.author?.name?.label,
                territory: territory,
                createdAt: date,
                appVersion: entry.version?.label,
                keyless: true
            )
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
