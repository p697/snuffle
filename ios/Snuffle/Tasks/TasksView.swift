import SnuffleKit
import SwiftUI

/// 定时: the person's scheduled tasks, running then paused, with templates to start from. A task's page is pushed
/// over it.
struct TasksView: View {
    @Environment(TaskStore.self) private var tasks
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var paywall = false
    /// Notifications are turned off for Snuffle: tasks only catch up when the app is opened.
    @State private var muted = false

    var body: some View {
        @Bindable var tasks = tasks
        NavigationStack(path: Binding(get: { tasks.editing.map { [$0] } ?? [] }, set: { tasks.editing = $0.last })) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        Text("定时").font(Typeface.title(32)).foregroundStyle(Palette.ink)
                        Spacer()
                        RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                    }
                    if muted, !tasks.tasks.isEmpty { mutedNotice }
                    let running = tasks.tasks.filter { !$0.paused }
                    let paused = tasks.tasks.filter(\.paused)
                    if !running.isEmpty { list(running) }
                    if !paused.isEmpty {
                        SectionLabel(String(localized: "已暂停")).padding(.top, 6)
                        list(paused)
                    }
                    templates
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
            .background(Palette.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                TaskEditView(id: id).toolbar(.hidden, for: .navigationBar)
            }
        }
        .sheet(isPresented: $paywall) { PaywallView(reason: .tasks) }
        // Again when back from Settings.
        .task(id: scenePhase) { muted = await TaskNotifications.denied() }
    }

    private var mutedNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.slash.fill").foregroundStyle(Palette.warn)
            Text("通知没开，到点不会提醒你").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
            Spacer(minLength: 6)
            Button("去打开") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .font(.system(size: 14, weight: .bold))
            .tint(Palette.ink)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func list(_ items: [ScheduledTask]) -> some View {
        CardGroup {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, task in
                if index > 0 { RowDivider() }
                Button { tasks.editing = task.id } label: { TaskRow(task: task, running: tasks.running.contains(task.id)) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(task.paused ? String(localized: "继续") : String(localized: "暂停"), systemImage: task.paused ? "play" : "pause") {
                            tasks.setPaused(task.id, !task.paused)
                        }
                        Button("删除", systemImage: "trash", role: .destructive) { tasks.delete(task.id) }
                    }
                    .accessibilityIdentifier("task-\(index)")
            }
        }
    }

    /// Starting points: the brief while there is none, a question (Pro) and a reminder.
    @ViewBuilder
    private var templates: some View {
        SectionLabel(String(localized: "模板")).padding(.top, 6)
        VStack(alignment: .leading, spacing: 8) {
            if !tasks.tasks.contains(where: { $0.kind == .brief }) {
                template(.brief, String(localized: "每天 8 点发早报"))
            }
            template(.ask, String(localized: "每周一问一句"))
            template(.reminder, String(localized: "到点提醒我"))
        }
        if !tasks.canAdd {
            Text(tasks.limit == 1 ? String(localized: "免费版可以有 1 个定时任务") : String(localized: "最多 \(tasks.limit) 个定时任务"))
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
            if ask.account?.isFree != false {
                Button(String(localized: "开通 Pro")) { paywall = true }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    /// A template the plan does not allow is a way to Pro, and so is every one once a free plan's task is made; at
    /// Pro's limit they are only dimmed.
    private func template(_ kind: ScheduledTask.Kind, _ title: String) -> some View {
        let full = !tasks.canAdd
        let locked = !tasks.kinds.contains(kind) || (full && ask.account?.isFree != false)
        return Button {
            if locked { paywall = true; return }
            var task = kind == .brief ? TaskStore.briefTemplate() : ScheduledTask(kind: kind, schedule: TaskSchedule(repeats: kind == .ask ? .weekly : .once, hour: 9, weekday: 1))
            if kind == .reminder { task.schedule.date = Self.tomorrow }
            tasks.add(task, via: .template)
        } label: {
            HStack(spacing: 10) {
                TaskBadge(kind: kind)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                Image(systemName: locked ? "lock.fill" : "plus").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.mute)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .buttonStyle(.plain)
        .disabled(full && !locked)
        .opacity(full && !locked ? 0.5 : 1)
        .accessibilityIdentifier("taskTemplate-\(kind.rawValue)")
    }

    static var tomorrow: String {
        let date = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// A task's kind as a small colored square: 早, 问, 提.
struct TaskBadge: View {
    var kind: ScheduledTask.Kind
    var size: CGFloat = 28

    var body: some View {
        Text(verbatim: String(TaskText.kind(kind).prefix(1)))
            .font(.system(size: size * 0.46, weight: .heavy))
            .foregroundStyle(Palette.onAccent)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch kind {
        case .brief: Color(hex: 0xFFDD33)
        case .ask: Color(hex: 0xCDEBDA)
        case .reminder: Color(hex: 0xE7E3DA)
        }
    }
}

/// One task in the list: what and when, and on the right how its last run went or that it is running.
private struct TaskRow: View {
    var task: ScheduledTask
    var running: Bool

    var body: some View {
        HStack(spacing: 12) {
            TaskBadge(kind: task.kind)
            VStack(alignment: .leading, spacing: 3) {
                Text(TaskText.name(task)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text(TaskText.schedule(task.schedule)).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
            Spacer(minLength: 8)
            if running {
                ProgressView()
            } else if let last = task.runs.first {
                TaskRunDot(outcome: last.outcome)
            }
            Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.faint)
        }
        .frame(minHeight: 58)
        .opacity(task.paused ? 0.55 : 1)
        .contentShape(Rectangle())
    }
}

/// How a run went: green on time, orange caught up later, red failed, grey run by hand.
struct TaskRunDot: View {
    var outcome: TaskRun.Outcome

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(Text(TaskRunDot.label(outcome)))
    }

    private var color: Color {
        switch outcome {
        case .onTime: Palette.up
        case .late: Palette.warn
        case .failed: Palette.bad
        case .manual: Palette.faint
        }
    }

    static func label(_ outcome: TaskRun.Outcome) -> String {
        switch outcome {
        case .onTime: String(localized: "准点")
        case .late: String(localized: "打开时补上")
        case .failed: String(localized: "没成功")
        case .manual: String(localized: "试了一次")
        }
    }
}

/// A task's page: when, what, try it now, its record, pause and delete. Every change is kept at once.
struct TaskEditView: View {
    @Environment(TaskStore.self) private var tasks
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    var id: UUID

    var body: some View {
        if let task = tasks.task(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        BackButton()
                        TaskBadge(kind: task.kind, size: 30)
                        Text(TaskText.kind(task.kind)).font(Typeface.title(26)).foregroundStyle(Palette.ink)
                        Spacer()
                    }
                    when(task)
                    what(task)
                    actions(task)
                    if !task.runs.isEmpty { record(task) }
                    Button(role: .destructive) {
                        tasks.delete(id)
                    } label: {
                        Text("删除").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: false))
                    .accessibilityIdentifier("taskDelete")
                }
                .padding(16)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.paper.ignoresSafeArea())
        } else {
            Color.clear.onAppear { tasks.editing = nil }
        }
    }

    /// A field of the task, kept at once. Reads the value drawn last once the task is gone: a deleted task's controls
    /// are read one more time while the page goes.
    private func binding<Value>(_ keyPath: WritableKeyPath<ScheduledTask, Value>, of shown: ScheduledTask) -> Binding<Value> {
        Binding(
            get: { (tasks.task(id) ?? shown)[keyPath: keyPath] },
            set: { value in
                guard var task = tasks.task(id) else { return }
                task[keyPath: keyPath] = value
                if let checked = try? task.schedule.checked().get() { task.schedule = checked }
                tasks.save(task)
            }
        )
    }

    private var time: Binding<Date> {
        Binding(
            get: {
                let schedule = tasks.task(id)?.schedule ?? .morning
                return Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: .now) ?? .now
            },
            set: { date in
                guard var task = tasks.task(id) else { return }
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                task.schedule.hour = parts.hour ?? 8
                task.schedule.minute = parts.minute ?? 0
                tasks.save(task)
            }
        )
    }

    private var day: Binding<Date> {
        Binding(
            get: {
                let text = tasks.task(id)?.schedule.date ?? TasksView.tomorrow
                let parts = text.split(separator: "-").compactMap { Int($0) }
                return parts.count == 3 ? Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? .now : .now
            },
            set: { date in
                guard var task = tasks.task(id) else { return }
                let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
                task.schedule.date = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                tasks.save(task)
            }
        )
    }

    private func when(_ task: ScheduledTask) -> some View {
        CardGroup {
            HStack {
                Text("时间").font(.system(size: 15, weight: .semibold))
                Spacer()
                DatePicker("时间", selection: time, displayedComponents: .hourAndMinute).labelsHidden()
            }
            .frame(minHeight: 52)
            RowDivider()
            HStack {
                Text("重复").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("重复", selection: binding(\.schedule.repeats, of: task)) {
                    ForEach(TaskSchedule.Repeat.allCases, id: \.self) { value in
                        Text(Self.repeatName(value)).tag(value)
                    }
                }
                .labelsHidden()
                .tint(Palette.ink)
            }
            .frame(minHeight: 52)
            switch task.schedule.repeats {
            case .weekly:
                RowDivider()
                weekdays(task)
            case .monthly:
                RowDivider()
                Stepper(value: Binding(get: { task.schedule.day ?? 1 }, set: { value in
                    var task = task
                    task.schedule.day = value
                    tasks.save(task)
                }), in: 1...31) {
                    Text("每月 \(task.schedule.day ?? 1) 日").font(.system(size: 15, weight: .semibold))
                }
                .frame(minHeight: 52)
            case .once:
                RowDivider()
                HStack {
                    Text("日期").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    DatePicker("日期", selection: day, in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date).labelsHidden()
                }
                .frame(minHeight: 52)
            case .daily, .weekdays:
                EmptyView()
            }
        }
    }

    private func weekdays(_ task: ScheduledTask) -> some View {
        HStack(spacing: 4) {
            ForEach(1...7, id: \.self) { weekday in
                let selected = (task.schedule.weekday ?? 1) == weekday
                Button {
                    var task = task
                    task.schedule.weekday = weekday
                    tasks.save(task)
                } label: {
                    Text(verbatim: Self.weekdayName(weekday))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(selected ? Palette.paper : Palette.ink2)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selected ? Palette.ink : Palette.track, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func what(_ task: ScheduledTask) -> some View {
        CardGroup {
            HStack {
                Text("项目").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("项目", selection: Binding(get: { task.projects.first }, set: { value in
                    var task = task
                    task.projects = value.map { [$0] } ?? []
                    tasks.save(task)
                })) {
                    Text("全部项目").tag(UUID?.none)
                    ForEach(ask.projects(for: nil)) { project in
                        Text(project.name).tag(UUID?.some(project.id))
                    }
                }
                .labelsHidden()
                .tint(Palette.ink)
            }
            .frame(minHeight: 52)
            switch task.kind {
            case .brief:
                ForEach(ScheduledTask.Section.allCases, id: \.self) { section in
                    RowDivider()
                    Toggle(TaskText.section(section), isOn: Binding(
                        get: { task.shownSections.contains(section) },
                        set: { on in
                            var task = task
                            var shown = task.shownSections
                            if on { shown.append(section) } else { shown.removeAll { $0 == section } }
                            // Turning everything off is not a brief: the last one stays.
                            guard !shown.isEmpty else { return }
                            task.sections = shown.count == ScheduledTask.Section.allCases.count ? [] : shown
                            tasks.save(task)
                        }
                    ))
                    .font(.system(size: 15, weight: .semibold))
                    .tint(Palette.up)
                    .frame(minHeight: 52)
                }
            case .ask, .reminder:
                RowDivider()
                TextField(task.kind == .ask ? String(localized: "要问的问题") : String(localized: "提醒什么"), text: Binding(
                    get: { task.text ?? "" },
                    set: { value in
                        var task = task
                        let text = String(value.prefix(ScheduledTask.maxText))
                        task.text = text.isEmpty ? nil : text
                        tasks.save(task)
                    }
                ), axis: .vertical)
                .font(.system(size: 15))
                .lineLimit(1...4)
                .padding(.vertical, 14)
                .accessibilityIdentifier("taskText")
            }
        }
        Toggle("暂停", isOn: binding(\.paused, of: task))
            .font(.system(size: 15, weight: .semibold))
            .tint(Palette.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func actions(_ task: ScheduledTask) -> some View {
        if task.kind != .reminder {
            HStack(spacing: 10) {
                Button {
                    tasks.runNow(id)
                } label: {
                    HStack {
                        if tasks.running.contains(id) { ProgressView().tint(Palette.paper) }
                        Text("现在试一次")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(tasks.running.contains(id) || (task.kind == .ask && (task.text == nil || !ask.consented)))
                .accessibilityIdentifier("taskRunNow")
                if ask.conversation(ofTask: id) != nil {
                    Button("看结果") { tasks.open(id) }
                        .buttonStyle(PrimaryButtonStyle(filled: false))
                        .accessibilityIdentifier("taskOpen")
                }
            }
        }
        if let next = task.next(after: .now) {
            Text("下次 \(Format.weekday(next))").font(.system(size: 13)).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity)
        }
    }

    private func record(_ task: ScheduledTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "记录")).padding(.top, 6)
            CardGroup {
                ForEach(Array(task.runs.prefix(10).enumerated()), id: \.element.id) { index, run in
                    if index > 0 { RowDivider() }
                    HStack(spacing: 10) {
                        TaskRunDot(outcome: run.outcome)
                        Text(Format.moment(run.ran)).font(.system(size: 14, weight: .semibold))
                        Text(run.detail ?? TaskRunDot.label(run.outcome)).font(.system(size: 13)).foregroundStyle(Palette.ink2).lineLimit(1)
                        Spacer()
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }

    static func repeatName(_ value: TaskSchedule.Repeat) -> String {
        switch value {
        case .once: String(localized: "一次")
        case .daily: String(localized: "每天")
        case .weekdays: String(localized: "工作日")
        case .weekly: String(localized: "每周", comment: "A task's repeat: once a week.")
        case .monthly: String(localized: "每个月", comment: "A task's repeat: once a month.")
        }
    }

    static func weekdayName(_ weekday: Int) -> String {
        Calendar.current.veryShortStandaloneWeekdaySymbols[weekday % 7]
    }
}

/// A task a question created, under its answer: what and when, with a way to change it or take it back.
struct TaskCard: View {
    @Environment(TaskStore.self) private var tasks
    var id: UUID

    var body: some View {
        if let task = tasks.task(id) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    TaskBadge(kind: task.kind, size: 26)
                    Text(TaskText.name(task)).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2)
                    Spacer(minLength: 6)
                    Label("已建好", systemImage: "checkmark").labelStyle(.titleAndIcon).font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.up)
                }
                Text(TaskText.schedule(task.schedule)).font(.system(size: 13)).foregroundStyle(Palette.ink2)
                HStack(spacing: 8) {
                    Button("改一下") {
                        tasks.editing = id
                        tasks.listShown = true
                    }
                    .accessibilityIdentifier("taskCardEdit")
                    Button("撤销") {
                        withAnimation(.snappy) { tasks.delete(id) }
                    }
                    .accessibilityIdentifier("taskCardUndo")
                }
                .font(.system(size: 13, weight: .semibold))
                .buttonStyle(.bordered)
                .tint(Palette.ink)
            }
            .padding(14)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line))
        } else {
            Label("已撤销", systemImage: "arrow.uturn.backward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.mute)
        }
    }
}

/// A task a question asked for that the plan refused, under its answer: what Pro allows, and the way there.
struct ProOfferRow: View {
    @Environment(RootSheets.self) private var sheets
    var refusal: TaskBook.Refusal

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(width: 28, height: 28)
                .background(Palette.pill, in: Circle())
            Text(refusal == .plan ? String(localized: "定时提问是 Pro 功能") : String(localized: "Pro 能建更多定时任务"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("看看 Pro") { sheets.openPaywall(.tasks) }
                .buttonStyle(PillButtonStyle(filled: true))
                .accessibilityIdentifier("askProOffer")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.line))
    }
}
