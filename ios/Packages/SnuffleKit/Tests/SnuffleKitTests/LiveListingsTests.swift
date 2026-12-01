import Foundation
import Testing
@testable import SnuffleKit

/// In the live refresh suite, which runs one test at a time: the stub routes are shared.
extension LiveProviderTests {
    @Test func readsAppStoreListingsLookupsHourlyAndPagesEverySixHours() async throws {
        let project = Project(name: "Clawket", tint: .coral, appStore: AppStoreLink(accountId: nil, appId: "6759597015", appName: "Clawket", bundleId: "com.p697.clawket", countries: ["us"]))
        let lookup = #"{"resultCount":1,"results":[{"wrapperType":"software","trackId":6759597015,"trackName":"Clawket","bundleId":"com.p697.clawket","averageUserRating":4.375,"userRatingCount":8,"version":"3.0.0","currentVersionReleaseDate":"2026-09-22T21:25:22Z"}]}"#
        StubProtocol.reset([
            "itunes.apple.com/lookup": (200, lookup),
            "apps.apple.com/us/app/id6759597015": (200, StoreListingTests.appStorePage(id: "6759597015", counts: "6,1,0,0,1"))
        ])
        let provider = provider(store: MemoryCredentialStore([:]))
        let first = try #require(await provider.listings(for: project, previous: nil).appStore)
        #expect(first.rating == 4.375 && first.ratingCount == 8)
        #expect(first.version == "3.0.0" && first.updated == ISO8601.parse("2026-09-22T21:25:22Z"))
        #expect(first.regions == [RegionRating(country: "us", rating: 4.375, count: 8, stars: [1, 0, 0, 1, 6])])
        #expect(first.stars == [1, 0, 0, 1, 6])
        #expect(first.release == nil, "without a key there is no review state")

        // Within the hour nothing is read; a page that fails later keeps the split read before.
        StubProtocol.reset([:])
        #expect(await provider.listings(for: project, previous: StoreListings(appStore: first)).appStore == first)
        #expect(StubProtocol.seen.isEmpty)
        var stale = first
        stale.readAt = first.readAt?.addingTimeInterval(-7 * 3600)
        stale.pagesReadAt = stale.readAt
        StubProtocol.reset(["itunes.apple.com/lookup": (200, lookup.replacingOccurrences(of: #""userRatingCount":8"#, with: #""userRatingCount":9"#))])
        let later = try #require(await provider.listings(for: project, previous: StoreListings(appStore: stale)).appStore)
        #expect(later.ratingCount == 9 && later.readAt == first.readAt)
        #expect(later.stars == [1, 0, 0, 1, 6] && later.pagesReadAt == stale.pagesReadAt, "the page is tried again next time")
    }

    @Test func readsGooglePlayListingsFromItsPageAndVitals() async throws {
        let google = UUID()
        let store = MemoryCredentialStore([google: .googleOAuth(GoogleOAuthToken(clientId: "c", accessToken: "ya29", refreshToken: "r", expiresAt: .distantFuture))])
        let project = Project(name: "Atlas", tint: .ink, googlePlay: GooglePlayLink(accountId: google, packageName: "com.example.atlas"))
        let reporting = "playdeveloperreporting.googleapis.com/v1beta1/apps/com.example.atlas/"
        StubProtocol.reset([
            "play.google.com/store/apps/details": (200, StoreListingTests.playPage(rating: false)),
            reporting + "crashRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[{"aggregationPeriod":"DAILY","latestEndTime":{"year":2026,"month":11,"day":19,"timeZone":{"id":"America/Los_Angeles"}}}]}}"#),
            reporting + "crashRateMetricSet:query": (200, #"{"rows":[{"metrics":[{"metric":"userPerceivedCrashRate28dUserWeighted","decimalValue":{"value":"0.0127"}}]}]}"#),
            reporting + "anrRateMetricSet": (200, #"{"freshnessInfo":{"freshnesses":[]}}"#)
        ])
        let listing = try #require(await provider(store: store).listings(for: project, previous: nil).googlePlay)
        #expect(listing.installs == "1K+" && listing.rating == nil)
        #expect(listing.crashRate == 0.0127 && listing.anrRate == nil)
        let page = try #require(StubProtocol.seen.first { $0.url?.host() == "play.google.com" }?.url?.query())
        #expect(page.contains("id=com.example.atlas") && page.contains("hl=en") && page.contains("gl=us"))

        // An app with no public page yet (testing only) has nothing to show, which is not a failure.
        StubProtocol.reset([:])
        let unreleased = try #require(await provider(store: store).listings(for: project, previous: nil).googlePlay)
        #expect(unreleased.installs == nil && unreleased.pagesReadAt != nil)
    }
}
