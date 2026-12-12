import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask: cumulative store ratings and local written reviews")
struct AskRatingsTests {
    @Test func theTwoCountsRemainDistinctEvenWhenNoTextWasRequested() async throws {
        let ferry = try #require(DemoWorld.projects.first { $0.id == DemoWorld.ferryId })
        let result = await AskToolsTests.demo("reviews", #"{"store":"app_store","days":7,"stars":[1,2],"reply":"unanswered","limit":0}"#, project: ferry)
        let output = try #require(JSONValue.parse(result.output))
        let record = try #require(output["ratings"]?.items?.first)
        #expect(result.source == .appStore)
        #expect(result.visual == nil && result.items == nil)
        #expect(output["reviews"] == [])
        #expect(output["held"]?["matching"] == 2 && output["held"]?["unanswered"] == 2)
        #expect(record["store"] == "app_store")
        #expect(record["rating"] == 4.32 && record["ratings"] == 318)
        #expect(record["starsOneToFive"] == [17, 9, 21, 69, 202])
        #expect(record["ratingsOneOrTwoStars"] == 26 && record["starsStatus"] == "cached")
        #expect(record["ratingsReadAt"] != nil && record["starsPagesCheckedAt"] != nil)
        #expect(record["version"] == nil && record["byCountry"] == nil)

        let world = AskToolsTests.world
        let now = world.simulatedNow
        let cache = RefreshCache(reviews: [ferry.id: world.reviews(of: ferry)[.appStore] ?? []],
                                 listings: [ferry.id: world.listings(for: ferry, at: now)])
        let context = try #require(AskContext.stores(ferry, cache: cache, now: now).first)
        for key in ["rating", "ratings", "ratingsOneOrTwoStars", "starsOneToFive", "starsStatus"] {
            #expect(context[key] == record[key])
        }
        #expect(context["ratingsReadAt"] != nil && context["lowReviewsLast7Days"] == 2)
        let full = AskReviews.run(project: ferry, store: .appStore, stars: [5], days: 1, limit: 1, cache: cache, now: now)
        #expect(full.visual?.ratings?.first?.shown.stars == [17, 9, 21, 69, 202])
        #expect(JSONValue.parse(full.json.text)?["ratings"]?.items?.first?["ratingsOneOrTwoStars"] == 26)
    }

    @Test func changedCountsCannotLendTheWrongSplitToAnAnswerOrChart() throws {
        let project = AskToolsTests.project(appStore: true)
        let now = AskToolsTests.now
        var listing = StoreListing(rating: 4, ratingCount: 5, stars: [1, 0, 0, 1, 3], regions: [
            RegionRating(country: "us", rating: 5, count: 2, stars: [0, 0, 0, 0, 3], starsCount: 3),
            RegionRating(country: "ca", rating: 2.5, count: 3, stars: [1, 0, 0, 1, 0], starsCount: 2)
        ], readAt: now, pagesReadAt: now)
        let cache = RefreshCache(listings: [project.id: StoreListings(appStore: listing)])
        let result = AskReviews.run(project: project, store: .appStore, stars: [], days: 30, limit: 1, cache: cache, now: now)
        let record = try #require(JSONValue.parse(result.json.text)?["ratings"]?.items?.first)
        #expect(record["ratings"] == 5 && record["starsStatus"] == "unavailable")
        #expect(record["starsOneToFive"] == nil && record["ratingsOneOrTwoStars"] == nil)
        #expect(result.visual?.ratings?.first?.shown.stars == nil)
        #expect(AskContext.stores(project, cache: cache, now: now).first?["starsOneToFive"] == nil)
        listing.regions = []
        let invalid: [[Int]?] = [nil, [], [1, 4], [1, 2, 0, 0, 1], [-1, 2, 2, 1, 1], [.max, 1, 0, 0, 0]]
        for split in invalid {
            listing.stars = split
            #expect(AskRating(listing, platform: .appStore, now: now).low == nil)
        }
    }

    @Test func theListingAndTheStarPagesExpireIndependently() {
        let now = AskToolsTests.now
        var listing = StoreListing(rating: 3, ratingCount: 5, stars: [1, 1, 1, 1, 1],
                                   readAt: now, pagesReadAt: now.addingTimeInterval(-StoreListing.pageInterval))
        let oldSplit = AskReviews.rating(.appStore, listing: listing, zone: .gmt, now: now)
        #expect(oldSplit["starsStatus"] == .string("stale") && oldSplit["ratingsStale"] == nil)
        listing.pagesReadAt = now
        listing.readAt = now.addingTimeInterval(-StoreListing.readInterval)
        let oldTotal = AskReviews.rating(.appStore, listing: listing, zone: .gmt, now: now)
        #expect(oldTotal["starsStatus"] == .string("stale") && oldTotal["ratingsStale"] == .bool(true))
    }

    @Test func playRegionalSharesAreNotStorewideCounts() async throws {
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let result = await AskToolsTests.demo("reviews", #"{"store":"google_play","limit":0}"#, project: lumen)
        let record = try #require(JSONValue.parse(result.output)?["ratings"]?.items?.first)
        #expect(result.source == .googlePlay && record["ratings"] == 612)
        #expect(record["rating"] == nil && record["starsOneToFive"] == nil && record["ratingsOneOrTwoStars"] == nil)
    }

    @Test func comparingMarketsDoesNotRequireReturningAnyReviewText() async throws {
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let result = await AskToolsTests.demo("reviews", #"{"store":"all","limit":0}"#, project: lumen)
        let output = try #require(JSONValue.parse(result.output))
        let stores = try #require(output["ratings"]?.items)
        #expect(stores.count == 2)
        #expect(output["reviews"] == [] && result.items == nil && result.visual == nil)
        for store in stores {
            let regions = try #require(store["byCountry"]?.items)
            #expect((1...5).contains(regions.count))
            #expect(regions.contains { $0["country"] == "US" && $0["rating"] != nil })
            #expect(store["version"] == nil)
        }
        let play = try #require(stores.first { $0["store"] == "google_play" })
        #expect(play["rating"] == nil && play["ratings"] == 612)
        let withoutText = AskReviews.rating(.googlePlay, listing: StoreListing(regions: (0..<9).map {
            RegionRating(country: "m\($0)", rating: 4, count: nil)
        }), zone: .gmt, now: .now, compact: true, comparing: true)
        #expect(JSONValue.parse(withoutText.text)?["byCountry"]?.items?.count == 5)
    }

    @Test func numbersAreBoundToTheirStoreAndTheirStarBin() {
        let thread = AskEvidenceTests.thread([
            .init(callId: "both", name: "reviews", arguments: [:],
                  output: #"{"ratings":[{"store":"app_store","ratingsOneOrTwoStars":26,"starsOneToFive":[17,9,21,69,202]},{"store":"google_play","ratings":22}]}"#,
                  sources: [.appStore, .googlePlay])
        ])
        let answer = AskAnswer(answer: "Ratings", cards: [
            .init(label: "Low", value: 26, source: "app_store"),
            .init(label: "One", value: 17, previous: 9, source: "app_store", callId: "r1.ratings.0.starsOneToFive.0"),
            .init(label: "Other store", value: 17, source: "google_play"),
            .init(label: "Other star", value: 17, source: "app_store", callId: "r1.ratings.0.starsOneToFive.1")
        ])
        let cards = answer.verified(in: thread).cards
        #expect(cards.map(\.field) == ["ratings.0.ratingsOneOrTwoStars", "ratings.0.starsOneToFive.0"])
        #expect(cards.last?.previous == nil)
    }
}

extension LiveProviderTests {
    @Test func ratingQuestionsDoNotStartAStoreRefresh() async {
        StubProtocol.reset([:])
        let result = await ask("reviews", #"{"store":"app_store","limit":0}"#, project: AskToolsTests.project(appStore: true))
        #expect(JSONValue.parse(result.output)?["ratings"]?.items?.first?["read"] == false)
        #expect(StubProtocol.seen.isEmpty)
    }
}
