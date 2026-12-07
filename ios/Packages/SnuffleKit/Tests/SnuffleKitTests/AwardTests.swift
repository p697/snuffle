import Foundation
@testable import SnuffleKit
import Testing

struct AwardTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let project = Project(name: "Pocket Ferry", tint: .ink)

    func day(_ n: Int) -> Date { start.addingTimeInterval(Double(n) * 86_400) }

    func snapshot(day n: Int = 0, _ values: [Metric: Double], previous: [Metric: Double] = [:], counting: MetricSettings? = nil) -> ProjectSnapshot {
        ProjectSnapshot(projectId: project.id, fetchedAt: day(n).addingTimeInterval(36_000), dayStart: day(n), values: values, previous: previous, countedAs: counting)
    }

    func kinds(_ book: AwardBook) -> [Award.Kind] { book.awards.map(\.kind) }

    @Test func theFirstReadOnlySetsWhereANumberStands() {
        var book = AwardBook()
        book.observe(snapshot([.totalUsers: 1_500, .mrr: 2_400, .activeSubscriptions: 300]), of: project, refresh: 1)
        #expect(book.awards.isEmpty)
        book.observe(snapshot([.totalUsers: 2_003, .mrr: 2_500, .activeSubscriptions: 300]), of: project, refresh: 2)
        #expect(kinds(book) == [.users(2_000)])
        #expect(book.awards[0].refresh == 2 && book.awards[0].projectName == "Pocket Ferry")
    }

    @Test func aNumberThatDipsAndComesBackIsNotGivenTwice() {
        var book = AwardBook()
        for total in [1_990.0, 2_003, 1_995, 2_010] {
            book.observe(snapshot([.totalUsers: total]), of: project, refresh: nil)
        }
        #expect(kinds(book) == [.users(2_000)])
    }

    @Test func aLeapIsARecountNotGrowth() {
        var book = AwardBook()
        book.observe(snapshot([.totalUsers: 600]), of: project, refresh: nil)
        book.observe(snapshot([.totalUsers: 9_000]), of: project, refresh: nil)
        #expect(book.awards.isEmpty)
        book.observe(snapshot([.totalUsers: 10_100]), of: project, refresh: nil)
        #expect(kinds(book) == [.users(10_000)])
        // A new product still gets its first hundred.
        var fresh = AwardBook()
        fresh.observe(snapshot([.totalUsers: 0]), of: project, refresh: nil)
        fresh.observe(snapshot([.totalUsers: 140]), of: project, refresh: nil)
        #expect(kinds(fresh) == [.users(100)])
    }

    @Test func countingUsersAnotherWayStartsThemOver() {
        var book = AwardBook()
        let signups = MetricSettings(newUsers: .event("user_signed_up"), revenue: .none)
        book.observe(snapshot([.totalUsers: 900], counting: MetricSettings(newUsers: .firstSeen, revenue: .none)), of: project, refresh: nil)
        book.observe(snapshot([.totalUsers: 1_400], counting: signups), of: project, refresh: nil)
        #expect(book.awards.isEmpty)
    }

    @Test func theFirstMoneyOnlyForAProductThatHadNone() {
        var book = AwardBook()
        book.observe(snapshot([.revenueMonth: 0, .mrr: 0, .totalUsers: 40]), of: project, refresh: nil)
        book.observe(snapshot([.revenueMonth: 0, .mrr: 0]), of: project, refresh: nil)
        #expect(book.awards.isEmpty)
        book.observe(snapshot([.revenue: 4.99, .orders: 1, .revenueMonth: 4.99, .mrr: 0]), of: project, refresh: nil)
        #expect(kinds(book) == [.firstRevenue(4.99)])
        #expect(book.awards[0].currency == "USD")

        var earning = AwardBook()
        earning.observe(snapshot([.revenueMonth: 12]), of: project, refresh: nil)
        earning.observe(snapshot([.revenue: 3]), of: project, refresh: nil)
        #expect(earning.awards.isEmpty)
    }

    @Test func mrrAndSubscriptionsGoByTens() {
        #expect(AwardBook.decade(from: 80, to: 120, first: 100) == 100)
        #expect(AwardBook.decade(from: 120, to: 990, first: 100) == nil)
        #expect(AwardBook.decade(from: 9, to: 12, first: 10) == 10)
        var book = AwardBook()
        book.observe(snapshot([.mrr: 950, .activeSubscriptions: 98]), of: project, refresh: nil)
        book.observe(snapshot([.mrr: 1_010, .activeSubscriptions: 101]), of: project, refresh: nil)
        #expect(kinds(book) == [.mrr(1_000), .subscriptions(100)])
    }

    /// Fifteen days of `daily` new users, read once a day: each day closes the one before.
    func watched(daily: Double = 10, days: Int = 15) -> AwardBook {
        var book = AwardBook()
        for n in 0..<days {
            let before = 1_000 + daily * Double(n)
            book.observe(snapshot(day: n, [.totalUsers: before + 3], previous: [.totalUsers: before]), of: project, refresh: nil)
        }
        return book
    }

    @Test func theBestDayComesAfterTwoWeeksAndOnceAWeek() {
        var book = watched()
        #expect(book.awards.isEmpty)
        // Day 15 so far beats every day seen.
        book.observe(snapshot(day: 15, [.totalUsers: 1_150 + 40], previous: [.totalUsers: 1_150]), of: project, refresh: nil, now: day(15))
        #expect(kinds(book) == [.bestDay(40, since: day(0))])
        // A better one the next day waits out the week.
        book.observe(snapshot(day: 16, [.totalUsers: 1_190 + 60], previous: [.totalUsers: 1_190]), of: project, refresh: nil, now: day(16))
        #expect(book.awards.count == 1)

        var early = watched(days: 10)
        early.observe(snapshot(day: 10, [.totalUsers: 1_100 + 80], previous: [.totalUsers: 1_100]), of: project, refresh: nil, now: day(10))
        #expect(early.awards.isEmpty)
    }

    @Test func aDayMissedCountsAsAllItsUsers() {
        var book = watched()
        // Days 15 and 16 were not read: 90 people came over them, so 60 today is no record.
        book.observe(snapshot(day: 17, [.totalUsers: 1_240 + 60], previous: [.totalUsers: 1_240]), of: project, refresh: nil, now: day(17))
        #expect(book.awards.isEmpty)
    }

    @Test func listingsBringTheFirstFiveStarsAndRoundCounts() {
        var book = AwardBook()
        func listings(stars: [Int], count: Int) -> StoreListings {
            StoreListings(appStore: StoreListing(rating: 3, ratingCount: count, stars: stars))
        }
        book.observe(listings(stars: [2, 0, 1, 0, 0], count: 92), of: project, refresh: nil)
        #expect(book.awards.isEmpty)
        book.observe(listings(stars: [2, 0, 1, 0, 1], count: 104), of: project, refresh: nil)
        #expect(kinds(book) == [.firstFiveStar, .ratings(100, store: .appStore)])

        var rated = AwardBook()
        rated.observe(listings(stars: [0, 0, 0, 0, 3], count: 3), of: project, refresh: nil)
        rated.observe(listings(stars: [0, 0, 0, 0, 4], count: 4), of: project, refresh: nil)
        #expect(rated.awards.isEmpty)
    }

    @Test func oneIsBroughtAtATimeAndOneADay() {
        var book = AwardBook()
        book.observe(snapshot([.totalUsers: 950, .mrr: 90]), of: project, refresh: nil, now: day(0))
        book.observe(snapshot([.totalUsers: 1_020, .mrr: 105]), of: project, refresh: nil, now: day(0))
        // Money first; the other goes straight to the wall.
        #expect(book.bring(now: day(0))?.kind == .mrr(100))
        #expect(book.awards.allSatisfy { $0.shown })
        book.observe(snapshot([.totalUsers: 2_050]), of: project, refresh: nil, now: day(0))
        #expect(book.bring(now: day(0)) == nil)
        #expect(book.bring(now: day(1))?.kind == .users(2_000))
        #expect(book.bring(now: day(1)) == nil)
    }

    @Test func aWeekOldAwardGoesToTheWallUnbrought() {
        var book = AwardBook()
        book.observe(snapshot([.totalUsers: 950]), of: project, refresh: nil, now: day(0))
        book.observe(snapshot([.totalUsers: 1_020]), of: project, refresh: nil, now: day(0))
        #expect(book.bring(now: day(8)) == nil)
        #expect(book.awards.allSatisfy { $0.shown })
    }

    @Test func aBookKeepsItsAwardsAcrossFieldsAddedLater() throws {
        var book = AwardBook()
        book.observe(snapshot([.totalUsers: 95]), of: project, refresh: nil)
        book.observe(snapshot([.totalUsers: 120]), of: project, refresh: 4)
        let data = try JSONEncoder().encode(book)
        let read = try JSONDecoder().decode(AwardBook.self, from: data)
        #expect(read == book)
        let old = #"{"awards":[{"kind":{"users":{"_0":100}},"projectId":"\#(project.id)","date":0}]}"#
        let decoded = try JSONDecoder().decode(AwardBook.self, from: Data(old.utf8))
        #expect(decoded.awards.first?.kind == .users(100))
        #expect(decoded.awards.first?.shown == true)
    }
}
