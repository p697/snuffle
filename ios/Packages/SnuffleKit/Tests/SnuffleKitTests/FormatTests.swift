import Foundation
import Testing
@testable import SnuffleKit

@Suite("Formatting")
struct FormatTests {
    @Test func numbersUseTheLanguagesSeparatorsWithLatinDigits() {
        #expect(Format.number(12_345, locale: Locale(identifier: "en_US")) == "12,345")
        #expect(Format.number(12_345, locale: Locale(identifier: "de_DE")) == "12.345")
        // Arabic and Hindi default to their own digits; the odometer only draws 0–9.
        #expect(Format.number(12_345, locale: Locale(identifier: "ar_SA")).allSatisfy { !$0.isNumber || $0.isASCII })
        #expect(Format.number(7, locale: Locale(identifier: "hi_IN")) == "7")
    }

    @Test func moneyIsDollarsWithCentsOnlyWhenThereAreSome() {
        #expect(Format.money(943, locale: Locale(identifier: "en_US")) == "$943")
        #expect(Format.money(3.28, locale: Locale(identifier: "en_US")) == "$3.28")
        #expect(Format.money(943, locale: Locale(identifier: "zh_CN")) == "$943")
        #expect(Format.money(3.28, locale: Locale(identifier: "de_DE")).hasPrefix("3,28"))
        // Right-to-left text keeps an amount in reading order inside an isolate.
        let arabic = Format.money(2488, locale: Locale(identifier: "ar_SA"))
        #expect(arabic.hasPrefix("\u{2066}") && arabic.hasSuffix("\u{2069}"))
    }

    @Test func compactNumbersShortenLargeValuesInTheLanguagesWords() {
        #expect(Format.compact(2_000_000, locale: Locale(identifier: "en_US")) == "2M")
        #expect(Format.compact(2_000_000, locale: Locale(identifier: "zh_CN")) == "200万")
        #expect(Format.compact(500, locale: Locale(identifier: "en_US")) == "500")
        #expect(Format.compact(0, locale: Locale(identifier: "en_US")) == "0")
        #expect(Format.compact(2_000_000, locale: Locale(identifier: "ar_SA")).allSatisfy { !$0.isNumber || $0.isASCII })
        #expect(Format.compactMoney(20_000, locale: Locale(identifier: "en_US")) == "$20K")
        #expect(Format.compactMoney(2_000_000, locale: Locale(identifier: "zh_CN")) == "$200万")
    }

    @Test func aMomentNamesTheDayOnlyWhenItIsNotToday() {
        let now = Date()
        let earlier = now.addingTimeInterval(-60)
        if Calendar.current.isDate(earlier, inSameDayAs: now) { #expect(Format.moment(earlier, now: now) == Format.clock(earlier)) }
        let yesterday = now.addingTimeInterval(-86_400)
        #expect(Format.moment(yesterday, now: now).count > Format.clock(yesterday).count)
    }

    @Test func aWeekdayIsNamedOnlyWhenItIsNotToday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_256_000) // Thursday 2026-12-03 00:00 UTC
        let monday = now.addingTimeInterval(4 * 86_400 + 9 * 3_600)
        let english = Format.weekday(monday, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        #expect(english.contains("Mon") && english.contains("9:00"))
        #expect(Format.weekday(monday, now: now, calendar: calendar, locale: Locale(identifier: "zh_CN")).contains("周一"))
        let later = now.addingTimeInterval(20 * 3_600)
        #expect(!Format.weekday(later, now: now, calendar: calendar, locale: Locale(identifier: "en_US")).contains("Thu"))
        // A week out the weekday would be today's: the date instead.
        let nextWeek = now.addingTimeInterval(7 * 86_400 + 9 * 3_600)
        #expect(Format.weekday(nextWeek, now: now, calendar: calendar, locale: Locale(identifier: "en_US")).contains("Dec 10"))
    }

    @Test func agoCountsTheLastMinuteOnlyWhenAskedTo() {
        let now = Date()
        let justNow = Format.ago(now.addingTimeInterval(-12), now: now)
        #expect(Format.ago(now.addingTimeInterval(-40), now: now) == justNow)
        #expect(Format.ago(now.addingTimeInterval(-12), now: now, seconds: true).contains("12"))
        #expect(Format.ago(now, now: now, seconds: true).contains("1"), "never \"now\": at least a second ago")
        #expect(Format.ago(now.addingTimeInterval(-180), now: now, seconds: true) == Format.ago(now.addingTimeInterval(-180), now: now))
    }

    @Test func ratesKeepTwoDecimalsLikePlayConsole() {
        #expect(Format.rate(0.0109, locale: Locale(identifier: "en_US")) == "1.09%")
        #expect(Format.rate(0.003, locale: Locale(identifier: "en_US")) == "0.30%")
        #expect(Format.rate(0.0109, locale: Locale(identifier: "de_DE")).hasPrefix("1,09"))
        #expect(Metric.crashRate.format(0.0027).contains("27"))
    }
}
