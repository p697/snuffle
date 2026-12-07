import Foundation
@testable import SnuffleKit
import Testing

struct CatGiftTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var dayStart: Date { now.addingTimeInterval(-10 * 3600) }

    func snapshot(_ project: Project, _ values: [Metric: Double], previous: [Metric: Double] = [:]) -> ProjectSnapshot {
        ProjectSnapshot(projectId: project.id, fetchedAt: now, dayStart: dayStart, values: values, previous: previous)
    }

    @Test func milestones() {
        #expect(CatGift.milestone(from: 9_990, to: 10_003) == 10_000)
        #expect(CatGift.milestone(from: 480, to: 2_100) == 2_000)
        #expect(CatGift.milestone(from: 50, to: 99) == nil)
        #expect(CatGift.milestone(from: 1_000, to: 1_001) == nil)
        #expect(CatGift.milestone(from: 1_200, to: 1_100) == nil)
    }

    @Test func bestFirstAndOnlyGoodNews() {
        let a = Project(name: "A", tint: .ink), b = Project(name: "B", tint: .ink)
        let snapshots = [
            a.id: snapshot(a, [.totalUsers: 10_003, .orders: 1, .revenue: 9.99, .newUsers: 20], previous: [.totalUsers: 9_990, .newUsers: 8]),
            b.id: snapshot(b, [.orders: 6, .revenue: 68, .newUsers: 3], previous: [.newUsers: 9]),
        ]
        let reviews = [a.id: [
            Review(storeId: "1", platform: .appStore, projectId: a.id, rating: 5, body: "Open it every day. Love it", createdAt: now.addingTimeInterval(-3600)),
            Review(storeId: "2", platform: .appStore, projectId: a.id, rating: 2, body: "Meh", createdAt: now.addingTimeInterval(-3600)),
            Review(storeId: "3", platform: .appStore, projectId: a.id, rating: 5, body: "Old", createdAt: now.addingTimeInterval(-86_400 * 3)),
        ]]
        let gifts = CatGift.today(projects: [a, b], snapshots: snapshots, reviews: reviews, now: now)
        #expect(gifts.map(\.kind) == [.milestone(10_000), .orders(6, 68), .firstOrder(9.99), .review("Open it every day"), .ahead(12)])
        // Another sale is new news.
        #expect(gifts[1].id == "orders:\(b.id):6")
    }

    @Test func yesterdaysSnapshotBringsNothing() {
        let a = Project(name: "A", tint: .ink)
        let old = ProjectSnapshot(projectId: a.id, fetchedAt: now.addingTimeInterval(-2 * 86_400), dayStart: now.addingTimeInterval(-2 * 86_400), values: [.orders: 3, .revenue: 30])
        #expect(CatGift.today(projects: [a], snapshots: [a.id: old], reviews: [:], now: now).isEmpty)
    }

    @Test func reviewLines() {
        let id = UUID()
        func line(_ title: String?, _ body: String) -> String? {
            CatGift.line(of: Review(storeId: "x", platform: .googlePlay, projectId: id, rating: 5, title: title, body: body, createdAt: now))
        }
        #expect(line("Great app", "Long body") == "Great app")
        #expect(line(nil, "每天打开十几次。真的好用") == "每天打开十几次")
        #expect(line(nil, String(repeating: "a", count: 40))?.count == 22)
        #expect(line(" ", "  ") == nil)
    }
}
