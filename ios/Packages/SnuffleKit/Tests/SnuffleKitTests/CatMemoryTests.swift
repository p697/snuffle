import Foundation
@testable import SnuffleKit
import Testing

struct CatMemoryTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func remembersTheFirstDayAndCounts() {
        var memory = CatMemory()
        memory.refreshed(at: date(2026, 3, 9))
        memory.refreshed(at: date(2026, 3, 10))
        #expect(memory.metOn == date(2026, 3, 9))
        #expect(memory.refreshes == 2)
    }

    @Test func asleepOnlyAfterThreeDaysAway() {
        let last = date(2026, 3, 9)
        #expect(!CatMemory.away(lastRefresh: nil, now: last))
        #expect(!CatMemory.away(lastRefresh: last, now: last.addingTimeInterval(3 * 86_400 - 60)))
        #expect(CatMemory.away(lastRefresh: last, now: last.addingTimeInterval(3 * 86_400 + 60)))
    }

    @Test func anniversaryOnlyOnTheDayAfterAYear() {
        let memory = CatMemory(metOn: date(2026, 3, 9, hour: 23))
        #expect(memory.anniversary(on: date(2026, 3, 9), calendar: calendar) == nil)
        #expect(memory.anniversary(on: date(2027, 3, 9, hour: 1), calendar: calendar) == 1)
        #expect(memory.anniversary(on: date(2027, 3, 10), calendar: calendar) == nil)
        #expect(memory.anniversary(on: date(2029, 3, 9), calendar: calendar) == 3)
        #expect(CatMemory().anniversary(on: date(2027, 3, 9), calendar: calendar) == nil)
    }

    @Test func hatOnNewYearAndLunarNewYearForChinese() {
        let memory = CatMemory()
        #expect(CatWear.today(pro: false, memory: memory, now: date(2027, 1, 1), calendar: calendar, language: "en").hat)
        // 2027's lunar new year falls on February 6.
        #expect(CatWear.today(pro: false, memory: memory, now: date(2027, 2, 6), calendar: calendar, language: "zh-Hans-CN").hat)
        #expect(!CatWear.today(pro: false, memory: memory, now: date(2027, 2, 6), calendar: calendar, language: "en").hat)
        #expect(!CatWear.today(pro: false, memory: memory, now: date(2027, 2, 7), calendar: calendar, language: "zh-Hant").hat)
    }

    @Test func bowWithPro() {
        #expect(CatWear.today(pro: true, memory: CatMemory(), now: date(2027, 5, 5), calendar: calendar, language: "en") == CatWear(bow: true))
        #expect(CatWear.today(pro: false, memory: CatMemory(), now: date(2027, 5, 5), calendar: calendar, language: "en") == CatWear())
    }

    @Test func decodesWhatAnOlderVersionWrote() throws {
        let memory = try JSONDecoder().decode(CatMemory.self, from: Data("{}".utf8))
        #expect(memory == CatMemory())
    }
}
