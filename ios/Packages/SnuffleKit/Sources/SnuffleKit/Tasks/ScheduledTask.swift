import Foundation

/// Something the person asked to have done on a schedule. It lives on this phone; reminders fire as local
/// notifications, the others are run by the app at their time (or when it is next opened).
public struct ScheduledTask: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Yesterday's numbers against the same weekday a week before, put together on the phone.
        case brief
        /// A question asked again at each time, as if the person had just asked it.
        case ask
        /// A note at a time: no numbers, no model, nothing leaves the phone.
        case reminder
    }

    /// What a brief covers.
    public enum Section: String, Codable, CaseIterable, Sendable {
        case newUsers = "new_users", revenue, store
    }

    public var id: UUID
    public var kind: Kind
    public var schedule: TaskSchedule
    /// Projects it reads; empty is every project.
    public var projects: [UUID]
    /// For a brief; empty is every section.
    public var sections: [Section]
    /// For `ask`: the question. For `reminder`: what to remind of.
    public var text: String?
    public var paused: Bool
    public var created: Date
    /// The conversation its results go to, once it has run.
    public var conversationId: UUID?
    /// The latest runs, newest first, at most `maxRuns`.
    public var runs: [TaskRun]

    public static let maxRuns = 30
    public static let maxText = 300

    public init(
        id: UUID = UUID(), kind: Kind, schedule: TaskSchedule, projects: [UUID] = [], sections: [Section] = [],
        text: String? = nil, paused: Bool = false, created: Date = .now, conversationId: UUID? = nil, runs: [TaskRun] = []
    ) {
        self.id = id
        self.kind = kind
        self.schedule = schedule
        self.projects = projects
        self.sections = sections
        self.text = text
        self.paused = paused
        self.created = created
        self.conversationId = conversationId
        self.runs = runs
    }

    /// The project's conversation, or the all-project conversation.
    public var conversationProject: UUID? { projects.count == 1 ? projects.first : nil }

    /// The brief and its saved access record must use the same projects.
    public func selectedProjects(from available: [Project]) -> [Project] {
        guard !projects.isEmpty else { return available }
        let ids = Set(projects)
        return available.filter { ids.contains($0.id) }
    }

    /// The sections a brief shows.
    public var shownSections: [Section] { sections.isEmpty ? Section.allCases : Section.allCases.filter(sections.contains) }

    /// When it next runs after `date`; nil when paused or a one-off already past.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        paused ? nil : schedule.next(after: date, calendar: calendar)
    }

    /// The latest time it should have run at or before `now` and has not: what opening the app catches up on.
    /// Only the latest one: a brief from three days ago is not worth three briefs.
    public func missed(now: Date, calendar: Calendar = .current) -> Date? {
        guard !paused, kind != .reminder else { return nil }
        let since = max(runs.first?.scheduled ?? created, created)
        var latest: Date?
        var cursor = since
        // At most a year of times; a daily task opened after a year away catches up once.
        for _ in 0..<400 {
            guard let time = schedule.next(after: cursor, calendar: calendar), time <= now else { break }
            latest = time
            cursor = time
        }
        return latest
    }

    public mutating func record(_ run: TaskRun) {
        runs.insert(run, at: 0)
        if runs.count > Self.maxRuns { runs.removeLast(runs.count - Self.maxRuns) }
    }
}

/// One time a task ran.
public struct TaskRun: Codable, Hashable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Sendable {
        /// Ran at its time.
        case onTime = "on_time"
        /// Ran when the app was next opened.
        case late
        /// Run by hand ("现在试一次").
        case manual
        case failed
    }

    public var id: UUID
    /// The time it was due; the time it ran for a manual run.
    public var scheduled: Date
    public var ran: Date
    public var outcome: Outcome
    /// Why it failed, in the person's language.
    public var detail: String?
    /// The turn of the task's conversation it produced.
    public var turnId: UUID?

    public init(id: UUID = UUID(), scheduled: Date, ran: Date = .now, outcome: Outcome, detail: String? = nil, turnId: UUID? = nil) {
        self.id = id
        self.scheduled = scheduled
        self.ran = ran
        self.outcome = outcome
        self.detail = detail
        self.turnId = turnId
    }
}

/// When a task runs, in the phone's time zone at the time: a task set for 8:00 runs at 8:00 wherever the phone is.
public struct TaskSchedule: Codable, Hashable, Sendable {
    public enum Repeat: String, Codable, CaseIterable, Sendable {
        case once, daily, weekdays, weekly, monthly
    }

    public var repeats: Repeat
    public var hour: Int
    public var minute: Int
    /// For `weekly`: 1 Monday … 7 Sunday.
    public var weekday: Int?
    /// For `monthly`: 1…31; a month without that day runs on its last day.
    public var day: Int?
    /// For `once`: YYYY-MM-DD.
    public var date: String?

    public init(repeats: Repeat, hour: Int, minute: Int = 0, weekday: Int? = nil, day: Int? = nil, date: String? = nil) {
        self.repeats = repeats
        self.hour = hour
        self.minute = minute
        self.weekday = weekday
        self.day = day
        self.date = date
    }

    public static let morning = TaskSchedule(repeats: .daily, hour: 8)

    /// The schedule with its fields in range and the ones its repeat needs filled in, or why it cannot be.
    public func checked() -> Result<TaskSchedule, TaskInvalid> {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return .failure(TaskInvalid("hour 0–23 and minute 0–59")) }
        var schedule = TaskSchedule(repeats: repeats, hour: hour, minute: minute)
        switch repeats {
        case .once:
            guard let date, Self.day(date) != nil else { return .failure(TaskInvalid("once needs date YYYY-MM-DD")) }
            schedule.date = date
        case .weekly:
            let weekday = weekday ?? 1
            guard (1...7).contains(weekday) else { return .failure(TaskInvalid("weekday 1 (Monday) – 7 (Sunday)")) }
            schedule.weekday = weekday
        case .monthly:
            let day = day ?? 1
            guard (1...31).contains(day) else { return .failure(TaskInvalid("day 1–31")) }
            schedule.day = day
        case .daily, .weekdays:
            break
        }
        return .success(schedule)
    }

    /// The first time after `date`, or nil for a one-off already past.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        if repeats == .once {
            guard let parts = self.date.flatMap(Self.day),
                  let time = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day, hour: hour, minute: minute)),
                  time > date else { return nil }
            return time
        }
        var day = calendar.startOfDay(for: date)
        for _ in 0..<370 {
            if runs(on: day, calendar: calendar),
               let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), time > date {
                return time
            }
            guard let following = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = following
        }
        return nil
    }

    private func runs(on day: Date, calendar: Calendar) -> Bool {
        // Calendar weekdays are 1 Sunday … 7 Saturday; ours are 1 Monday … 7 Sunday.
        let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
        switch repeats {
        case .once: return false
        case .daily: return true
        case .weekdays: return weekday <= 5
        case .weekly: return weekday == (self.weekday ?? 1)
        case .monthly:
            let wanted = self.day ?? 1
            let date = calendar.component(.day, from: day)
            let last = calendar.range(of: .day, in: .month, for: day)?.count ?? 31
            return date == min(wanted, last)
        }
    }

    static func day(_ text: String) -> (year: Int, month: Int, day: Int)? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (2000...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return (parts[0], parts[1], parts[2])
    }
}

public struct TaskInvalid: Error, Equatable, Sendable {
    public var detail: String
    public init(_ detail: String) { self.detail = detail }
}
