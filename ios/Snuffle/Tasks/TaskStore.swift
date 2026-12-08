import SnuffleKit
import SwiftUI
import UserNotifications

/// The person's scheduled tasks on this phone (demo mode keeps its own): kept on disk, put on the notification
/// schedule, and run at their time or when the app is next opened.
@MainActor
@Observable
final class TaskStore {
    let model: AppModel
    @ObservationIgnored private unowned let ask: AskStore
    private(set) var tasks: [ScheduledTask] = []
    /// The task whose page is open.
    var editing: ScheduledTask.ID?
    /// The list of tasks is open.
    var listShown = false
    /// Tasks running now.
    private(set) var running: Set<UUID> = []

    @ObservationIgnored private var demo: Bool
    @ObservationIgnored private var store: FileStore<[ScheduledTask]>

    init(model: AppModel, ask: AskStore) {
        self.model = model
        self.ask = ask
        demo = model.settings.demoMode
        store = Self.store(demo: demo)
        tasks = store.load() ?? []
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-resetState") {
            for demo in [false, true] { Self.store(demo: demo).remove() }
            tasks = []
        }
        #endif
    }

    private static func store(demo: Bool) -> FileStore<[ScheduledTask]> {
        FileStore(directory: URL.applicationSupportDirectory.appending(path: "Tasks"), name: demo ? "demo.json" : "tasks.json")
    }

    /// Demo mode went on or off: the other mode's tasks come in.
    func followMode() {
        guard model.settings.demoMode != demo else { return }
        demo = model.settings.demoMode
        store = Self.store(demo: demo)
        tasks = store.load() ?? []
        reschedule()
    }

    func task(_ id: UUID?) -> ScheduledTask? { id.flatMap { id in tasks.first { $0.id == id } } }

    /// How many tasks the plan allows; before 问问's account is known, one.
    var limit: Int { ask.account?.tasks ?? 1 }

    /// The kinds the plan allows. Reminders read nothing, so every plan has them.
    var kinds: Set<ScheduledTask.Kind> {
        var kinds: Set<ScheduledTask.Kind> = [.reminder, .brief]
        if ask.account?.features["task_ask"] != nil { kinds.insert(.ask) }
        return kinds
    }

    var canAdd: Bool { tasks.count < limit }

    /// The brief template: every morning at 8, every project, every section.
    static func briefTemplate() -> ScheduledTask { ScheduledTask(kind: .brief, schedule: .morning) }

    // MARK: Changing

    /// Adds a task from the list or a template and opens its page.
    func add(_ task: ScheduledTask, via: Analytics.TaskVia) {
        guard canAdd else { return }
        tasks.append(task)
        changed()
        Analytics.taskCreated(task.kind, via: via)
        editing = task.id
        Task { await TaskNotifications.ask() }
    }

    func save(_ task: ScheduledTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index] = task
        changed()
    }

    func delete(_ id: UUID) {
        guard let task = task(id) else { return }
        tasks.removeAll { $0.id == id }
        if editing == id { editing = nil }
        changed()
        Analytics.taskDeleted(task.kind)
    }

    func setPaused(_ id: UUID, _ paused: Bool) {
        guard var task = task(id) else { return }
        task.paused = paused
        save(task)
    }

    /// A task tool the model called in a question.
    func run(_ call: AskToolCall, projects: [Project], scope: UUID?, fromTask: Bool) -> TaskBook.Outcome {
        var book = TaskBook(tasks: tasks, limit: limit, kinds: kinds)
        let outcome = book.run(call, projects: projects, scope: scope, fromTask: fromTask)
        guard book.tasks != tasks else { return outcome }
        let created = book.tasks.first { new in !tasks.contains { $0.id == new.id } }
        tasks = book.tasks
        changed()
        if let created {
            Analytics.taskCreated(created.kind, via: .chat)
            Task { await TaskNotifications.ask() }
        }
        return outcome
    }

    private func changed() {
        store.save(tasks)
        reschedule()
    }

    private func reschedule() {
        let tasks = tasks
        let accent = model.settings.accent.color
        Task { await TaskNotifications.schedule(tasks, accent: accent) }
    }

    // MARK: Running

    /// Back on screen: runs what came due while the app was away (each task once, for its latest time) and puts the
    /// next times back on the schedule, in case the time zone moved.
    func catchUp(now: Date = .now) {
        followMode()
        for task in tasks {
            guard let due = task.missed(now: now) else { continue }
            // Within half an hour of its time counts as on time: the notification brought the person here.
            perform(task.id, scheduled: due, outcome: now.timeIntervalSince(due) < 30 * 60 ? .onTime : .late)
        }
        reschedule()
    }

    /// "现在试一次": runs a task as it would at its time.
    func runNow(_ id: UUID) {
        perform(id, scheduled: .now, outcome: .manual)
    }

    /// Opens a task's conversation, from its notification or its page.
    func open(_ id: UUID) {
        guard let conversation = ask.conversation(ofTask: id) else { return }
        editing = nil
        listShown = false
        ask.show(conversation.id)
    }

    private func perform(_ id: UUID, scheduled: Date, outcome: TaskRun.Outcome) {
        followMode()
        guard let task = task(id), !running.contains(id) else { return }
        // Recorded first, so opening the app twice does not run it twice.
        var run = TaskRun(scheduled: scheduled, outcome: outcome)
        record(run, for: id)
        switch task.kind {
        case .reminder:
            break
        case .ask:
            if let started = ask.ask(for: task) {
                run.turnId = started.turn
            } else {
                run.outcome = .failed
                run.detail = String(localized: "问问还没打开")
            }
            record(run, for: id, replacing: true)
            Analytics.taskRan(task.kind, outcome: run.outcome)
            if outcome == .manual, run.turnId != nil { open(id) }
        case .brief:
            running.insert(id)
            let provider = model.provider
            let cache = model.cache
            let projects = ask.projects(for: nil)
            let demo = demo
            let pending = run
            Task {
                defer { running.remove(id) }
                let started = Date.now
                let brief = await Brief.make(task, projects: projects, now: .now) { call in
                    await provider.ask(call, projects: projects, cache: cache)
                }
                guard model.settings.demoMode == demo else { return }
                let delivered = ask.deliver(brief, question: Self.title(of: task, scheduled: scheduled), seconds: Date.now.timeIntervalSince(started), for: task)
                var run = pending
                run.turnId = delivered.turn
                if brief.failed > 0, brief.totals.isEmpty {
                    run.outcome = .failed
                    run.detail = String(localized: "没取到数据")
                }
                record(run, for: id, replacing: true)
                Analytics.taskRan(task.kind, outcome: run.outcome)
                if outcome == .manual { open(id) }
            }
        }
    }

    private func record(_ run: TaskRun, for id: UUID, replacing: Bool = false) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if replacing, tasks[index].runs.first?.id == run.id { tasks[index].runs[0] = run } else { tasks[index].record(run) }
        store.save(tasks)
    }

    /// A run's question in its conversation: "早报 · 12/2", the day the numbers are for.
    static func title(of task: ScheduledTask, scheduled: Date) -> String {
        guard task.kind == .brief else { return task.text ?? TaskText.kind(task.kind) }
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: scheduled) ?? scheduled
        return "\(TaskText.kind(.brief)) · \(Format.day(yesterday))"
    }
}

/// Tasks on the phone's notification schedule: each task's next times as one-off notifications, so every repeat,
/// a month's last day and a moved time zone all work the same way. Opening the app puts the next ones back.
enum TaskNotifications {
    static let prefix = "task."
    /// iOS keeps at most 64 pending; the rest of the app uses none.
    static let maxPending = 60
    static let perTask = 8

    static func ask() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// The person turned Snuffle's notifications off (not merely not asked yet).
    static func denied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    static func schedule(_ tasks: [ScheduledTask], accent: Color, now: Date = .now) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)

        var upcoming: [(task: ScheduledTask, date: Date)] = []
        for task in tasks {
            var cursor = now
            for _ in 0..<perTask {
                guard let date = task.next(after: cursor) else { break }
                upcoming.append((task, date))
                cursor = date
            }
        }
        upcoming.sort { $0.date < $1.date }
        let picture = upcoming.isEmpty ? nil : self.picture(accent: accent)
        for (task, date) in upcoming.prefix(maxPending) {
            let content = UNMutableNotificationContent()
            content.title = TaskText.name(task)
            content.body = body(task)
            content.sound = .default
            content.threadIdentifier = task.id.uuidString
            content.userInfo = ["taskId": task.id.uuidString, "scheduled": date.timeIntervalSince1970]
            if let picture { content.attachments = attachment(picture).map { [$0] } ?? [] }
            // Without a time zone the components are the phone's local time when they fire.
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let request = UNNotificationRequest(
                identifier: "\(prefix)\(task.id.uuidString).\(Int(date.timeIntervalSince1970))",
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            )
            try? await center.add(request)
        }
    }

    /// The picture beside a task's notification, as PNG: the cat peeking up over the bottom of an accent square, as it
    /// does when it has brought something. It is set before anything is read, so it is always this one.
    private static func picture(accent: Color) -> Data? {
        let renderer = ImageRenderer(content: NotificationCat(accent: accent))
        renderer.scale = 2
        return renderer.uiImage?.pngData()
    }

    /// Each notification takes its own copy: the system moves the file into its store when the request is added.
    private static func attachment(_ picture: Data) -> UNNotificationAttachment? {
        let url = FileManager.default.temporaryDirectory.appending(path: "cat-\(UUID().uuidString).png")
        guard (try? picture.write(to: url)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: "cat", url: url)
    }

    private static func body(_ task: ScheduledTask) -> String {
        switch task.kind {
        case .reminder: String(localized: "到时间了")
        case .brief: String(localized: "昨天的新增、收入和评论，点开看")
        case .ask: String(localized: "点开看这次的回答")
        }
    }
}

/// The cat for a notification's picture, on a square 120 pt wide: its head nearly as wide, up to its nose over the
/// bottom edge, looking up.
private struct NotificationCat: View {
    var accent: Color
    private static let side: CGFloat = 120
    private static let width: CGFloat = 112

    var body: some View {
        let unit = Self.width / CatGeometry.size.width
        accent
            .frame(width: Self.side, height: Self.side)
            .overlay(alignment: .bottom) {
                CatFace(pose: CatPose(look: CGPoint(x: 0, y: -0.9)), unit: unit, colors: CatColors(cat: Palette.onAccent, eye: accent, pupil: Palette.onAccent))
                    .frame(width: Self.width, height: CatGeometry.size.height * unit)
                    .offset(y: (CatGeometry.size.height - CatGeometry.Rim.out) * unit)
            }
            .clipped()
    }
}

/// Notifications of tasks: shown while the app is open too, and opening one runs its task and opens its answers.
final class TaskNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    weak var tasks: TaskStore?

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { tasks?.catchUp() }
        return [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["taskId"] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run {
            guard let tasks else { return }
            tasks.catchUp()
            if let id { tasks.open(id) }
        }
    }
}
