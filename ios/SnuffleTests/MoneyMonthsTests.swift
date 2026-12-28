import SnuffleKit
import XCTest
@testable import Snuffle

@MainActor
final class MoneyMonthsTests: XCTestCase {
    func testRevenueCatMonthsFollowSalesAndIgnoreRepeatedRefreshes() {
        let now = Date()
        var project = Project(name: "Shop", tint: .ink)
        project.metrics.revenue = .revenueCat
        var snapshot = ProjectSnapshot(projectId: project.id, fetchedAt: now, dayStart: now, values: [.revenueTotal: 35])
        func key() -> RevenueMonthsKey { RevenueMonthsKey(project: project, snapshot: snapshot, now: now) }
        let first = key()
        snapshot.fetchedAt = now.addingTimeInterval(10)
        snapshot[.revenueTotal] = 35.00000001
        XCTAssertEqual(key(), first)
        snapshot[.revenueTotal] = 44.99
        XCTAssertNotEqual(key(), first)
        let second = key()
        snapshot[.orders] = 2
        XCTAssertNotEqual(key(), second)
        project.metrics.revenue = .stripe
        let stripe = key()
        snapshot[.revenueTotal] = 60
        XCTAssertEqual(key(), stripe)
    }

    /// 12 个月 and 全部 add up the demo's months: a year highlighted among them, the year before for comparison,
    /// everything since the first sale, a picked month alone, and no order list.
    func testYearAndAllTimeCountByTheMonth() async throws {
        let priorWorkspace = SharedContainer.workspace.load()
        let priorSettings = SharedContainer.settings.load()
        defer {
            if let priorWorkspace { SharedContainer.workspace.save(priorWorkspace) } else { SharedContainer.workspace.remove() }
            if let priorSettings { SharedContainer.settings.save(priorSettings) } else { SharedContainer.settings.remove() }
        }
        SharedContainer.settings.save(AppSettings(demoMode: true))
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let lumen = DemoWorld.lumenId
        let empty = MoneyPage(model: model, period: .year, day: nil, picked: lumen)
        XCTAssertFalse(empty.complete)
        XCTAssertNil(empty.total, "no total before the months are read")

        await model.readRevenueMonths()
        let months = try XCTUnwrap(model.revenueMonths[lumen])
        XCTAssertGreaterThan(months.months.count, 12)

        let year = MoneyPage(model: model, period: .year, day: nil, picked: lumen)
        XCTAssertEqual(year.range, 0..<12)
        XCTAssertEqual(year.columns, months.months.count)
        XCTAssertEqual(year.bars.count, months.months.count)
        XCTAssertEqual(try XCTUnwrap(year.total), months.year, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(year.before?.amount), try XCTUnwrap(months.yearBefore), accuracy: 0.01)
        XCTAssertTrue(year.orderGroups.isEmpty)
        XCTAssertNil(year.marked)
        XCTAssertEqual(year.label(0), String(localized: "本月"))

        let all = MoneyPage(model: model, period: .all, day: nil, picked: lumen)
        XCTAssertEqual(all.range, 0..<months.months.count)
        XCTAssertEqual(try XCTUnwrap(all.total), months.allTime, accuracy: 0.01)
        XCTAssertNil(all.before)
        XCTAssertFalse(all.splits.isEmpty, "months split by country and product")

        let picked = MoneyPage(model: model, period: .all, day: 2, picked: lumen)
        XCTAssertEqual(try XCTUnwrap(picked.total), months.months[2].revenue, accuracy: 0.01)

        // The months are kept for the hour: asking again reads nothing new.
        let readAt = months.readAt
        await model.readRevenueMonths()
        XCTAssertEqual(model.revenueMonths[lumen]?.readAt, readAt)
    }
}
