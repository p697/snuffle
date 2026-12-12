import Foundation
import Testing
@testable import SnuffleKit

@Suite("Scheduled tasks")
struct ScheduledTaskTests {
    /// Thursday 2026-12-03 10:00 in Shanghai.
    static let now = ISO8601.parse("2026-12-03T02:00:00Z")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    static func at(_ text: String) -> Date {
        let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
    }

    static func next(_ schedule: TaskSchedule, after date: Date = now) -> Date? {
        schedule.next(after: date, calendar: calendar)
    }

    @Test func nextTimeFollowsTheRepeat() {
        #expect(Self.next(TaskSchedule(repeats: .daily, hour: 8)) == Self.at("2026-12-04 08:00"), "8:00 has passed today")
        #expect(Self.next(TaskSchedule(repeats: .daily, hour: 18, minute: 30)) == Self.at("2026-12-03 18:30"))
        #expect(Self.next(TaskSchedule(repeats: .weekdays, hour: 8), after: Self.at("2026-12-04 09:00")) == Self.at("2026-12-07 08:00"), "Friday → Monday")
        #expect(Self.next(TaskSchedule(repeats: .weekly, hour: 9, weekday: 1)) == Self.at("2026-12-07 09:00"))
        #expect(Self.next(TaskSchedule(repeats: .weekly, hour: 11, weekday: 4)) == Self.at("2026-12-03 11:00"), "Thursday, later today")
        #expect(Self.next(TaskSchedule(repeats: .once, hour: 10, date: "2026-12-04")) == Self.at("2026-12-04 10:00"))
        #expect(Self.next(TaskSchedule(repeats: .once, hour: 9, date: "2026-12-03")) == nil, "a one-off already past")
    }

    @Test func aMonthWithoutTheDayUsesItsLastDay() {
        let schedule = TaskSchedule(repeats: .monthly, hour: 9, day: 31)
        #expect(Self.next(schedule, after: Self.at("2026-12-31 10:00")) == Self.at("2027-01-31 09:00"))
        #expect(Self.next(schedule, after: Self.at("2027-02-01 00:00")) == Self.at("2027-02-28 09:00"))
    }

    @Test func checkingFillsWhatTheRepeatNeeds() throws {
        #expect(try TaskSchedule(repeats: .weekly, hour: 9).checked().get().weekday == 1)
        #expect(try TaskSchedule(repeats: .daily, hour: 9, weekday: 3, day: 2).checked().get() == TaskSchedule(repeats: .daily, hour: 9))
        #expect((try? TaskSchedule(repeats: .daily, hour: 24).checked().get()) == nil)
        #expect((try? TaskSchedule(repeats: .once, hour: 9, date: "tomorrow").checked().get()) == nil)
    }

    @Test func openingCatchesUpOnlyTheLatestMissedTime() {
        let created = Self.at("2026-11-30 07:00")
        var task = ScheduledTask(kind: .brief, schedule: .morning, created: created)
        #expect(task.missed(now: Self.now, calendar: Self.calendar) == Self.at("2026-12-03 08:00"))
        task.record(TaskRun(scheduled: Self.at("2026-12-03 08:00"), outcome: .onTime))
        #expect(task.missed(now: Self.now, calendar: Self.calendar) == nil)
        task.paused = true
        #expect(task.next(after: Self.now, calendar: Self.calendar) == nil)
        let reminder = ScheduledTask(kind: .reminder, schedule: .morning, text: "x", created: created)
        #expect(reminder.missed(now: Self.now, calendar: Self.calendar) == nil, "a reminder is the notification itself")
    }

    @Test func runsKeepTheLatestThirty() {
        var task = ScheduledTask(kind: .brief, schedule: .morning)
        for index in 0..<35 { task.record(TaskRun(scheduled: Date(timeIntervalSince1970: Double(index)), outcome: .onTime)) }
        #expect(task.runs.count == ScheduledTask.maxRuns)
        #expect(task.runs.first?.scheduled == Date(timeIntervalSince1970: 34))
    }

    // MARK: Tools

    static let ferry = AskToolsTests.project()
    static let lumen = AskToolsTests.project(name: "Lumen Notes", id: UUID(uuidString: "5F2C9A1E-0000-4000-8000-000000000002")!)

    static func call(_ name: String, _ json: String) -> AskToolCall {
        AskToolCall(id: "c1", name: name, arguments: AskToolsTests.arguments(json))
    }

    static func book(_ tasks: [ScheduledTask] = [], limit: Int = 10, kinds: Set<ScheduledTask.Kind> = Set(ScheduledTask.Kind.allCases)) -> TaskBook {
        TaskBook(tasks: tasks, limit: limit, kinds: kinds)
    }

    static func run(_ book: inout TaskBook, _ name: String, _ json: String, scope: UUID? = nil, fromTask: Bool = false) throws -> (json: [String: Any], changed: UUID?) {
        let outcome = book.run(call(name, json), projects: [ferry, lumen], scope: scope, fromTask: fromTask, now: now, calendar: calendar)
        return (try AskToolsTests.object(outcome.result.output), outcome.changed)
    }

    @Test func createsATaskWithTheScopeAsItsProject() throws {
        var book = Self.book()
        let (json, changed) = try Self.run(&book, TaskTools.create, #"{"kind":"brief","repeat":"weekdays","time":"08:00"}"#, scope: Self.ferry.id)
        let task = try #require(book.tasks.first)
        #expect(changed == task.id)
        #expect(task.projects == [Self.ferry.id])
        #expect(task.schedule == TaskSchedule(repeats: .weekdays, hour: 8))
        let created = try #require(json["created"] as? [String: Any])
        #expect(created["next"] as? String == "2026-12-04 08:00")
        #expect(created["projects"] as? [String] == [AskRun.id(of: Self.ferry)])
    }

    @Test func refusesWhatThePlanOrTheArgumentsDoNotAllow() throws {
        var free = Self.book(limit: 1, kinds: [.brief, .reminder])
        let asking = free.run(Self.call(TaskTools.create, #"{"kind":"ask","repeat":"daily","time":"09:00","text":"Who paid most?"}"#), projects: [Self.ferry], scope: nil, fromTask: false, now: Self.now, calendar: Self.calendar)
        #expect(asking.refusal == .plan)
        let plan = try AskToolsTests.object(asking.result.output)
        #expect(plan["error"] as? String == "plan")
        #expect((plan["detail"] as? String)?.contains("brief, reminder") == true, "says what the plan can do instead")
        #expect(try Self.run(&free, TaskTools.create, #"{"kind":"reminder","repeat":"daily","time":"09:00"}"#).json["error"] as? String == "invalid", "a reminder needs its text")
        #expect(try Self.run(&free, TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"25:00"}"#).json["error"] as? String == "invalid")
        _ = try Self.run(&free, TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"08:00"}"#)
        let full = try Self.run(&free, TaskTools.create, #"{"kind":"reminder","repeat":"once","date":"2026-12-04","time":"10:00","text":"Check the review"}"#)
        #expect(full.json["error"] as? String == "limit")
        #expect(free.run(Self.call(TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"09:00"}"#), projects: [Self.ferry], scope: nil, fromTask: false, now: Self.now, calendar: Self.calendar).refusal == .limit)
        #expect(full.json["leastUsed"] != nil, "offers one to replace")
        #expect(free.tasks.count == 1)
    }

    @Test func aRunningTaskCannotMakeTasks() throws {
        var book = Self.book()
        #expect(try Self.run(&book, TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"08:00"}"#, fromTask: true).json["error"] as? String == "not_allowed")
        #expect(book.tasks.isEmpty)
        #expect(try Self.run(&book, TaskTools.list, "{}", fromTask: true).json["tasks"] != nil, "listing is fine")
    }

    @Test func projectTasksKeepOtherQuestionsOutOfListsLimitsAndErrors() throws {
        let project = Self.ferry.id
        let visible = ScheduledTask(kind: .ask, schedule: .morning, projects: [project], text: "Visible", created: Self.now)
        let hidden = ScheduledTask(kind: .ask, schedule: .morning, projects: [Self.lumen.id], text: "Other question", created: .distantPast)
        let all = ScheduledTask(kind: .reminder, schedule: .morning, text: "Global reminder")
        let mixed = ScheduledTask(kind: .brief, schedule: .morning, projects: [project, Self.lumen.id])
        let original = [hidden, visible, all, mixed]
        var book = Self.book(original, limit: original.count)
        let hiddenId = TaskTools.shortId(hidden)
        for call in [
            Self.call(TaskTools.list, "{}"),
            Self.call(TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"08:00"}"#),
            Self.call(TaskTools.update, #"{"id":"\#(hiddenId)","paused":true}"#),
            Self.call(TaskTools.delete, #"{"id":"\#(TaskTools.shortId(all))"}"#),
            Self.call(TaskTools.delete, #"{"id":"\#(TaskTools.shortId(mixed))"}"#)
        ] {
            let outcome = book.run(call, projects: [Self.ferry, Self.lumen], scope: project, fromTask: call.name == TaskTools.list)
            let output = outcome.result.output
            #expect(output.contains("Visible"))
            #expect(!output.contains("Other question") && !output.contains("Global reminder"))
            #expect(!output.contains(hiddenId) && !output.contains(TaskTools.shortId(mixed)))
            #expect(outcome.changed == nil && book.tasks == original)
            if call.name == TaskTools.create { #expect(outcome.refusal == .limit) }
        }
        var locked = Self.book([hidden], limit: 1)
        let refused = locked.run(Self.call(TaskTools.create, #"{"kind":"brief","repeat":"daily","time":"08:00"}"#),
                                 projects: [Self.ferry], scope: nil, fromTask: false)
        #expect(refused.refusal == .limit && !refused.result.output.contains("leastUsed"))
        let list = locked.run(Self.call(TaskTools.list, "{}"), projects: [Self.ferry], scope: nil, fromTask: false)
        #expect(JSONValue.parse(list.result.output)?["tasks"] == .array([]))
        let deletion = locked.run(Self.call(TaskTools.delete, #"{"id":"\#(hiddenId)"}"#), projects: [Self.ferry], scope: nil, fromTask: false)
        #expect(deletion.changed == nil && locked.tasks == [hidden])
    }

    @Test func onlyAnExplicitReadableProjectCanMoveATask() throws {
        let task = ScheduledTask(kind: .ask, schedule: .morning, projects: [Self.ferry.id], text: "Question")
        let id = TaskTools.shortId(task)
        let target = AskContext.id(Self.lumen)
        var book = Self.book([task])
        for call in [
            Self.call(TaskTools.create, #"{"kind":"brief","project":"\#(target)","repeat":"daily","time":"08:00"}"#),
            Self.call(TaskTools.update, #"{"id":"\#(id)","project":"\#(target)","paused":true}"#)
        ] {
            let outcome = book.run(call, projects: [Self.ferry, Self.lumen], scope: Self.ferry.id, fromTask: false)
            #expect(outcome.changed == nil && book.tasks == [task])
            #expect(!outcome.result.output.contains(target))
        }
        let edited = try Self.run(&book, TaskTools.update, #"{"id":"\#(id)","project":null,"paused":true}"#)
        #expect(edited.changed == task.id && book.tasks[0].paused && book.tasks[0].projects == [Self.ferry.id])
        let move = try Self.run(&book, TaskTools.update, #"{"id":"\#(id)","project":"\#(target)"}"#)
        #expect(move.changed == task.id && book.tasks[0].projects == [Self.lumen.id])
        let denied = try Self.run(&book, TaskTools.delete, #"{"id":"\#(id)"}"#, scope: Self.ferry.id)
        #expect(denied.changed == nil)
        let deleted = try Self.run(&book, TaskTools.delete, #"{"id":"\#(id)"}"#, scope: Self.lumen.id)
        #expect(deleted.changed == task.id && book.tasks.isEmpty)
    }

    @Test func returningToAllProjectsRequiresAnExplicitChoiceInAnAllProjectConversation() throws {
        var book = Self.book()
        let project = Self.ferry.id
        let create = #"{"kind":"brief","repeat":"daily","time":"08:00","project":null}"#
        _ = try Self.run(&book, TaskTools.create, create, scope: project)
        let task = try #require(book.tasks.first)
        #expect(task.projects == [project])
        let id = TaskTools.shortId(task)
        _ = try Self.run(&book, TaskTools.update, #"{"id":"\#(id)","time":"07:30"}"#)
        #expect(book.tasks[0].projects == [project])
        let all = #"{"id":"\#(id)","project":"all","paused":true}"#
        let denied = try Self.run(&book, TaskTools.update, all, scope: project)
        #expect(denied.changed == nil && !book.tasks[0].paused && book.tasks[0].projects == [project])
        let createAll = #"{"kind":"brief","repeat":"daily","time":"08:00","project":"all"}"#
        let made = try Self.run(&book, TaskTools.create, createAll, scope: project)
        #expect(made.changed == nil && book.tasks.count == 1)
        let changed = try Self.run(&book, TaskTools.update, all)
        #expect(changed.changed == task.id && book.tasks[0].paused && book.tasks[0].projects.isEmpty)
        let updated = try #require(changed.json["updated"] as? [String: Any])
        #expect(updated["projects"] as? String == "all")
        let global = try Self.run(&book, TaskTools.create, createAll)
        #expect(global.changed == book.tasks.last?.id && book.tasks.count == 2 && book.tasks.last?.projects == [])
    }

    @Test func updatesAndDeletesByShortId() throws {
        let task = ScheduledTask(kind: .brief, schedule: .morning, created: Self.now)
        var book = Self.book([task])
        let id = TaskTools.shortId(task)
        _ = try Self.run(&book, TaskTools.update, #"{"id":"\#(id)","time":"07:30","paused":true}"#)
        #expect(book.tasks[0].schedule == TaskSchedule(repeats: .daily, hour: 7, minute: 30))
        #expect(book.tasks[0].paused)
        #expect(try Self.run(&book, TaskTools.update, #"{"id":"nope","time":"07:30"}"#).json["error"] as? String == "invalid")
        let deleted = try Self.run(&book, TaskTools.delete, #"{"id":"\#(id)"}"#)
        #expect(deleted.changed == task.id)
        #expect(book.tasks.isEmpty)
    }
}

@Suite("Morning brief")
struct BriefTests {
    @Test func readsEveryProjectAndCitesItsSteps() async throws {
        let provider = DemoProvider(world: AskToolsTests.world, latency: .zero) { _ in }
        let task = ScheduledTask(kind: .brief, schedule: .morning)
        let brief = await Brief.make(task, projects: DemoWorld.projects, now: AskToolsTests.now) { call in
            await provider.ask(call, projects: DemoWorld.projects, cache: RefreshCache())
        }
        #expect(brief.failed == 0)
        #expect(!brief.totals.isEmpty)
        #expect(!brief.answer.cards.isEmpty && brief.answer.cards.count <= 6)
        let ids = Set(brief.steps.map(\.callId))
        #expect(brief.answer.cards.allSatisfy { $0.callId.map(ids.contains) == true }, "every card opens its source")
        #expect(brief.answer.answer.contains(brief.totals))
    }

    @Test func onlyTheChosenProjectAndSections() async {
        let provider = DemoProvider(world: AskToolsTests.world, latency: .zero) { _ in }
        let ferry = DemoWorld.projects[1]
        let task = ScheduledTask(kind: .brief, schedule: .morning, projects: [ferry.id], sections: [.revenue])
        let brief = await Brief.make(task, projects: DemoWorld.projects, now: AskToolsTests.now) { call in
            await provider.ask(call, projects: DemoWorld.projects, cache: RefreshCache())
        }
        #expect(brief.steps.map { $0.title }.count == (ferry.revenueCat == nil ? 0 : 1))
    }

    static func daily(_ values: [Double], platforms: [(String, Double, Double)] = []) -> Brief.Daily {
        let rows = values.enumerated().map { index, value -> JSONValue in [.string("d\(index)"), .number(value)] }
        var read = Brief.Daily(revenue: ["columns": ["day", "revenue"], "rows": .array(rows + [["later", 0]])], day: "d\(values.count - 1)")!
        read.platforms = platforms.map { ($0.0, $0.1, $0.2) }
        return read
    }

    @Test func aDropComesBeforeARiseAndNeedsABase() {
        let project = AskToolsTests.project()
        let flat = Array(repeating: 100.0, count: 29)
        let dropped = Brief.judge(Self.daily(flat + [70]), project: project, card: 1, money: false)
        #expect(dropped.map(\.kind) == [.drop])
        let small = Brief.judge(Self.daily(Array(repeating: 10.0, count: 29) + [2]), project: project, card: 1, money: false)
        #expect(small.isEmpty, "10 people a week before is too few to call")
        let android = Brief.judge(Self.daily(flat + [95], platforms: [("Android", 20, 50)]), project: project, card: 1, money: false)
        #expect(android.first?.kind == .drop && android.first?.sentence.contains("Android") == true, "the drop sits in one platform")
        let high = Brief.judge(Self.daily(flat + [140]), project: project, card: 1, money: false)
        #expect(high.map(\.kind) == [.high, .rise])
    }

    @Test func aSourceThatHasNotReachedYesterdayIsNotReadAsYesterday() {
        let rows: JSONValue = ["columns": ["day", "revenue"], "rows": .array((1...20).map { day -> JSONValue in [.string(String(format: "2026-11-%02d", day)), 5] })]
        #expect(Brief.Daily(revenue: rows, day: "2026-12-02") == nil)
        #expect(Brief.Daily(revenue: rows, day: "2026-11-05") == nil, "needs the week before")
        #expect(Brief.Daily(revenue: rows, day: "2026-11-12")?.before.count == 11)
    }
}
