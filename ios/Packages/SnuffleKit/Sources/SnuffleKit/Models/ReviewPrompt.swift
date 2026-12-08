import Foundation

/// When Snuffle may ask for an App Store rating, kept on this phone only.
///
/// Two ways in. A refresh streak: the person refreshed their own numbers on `streakDays` days in a row, and the first
/// smooth refresh from then on asks. Or a moment of their own success (an award closed, a card shared, 👍 on an answer,
/// a reply sent) once they have refreshed on `momentDays` different days. Both share one budget: `cooldown` between
/// requests, one per app version, `perYear` a year; rating from 设置 starts the cooldown too. iOS shows the dialog at
/// most three times a year and may show nothing, so a request only spends the budget.
public struct ReviewPrompt: Codable, Equatable, Sendable {
    public struct Attempt: Codable, Equatable, Sendable {
        public var at: Date
        public var version: String

        public init(at: Date, version: String) {
            self.at = at
            self.version = version
        }
    }

    public static let streakDays = 3
    public static let momentDays = 2
    public static let cooldown: TimeInterval = 90 * 86_400
    public static let year: TimeInterval = 365 * 86_400
    public static let perYear = 3

    /// Requests in the last year, oldest first.
    public var attempts: [Attempt]
    /// When the person last rated from 设置.
    public var manualAt: Date?
    /// The local day (`yyyy-MM-dd`) of the last refresh of their own numbers in the app.
    public var lastDay: String?
    /// Days in a row up to `lastDay`, back to 0 when a request is made.
    public var streak: Int
    /// Different days with a refresh, counted up to `momentDays`.
    public var days: Int

    public init(attempts: [Attempt] = [], manualAt: Date? = nil, lastDay: String? = nil, streak: Int = 0, days: Int = 0) {
        self.attempts = attempts
        self.manualAt = manualAt
        self.lastDay = lastDay
        self.streak = streak
        self.days = days
    }

    public var streakReached: Bool { streak >= Self.streakDays }
    public var momentsOpen: Bool { days >= Self.momentDays }

    /// A refresh of the person's own numbers ran to the end in the app.
    public mutating func refreshed(at date: Date, calendar: Calendar = .current) {
        let today = Self.day(date, calendar: calendar)
        guard today != lastDay else { return }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: date).map { Self.day($0, calendar: calendar) }
        streak = lastDay != nil && lastDay == yesterday ? streak + 1 : 1
        lastDay = today
        days = min(days + 1, Self.momentDays)
    }

    public func allows(at date: Date, version: String) -> Bool {
        guard !version.isEmpty else { return false }
        if let manualAt, date.timeIntervalSince(manualAt) < Self.cooldown { return false }
        if attempts.contains(where: { $0.version == version || date.timeIntervalSince($0.at) < Self.cooldown }) { return false }
        return attempts.filter { date.timeIntervalSince($0.at) < Self.year }.count < Self.perYear
    }

    /// Spends the budget before the system is asked. The streak starts over; today stays counted.
    public mutating func asked(at date: Date, version: String) {
        attempts = attempts.filter { date.timeIntervalSince($0.at) < Self.year } + [Attempt(at: date, version: version)]
        streak = 0
    }

    public mutating func ratedByHand(at date: Date) {
        manualAt = date
    }

    static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
