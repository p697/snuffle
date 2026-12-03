import Foundation

/// `reviews`: the ratings and reviews the phone already keeps from its last refreshes, read without the network.
/// Never the author; text cut to `textLimit` characters.
enum AskReviews {
    static let textLimit = 600

    static func run(project: Project, store: AskStore, stars: Set<Int>, days: Int, limit: Int, cache: RefreshCache, now: Date) -> AskOutcome {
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
        let held = (cache.reviews[project.id] ?? []).filter { wanted.contains($0.platform) }
        let recent = held.filter { $0.createdAt >= since }
        let matching = recent.filter { stars.isEmpty || stars.contains($0.rating) }.sorted { $0.createdAt > $1.createdAt }
        let shown = matching.prefix(limit)

        var fields: [AskJSON.Field] = [
            AskJSON.Field(key: "project", value: .string(AskRun.id(of: project))),
            AskJSON.Field(key: "definition", value: .string("ratings as the stores show them, and the reviews this phone keeps from its last refreshes (each store's newest), newest first; dates in \(zone.identifier)"))
        ]
        let listings = cache.listings[project.id]
        fields.append(AskJSON.Field(key: "ratings", value: .array(wanted.map { rating($0, listing: listings?[$0], zone: zone) })))
        var filter: [AskJSON.Field] = [AskJSON.Field(key: "days", value: .int(days))]
        if !stars.isEmpty { filter.append(AskJSON.Field(key: "stars", value: .array(stars.sorted().map { .int($0) }))) }
        fields.append(AskJSON.Field(key: "filter", value: .object(filter)))
        fields.append(AskJSON.Field(key: "held", value: .obj([
            "inDays": .int(recent.count),
            "byStars": .array((1...5).map { star in .int(recent.filter { $0.rating == star }.count) }),
            "matching": .int(matching.count),
            "unanswered": .int(matching.filter(\.needsReply).count),
            "oldest": held.map(\.createdAt).min().map { .string(AskDay($0, in: zone).description) }
        ])))
        fields.append(AskJSON.Field(key: "reviews", value: .array(shown.enumerated().map { review($1, n: $0 + 1, zone: zone) })))
        let source: ConnectorID? = wanted.count == 1 ? wanted[0] : nil
        let drawn = wanted.compactMap { platform in
            listings?[platform].map { AskVisual.Rating(platform: platform, shown: ShownRating($0, platform: platform, region: nil)) }
        }
        return AskOutcome(json: .object(fields), detail: String(localized: "\(matching.count) 条评论", bundle: .module), source: source,
                          visual: AskVisual.ratings(drawn), reviews: shown.map(\.id))
    }

    static func rating(_ platform: ConnectorID, listing: StoreListing?, zone: TimeZone) -> AskJSON {
        guard let listing else { return .obj(["store": .string(AskRun.sourceName(platform)), "read": false]) }
        let regions = listing.regions.prefix(5).map { region in
            AskJSON.obj([
                "country": .string(region.country.uppercased()),
                "rating": region.rating.map { .number($0, digits: 2) },
                "ratings": region.count.map { .int($0) }
            ])
        }
        return .obj([
            "store": .string(AskRun.sourceName(platform)),
            "rating": listing.rating.map { .number($0, digits: 2) },
            "ratings": listing.ratingCount.map { .int($0) },
            "starsOneToFive": platform == .appStore ? listing.stars.map { .array($0.map { .int($0) }) } : nil,
            "byCountry": regions.isEmpty ? nil : .array(regions),
            "version": listing.version.map { .string($0) },
            "installs": listing.installs.map { .string($0) },
            "crashRatePercent": listing.crashRate.map { .number($0 * 100, digits: 2) },
            "anrRatePercent": listing.anrRate.map { .number($0 * 100, digits: 2) },
            "readAt": listing.readAt.map { .string(AskDay($0, in: zone).description) }
        ])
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
