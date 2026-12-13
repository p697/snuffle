import Foundation

/// The tools that create and manage scheduled tasks from a conversation. They are in every request, but only a question
/// the person asked may change anything with them: a task's own run is refused, so tasks never make more tasks.
public enum TaskTools {
    public static let create = "task_create"
    public static let list = "task_list"
    public static let update = "task_update"
    public static let delete = "task_delete"

    public static func handles(_ name: String) -> Bool { [create, list, update, delete].contains(name) }

    private static func string(_ description: String, values: [String]? = nil) -> JSONValue {
        var schema: JSONValue = ["type": "string", "description": .string(description)]
        if let values { schema.set("enum", .array(values.map(JSONValue.string))) }
        return schema
    }

    private static let id = ToolParameter("id", string("The task's id from task_list or task_create."), optional: false)
    private static func fields(required: Bool) -> [ToolParameter] {
        [
            ToolParameter(
                "repeat",
                string("once, daily, weekdays (Monday–Friday), weekly or monthly.", values: TaskSchedule.Repeat.allCases.map(\.rawValue)),
                optional: !required
            ),
            ToolParameter(
                "time",
                string("HH:MM, 24-hour, in the phone's time zone. Vague times: morning 08:00, late morning 09:00, noon 12:00, afternoon 15:00, end of the workday 18:00, evening 20:00."),
                optional: !required
            ),
            ToolParameter("weekday", ["type": "integer", "description": "For weekly: 1 Monday … 7 Sunday; default 1."]),
            ToolParameter("day", ["type": "integer", "description": "For monthly: 1–31; a shorter month uses its last day."]),
            ToolParameter("date", string("For once: YYYY-MM-DD.")),
            ToolParameter("project", string("A project id, or \"all\" in an all-project conversation. Omit to inherit the question's scope on creation or keep the task's scope on update.")),
            ToolParameter(
                "sections",
                ["type": "array", "items": ["type": "string", "enum": .array(ScheduledTask.Section.allCases.map { .string($0.rawValue) })], "description": "For brief: what it covers; default all."]
            ),
            ToolParameter("text", string("For ask: the question, in the person's words and language. For reminder: what to remind them of."))
        ]
    }

    private static let fieldNames = "`repeat`, `time`, `date`, `weekday`, `day`, `text`, `project`, `sections`"

    private static func tool(_ name: String, _ summary: String, _ parameters: [ToolParameter], access: ToolSpec.Access, doc: ToolDoc) -> ToolSpec {
        ToolSpec(name: name, summary: summary, parameters: parameters, access: access, shapes: [], doc: doc, runner: .phone(title: TaskBook.title))
    }

    static let tools: [ToolSpec] = [
        tool(
            create,
            "Schedules something the person asked to have done at a time: brief (yesterday's new users, revenue and store reviews against the same weekday a week before), ask (their question asked again each time) or reminder (a note at a time, nothing read). It takes effect at once; the app shows it with an undo, so do not ask to confirm.",
            [ToolParameter("kind", string("brief, ask or reminder.", values: ScheduledTask.Kind.allCases.map(\.rawValue)), optional: false)] + fields(required: true),
            access: .writes,
            doc: ToolDoc(arguments: "`kind` (`brief`, `ask`, `reminder`), \(fieldNames)", result: "Makes a scheduled task; the plan limits how many and which kinds (`\"plan\"`, `\"limit\"`).")
        ),
        tool(list, "Scheduled tasks in this conversation's scope: id, kind, schedule, next time, paused.", [], access: .reads, doc: ToolDoc(arguments: "", result: "Lists the scheduled tasks: id, kind, schedule, next time, paused.")),
        tool(
            update,
            "Changes a scheduled task: only the fields given change; paused true or false pauses or resumes it.",
            [id] + fields(required: false) + [ToolParameter("paused", ["type": "boolean"])],
            access: .writes,
            doc: ToolDoc(arguments: "`id`; any of \(fieldNames), `paused`", result: "Changes only the fields given; `paused` pauses or resumes the task.")
        ),
        tool(delete, "Deletes a scheduled task.", [id], access: .writes, doc: ToolDoc(arguments: "`id`", result: "Deletes a scheduled task."))
    ]
    /// How the model names a task: the start of its id.
    public static func shortId(_ task: ScheduledTask) -> String { String(task.id.uuidString.lowercased().prefix(8)) }
}

/// The person's tasks as a conversation's task tools see and change them.
public struct TaskBook: Sendable {
    public var tasks: [ScheduledTask]
    /// How many tasks the plan allows.
    public var limit: Int
    /// The kinds the plan allows.
    public var kinds: Set<ScheduledTask.Kind>

    public init(tasks: [ScheduledTask], limit: Int, kinds: Set<ScheduledTask.Kind>) {
        self.tasks = tasks
        self.limit = limit
        self.kinds = kinds
    }

    /// A task the plan does not allow: a kind it lacks, or one more than it holds.
    public enum Refusal: String, Codable, Sendable {
        case plan, limit
    }

    /// What a task tool did: the result for the model and the step, the task it created or changed, and what the
    /// plan refused.
    public struct Outcome: Sendable {
        public var result: AskToolResult
        public var changed: UUID?
        public var refusal: Refusal?
    }

    /// Runs a task tool for a question about `scope` (one project, or nil for all of them). `fromTask` is true while
    /// a task runs: then nothing is created or changed.
    public mutating func run(
        _ call: AskToolCall, projects all: [Project], scope: UUID?, fromTask: Bool, now: Date = .now, calendar: Calendar = .current
    ) -> Outcome {
        let title = Self.title(call.name)
        func done(_ json: AskJSON, detail: String? = nil, changed: UUID? = nil, refusal: Refusal? = nil) -> Outcome {
            Outcome(result: AskToolResult(callId: call.id, output: json.fitted(), title: title, detail: detail), changed: changed, refusal: refusal)
        }
        func refused(_ code: String, _ detail: String) -> Outcome { done(.obj(["error": .string(code), "detail": .string(detail)])) }

        // A task's text can itself contain project data. Keep the entire task out of
        // lists, limit hints, error messages and mutations unless its scope fits.
        let projects = scope.map { id in all.filter { $0.id == id } } ?? all
        guard scope == nil || !projects.isEmpty else { return refused("unavailable", "This project's tasks are unavailable.") }
        let readable = Dictionary(projects.map { ($0.id, AskRun.id(of: $0)) }, uniquingKeysWith: { first, _ in first })
        let visible = tasks.indices.filter { index in
            let ids = tasks[index].projects
            return ids.isEmpty ? scope == nil : ids.allSatisfy { readable[$0] != nil }
        }
        func describe(_ task: ScheduledTask) -> AskJSON { Self.describe(task, projects: readable, now: now, calendar: calendar) }
        func list() -> AskJSON {
            .array(visible.map { describe(tasks[$0]) })
        }
        if call.name == TaskTools.list { return done(.obj(["tasks": list()])) }
        guard !fromTask else { return refused("not_allowed", "Tasks cannot be created or changed while a task runs.") }
        let arguments = call.arguments

        switch call.name {
        case TaskTools.create:
            guard let kind = arguments["kind"]?.string.flatMap(ScheduledTask.Kind.init(rawValue:)) else {
                return refused("invalid", "kind must be brief, ask or reminder.")
            }
            guard kinds.contains(kind) else {
                let allowed = ScheduledTask.Kind.allCases.filter(kinds.contains).map(\.rawValue).joined(separator: ", ")
                return done(.obj([
                    "error": "plan",
                    "detail": .string("\(kind == .ask ? "Asking on a schedule" : "Scheduling a \(kind.rawValue)") needs Pro; the app offers it under the answer. This plan can schedule: \(allowed). Offer one of those that fits (a reminder at that time to ask), and make it only if the person says so.")
                ]), refusal: .plan)
            }
            guard tasks.count < limit else {
                let oldest = visible.map { tasks[$0] }.min { ($0.runs.first?.ran ?? $0.created) < ($1.runs.first?.ran ?? $1.created) }
                return done(.obj([
                    "error": "limit", "detail": .string("This plan allows \(limit) task\(limit == 1 ? "" : "s"); delete or replace one first."),
                    "leastUsed": oldest.map(describe)
                ]), refusal: .limit)
            }
            var task = ScheduledTask(kind: kind, schedule: .morning, created: now)
            if let problem = apply(arguments, to: &task, projects: projects, scope: scope, creating: true) { return refused("invalid", problem) }
            tasks.append(task)
            return done(.obj(["created": describe(task)]), detail: Self.summary(task), changed: task.id)

        case TaskTools.update, TaskTools.delete:
            let wanted = arguments["id"]?.string?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
            let matching = visible.filter { !wanted.isEmpty && tasks[$0].id.uuidString.lowercased().hasPrefix(wanted) }
            guard matching.count == 1, let index = matching.first else {
                return done(.obj([
                    "error": "invalid", "detail": .string(matching.isEmpty ? "Use a task id in this conversation." : "This id names more than one task."),
                    "tasks": list()
                ]))
            }
            if call.name == TaskTools.delete {
                let task = tasks.remove(at: index)
                return done(.obj(["deleted": .string(TaskTools.shortId(task))]), detail: Self.summary(task), changed: task.id)
            }
            var task = tasks[index]
            if let problem = apply(arguments, to: &task, projects: projects, scope: scope, creating: false) { return refused("invalid", problem) }
            if case .bool(let paused) = arguments["paused"] { task.paused = paused }
            tasks[index] = task
            return done(.obj(["updated": describe(task)]), detail: Self.summary(task), changed: task.id)

        default:
            return refused("invalid", "Unknown task tool.")
        }
    }

    /// Sets the fields `arguments` gives; returns what is wrong instead when something is.
    private func apply(_ arguments: JSONValue, to task: inout ScheduledTask, projects: [Project], scope: UUID?, creating: Bool) -> String? {
        var schedule = task.schedule
        if let value = arguments["repeat"]?.string {
            guard let repeats = TaskSchedule.Repeat(rawValue: value) else { return "repeat must be once, daily, weekdays, weekly or monthly." }
            schedule.repeats = repeats
        }
        if let time = arguments["time"]?.string {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2 else { return "time must be HH:MM." }
            schedule.hour = parts[0]
            schedule.minute = parts[1]
        }
        if let weekday = arguments["weekday"]?.int { schedule.weekday = weekday }
        if let day = arguments["day"]?.int { schedule.day = day }
        if let date = arguments["date"]?.string { schedule.date = date }
        switch schedule.checked() {
        case .success(let checked): task.schedule = checked
        case .failure(let invalid): return invalid.detail
        }

        let input = ToolArguments(arguments)
        if input.has("project") {
            guard let id = try? input.text("project") else { return "project must be a non-empty id." }
            if AskRun.normalized(id) == "all" {
                guard scope == nil else { return "An all-project task requires an all-project conversation." }
                task.projects = []
            } else if let project = AskRun.project(id, in: projects) {
                task.projects = [project.id]
            } else {
                return "Use a project id from this conversation: \(projects.map(AskRun.id(of:)).joined(separator: ", "))."
            }
        } else if creating {
            task.projects = scope.map { [$0] } ?? []
        }
        if let sections = arguments["sections"]?.items {
            task.sections = sections.compactMap { $0.string.flatMap(ScheduledTask.Section.init(rawValue:)) }
        }
        if let text = arguments["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            task.text = String(text.prefix(ScheduledTask.maxText))
        }
        if task.kind != .brief, task.text == nil {
            return task.kind == .ask ? "text: the question to ask." : "text: what to remind them of."
        }
        return nil
    }

    private static func describe(_ task: ScheduledTask, projects: [UUID: String], now: Date, calendar: Calendar) -> AskJSON {
        let schedule = task.schedule
        let time = String(format: "%02d:%02d", schedule.hour, schedule.minute)
        let named = task.projects.compactMap { projects[$0] }
        let next = task.next(after: now, calendar: calendar).map { date -> String in
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return String(format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        }
        return .obj([
            "id": .string(TaskTools.shortId(task)),
            "kind": .string(task.kind.rawValue),
            "repeat": .string(schedule.repeats.rawValue),
            "time": .string(time),
            "weekday": schedule.weekday.map(AskJSON.int),
            "day": schedule.day.map(AskJSON.int),
            "date": schedule.date.map(AskJSON.string),
            "projects": task.projects.isEmpty ? AskJSON.string("all") : .array(named.map(AskJSON.string)),
            "sections": task.kind == .brief ? .array(task.shownSections.map { .string($0.rawValue) }) : nil,
            "text": task.text.map(AskJSON.string),
            "paused": task.paused ? .bool(true) : nil,
            "next": next.map(AskJSON.string)
        ])
    }

    static func title(_ name: String) -> String {
        switch name {
        case TaskTools.create: String(localized: "建定时任务", bundle: .module, comment: "A step of an answer: a scheduled task was created.")
        case TaskTools.update: String(localized: "改定时任务", bundle: .module, comment: "A step of an answer: a scheduled task was changed.")
        case TaskTools.delete: String(localized: "删定时任务", bundle: .module, comment: "A step of an answer: a scheduled task was deleted.")
        default: String(localized: "查看定时任务", bundle: .module, comment: "A step of an answer: the scheduled tasks were listed.")
        }
    }

    /// The task in a few words for its step: "每天 08:00".
    public static func summary(_ task: ScheduledTask) -> String { TaskText.schedule(task.schedule) }
}
