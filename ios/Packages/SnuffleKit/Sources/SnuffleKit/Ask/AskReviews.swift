import Foundation

/// `reviews`: the ratings and reviews the phone already keeps from its last refreshes, read without the network, so live
/// and demo read alike. Both stores list it.
struct ReviewsTool: SourceTool {
    struct Arguments: Equatable, Sendable {
        var store: AskStore
        var stars: Set<Int>
        var days: Int
        var limit: Int
        var filters = ReviewFilters()
    }

    let name = "reviews"
    let summary = "Cached ratings include votes without comments. Use limit=0 for aggregates only: byCountry (up to five markets, or the requested territory), App Store starsOneToFive and ratingsOneOrTwoStars, Play crash and ANR rates. Compare the same markets. Written reviews saved on this phone: apply every filter, count held.matching even at limit=0. For affected versions also check issues by symptom."
    let parameters = [
        ToolParameter("store", ToolParameter.string("Default all.", values: AskStore.allCases.map(\.rawValue))),
        ToolParameter("stars", ["type": "array", "items": ["type": "integer", "enum": [1, 2, 3, 4, 5]]]),
        ToolParameter("territory", ToolParameter.string("Country (ISO alpha-2 or alpha-3) for byCountry and App Store written reviews. Play reviews have no territory.")),
        ToolParameter("language", ToolParameter.string("Review text language, ISO code such as en or de.")),
        ToolParameter("version", ToolParameter.string("Exact app version.")),
        ToolParameter("reply", ToolParameter.string("For “not replied”, set unanswered; waiting: in the app’s to-reply queue (recent, not set aside); answered or unknown.", values: ReviewFilters.Reply.allCases.map(\.rawValue))),
        ToolParameter("search", ToolParameter.string("Literal phrase in title or text. For a topic across languages read low-star examples without this filter.")),
        ToolParameter("days", ToolParameter.integer("1–365, default 30.")),
        ToolParameter("limit", ToolParameter.integer("Maximum written reviews to return (0–40, default 20). Use 0 for aggregates only."))
    ]
    let shapes: [ToolResultShape] = [.ratings, .list]
    let doc = ToolDoc(
        arguments: "`project`, `store` (`all`, `app_store`, `google_play`), `stars` (list of 1–5), `territory`, `language`, `version`, `reply`, `search`, `days` (1–365, default 30), `limit` (0 for aggregates only, up to 40, default 20)",
        result: "Even at `limit=0`, cumulative ratings include votes without text, up to five cached markets per store (only the requested one with `territory`) and cached Play 28-day vitals. Store totals span markets. A missing market is unknown. Check `ratingsStale` and `starsStatus` separately. App Store: `starsOneToFive` and `ratingsOneOrTwoStars` require a split matching the total. Play has no per-country counts. For on-device written reviews, `held.inDaysByStars` counts before filters, `held.matching` and `matchingByStars` (when filtering) count after filters, `shown` counts returned texts. Reviews include store, stars, date, version, territory, language, title, text (≤ \(AskReviews.textLimit) characters), reply status (null without a key) and `n`. Never the author."
    )

    func offered(to project: Project) -> Bool { project.hasStore }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        let stars = try read.ints("stars")
        guard stars.allSatisfy((1...5).contains) else { throw ToolInvalid(detail: "\"stars\" takes numbers from 1 to 5.") }
        return Arguments(
            store: try read.choice("store", AskStore.self, default: .all),
            stars: Set(stars),
            days: try read.int("days", in: 1...365, default: 30),
            limit: try read.int("limit", in: 0...40, default: 20),
            filters: try ReviewFilters(read)
        )
    }

    func title(_ arguments: Arguments, project: Project?) -> String {
        let stars = arguments.stars, days = arguments.days
        if !stars.isEmpty, stars.isSubset(of: [1, 2]) { return String(localized: "近 \(days) 天的差评", bundle: .module) }
        if !stars.isEmpty, stars.isSubset(of: [4, 5]) { return String(localized: "近 \(days) 天的好评", bundle: .module) }
        return String(localized: "近 \(days) 天的评论", bundle: .module)
    }

    /// The store asked for, or the only one the project has.
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? {
        let list = sources(arguments, project: project)
        return list.count == 1 ? list[0] : nil
    }

    /// All stores this call reads, in registry order.
    func sources(_ arguments: Arguments, project: Project?) -> [ConnectorID] {
        switch arguments.store {
        case .appStore: return [.appStore]
        case .googlePlay: return [.googlePlay]
        case .all:
            return [project?.appStore != nil ? ConnectorID.appStore : nil, project?.googlePlay != nil ? .googlePlay : nil].compactMap { $0 }
        }
    }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        AskReviews.run(project: project, store: arguments.store, stars: arguments.stars, days: arguments.days, limit: arguments.limit, filters: arguments.filters, cache: cache, now: provider.now())
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        AskReviews.run(project: project, store: arguments.store, stars: arguments.stars, days: arguments.days, limit: arguments.limit, filters: arguments.filters, cache: world.held(project, cache: cache), now: world.now)
    }
}

/// Optional predicates on reviews saved by the phone. A missing field can make a match unknowable.
struct ReviewFilters: Equatable, Sendable {
    enum Reply: String, CaseIterable, Sendable { case answered, unanswered, waiting, unknown }
    var territory: String?
    var language: String?
    var version: String?
    var reply: Reply?
    var search: String?

    init() {}

    init(_ read: ToolArguments) throws(ToolInvalid) {
        if let code = try read.text("territory")?.uppercased() {
            guard let alpha3 = Territory.alpha3(fromAlpha2: code) ?? (Territory.alpha2(fromAlpha3: code) != nil ? code : nil) else {
                throw ToolInvalid(detail: "Use an App Store territory code such as US or USA.")
            }
            territory = alpha3
        }
        if let code = try read.text("language")?.lowercased() {
            guard code.wholeMatch(of: /[a-z]{2,3}/) != nil else { throw ToolInvalid(detail: "Use a language code such as en.") }
            language = code
        }
        version = try read.text("version")
        reply = try read.has("reply") ? read.choice("reply", Reply.self, default: nil) : nil
        search = try read.text("search")
    }

    var fields: [AskJSON.Field] {
        [("territory", territory), ("language", language), ("version", version), ("reply", reply?.rawValue), ("search", search)]
            .compactMap { key, text in text.map { .init(key: key, value: .string($0)) } }
    }

    func match(_ review: Review, waiting: Bool) -> Bool? {
        var unknown = false
        if let territory {
            if let value = review.territory {
                guard (Territory.alpha3(fromAlpha2: value) ?? value.uppercased()) == territory else { return false }
            } else { unknown = true }
        }
        if let version {
            if let value = review.appVersion {
                guard value == version else { return false }
            } else { unknown = true }
        }
        if let reply {
            switch reply {
            case .waiting: if !waiting { return false }
            case .unknown: if review.canReply { return false }
            case .answered, .unanswered:
                if !review.canReply { unknown = true }
                else if (review.reply != nil) != (reply == .answered) { return false }
            }
        }
        if let search, !(review.title ?? "").localizedCaseInsensitiveContains(search) && !review.body.localizedCaseInsensitiveContains(search) { return false }
        if let language {
            if let code = ReviewLanguage.of(review, sampleLimit: AskReviews.textLimit)?.languageCode?.identifier {
                guard code == language else { return false }
            } else { unknown = true }
        }
        return unknown ? nil : true
    }
}

/// A storefront lookup and the separate star page can refresh at different times. Only an App Store
/// split that still covers the same population can supply counts. Play scales regional proportions.
struct AskRating {
    let stars: [Int]?
    let stale: Bool
    let splitStatus: String?
    var low: Int? { stars.map { $0[0] + $0[1] } }

    init(_ listing: StoreListing, platform: ConnectorID, now: Date) {
        stale = platform == .appStore ? listing.needsRead(at: now) : listing.needsPages(at: now)
        guard platform == .appStore else {
            stars = nil
            splitStatus = nil
            return
        }
        // A failed page read retains the previous bins. A changed count in two regions can even cancel
        // out, so check the per-region count at the last successful read as well as the five-bin total.
        func matches(_ values: [Int]?, total: Int?) -> Bool {
            guard let values, values.count == 5, var left = total, left >= 0 else { return false }
            for value in values {
                guard value >= 0, value <= left else { return false }
                left -= value
            }
            return left == 0
        }
        guard matches(listing.stars, total: listing.ratingCount),
              listing.regions.count <= AppStoreLink.maxCountries,
              listing.regions.allSatisfy({ $0.count == $0.starsCount && matches($0.stars, total: $0.count) }) else {
            stars = nil
            splitStatus = "unavailable"
            return
        }
        stars = listing.stars
        splitStatus = stale || listing.needsPages(at: now) ? "stale" : "cached"
    }
}

/// What `reviews` returns. Never the author; text cut to `textLimit` characters.
enum AskReviews {
    static let textLimit = 600

    static func run(project: Project, store: AskStore, stars: Set<Int>, days: Int, limit: Int, filters: ReviewFilters = ReviewFilters(), cache: RefreshCache, now: Date) -> AskOutcome {
        let connected = [project.appStore != nil ? ConnectorID.appStore : nil, project.googlePlay != nil ? .googlePlay : nil].compactMap { $0 }
        let wanted: [ConnectorID] = switch store {
        case .all: connected
        case .appStore: [.appStore]
        case .googlePlay: [.googlePlay]
        }
        if let missing = wanted.first(where: { !connected.contains($0) }) ?? (wanted.isEmpty ? .appStore : nil) {
            let detail = wanted.isEmpty
                ? "This project has no store connected: connect the App Store or Google Play to read ratings and reviews."
                : "This project has no \(missing.displayName) connected."
            return AskRun.notAvailable(missing, detail)
        }
        let zone = AskOutput.zone(project)
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        // One pass over the project's retained reviews (up to 500 per store). Keep
        // both distributions independent of the number of texts the caller wants.
        var oldest: Date?
        var inDays = 0, matching = 0, unknown = 0, unanswered = 0
        var allStars = Array(repeating: 0, count: 5)
        var matchedStars = allStars
        var matches: [Review] = []
        for review in cache.reviews[project.id] ?? [] where wanted.contains(review.platform) {
            oldest = min(oldest ?? review.createdAt, review.createdAt)
            guard review.createdAt >= since else { continue }
            inDays += 1
            let rated = (1...5).contains(review.rating)
            if rated { allStars[review.rating - 1] += 1 }
            guard stars.isEmpty || stars.contains(review.rating) else { continue }
            let match = filters.match(review, waiting: cache.waitsForReply(review, at: now))
            if match == nil { unknown += 1 }
            guard match == true else { continue }
            matching += 1
            if rated { matchedStars[review.rating - 1] += 1 }
            if review.needsReply { unanswered += 1 }
            if limit > 0 { matches.append(review) }
        }
        matches.sort { $0.createdAt > $1.createdAt }
        let shown = matches.prefix(limit)
        func bins(_ counts: [Int]) -> AskJSON {
            .object(counts.enumerated().map { .init(key: String($0.offset + 1), value: .int($0.element)) })
        }

        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("ratings: cumulative including no-text votes. Store totals combine markets. Use only byCountry for regional values. held: saved reviews on this phone. inDays before filters, matching after all filters, shown only counts texts returned. Dates in \(zone.identifier)"))
        ]
        if filters.search != nil {
            fields.append(.init(key: "searchScope", value: .string("Literal matches only. Other wording and languages may still describe the same issue.")))
        }
        let listings = cache.listings[project.id]
        let country = filters.territory.flatMap(Territory.alpha2(fromAlpha3:))
        let ratings = wanted.map { rating($0, listing: listings?[$0], zone: zone, now: now, compact: limit == 0, country: country) }
        fields.append(AskJSON.Field(key: "ratings", value: .array(ratings.map(\.json))))
        var filter = filters.fields
        let filtered = !filter.isEmpty || !stars.isEmpty
        filter.append(AskJSON.Field(key: "days", value: .int(days)))
        filter.append(AskJSON.Field(key: "store", value: .string(store.rawValue)))
        if !stars.isEmpty { filter.append(AskJSON.Field(key: "stars", value: .array(stars.sorted().map { .int($0) }))) }
        fields.append(AskJSON.Field(key: "filter", value: .object(filter)))
        fields.append(AskJSON.Field(key: "held", value: .obj([
            "coverage": "saved on device only",
            "inDays": .int(inDays), "inDaysByStars": bins(allStars),
            "matching": .int(matching), "matchingByStars": filtered ? bins(matchedStars) : nil,
            "unanswered": .int(unanswered), "unknownMatch": .int(unknown),
            "shown": .int(shown.count),
            "oldest": oldest.map { .string(AskDay($0, in: zone).description) }
        ])))
        fields.append(AskJSON.Field(key: "reviews", value: .array(shown.enumerated().map { review($1, n: $0 + 1, zone: zone) })))
        let source: ConnectorID? = wanted.count == 1 ? wanted[0] : nil
        return AskOutcome(json: .object(fields), detail: String(localized: "\(matching) 条评论", bundle: .module), source: source,
                          sources: wanted.isEmpty ? nil : wanted,
                          visual: AskVisual.ratings(ratings.compactMap(\.visual)),
                          items: limit == 0 ? nil : AskItems(.review, ids: shown.map(\.id)))
    }

    static func rating(_ platform: ConnectorID, listing: StoreListing?, zone: TimeZone, now: Date,
                       compact: Bool = false, country: String? = nil) -> (json: AskJSON, visual: AskVisual.Rating?) {
        guard let listing else { return (.obj(["store": .string(AskRun.sourceName(platform)), "read": false]), nil) }
        let snapshot = AskRating(listing, platform: platform, now: now)
        let details = compact ? nil : listing
        // Even a single-store, text-free read can compare markets across apps. Look
        // for an explicit country before applying the five-market preview limit.
        let available = listing.regions.prefix(platform == .appStore ? AppStoreLink.maxCountries : GooglePlayRegions.most)
        let markets = country.map { code in
            available.first { $0.country.uppercased() == code }.map { [$0] } ?? []
        } ?? Array(available.prefix(5))
        let regions = markets.map { region in
            AskJSON.obj([
                "country": .string(region.country.uppercased()),
                "rating": region.rating.map { .number($0, digits: 2) },
                "ratings": platform == .appStore ? region.count.map(AskJSON.int) : nil
            ])
        }
        let vitals = platform == .googlePlay ? listing : nil
        let json = AskJSON.obj([
            "store": .string(AskRun.sourceName(platform)),
            "rating": platform == .appStore ? listing.rating.map { .number($0, digits: 2) } : nil,
            "ratings": listing.ratingCount.map { .int($0) },
            "starsOneToFive": snapshot.stars.map { .array($0.map(AskJSON.int)) },
            "ratingsOneOrTwoStars": snapshot.low.map(AskJSON.int),
            "starsStatus": snapshot.splitStatus.map(AskJSON.string),
            "ratingsStale": snapshot.stale ? .bool(true) : nil,
            "ratingsReadAt": listing.readAt.map { .string($0.formatted(.iso8601)) },
            "starsPagesCheckedAt": platform == .appStore ? listing.pagesReadAt.map { .string($0.formatted(.iso8601)) } : nil,
            "requestedCountry": country.map(AskJSON.string),
            "countryNotCached": country != nil && regions.isEmpty ? .bool(true) : nil,
            "moreCountries": country == nil && available.count > 5 ? .bool(true) : nil,
            "byCountry": regions.isEmpty ? nil : .array(regions),
            "version": details?.version.map { .string($0) },
            "versionStale": platform == .appStore && details?.version != nil && !listing.hasFreshVersion(at: now) ? .bool(true) : nil,
            "installs": details?.installs.map { .string($0) },
            "vitalsWindow": vitals?.crashRate != nil || vitals?.anrRate != nil ? "cached 28-day rates across markets, refresh time unknown" : nil,
            "crashRatePercent": vitals?.crashRate.map { .number($0 * 100, digits: 2) },
            "anrRatePercent": vitals?.anrRate.map { .number($0 * 100, digits: 2) },
            "readAt": details?.readAt.map { .string(AskDay($0, in: zone).description) }
        ])
        guard !compact else { return (json, nil) }
        var shown: ShownRating
        if country != nil {
            // Never put the combined average or a different market beside a regional answer.
            guard let market = markets.first, let average = market.rating,
                  let count = platform == .appStore ? market.count : listing.ratingCount else { return (json, nil) }
            let stars = platform == .appStore && snapshot.stars == nil ? nil : market.stars
            shown = ShownRating(rating: average, count: count, stars: stars, country: market.country)
        } else {
            shown = ShownRating(listing, platform: platform, region: nil)
            if platform == .appStore { shown.stars = snapshot.stars }
        }
        return (json, AskVisual.Rating(platform: platform, shown: shown))
    }

    /// A review as the model reads it; `n` is how an answer points at it ("r3.2").
    static func review(_ review: Review, n: Int, zone: TimeZone) -> AskJSON {
        let text = review.body.count > textLimit ? String(review.body.prefix(textLimit)) + "…" : review.body
        return .obj([
            "n": .int(n),
            "store": .string(AskRun.sourceName(review.platform)),
            "stars": .int(review.rating),
            "date": .string(AskDay(review.createdAt, in: zone).description),
            "version": review.appVersion.map { .string($0) },
            "territory": review.territory.map { .string($0) },
            "language": review.language.map { .string($0) },
            "title": review.title.flatMap { $0.isEmpty ? nil : .string($0) },
            "text": .string(text),
            // Read without a key, the App Store does not say whether it was answered.
            "answered": review.keyless == true ? .null : .bool(review.reply != nil)
        ])
    }
}
