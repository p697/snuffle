import Foundation
import Testing
@testable import SnuffleKit

/// In the live refresh suite, which runs one test at a time: the stub routes are shared.
extension LiveProviderTests {
    static func lookup(_ count: Int, rating: Double) -> String {
        #"{"resultCount":1,"results":[{"wrapperType":"software","trackId":6759597015,"trackName":"Clawket","bundleId":"com.p697.clawket","averageUserRating":\#(rating),"userRatingCount":\#(count),"version":"3.0.0","currentVersionReleaseDate":"2026-09-22T21:25:22Z"}]}"#
    }

    @Test func readsEveryAppStoreStorefrontDailyAndTheRatedOnesHourly() async throws {
        let project = Project(name: "Clawket", tint: .coral, appStore: AppStoreLink(accountId: nil, appId: "6759597015", appName: "Clawket", bundleId: "com.p697.clawket", countries: ["us"]))
        let lookup = "itunes.apple.com/lookup?id=6759597015&country="
        let routes: [String: (Int, String)] = [
            "itunes.apple.com/lookup": (200, #"{"resultCount":0,"results":[]}"#),
            lookup + "us": (200, Self.lookup(8, rating: 4.375)),
            lookup + "tw": (200, Self.lookup(1, rating: 5)),
            "apps.apple.com/us/app/id6759597015": (200, StoreListingTests.appStorePage(id: "6759597015", counts: "6,1,0,0,1")),
            "apps.apple.com/tw/app/id6759597015": (200, StoreListingTests.appStorePage(id: "6759597015", counts: "1,0,0,0,0"))
        ]
        StubProtocol.reset(routes)
        let provider = provider(store: MemoryCredentialStore([:]))
        let first = try #require(await provider.listings(for: project, previous: nil).appStore)
        #expect(StubProtocol.seen.filter { $0.url?.host() == "itunes.apple.com" }.count == Territory.storefronts.count, "every storefront once")
        #expect(first.regions.map(\.country) == ["us", "tw"], "the storefronts with ratings, most first")
        #expect(first.ratingCount == 9 && first.rating == (4.375 * 8 + 5) / 9)
        #expect(first.stars == [1, 0, 0, 1, 7], "both storefronts' splits added up")
        #expect(first.version == "3.0.0" && first.sweptAt != nil && first.release == nil)

        // Within the hour nothing is read.
        StubProtocol.reset([:])
        #expect(await provider.listings(for: project, previous: StoreListings(appStore: first)).appStore == first)
        #expect(StubProtocol.seen.isEmpty)

        // Hours later only the rated storefronts are looked up, and only the page of the one whose count moved.
        var stale = first
        stale.readAt = first.readAt?.addingTimeInterval(-7 * 3600)
        stale.pagesReadAt = stale.readAt
        var moved = routes
        moved[lookup + "us"] = (200, Self.lookup(9, rating: 4.4))
        moved["apps.apple.com/us/app/id6759597015"] = (200, StoreListingTests.appStorePage(id: "6759597015", counts: "7,1,0,0,1"))
        StubProtocol.reset(moved)
        let later = try #require(await provider.listings(for: project, previous: StoreListings(appStore: stale)).appStore)
        #expect(StubProtocol.seen.filter { $0.url?.host() == "itunes.apple.com" }.count == 2)
        #expect(StubProtocol.seen.filter { $0.url?.host() == "apps.apple.com" }.map { $0.url?.path() } == ["/us/app/id6759597015"])
        #expect(later.ratingCount == 10 && later.stars == [1, 0, 0, 1, 8])
        #expect(later.sweptAt == first.sweptAt)
    }

    @Test func readsGooglePlayInEachCountryThatShowsARating() async throws {
        let google = UUID()
        let store = MemoryCredentialStore([google: .googleOAuth(GoogleOAuthToken(clientId: "c", accessToken: "ya29", refreshToken: "r", expiresAt: .distantFuture))])
        let project = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(accountId: google, packageName: "com.example.atlas"))
        let reporting = "playdeveloperreporting.googleapis.com/v1beta1/apps/com.example.atlas/"
        let routes: [String: (Int, String)] = [
            "play.google.com/store/apps/details": (200, StoreListingTests.playPage(rating: false)),
            "play.google.com/store/apps/details?id=com.example.atlas&hl=en&gl=gb": (200, StoreListingTests.playPage(rating: true)),
            reporting + "crashRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[{"aggregationPeriod":"DAILY","latestEndTime":{"year":2026,"month":11,"day":19,"timeZone":{"id":"America/Los_Angeles"}}}]}}"#),
            reporting + "crashRateMetricSet:query": (200, #"{"rows":[{"metrics":[{"metric":"userPerceivedCrashRate28dUserWeighted","decimalValue":{"value":"0.0127"}}]}]}"#),
            reporting + "anrRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[]}}"#)
        ]
        StubProtocol.reset(routes)
        let first = try #require(await provider(store: store).listings(for: project, previous: nil).googlePlay)
        let pages = StubProtocol.seen.filter { $0.url?.host() == "play.google.com" }.compactMap { $0.url?.query() }
        #expect(pages.count == GooglePlayRegions.most && pages.contains { $0.contains("gl=ua") }, "the phone's country among them")
        #expect(first.regions == [RegionRating(country: "gb", rating: 4.6, count: nil, stars: [3, 1, 2, 10, 84])])
        #expect(first.rating == nil && first.ratingCount == 100, "one country's average is not the store's")
        #expect(first.installs == "1K+" && first.crashRate == 0.0127 && first.anrRate == nil)
        #expect(first.sweptAt != nil)

        // Six hours on, only the country with a rating is read again.
        var stale = first
        stale.pagesReadAt = first.pagesReadAt?.addingTimeInterval(-7 * 3600)
        StubProtocol.reset(routes)
        let later = try #require(await provider(store: store).listings(for: project, previous: StoreListings(googlePlay: stale)).googlePlay)
        #expect(StubProtocol.seen.filter { $0.url?.host() == "play.google.com" }.compactMap { $0.url?.query() }.allSatisfy { $0.contains("gl=gb") })
        #expect(later.regions == first.regions && later.sweptAt == first.sweptAt)

        // An app with no public page yet (testing only) has nothing to show, which is not a failure.
        StubProtocol.reset([:])
        let unreleased = try #require(await provider(store: store).listings(for: project, previous: nil).googlePlay)
        #expect(unreleased.installs == nil && unreleased.regions.isEmpty && unreleased.pagesReadAt != nil)
    }
}
