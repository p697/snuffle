import Foundation

/// How tasks read in the person's language.
public enum TaskText {
    /// "每天 08:00", "工作日 08:00", "每周一 09:00", "每月 1 日 09:00", "12/4 10:00".
    public static func schedule(_ schedule: TaskSchedule, calendar: Calendar = .current) -> String {
        let time = clock(schedule, calendar: calendar)
        switch schedule.repeats {
        case .daily:
            return String(localized: "每天 \(time)", bundle: .module, comment: "A task's schedule: every day at a time.")
        case .weekdays:
            return String(localized: "工作日 \(time)", bundle: .module, comment: "A task's schedule: Monday to Friday at a time.")
        case .weekly:
            return String(localized: "每\(weekday(schedule.weekday ?? 1, calendar: calendar)) \(time)", bundle: .module, comment: "A task's schedule: every week on a weekday (its name), at a time.")
        case .monthly:
            return String(localized: "每月 \(schedule.day ?? 1) 日 \(time)", bundle: .module, comment: "A task's schedule: every month on a day of the month, at a time.")
        case .once:
            let date = schedule.date.flatMap(TaskSchedule.day).flatMap { calendar.date(from: DateComponents(year: $0.year, month: $0.month, day: $0.day)) }
            return date.map { "\(Format.day($0, in: calendar.timeZone)) \(time)" } ?? time
        }
    }

    /// The kind's name: 早报, 问一句, 提醒.
    public static func kind(_ kind: ScheduledTask.Kind) -> String {
        switch kind {
        case .brief: String(localized: "早报", bundle: .module, comment: "A scheduled task kind: yesterday's numbers each morning.")
        case .ask: String(localized: "问一句", bundle: .module, comment: "A scheduled task kind: a question asked again at each time.")
        case .reminder: String(localized: "提醒", bundle: .module, comment: "A scheduled task kind: a reminder note at a time.")
        }
    }

    /// What the task is called in a list: the kind for a brief, the text for the others.
    public static func name(_ task: ScheduledTask) -> String {
        task.kind == .brief ? kind(.brief) : (task.text ?? kind(task.kind))
    }

    public static func section(_ section: ScheduledTask.Section) -> String {
        switch section {
        case .newUsers: String(localized: "新增", bundle: .module, comment: "A brief's section: new users.")
        case .revenue: String(localized: "收入", bundle: .module, comment: "A brief's section: revenue.")
        case .store: String(localized: "商店", bundle: .module, comment: "A brief's section: store ratings and reviews.")
        }
    }

    /// "08:00" or "8:00 AM", as the person's clock shows it.
    static func clock(_ schedule: TaskSchedule, calendar: Calendar) -> String {
        let date = calendar.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: Date(timeIntervalSince1970: 1_796_256_000)) ?? .now
        return Format.clock(date)
    }

    /// "周一", "Mon": 1 Monday … 7 Sunday.
    static func weekday(_ weekday: Int, calendar: Calendar) -> String {
        var calendar = calendar
        calendar.locale = Format.latin()
        // Calendar symbols start on Sunday.
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return symbols[weekday % 7]
    }
}
