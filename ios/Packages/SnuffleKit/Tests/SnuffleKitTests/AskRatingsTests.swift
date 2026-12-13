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
        #expect(record["version"] == nil)
        #expect(record["byCountry"]?.items?.first == ["country": "US", "rating": 4.3, "ratings": 241])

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
        let oldSplit = AskReviews.rating(.appStore, listing: listing, zone: .gmt, now: now).json
        #expect(oldSplit["starsStatus"] == .string("stale") && oldSplit["ratingsStale"] == nil)
        listing.pagesReadAt = now
        listing.readAt = now.addingTimeInterval(-StoreListing.readInterval)
        let oldTotal = AskReviews.rating(.appStore, listing: listing, zone: .gmt, now: now).json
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
        }), zone: .gmt, now: .now, compact: true)
        #expect(JSONValue.parse(withoutText.json.text)?["byCountry"]?.items?.count == 5)
    }

    @Test func filteredStarsDescribeMatchesBeforeLimitingTexts() async throws {
        let atlas = try #require(DemoWorld.projects.first { $0.id == DemoWorld.atlasId })
        for limit in [0, 1, 40] {
            let request = #"{"store":"google_play","days":7,"stars":[4,5],"limit":\#(limit)}"#
            let result = await AskToolsTests.demo("reviews", request, project: atlas)
            let body = try #require(JSONValue.parse(result.output))
            let held = try #require(body["held"])
            #expect(held["inDays"] == 2 && held["inDaysByStars"]?["3"] == 1)
            #expect(held["matching"] == 1 && held["matchingByStars"] == ["1": 0, "2": 0, "3": 0, "4": 1, "5": 0])
            #expect(held["shown"]?.int == min(1, limit))
            #expect(body["reviews"]?.items?.count == min(1, limit))
            #expect(!result.output.contains("Offline-Karten"))
            if limit == 0 {
                #expect(result.items == nil && !result.output.contains("hiking trails"))
            }
        }
    }

    @Test func aggregateOnlyReadsIncludeVitalsAndOneMarketWithoutInferringPlayCounts() async throws {
        let atlas = try #require(DemoWorld.projects.first { $0.id == DemoWorld.atlasId })
        let result = await AskToolsTests.demo("reviews", #"{"store":"google_play","limit":0,"territory":"GBR"}"#, project: atlas)
        let body = try #require(JSONValue.parse(result.output))
        let play = try #require(body["ratings"]?.items?.first)
        #expect(play["ratings"] == 96 && play["rating"] == nil)
        #expect(play["crashRatePercent"] == 1.27 && play["anrRatePercent"] == 0.21)
        #expect(play["byCountry"] == [["country": "GB", "rating": 4.1]])
        #expect(body["reviews"] == [] && result.items == nil && result.visual == nil)
        let listing = StoreListing(regions: [RegionRating(country: "us", rating: 4, count: 52)], crashRate: 0)
        let cached = AskReviews.rating(.googlePlay, listing: listing, zone: .gmt, now: .now, compact: true).json
        let saved = try #require(JSONValue.parse(cached.text))
        #expect(saved["ratingsStale"] == true && saved["crashRatePercent"] == 0)
        #expect(saved["anrRatePercent"] == nil)
        #expect(saved["byCountry"] == [["country": "US", "rating": 4]])
    }

    @Test func territorySelectsTheRequestedMarketEvenBeyondThePreview() throws {
        let project = AskToolsTests.project(appStore: true)
        let labels = ["us", "jp", "gb", "de", "br", "ca"]
        let regions = labels.map { RegionRating(country: $0, rating: 4.5, count: 10) }
        let listing = StoreListing(rating: 4.5, ratingCount: 60, regions: regions, readAt: AskToolsTests.now)
        let cache = RefreshCache(listings: [project.id: StoreListings(appStore: listing)])
        func fetch(_ request: String) throws -> JSONValue {
            let args = try AskToolsTests.read(ReviewsTool(), request)
            let result = AskReviews.run(project: project, store: .appStore, stars: [], days: 30, limit: 0,
                                        filters: args.filters, cache: cache, now: AskToolsTests.now)
            return try #require(JSONValue.parse(result.json.text)?["ratings"]?.items?.first)
        }
        let preview = try fetch("{}")
        #expect(preview["moreCountries"] == true && preview["byCountry"]?.items?.count == 5)
        let named = try fetch(#"{"territory":"ca"}"#)
        #expect(named == (try fetch(#"{"territory":"CAN"}"#)))
        #expect(named["ratings"] == 60 && named["requestedCountry"] == "CA")
        #expect(named["byCountry"] == [["country": "CA", "rating": 4.5, "ratings": 10]])
        let missing = try fetch(#"{"territory":"FR"}"#)
        #expect(missing["countryNotCached"] == true && missing["byCountry"] == nil)
    }

    @Test func chartsUseOnlyTheRequestedMarketAndKeepThePlayCountGlobal() async throws {
        let lumen = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        let result = await AskToolsTests.demo("reviews", #"{"store":"all","territory":"BRA"}"#, project: lumen)
        let ratings = try #require(result.visual?.ratings)
        #expect(ratings.count == 2 && ratings.allSatisfy { $0.shown.country == "br" })
        let app = try #require(ratings.first { $0.platform == .appStore }?.shown)
        let play = try #require(ratings.first { $0.platform == .googlePlay }?.shown)
        #expect(app.rating == 4.8 && app.count == 21 && app.stars == [0, 0, 1, 3, 17])
        #expect(play.rating == 4.6 && play.count == 612)
        let missing = await AskToolsTests.demo("reviews", #"{"store":"app_store","territory":"CA"}"#, project: lumen)
        #expect(missing.visual == nil)
    }

    @Test func croppedReviewsKeepOnlyTheReturnedReferences() async throws {
        let project = AskToolsTests.project(appStore: true)
        let now = AskToolsTests.now
        let reviews = (0..<40).map { Review(storeId: String($0), platform: .appStore, projectId: project.id, rating: 4,
                                             body: String(repeating: "⭐️", count: 600), author: "Never shown", createdAt: now) }
        let listing = StoreListing(rating: 4, ratingCount: 40)
        let cache = RefreshCache(reviews: [project.id: reviews], listings: [project.id: StoreListings(appStore: listing)])
        let call = AskToolsTests.call("reviews", #"{"store":"app_store","stars":[4],"days":7,"limit":40}"#)
        let result = await AskRun.result(call, projects: [project]) { _, project in
            AskReviews.run(project: project, store: .appStore, stars: [4], days: 7, limit: 40, cache: cache, now: now)
        }
        #expect(result.visual != nil)
        let name = "r\(Int.max)"
        let data = AskVisual.named(AskVisual.named(result.output, name, key: "ref"), name)
        #expect(data.utf16.count <= AskToolResult.maxOutput && !data.contains("Never shown"))
        let body = try #require(JSONValue.parse(data))
        let held = try #require(body["held"])
        let count = try #require(body["reviews"]?.items?.count)
        #expect(count > 0 && count < 40 && held["shown"]?.int == count)
        #expect(held["matching"] == 40 && held["matchingByStars"]?["4"] == 40)
        #expect(result.items?.ids == reviews.prefix(count).map(\.id))

        var thread = AskEvidenceTests.thread([.init(callId: call.id, name: call.name, arguments: call.arguments,
                                                    output: data, listed: result.items, source: .appStore, projectId: project.id)])
        #expect(thread.listed(.review)["r1.\(count + 1)"] == nil)
        #expect(thread.listed(.review)["\(call.id).\(count + 1)"] == nil)
        let turn = UUID()
        thread.steps = []
        thread.history = [.init(question: "Read", answer: "Read", turnId: turn)]
        thread.earlier = [call.id: data]
        thread.origins = [call.id: .init(turnId: turn, name: "reviews", ref: name, chart: true, source: .appStore, projectId: project.id)]
        #expect(thread.draftFromHistory(.init(review: "\(name).\(count)", reply: "Thanks")) == "Thanks")
        #expect(thread.draftFromHistory(.init(review: "\(name).\(count + 1)", reply: "Thanks")) == nil)
    }

    @Test func evidenceKeepsExactMarketsAndStarKeysAcrossReads() throws {
        let id = UUID()
        let thread = AskEvidenceTests.thread([
            .init(callId: "ca", name: "reviews", arguments: [:],
                  output: #"{"ratings":[{"store":"app_store","byCountry":[{"country":"CA","ratings":44}]}],"filter":{"territory":"CAN"},"held":{"matching":11,"matchingByStars":{"3":2,"4":9}}}"#,
                  source: .appStore, projectId: id),
            .init(callId: "us", name: "reviews", arguments: [:],
                  output: #"{"ratings":[{"store":"app_store","byCountry":[{"country":"US","ratings":75}]}],"filter":{"territory":"USA"},"held":{"matching":4,"byStars":[0,0,1,3,0]}}"#,
                  source: .appStore, projectId: id)
        ])
        let answer = AskAnswer(answer: "Ratings", cards: [
            .init(label: "CA", value: 44, previous: 75, source: "app_store", callId: "r1.ratings.0.byCountry.0.ratings"),
            .init(label: "Four", value: 9, previous: 2, source: "app_store", callId: "r1.held.matchingByStars.4"),
            .init(label: "Wrong bin", value: 9, source: "app_store", callId: "r1.held.matchingByStars.3"),
            .init(label: "Saved", value: 3, source: "app_store", callId: "r2.held.byStars.3"),
            .init(label: "Reviews", value: 11, previous: 4, source: "app_store", callId: "r1.held.matching")
        ])
        let cards = answer.verified(in: thread).cards
        #expect(cards.map(\.field) == ["ratings.0.byCountry.0.ratings", "held.matchingByStars.4", "held.byStars.3", "held.matching"])
        #expect(cards.allSatisfy { $0.previous == nil })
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
