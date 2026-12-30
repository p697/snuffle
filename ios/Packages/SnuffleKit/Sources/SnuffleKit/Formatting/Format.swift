import Foundation
import Synchronization

/// Numbers, money, times and place names for the app and its widgets, in the person's language and with their
/// separators. Digits stay Latin: the odometer rolls and the condensed number face draws 0–9.
public enum Format {
    private static let latinCache = Mutex<[String: Locale]>([:])
    private static let placeCache = Mutex<(locale: String, values: [String: String])>(("", [:]))
    private static let languageCache = Mutex<(locale: String, values: [String: String?])>(("", [:]))

    private final class Formatters: @unchecked Sendable {
        var relative = RelativeDateTimeFormatter()
        var relativeLocale = ""
        var span = DateComponentsFormatter()
        var spanKey = ""

        init() {
            relative.dateTimeStyle = .named
            relative.unitsStyle = .full
            span.allowedUnits = [.year, .month, .day]
            span.maximumUnitCount = 1
            span.unitsStyle = .full
        }
    }

    private static let formatters = Mutex(Formatters())

    /// The person's locale with Latin digits.
    static func latin(_ base: Locale = .current) -> Locale {
        let id = base.identifier
        return latinCache.withLock { cache in
            if let hit = cache[id] { return hit }
            var components = Locale.Components(locale: base)
            components.numberingSystem = Locale.NumberingSystem("latn")
            let built = Locale(components: components)
            if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
            cache[id] = built
            return built
        }
    }

    public static func number(_ value: Int) -> String { number(value, locale: .current) }

    static func number(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.locale(latin(locale)))
    }

    /// Amounts are US dollars: "$943", "$3.28" in English, "943 $" in German. Cents only when there are some.
    public static func money(_ value: Double) -> String { money(value, locale: .current) }

    static func money(_ value: Double, locale: Locale) -> String { money(value, currency: "USD", locale: locale) }

    /// An amount in another currency ("EUR", "JPY"), written the same way: a PostHog chart's, in its project's currency.
    public static func money(_ value: Double, currency: String) -> String { money(value, currency: currency, locale: .current) }

    static func money(_ value: Double, currency: String, locale: Locale) -> String {
        let digits = moneyDigits(currency)
        let scale: Double = digits == 3 ? 1000 : 100
        let rounded = (value * scale).rounded() / scale
        let whole = rounded == rounded.rounded()
        return leftToRight(rounded.formatted(
            .currency(code: currency).presentation(.narrow).precision(.fractionLength(whole ? 0 : digits)).locale(latin(locale))
        ), locale: locale)
    }

    static func moneyDigits(_ currency: String) -> Int {
        switch currency {
        case "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND": 3
        default: 2
        }
    }

    /// "2M", "200万", "1.5K": a number shortened for a chart's axis or a crowded line. Small numbers stay whole.
    public static func compact(_ value: Int) -> String { compact(value, locale: .current) }

    static func compact(_ value: Int, locale: Locale) -> String {
        value.formatted(.number.notation(.compactName).locale(latin(locale)))
    }

    /// "$2M", "$20K": money shortened the same way.
    public static func compactMoney(_ value: Double) -> String { compactMoney(value, locale: .current) }

    static func compactMoney(_ value: Double, locale: Locale) -> String { compactMoney(value, currency: "USD", locale: locale) }

    public static func compactMoney(_ value: Double, currency: String) -> String { compactMoney(value, currency: currency, locale: .current) }

    static func compactMoney(_ value: Double, currency: String, locale: Locale) -> String {
        leftToRight(value.formatted(
            .currency(code: currency).presentation(.narrow).notation(.compactName).locale(latin(locale))
        ), locale: locale)
    }

    /// "20.7%" in the person's language, one decimal at most: a change from the period before.
    public static func percent(_ fraction: Double) -> String { percent(fraction, locale: .current) }

    static func percent(_ fraction: Double, locale: Locale) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0...1)).locale(latin(locale)))
    }

    /// "0.27%": a rate as Play Console writes it, always two decimals.
    public static func rate(_ fraction: Double) -> String { rate(fraction, locale: .current) }

    static func rate(_ fraction: Double, locale: Locale) -> String {
        fraction.formatted(.percent.precision(.fractionLength(2)).locale(latin(locale)))
    }

    /// "4.7": a star rating as the App Store shows it, always one decimal.
    public static func rating(_ value: Double) -> String { rating(value, locale: .current) }

    static func rating(_ value: Double, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(latin(locale)))
    }

    /// "11/26" or "26.11.", a day without the year, as the person writes it.
    public static func day(_ date: Date, in zone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted).month(.defaultDigits).day().locale(latin())
        style.timeZone = zone
        return date.formatted(style)
    }

    /// "Nov 2026" or "2026年11月": a month with its year, as the person writes it.
    public static func month(_ date: Date, in zone: TimeZone = .current) -> String { month(date, in: zone, locale: .current) }

    static func month(_ date: Date, in zone: TimeZone, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .omitted).year().month(.abbreviated).locale(latin(locale))
        style.timeZone = zone
        return date.formatted(style)
    }

    /// "December 7, 2026" or "2026年12月7日": a whole date, as on a certificate.
    public static func date(_ date: Date) -> String { self.date(date, locale: .current) }

    static func date(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(latin(locale)))
    }

    /// "1,234", "12.5", "0.42": a chart's value as the person writes numbers. Whole numbers stay whole; others get
    /// `digits` decimals, or up to two. `compact` shortens large ones: "1.2K", "120万".
    public static func decimal(_ value: Double, digits: Int? = nil, compact: Bool = false) -> String {
        decimal(value, digits: digits, compact: compact, locale: .current)
    }

    static func decimal(_ value: Double, digits: Int?, compact: Bool, locale: Locale) -> String {
        let style = FloatingPointFormatStyle<Double>.number.locale(latin(locale))
        if compact, abs(value) >= 1000 {
            return value.formatted(style.notation(.compactName).precision(.fractionLength(0...1)))
        }
        let fraction = digits.map { $0...$0 } ?? (value == value.rounded() ? 0...0 : 0...2)
        return value.formatted(style.precision(.fractionLength(fraction)))
    }

    /// "2h 5m", "45s", "0.3s": a length of time in the person's language, two units at most.
    public static func duration(_ seconds: Double) -> String { duration(seconds, locale: .current) }

    static func duration(_ seconds: Double, locale: Locale) -> String {
        guard seconds.isFinite else { return "–" }
        if abs(seconds) < 1 {
            return Duration.milliseconds(Int64((seconds * 1000).rounded())).formatted(
                .units(allowed: [.seconds], width: .narrow, fractionalPart: .show(length: 1)).locale(latin(locale))
            )
        }
        return Duration.seconds(Int64(seconds.rounded())).formatted(
            .units(allowed: [.days, .hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2).locale(latin(locale))
        )
    }

    /// "4 个月", "12 天", "1 年": the time from `start` to `end` in its largest whole unit, as the person writes it.
    public static func span(from start: Date, to end: Date) -> String { span(from: start, to: end, locale: .current) }

    static func span(from start: Date, to end: Date, locale: Locale) -> String {
        let latinLocale = latin(locale)
        let current = Calendar.current
        let key = "\(current.identifier)|\(current.timeZone.identifier)|\(latinLocale.identifier)"
        let clampedEnd = max(start, end)
        return formatters.withLock { box in
            if box.spanKey != key {
                var calendar = current
                calendar.locale = latinLocale
                box.span.calendar = calendar
                box.spanKey = key
            }
            return box.span.string(from: start, to: clampedEnd) ?? "–"
        }
    }

    /// A chart's period: "13:00" for an hour, "13:05" for a minute, "11/26" for a day or a week, "Nov" for a month;
    /// `long` adds the day to an hour or minute and the year to a month. PostHog's labels carry the project's clock without a zone, so they are read and
    /// written as UTC, keeping the wall time PostHog shows.
    public static func period(_ date: Date, interval: String, long: Bool = false) -> String {
        period(date, interval: interval, long: long, locale: .current)
    }

    static func period(_ date: Date, interval: String, long: Bool, locale: Locale) -> String {
        var style = Date.FormatStyle(locale: latin(locale), timeZone: .gmt)
        switch interval {
        case "hour", "minute", "HOUR", "MINUTE":
            style = long ? style.month(.defaultDigits).day().hour().minute() : style.hour().minute()
        case "month", "MONTH":
            style = long ? style.year().month(.abbreviated) : style.month(.abbreviated)
        default:
            switch interval.lowercased() {
            case "hour", "minute": style = long ? style.month(.defaultDigits).day().hour().minute() : style.hour().minute()
            case "month": style = long ? style.year().month(.abbreviated) : style.month(.abbreviated)
            default: style = style.month(.defaultDigits).day()
            }
        }
        return date.formatted(style)
    }

    /// A number as HogQL writes it: "1", "0.5". Never localized.
    public static func plain(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// "+48" or "+$300".
    public static func delta(users: Int) -> String { (users >= 0 ? "+" : "") + number(users) }
    public static func delta(money value: Double, currency: String = "USD") -> String {
        let text = money(value, currency: currency)
        return value < 0 ? text : leftToRight("+" + text, locale: .current)
    }

    /// In Arabic text an amount like "2,488 US$" would be reordered into "US$ 2,488"-like noise; an isolate keeps it
    /// in reading order. Left-to-right languages get the plain string.
    static func leftToRight(_ text: String, locale: Locale) -> String {
        guard locale.language.characterDirection == .rightToLeft else { return text }
        return "\u{2066}" + text.replacingOccurrences(of: "\u{2066}", with: "").replacingOccurrences(of: "\u{2069}", with: "") + "\u{2069}"
    }

    /// "刚刚", then "3 分钟前", "2 小时前", "昨天"… in the person's language. With `seconds`, the last minute is
    /// counted too: "12 秒前".
    public static func ago(_ date: Date, now: Date = .now, seconds: Bool = false) -> String {
        if !seconds, now.timeIntervalSince(date) < 60 { return String(localized: "刚刚", bundle: .module) }
        let latinLocale = latin()
        let key = latinLocale.identifier
        let target = min(date, now.addingTimeInterval(-1))
        return formatters.withLock { box in
            if box.relativeLocale != key {
                box.relative.locale = latinLocale
                box.relativeLocale = key
            }
            return box.relative.localizedString(for: target, relativeTo: now)
        }
    }

    /// A day in words: "12月4日", "Dec 4"; with the year when it is not this year's.
    public static func date(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        var style = Date.FormatStyle(locale: latin(), calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return date.formatted(style)
    }

    /// "20:05" or "8:05 PM", as the person's clock shows it.
    public static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(latin()))
    }

    /// The same on another place's clock.
    public static func clock(_ date: Date, in zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: latin(), timeZone: zone))
    }

    /// "12月27日 周日", "Sun, Dec 27".
    public static func dayAndWeekday(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: latin()).month(.abbreviated).day().weekday(.abbreviated))
    }

    /// "周日", "Sun".
    public static func weekdayName(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: latin()).weekday(.abbreviated))
    }

    /// "12月21日–27日", "Dec 21 – 27": the days from `start` to `end`, both counted.
    public static func days(from start: Date, to end: Date) -> String {
        // Across New Year the system adds both years, which a week needs no more than any other.
        guard Calendar.current.isDate(start, equalTo: end, toGranularity: .year) else {
            let style = Date.FormatStyle(locale: latin()).month(.abbreviated).day()
            return start.formatted(style) + " – " + end.formatted(style)
        }
        return (start..<max(start, end)).formatted(Date.IntervalFormatStyle(locale: latin()).month(.abbreviated).day())
    }

    /// When a number stopped: "20:05" today, with the day in front on another day.
    public static func moment(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        guard !calendar.isDate(date, inSameDayAs: now) else { return clock(date) }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).year(.omitted).locale(latin()))
    }

    /// When something comes back: "09:00" later today, "周一 09:00" within the week, "12月10日 09:00" a week or more
    /// away (where the weekday would read as today's).
    public static func weekday(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        weekday(date, now: now, calendar: calendar, locale: .current)
    }

    static func weekday(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened, locale: latin(locale), calendar: calendar, timeZone: calendar.timeZone)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return date.formatted(style)
        case 1..<7: return date.formatted(style.weekday(.abbreviated))
        default: return date.formatted(style.month(.abbreviated).day())
        }
    }

    /// A country or territory name from an ISO alpha-2 or alpha-3 code.
    public static func place(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        let locale = Locale.current
        let localeId = locale.identifier
        return placeCache.withLock { cache in
            if cache.locale != localeId {
                cache = (localeId, [:])
            }
            if let hit = cache.values[code] { return hit }
            let alpha2 = code.count == 3 ? (Territory.alpha2(fromAlpha3: code) ?? code) : code.uppercased()
            let resolved = locale.localizedString(forRegionCode: alpha2) ?? code
            if cache.values.count >= 256 { cache.values.removeAll(keepingCapacity: true) }
            cache.values[code] = resolved
            return resolved
        }
    }

    /// A language name from a code like "uk_UA".
    public static func language(_ code: String?) -> String? {
        guard let code else { return nil }
        let locale = Locale.current
        let localeId = locale.identifier
        return languageCache.withLock { cache in
            if cache.locale != localeId {
                cache = (localeId, [:])
            }
            if let hit = cache.values[code] { return hit }
            let base = String(code.split(whereSeparator: { $0 == "_" || $0 == "-" }).first ?? "")
            let resolved = locale.localizedString(forLanguageCode: base)
            if cache.values.count >= 128 { cache.values.removeAll(keepingCapacity: true) }
            cache.values[code] = resolved
            return resolved
        }
    }
}
