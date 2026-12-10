import Foundation
import Testing
@testable import SnuffleKit

@Suite("Store listings")
struct StoreListingTests {
    /// The shape of an apps.apple.com product page: other apps' ratings may come first.
    static func appStorePage(id: String, counts: String) -> String {
        """
        <html><script type="application/json">{"shelves":{"similar":{"items":[{"$kind":"Ratings","productId":"999","ratingAverage":3.1,"totalNumberOfRatings":40,"context":"productPage","ratingCounts":[1,2,3,4,30]}]},\
        "productRatings":{"$kind":"Shelf","items":[{"$kind":"Ratings","productId":"\(id)","ratingAverage":4.4,"totalNumberOfRatings":8,"context":"productPage","ratingCounts":[\(counts)]}]}}}</script></html>
        """
    }

    /// The shape of a Google Play page: a rating block in another data callback, then the app's own in `ds:5`.
    static func playPage(rating: Bool) -> String {
        let block = rating ? #"[["4.6",4.6],[null,["3",3],["1",1],["2",2],["10",10],["84",84]],["100",100],["12",12],null,[null,[]]],"# : ""
        return """
        <html><script>AF_initDataCallback({key: 'ds:9', data:[[["5.0",5],[null,["0",0],["0",0],["0",0],["0",0],["7",7]],["7",7],["1",1]]]});</script>\
        <script>AF_initDataCallback({key: 'ds:5', data:[\(block)["1,000+",1000,1236,"1K+"],null,[2]]});</script>\
        <script>AF_initDataCallback({key: 'ds:6', data:[]});</script>\
        <div class="TKjAsc"><div><div class="lXlx5">Updated on</div><div class="xg1aie">Oct 7, 2026</div></div></div></html>
        """
    }

    @Test func readsAnAppStoreStorefrontsStarsForThatApp() {
        #expect(StorePageParsing.appStoreStars(Self.appStorePage(id: "6759597015", counts: "6,1,0,0,1"), appId: "6759597015") == [1, 0, 0, 1, 6],
                "five stars first on the page, one star first here")
        #expect(StorePageParsing.appStoreStars(Self.appStorePage(id: "6759597015", counts: "6,1,0,0,1"), appId: "123") == nil, "another app's ratings are not this one's")
        #expect(StorePageParsing.appStoreStars("<html>Not Found</html>", appId: "6759597015") == nil)
    }

    @Test func readsAGooglePlayPage() throws {
        let listing = StorePageParsing.googlePlay(Self.playPage(rating: true))
        #expect(listing.rating == 4.6 && listing.ratingCount == 100)
        #expect(listing.stars == [3, 1, 2, 10, 84], "the app's own block in ds:5, not another callback's")
        #expect(listing.installs == "1K+")
        let updated = try #require(listing.updated)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        #expect(calendar.dateComponents([.year, .month, .day], from: updated) == DateComponents(year: 2026, month: 10, day: 7))

        let few = StorePageParsing.googlePlay(Self.playPage(rating: false))
        #expect(few.rating == nil && few.ratingCount == nil && few.stars == nil, "Google shows no rating until enough people rated")
        #expect(few.installs == "1K+")
        #expect(StorePageParsing.googlePlay("<html></html>") == StoreListing())
    }

    @Test func readsAGooglePlayIconFromPageHTML() {
        let full = """
        <html>
        <meta property="og:image" content="https://play-lh.googleusercontent.com/icon=s0-br30">
        <img src="https://play-lh.googleusercontent.com/icon=w240-h480" srcset="https://play-lh.googleusercontent.com/icon=w480-h960 2x" alt="Icon image" itemprop="image" />
        </html>
        """
        #expect(StorePageParsing.googlePlayIcon(full)?.absoluteString == "https://play-lh.googleusercontent.com/icon=w480-h960",
                "prefers the full-bleed 2x icon over og:image")

        let singleRes = #"<img data-src="https://bad.example/x.png" src="https://play-lh.googleusercontent.com/icon=w240-h480&amp;v=1" alt="Icon image" itemprop="image" />"#
        #expect(StorePageParsing.googlePlayIcon(singleRes)?.absoluteString == "https://play-lh.googleusercontent.com/icon=w240-h480&v=1")

        let ogOnly = #"<meta content="https://play-lh.googleusercontent.com/og-icon=s0-br30" property="og:image">"#
        #expect(StorePageParsing.googlePlayIcon(ogOnly)?.absoluteString == "https://play-lh.googleusercontent.com/og-icon=s0-br30")

        #expect(StorePageParsing.googlePlayIcon(#"<meta property="og:image" content="http://insecure.example/icon.png">"#) == nil)
        #expect(StorePageParsing.googlePlayIcon("<html></html>") == nil)
    }

    @Test func tracksWhetherAProjectCanAutoAdoptAnIcon() throws {
        var fresh = Project(name: "Lumen", tint: .ink)
        #expect(fresh.canAutoAdoptIcon)

        fresh.iconVersion = 1
        #expect(!fresh.canAutoAdoptIcon, "a project with a picture already keeps it")

        fresh.iconVersion = nil
        fresh.iconCustomized = true
        #expect(!fresh.canAutoAdoptIcon, "reverting to the monogram explicitly stops automatic store sync")

        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(fresh))
        #expect(decoded.iconCustomized && !decoded.canAutoAdoptIcon)
    }

    @Test func readsTheNewestVersionsReviewState() throws {
        let json = """
        {"data":[
          {"type":"appStoreVersions","id":"a","attributes":{"versionString":"3.0.0","appVersionState":"READY_FOR_DISTRIBUTION","appStoreState":"READY_FOR_SALE","createdDate":"2026-09-10T08:00:00-07:00"}},
          {"type":"appStoreVersions","id":"b","attributes":{"versionString":"3.1.0","appVersionState":"WAITING_FOR_REVIEW","appStoreState":"WAITING_FOR_REVIEW","createdDate":"2026-11-27T08:00:00-07:00"}},
          {"type":"appStoreVersions","id":"c","attributes":{"versionString":"2.9.0","appStoreState":"REPLACED_WITH_NEW_VERSION","createdDate":"2026-12-01T08:00:00-07:00"}}
        ]}
        """
        #expect(try AppStoreParsing.release(Data(json.utf8)) == AppRelease(version: "3.1.0", state: .waiting), "the newest with a current state")
        let old = #"{"data":[{"type":"appStoreVersions","id":"a","attributes":{"versionString":"1.0","appStoreState":"IN_REVIEW"}}]}"#
        #expect(try AppStoreParsing.release(Data(old.utf8)) == AppRelease(version: "1.0", state: .inReview), "the older field still reads")
        #expect(try AppStoreParsing.release(Data(#"{"data":[]}"#.utf8)) == nil)
        #expect(throws: SourceError.self) { try AppStoreParsing.release(Data("<html>".utf8)) }
    }

    @Test func readsEachPartAtItsOwnPace() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let listing = StoreListing(readAt: now.addingTimeInterval(-1800), pagesReadAt: now.addingTimeInterval(-3 * 3600))
        #expect(!listing.needsRead(at: now) && !listing.needsPages(at: now))
        #expect(listing.needsRead(at: now.addingTimeInterval(1800)), "lookups hourly")
        #expect(!listing.needsPages(at: now.addingTimeInterval(1800)) && listing.needsPages(at: now.addingTimeInterval(3 * 3600)), "pages every six hours")
        #expect(StoreListing().needsRead(at: now) && StoreListing().needsPages(at: now))
        #expect(StoreListing(readAt: now.addingTimeInterval(600)).needsRead(at: now), "a clock set back reads again")
        let swept = StoreListing(sweptAt: now.addingTimeInterval(-2 * 86400))
        #expect(swept.needsSweep(.appStore, at: now) && !swept.needsSweep(.googlePlay, at: now), "every storefront daily, Google Play's pages every three days")
        #expect(RegionRating(country: "us", rating: 4, count: 9, stars: [1, 0, 0, 1, 6], starsCount: 8).needsStars, "a page is read again once its count moved")
        #expect(!RegionRating(country: "us", rating: 4, count: 8, stars: [1, 0, 0, 1, 6], starsCount: 8).needsStars)
    }

    @Test func addsStorefrontSplitsOnlyWhenEveryOneIsKnown() {
        #expect(StoreListing.summed([[1, 0, 0, 1, 6], [0, 0, 0, 0, 1]]) == [1, 0, 0, 1, 7])
        #expect(StoreListing.summed([[1, 0, 0, 1, 6], nil]) == nil)
        #expect(StoreListing.summed([]) == [0, 0, 0, 0, 0])
    }

    @Test func keepsListingsAndCountsNewRatings() throws {
        let project = Project(name: "Clawket", tint: .coral, appStore: AppStoreLink(connectionId: nil, appId: "1", appName: "Clawket", bundleId: "a", countries: ["us"]))
        var cache = RefreshCache()
        let first = StoreListings(appStore: StoreListing(rating: 4.4, ratingCount: 8), googlePlay: StoreListing(rating: 5, ratingCount: 3))
        #expect(cache.land(first, for: project).isEmpty, "nothing to compare the first read with")
        #expect(cache.listings[project.id]?.googlePlay == nil, "a store the project does not connect is not kept")
        #expect(cache.land(StoreListings(appStore: StoreListing(rating: 4.4, ratingCount: 9)), for: project) == [.appStore: 1])
        #expect(cache.land(StoreListings(appStore: StoreListing(rating: 4.4, ratingCount: 9)), for: project).isEmpty)

        cache.forgetStore(.appStore, of: project.id)
        #expect(cache.listings[project.id]?.appStore == nil)

        // A cache saved before listings were kept still opens.
        let old = #"{"snapshots":[],"reviews":[],"refreshCountToday":2}"#
        let decoded = try JSONDecoder().decode(RefreshCache.self, from: Data(old.utf8))
        #expect(decoded.listings.isEmpty && decoded.refreshCountToday == 2)
        let again = try JSONDecoder().decode(RefreshCache.self, from: JSONEncoder().encode(cache))
        #expect(again == cache)
    }

    @Test func mapsAppStoreConnectStates() {
        #expect(AppRelease.state("IN_REVIEW") == .inReview)
        #expect(AppRelease.state("READY_FOR_SALE") == .live && AppRelease.state("READY_FOR_DISTRIBUTION") == .live)
        #expect(AppRelease.state("METADATA_REJECTED") == .rejected)
        #expect(AppRelease.state("PENDING_DEVELOPER_RELEASE") == .pendingRelease)
        #expect(AppRelease.state("REPLACED_WITH_NEW_VERSION") == nil)
    }
}
