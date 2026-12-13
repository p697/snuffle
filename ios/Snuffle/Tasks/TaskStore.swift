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
    @ObservationIgnored private var rescheduleTask: Task<Void, Never>?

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
        followMode()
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

    private func changed(debounceSchedule: Bool = false) {
        store.saveInBackground(tasks)
        reschedule(debounced: debounceSchedule)
    }

    private func reschedule(debounced: Bool = false) {
        rescheduleTask?.cancel()
        let tasks = tasks
        let accent = model.settings.accent
        let look = model.catLook
        rescheduleTask = Task {
            if debounced {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
            }
            await TaskNotifications.schedule(tasks, accent: accent, look: look)
        }
    }

    /// Saves text edits without re-building notifications on every keystroke.
    func saveDebounced(_ task: ScheduledTask) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index] = task
        changed(debounceSchedule: true)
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
        guard let task = task(id), let conversation = ask.conversation(ofTask: task) else { return }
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
            let projects = task.selectedProjects(from: ask.projects(for: task.conversationProject))
            let demo = demo
            let pending = run
            Task {
                defer { running.remove(id) }
                let started = Date.now
                let brief = await Brief.make(task, projects: projects, now: .now) { call in
                    await provider.ask(call, projects: projects, cache: cache)
                }
                guard model.settings.demoMode == demo else { return }
                let delivered = ask.deliver(brief, question: Self.title(of: task, scheduled: scheduled), seconds: Date.now.timeIntervalSince(started), for: task, projects: projects)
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
        store.saveInBackground(tasks)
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

    private struct ScheduleSignature: Equatable {
        struct Entry: Equatable {
            let taskId: UUID
            let title: String
            let body: String
            let epoch: Int
        }
        let accent: AppSettings.Accent
        let look: CatLook
        let timeZone: String
        let entries: [Entry]
    }

    private struct PictureKey: Hashable {
        let accent: AppSettings.Accent
        let look: CatLook
    }

    @MainActor private static var lastSignature: ScheduleSignature?
    @MainActor private static var pictureCache: [PictureKey: Data] = [:]

    static func schedule(_ tasks: [ScheduledTask], accent: AppSettings.Accent, look: CatLook = .standard, now: Date = .now) async {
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
        let limited = Array(upcoming.prefix(maxPending))
        let signature = ScheduleSignature(
            accent: accent,
            look: look,
            timeZone: TimeZone.current.identifier,
            entries: limited.map {
                .init(taskId: $0.task.id, title: TaskText.name($0.task), body: body($0.task), epoch: Int($0.date.timeIntervalSince1970))
            }
        )
        // Skip tearing down and re-writing up to 60 notifications + PNGs when nothing on the schedule changed.
        if lastSignature == signature { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        guard !Task.isCancelled else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending)

        let picture = limited.isEmpty ? nil : self.picture(accent: accent, look: look)
        let calendar = Calendar.current
        for (task, date) in limited {
            guard !Task.isCancelled else { return }
            let content = UNMutableNotificationContent()
            content.title = TaskText.name(task)
            content.body = body(task)
            content.sound = .default
            content.threadIdentifier = task.id.uuidString
            content.userInfo = ["taskId": task.id.uuidString, "scheduled": date.timeIntervalSince1970]
            if let picture { content.attachments = await attachment(picture).map { [$0] } ?? [] }
            // Without a time zone the components are the phone's local time when they fire.
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let request = UNNotificationRequest(
                identifier: "\(prefix)\(task.id.uuidString).\(Int(date.timeIntervalSince1970))",
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            )
            try? await center.add(request)
        }
        if !Task.isCancelled { lastSignature = signature }
    }

    /// The picture beside a task's notification, as PNG: cached per accent & look so foreground resumes never re-render it.
    @MainActor
    private static func picture(accent: AppSettings.Accent, look: CatLook) -> Data? {
        let key = PictureKey(accent: accent, look: look)
        if let cached = pictureCache[key] { return cached }
        let renderer = ImageRenderer(content: NotificationCat(accent: accent, look: look))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { return nil }
        pictureCache[key] = data
        return data
    }

    /// Each notification takes its own copy: the system moves the file into its store when the request is added.
    private static func attachment(_ picture: Data) async -> UNNotificationAttachment? {
        let url: URL? = await Task.detached(priority: .utility) {
            let url = FileManager.default.temporaryDirectory.appending(path: "cat-\(UUID().uuidString).png")
            guard (try? picture.write(to: url, options: .atomic)) != nil else { return nil }
            return url
        }.value
        guard let url else { return nil }
        if let attachment = try? UNNotificationAttachment(identifier: "cat", url: url) {
            return attachment
        }
        try? FileManager.default.removeItem(at: url)
        return nil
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
    var accent: AppSettings.Accent
    var look: CatLook
    private static let side: CGFloat = 120
    private static let width: CGFloat = 112

    var body: some View {
        let unit = Self.width / CatGeometry.size.width
        let accentColor = accent.color
        let colors = CatColors.resolved(cat: Palette.onAccent, accent: accent, accentColor: accentColor, pupil: Palette.onAccent, look: look)
        accentColor
            .frame(width: Self.side, height: Self.side)
            .overlay(alignment: .bottom) {
                CatFace(pose: CatPose(look: CGPoint(x: 0, y: -0.9)), unit: unit, colors: colors, look: look)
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
