import Foundation
@testable import SnuffleKit
import Testing

struct RefreshRecapTests {
    typealias Entry = RefreshRecord.ProjectEntry

    let ferry = UUID(), lumen = UUID()
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    let users = Metric.newUsers.id, money = Metric.revenue.id, orders = Metric.orders.id

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        calendar.firstWeekday = 2
        return calendar
    }

    /// "30 09:28" is that time in Shanghai in December 2026.
    func at(_ text: String) -> Date { try! Date("2026-12-\(text.replacingOccurrences(of: " ", with: "T")):00+08:00", strategy: .iso8601) }
    func day(_ number: Int) -> Date { at("\(number) 00:00") }

    func record(_ time: String, zone: TimeZone? = nil, _ entries: Entry...) -> RefreshRecord {
        RefreshRecord(at: at(time), zone: zone ?? shanghai, place: .app, trigger: "manual", number: 1, projects: entries)
    }

    func first(_ day: Int, _ values: [String: Double]) -> Entry { Entry(id: ferry, outcome: .unknown, day: self.day(day), values: values) }
    func moved(_ day: Int, _ values: [String: Double], by changes: [String: Double]) -> Entry {
        Entry(id: ferry, outcome: .moved, day: self.day(day), values: values, changes: changes)
    }
    func quiet(_ day: Int) -> Entry { Entry(id: ferry, outcome: .quiet, day: self.day(day)) }

    @Test func addsUpWhatEachRefreshBrought() {
        let recap = RefreshHistory([
            record("30 09:28", first(30, [users: 11, money: 0, orders: 0])),
            record("30 10:00", quiet(30)),
            record("30 10:05", quiet(30)),
            record("30 10:10", quiet(30)),
            record("30 16:36", moved(30, [users: 13, money: 4.99, orders: 1], by: [users: 2, money: 4.99, orders: 1])),
            record("30 19:01", moved(30, [users: 13, money: 34.98, orders: 2], by: [money: 29.99, orders: 1])),
            record("30 23:51", quiet(30))
        ], calendar: calendar).day(at("30 12:00"))
        #expect(recap.looks.count == 7 && recap.hits == 3 && recap.sales == 2)
        #expect(recap.users == 13)
        #expect(recap.money == [ferry: 34.98])
        #expect(recap.longestDry.map(\.id) == [2, 3, 4])
        #expect(recap.lines.count == 5)
        #expect(recap.moments.map(\.kind) == [.first, .dry(3), .firstSale, .best, .last])
        #expect(recap.looks[4].minute == 16 * 60 + 36)
    }

    /// The first line of the log comes from a project the phone was already reading: what stood there is not news.
    @Test func theLogsFirstLineCountsOnlyWhatMoved() {
        let recap = RefreshHistory([
            record("30 13:00", moved(30, [users: 40, money: 9.98, orders: 2], by: [users: 1])),
            record("30 13:05", moved(30, [users: 42, money: 9.98, orders: 2], by: [users: 2]))
        ], calendar: calendar).day(at("30 12:00"))
        #expect(recap.users == 3 && recap.money.isEmpty)
    }

    /// RevenueCat's day is UTC's: at the project's midnight its sales stand, and at 08:00 in Shanghai they start over.
    @Test func utcSalesAreNotCountedTwiceAtMidnight() {
        let records = [
            record("29 23:50", first(29, [users: 5, money: 4.99, orders: 1])),
            record("30 00:20", first(30, [users: 1, money: 4.99, orders: 1])),
            record("30 00:40", moved(30, [users: 1, money: 9.98, orders: 2], by: [money: 4.99, orders: 1])),
            record("30 08:10", moved(30, [users: 2, money: 0, orders: 0], by: [users: 1, money: -9.98, orders: -2])),
            record("30 09:00", moved(30, [users: 2, money: 29.99, orders: 1], by: [money: 29.99, orders: 1]))
        ]
        let recap = RefreshHistory(records, utcSales: [ferry], calendar: calendar).day(at("30 12:00"))
        #expect(recap.looks.map { $0.money[ferry] ?? 0 } == [0, 4.99, 0, 29.99])
        #expect(recap.looks.map(\.users) == [1, 0, 1, 0])
        #expect(recap.sales == 2)
    }

    @Test func aRefundKeepsItsLine() {
        let recap = RefreshHistory([
            record("30 09:00", first(30, [money: 4.99, orders: 1])),
            record("30 10:00", moved(30, [money: 0, orders: 0], by: [money: -4.99, orders: -1]))
        ], calendar: calendar).day(at("30 12:00"))
        #expect(recap.hits == 1 && recap.lines.count == 2)
        #expect(recap.money == [ferry: 0])
    }

    @Test func aProjectWithoutUsersOrSalesShowsWhatRose() {
        let entry = Entry(id: lumen, outcome: .moved, day: day(30), values: [Metric.activeToday.id: 9], changes: [Metric.activeToday.id: 2, Metric.reviewsToAnswer.id: 1])
        let look = RefreshHistory([record("30 09:00", entry)], calendar: calendar).day(at("30 12:00")).looks[0]
        #expect(look.finds == [RefreshFind(project: lumen, others: [Metric.activeToday.id: 2])])
    }

    /// 23:58 on a trip stays on the day it was there.
    @Test func keepsTheDayWhereThePhoneWas() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let history = RefreshHistory([record("29 23:30", zone: tokyo, quiet(29))], calendar: calendar)
        #expect(history.day(at("29 12:00")).looks.isEmpty)
        #expect(history.day(at("30 12:00")).looks.first?.minute == 30)
    }

    @Test func aWeekStartsWhereTheCalendarSays() {
        let history = RefreshHistory([record("28 09:00", quiet(28)), record("30 09:00", quiet(30))], calendar: calendar)
        let week = history.week(at("30 12:00"))
        #expect(week.date == day(28))
        #expect(week.days.map(\.looks.count) == [1, 0, 1, 0, 0, 0, 0] && week.count == 2)
        var american = calendar
        american.firstWeekday = 1
        #expect(RefreshHistory.weekStart(at("30 12:00"), calendar: american) == day(27))
    }

    @Test func aWeekAcrossNewYearNamesNoYear() {
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28))!
        let text = Format.days(from: start, to: Calendar.current.date(byAdding: .day, value: 6, to: start)!)
        #expect(!text.contains("202") && text.contains("28") && text.contains("3"))
    }

    @Test func demoDaysAreAlwaysTheSame() {
        let now = at("30 12:00")
        let records = DemoRefreshes.records(now: now, calendar: calendar)
        #expect(records == DemoRefreshes.records(now: now, calendar: calendar))
        #expect(records.allSatisfy { $0.at < day(30) })
        let history = RefreshHistory(records, calendar: calendar)
        #expect(history.days.count == 13)
        #expect(history.days.values.allSatisfy { (26...52).contains($0.looks.count) && $0.users > 20 })
    }

    @Test func passesOverOtherDaysLines() {
        let log = RefreshLog(directory: FileManager.default.temporaryDirectory.appending(path: "refresh-log-\(UUID().uuidString)"))
        #expect(log.first == nil)
        for time in ["28 09:00", "29 09:00", "30 09:00"] { log.append(record(time, quiet(28))) }
        #expect(log.records(from: day(29), to: day(30)).map(\.at) == [at("29 09:00")])
        #expect(log.first == at("28 09:00"))
    }
}
