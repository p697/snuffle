import Foundation

/// What the cat remembers of the person, kept apart from the refresh cache so clearing numbers never makes it forget.
/// Only dates and counts, never a number read from a source.
public struct CatMemory: Codable, Sendable, Equatable {
    /// The day it first read the person's own numbers (not the demo's): their anniversary.
    public var metOn: Date?
    /// Refreshes of the person's own numbers that ran to the end, all time.
    public var refreshes: Int

    public init(metOn: Date? = nil, refreshes: Int = 0) {
        self.metOn = metOn
        self.refreshes = refreshes
    }

    enum CodingKeys: String, CodingKey { case metOn, refreshes }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        metOn = try container.decodeIfPresent(Date.self, forKey: .metOn)
        refreshes = try container.decodeIfPresent(Int.self, forKey: .refreshes) ?? 0
    }

    /// A refresh of the person's own numbers ran to the end at `date`.
    public mutating func refreshed(at date: Date) {
        if metOn == nil { metOn = date }
        refreshes += 1
    }

    /// Whole years since they met, on the anniversary itself; nil on every other day.
    public func anniversary(on date: Date, calendar: Calendar = .current) -> Int? {
        guard let metOn else { return nil }
        let met = calendar.dateComponents([.month, .day], from: metOn)
        let today = calendar.dateComponents([.month, .day], from: date)
        guard met.month == today.month, met.day == today.day else { return nil }
        let years = calendar.dateComponents([.year], from: calendar.startOfDay(for: metOn), to: calendar.startOfDay(for: date)).year ?? 0
        return years > 0 ? years : nil
    }

    /// True once at least one full year has passed since the cat first read the person's own numbers.
    public func hasReachedAnniversary(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let metOn else { return false }
        let years = calendar.dateComponents([.year], from: calendar.startOfDay(for: metOn), to: calendar.startOfDay(for: now)).year ?? 0
        return years >= 1
    }

    /// Nothing refreshed for this many days, the cat has fallen asleep: it sleeps on the widgets, and yawns awake at the
    /// next refresh.
    public static let awayDays: Double = 3

    /// Whether the person has been away long enough, the last refresh at `lastRefresh`.
    public static func away(lastRefresh: Date?, now: Date) -> Bool {
        guard let lastRefresh else { return false }
        return now.timeIntervalSince(lastRefresh) > awayDays * 86_400
    }
}

extension FileStore where Value == CatMemory {
    /// Counts a refresh of the person's own numbers. Reads the file first, so the app's and the widget's refreshes
    /// both count.
    @discardableResult
    public func recordRefresh(at date: Date) -> CatMemory {
        var memory = load() ?? CatMemory()
        memory.refreshed(at: date)
        save(memory)
        return memory
    }
}

/// What the cat wears today: a party hat on a day worth one.
public struct CatWear: Equatable, Sendable {
    public var hat = false

    public init(hat: Bool = false) {
        self.hat = hat
    }

    /// The hat comes out on their anniversary and on New Year's Day; with a Chinese first language, on the first day
    /// of the lunar year too. At most a few days a year, so it stays a surprise.
    public static func today(memory: CatMemory, now: Date = .now, calendar: Calendar = .current, language: String? = Locale.preferredLanguages.first) -> CatWear {
        CatWear(hat: memory.anniversary(on: now, calendar: calendar) != nil || isNewYear(now, calendar: calendar, language: language))
    }

    static func isNewYear(_ date: Date, calendar: Calendar, language: String?) -> Bool {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.month, .day], from: date)
        if day.month == 1, day.day == 1 { return true }
        guard language?.hasPrefix("zh") == true else { return false }
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = calendar.timeZone
        let lunarDay = lunar.dateComponents([.month, .day, .isLeapMonth], from: date)
        return lunarDay.month == 1 && lunarDay.day == 1 && lunarDay.isLeapMonth != true
    }
}
