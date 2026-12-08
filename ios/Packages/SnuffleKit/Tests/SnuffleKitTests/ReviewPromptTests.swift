import Foundation
@testable import SnuffleKit
import Testing

struct ReviewPromptTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    func date(_ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    @Test func streakCountsDaysInARow() {
        var prompt = ReviewPrompt()
        prompt.refreshed(at: date(3, 9, hour: 9), calendar: calendar)
        prompt.refreshed(at: date(3, 9, hour: 22), calendar: calendar)
        #expect(prompt.streak == 1)
        #expect(!prompt.momentsOpen)
        prompt.refreshed(at: date(3, 10, hour: 0), calendar: calendar)
        #expect(prompt.streak == 2)
        #expect(prompt.momentsOpen)
        #expect(!prompt.streakReached)
        prompt.refreshed(at: date(3, 11, hour: 23), calendar: calendar)
        #expect(prompt.streakReached)
    }

    @Test func aMissedDayStartsOver() {
        var prompt = ReviewPrompt()
        prompt.refreshed(at: date(3, 9), calendar: calendar)
        prompt.refreshed(at: date(3, 10), calendar: calendar)
        prompt.refreshed(at: date(3, 12), calendar: calendar)
        #expect(prompt.streak == 1)
        #expect(prompt.days == ReviewPrompt.momentDays)
    }

    @Test func streakCrossesMonthEnds() {
        var prompt = ReviewPrompt()
        prompt.refreshed(at: date(2, 28), calendar: calendar)
        prompt.refreshed(at: date(3, 1), calendar: calendar)
        #expect(prompt.streak == 2)
    }

    @Test func askingRestartsTheStreakFromTomorrow() {
        var prompt = ReviewPrompt()
        for day in 9...11 { prompt.refreshed(at: date(3, day), calendar: calendar) }
        prompt.asked(at: date(3, 11), version: "1.0")
        #expect(prompt.streak == 0)
        prompt.refreshed(at: date(3, 11, hour: 20), calendar: calendar)
        #expect(prompt.streak == 0)
        prompt.refreshed(at: date(3, 12), calendar: calendar)
        #expect(prompt.streak == 1)
    }

    @Test func budgetHoldsCooldownVersionAndYear() {
        var prompt = ReviewPrompt()
        let start = date(1, 1)
        #expect(prompt.allows(at: start, version: "1.0"))
        #expect(!prompt.allows(at: start, version: ""))
        prompt.asked(at: start, version: "1.0")
        #expect(!prompt.allows(at: start.addingTimeInterval(89 * 86_400), version: "1.1"))
        #expect(!prompt.allows(at: start.addingTimeInterval(200 * 86_400), version: "1.0"))
        #expect(prompt.allows(at: start.addingTimeInterval(91 * 86_400), version: "1.1"))
        prompt.asked(at: start.addingTimeInterval(91 * 86_400), version: "1.1")
        prompt.asked(at: start.addingTimeInterval(182 * 86_400), version: "1.2")
        #expect(!prompt.allows(at: start.addingTimeInterval(300 * 86_400), version: "1.3"), "three in a year")
        #expect(prompt.allows(at: start.addingTimeInterval(366 * 86_400), version: "1.3"))
        prompt.asked(at: start.addingTimeInterval(366 * 86_400), version: "1.3")
        #expect(prompt.attempts.count == 3, "a year-old request is dropped")
    }

    @Test func ratingByHandStartsTheCooldown() {
        var prompt = ReviewPrompt()
        prompt.ratedByHand(at: date(1, 1))
        #expect(!prompt.allows(at: date(3, 1), version: "1.0"))
        #expect(prompt.allows(at: date(4, 2), version: "1.0"))
    }
}
