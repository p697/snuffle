import SnuffleKit
import SwiftUI

/// One single number on a project's counting dashboard, to set Snuffle's own beside it.
struct DashboardNumber: Hashable, Sendable {
    /// The chart's name, and the column's when the chart shows several numbers.
    var chart: String
    var value: Double
    var previous: Double?

    /// The dashboard's number that says the same as `value`: the same number, or one within 1% for numbers in the
    /// hundreds and up (the two are read a moment apart). Nil when the dashboard has none.
    static func match(_ value: Double?, in numbers: [DashboardNumber]) -> (number: DashboardNumber, exact: Bool)? {
        guard let value else { return nil }
        if let exact = numbers.first(where: { $0.value == value }) { return (exact, true) }
        guard value >= 100 else { return nil }
        let close = numbers.filter { abs($0.value - value) <= value * 0.01 }.min { abs($0.value - value) < abs($1.value - value) }
        return close.map { ($0, false) }
    }
}

extension Project {
    /// How the people numbers are counted, in a line: "用户 = Android + iOS · 按人 · 任何事件", or the dashboard
    /// they follow.
    var countingLine: String {
        if let dashboard = metrics.dashboard { return String(localized: "照看板「\(dashboard.name)」算") }
        var parts: [String] = []
        if let users = metrics.surfaces?.counted, !users.isEmpty {
            parts.append(String(localized: "用户 = \(users.map(\.title).joined(separator: " + "))", comment: "The surfaces whose people count as users, joined by +."))
        }
        parts.append(metrics.unit == .install ? String(localized: "按安装") : String(localized: "按人"))
        parts.append(metrics.activityEvent ?? String(localized: "任何事件"))
        return parts.joined(separator: " · ")
    }

    /// Where revenue comes from, in a few words.
    var revenueLine: String {
        switch metrics.revenue {
        case .posthogEvent(let event, _): "PostHog · \(event)"
        case .stripe: "Stripe"
        case .revenueCat: "RevenueCat"
        case .none: String(localized: "不统计")
        }
    }
}

extension ProjectSurface {
    /// With its name trimmed, and none when that leaves it empty or the detected one.
    var tidied: ProjectSurface {
        var surface = self
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        surface.name = name?.isEmpty == false && name != rule.title ? name : nil
        return surface
    }
}

/// "口径" on its own, for a saved project: changes apply on 保存, and the numbers are read again under them.
struct CountingEditor: View {
    let original: Project
    @State private var draft: Project
    @State private var source: Analytics.CountingSource = .manual
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    init(project: Project) {
        original = project
        _draft = State(initialValue: project)
    }

    var body: some View {
        NavigationStack {
            CountingForm(project: $draft, source: $source) {
                HStack {
                    RoundIconButton(systemName: "xmark", label: String(localized: "取消")) { dismiss() }
                    Spacer()
                    Button("保存") {
                        model.saveEdits(draft, from: original, source: source)
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 44)
                    .background(Palette.ink, in: Capsule())
                    .opacity(draft == original ? 0.35 : 1)
                    .disabled(draft == original)
                    .accessibilityIdentifier("saveCounting")
                }
            }
        }
    }
}

/// "口径" over a project being edited elsewhere (the card editor, project settings): changes go straight into it,
/// and that page saves them.
struct CountingSheet: View {
    @Binding var project: Project
    @Binding var source: Analytics.CountingSource
    /// Called with each surface whose role changed.
    var changed: (String) -> Void = { _ in }
    /// The people numbers the page beneath reads (`CountingForm.numbers`).
    var numbers: [Metric: Double]?
    var reading = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CountingForm(project: $project, source: $source, changed: changed, numbers: numbers, reading: reading) {
                HStack {
                    Spacer()
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(Palette.paper)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Palette.ink, in: Capsule())
                        .accessibilityIdentifier("countingDone")
                }
            }
        }
    }
}

/// Who counts as a user and how, for one project: what the numbers are this way, which surfaces are users', watched
/// alone or left out, how a person, a use, a new user and revenue are counted, and following a PostHog dashboard.
struct CountingForm<Header: View>: View {
    @Binding var project: Project
    @Binding var source: Analytics.CountingSource
    var changed: (String) -> Void = { _ in }
    /// The people numbers under the counting being chosen as the page beneath reads them for the same project (the
    /// card editor), and whether it is reading the missing ones; nil to read them here.
    var numbers: [Metric: Double]?
    var reading = false
    @ViewBuilder var header: Header
    @Environment(AppModel.self) private var model
    @State private var readHere: [Metric: Double] = [:]
    @State private var readingHere = false
    @State private var dashboardNumbers: [DashboardNumber] = []
    /// Today's people on each surface, and whether the project's surfaces were looked for since the page opened.
    @State private var today: [String: Int] = [:]
    @State private var detected = false
    @State private var surfacesFailed = false
    @State private var opened: OpenedSurface?
    @State private var added: String?
    @State private var choosingEvent = false
    @State private var addingCondition = false
    @State private var addingSurface = false
    @State private var choosingPlatform = false

    private struct OpenedSurface: Identifiable { var id: String }

    private var surfaces: [ProjectSurface] { project.metrics.surfaces ?? [] }
    private var values: [Metric: Double] { numbers ?? readHere }
    private var measuring: Bool { numbers == nil ? readingHere : reading }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                PageTitle(title: String(localized: "口径"), subtitle: project.name)
                if project.posthog != nil {
                    preview
                    usersSection
                }
                howSection
                if project.posthog != nil {
                    moreSection
                    DashboardRow(project: $project, source: $source)
                    Button("恢复 Snuffle 默认") {
                        project.metrics = project.metrics.snuffleDefault
                        source = .standard
                        detected = false
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("countingDefault")
                }
            }
            .padding(16)
        }
        .sheetPage()
        .navigationDestination(for: CountingKind.self) { kind in
            switch kind {
            case .newUsers: NewUsersPage(project: $project)
            case .revenue: RevenueSourcePage(project: $project)
            }
        }
        .task(id: project.metrics.inEffect) { await measure() }
        .task(id: project.metrics.inEffect) { await readSurfaces() }
        .onChange(of: project.metrics.dashboard) { old, new in
            if old != nil, new == nil, source == .dashboard { source = .manual }
        }
        .sheet(item: $opened) { surface in
            SurfaceSheet(project: $project, id: surface.id, values: values, reading: measuring, changed: changed)
        }
        .sheet(isPresented: $choosingEvent) {
            NavigationStack {
                EventPicker(project: project, purpose: .activity) { metric in
                    if case .event(let name, _) = metric { change { $0.activityEvent = name } }
                }
            }
        }
        .sheet(isPresented: $addingCondition) {
            ConditionSheet(project: project) { condition in change { $0.conditions.append(condition) } }
        }
        .sheet(isPresented: $addingSurface, onDismiss: openAdded) {
            ConditionSheet(project: project, subtitle: String(localized: "符合这条的事件单独算一端，先于自动认出的规则。")) { condition in
                let surface = ProjectSurface(id: "c:" + UUID().uuidString.prefix(8).lowercased(), rule: .condition(condition))
                change { $0.surfaces = surfaces.filter(\.counted) + [surface] + surfaces.filter { !$0.counted } }
                changed(surface.id)
                added = surface.id
            }
        }
        .sheet(isPresented: $choosingPlatform) {
            PlatformPropertySheet(current: project.metrics.platformProperty) { property in change { $0.platformProperty = property } }
        }
    }

    /// A change by hand (`MetricSettings.edited`): one that changes the numbers makes the counting the person's own.
    private func change(_ edit: (inout MetricSettings) -> Void) {
        let next = project.metrics.edited(edit)
        if next.inEffect != project.metrics.inEffect { source = .manual }
        project.metrics = next
    }

    // MARK: Numbers

    /// What the people numbers are counted this way, each beside the dashboard's own when it has the same.
    private var preview: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(SurfaceSheet.impact, id: \.self) { metric in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: metric.title(in: project))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if measuring && values[metric] == nil {
                        ProgressView().controlSize(.small).frame(height: 30)
                    } else {
                        Text(verbatim: metric.text(values[metric], currency: project.revenueCurrency))
                            .font(Typeface.number(26))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .contentTransition(.numericText())
                    }
                    if let match = DashboardNumber.match(values[metric], in: dashboardNumbers) {
                        Text(match.exact ? "看板 \(Format.number(Int(match.number.value))) ✓" : "看板 ≈ \(Format.number(Int(match.number.value)))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.up)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityIdentifier("countingPreview")
    }

    /// The dashboard's numbers, and the people numbers unless the page beneath reads them.
    private func measure() async {
        async let dashboard = model.dashboardNumbers(for: project)
        if numbers == nil { await readPeople() }
        let found = await dashboard
        if !Task.isCancelled { dashboardNumbers = found }
    }

    /// The people numbers the cache has under the counting being chosen, then, after a pause, the rest.
    private func readPeople() async {
        let settings = project.metrics
        let snapshot = model.snapshot(project.id)
        let wanted = SurfaceSheet.impact.filter { $0.isAvailable(in: project) }
        let cached = (snapshot?.values(countedAs: settings) ?? [:]).filter { wanted.contains($0.key) }
        withAnimation(.snappy) { readHere = cached }
        let missing = Set(wanted.filter { cached[$0] == nil })
        readingHere = !missing.isEmpty
        guard readingHere else { return }
        try? await Task.sleep(for: .milliseconds(400))
        if !Task.isCancelled, let read = try? await model.provider.measure(project, metrics: missing, previous: snapshot), !Task.isCancelled {
            withAnimation(.snappy) { readHere.merge(read) { $1 } }
        }
        if !Task.isCancelled { readingHere = false }
    }

    // MARK: Who counts

    private var usersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionLabel(String(localized: "谁算用户"))
                Spacer()
                Text("今天")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 6)
            }
            CardGroup {
                if surfaces.isEmpty {
                    HStack {
                        if surfacesFailed {
                            Text("没读到这个项目的端。").font(.system(size: 14)).foregroundStyle(Palette.ink2)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 60)
                }
                ForEach([SurfaceRole.user, .alone, .hidden], id: \.self) { role in
                    let group = surfaces.filter { $0.role == role }
                    if !group.isEmpty {
                        Text(role.label)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Palette.ink2)
                            .padding(.top, 10)
                            .accessibilityAddTraits(.isHeader)
                        rows(group, role: role)
                    }
                }
                if !surfaces.isEmpty { RowDivider() }
                Button { addingSurface = true } label: {
                    Label("按条件加一端", systemImage: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addSurface")
            }
        }
    }

    /// One role's surfaces, held and dragged to change their order on the card where the system can (iOS 27).
    @ViewBuilder
    private func rows(_ group: [ProjectSurface], role: SurfaceRole) -> some View {
        if #available(iOS 27, *), group.count > 1, role != .hidden {
            VStack(spacing: 0) {
                ForEach(group) { row($0, handle: true) }
                    .reorderable()
            }
            .reorderContainer(for: ProjectSurface.self) { difference in
                var order = group
                difference.apply(to: &order)
                reorder(order, role: role)
            }
        } else {
            VStack(spacing: 0) {
                ForEach(group) { row($0, handle: false) }
            }
        }
    }

    private func row(_ surface: ProjectSurface, handle: Bool) -> some View {
        Button { opened = OpenedSurface(id: surface.id) } label: {
            HStack(spacing: 12) {
                if handle {
                    Image(systemName: "line.3.horizontal")
                        .font(.rowIcon)
                        .foregroundStyle(Palette.faint)
                        .accessibilityHidden(true)
                }
                SurfaceLabel(surface: surface, muted: !surface.shown)
                Text(verbatim: detected ? Format.number(today[surface.id] ?? 0) : "–")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(surface.shown ? Palette.ink : Palette.ink2)
                    .monospacedDigit()
                Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
            }
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("surface-\(surface.id)")
        .accessibilityAction(named: Text("往前移")) { move(surface.id, by: -1) }
        .accessibilityAction(named: Text("往后移")) { move(surface.id, by: 1) }
    }

    /// The surfaces with one role's in `order`, the rest where they were.
    private func reorder(_ order: [ProjectSurface], role: SurfaceRole) {
        var queue = order[...]
        let list = surfaces.map { surface in surface.role == role ? queue.popFirst() ?? surface : surface }
        change { $0.surfaces = list }
    }

    private func move(_ id: String, by offset: Int) {
        guard let surface = surfaces[id: id] else { return }
        var group = surfaces.filter { $0.role == surface.role }
        guard let index = group.firstIndex(where: { $0.id == id }), group.indices.contains(index + offset) else { return }
        group.swapAt(index, index + offset)
        reorder(group, role: surface.role)
    }

    private func openAdded() {
        guard let added else { return }
        self.added = nil
        opened = OpenedSurface(id: added)
    }

    /// Finds the project's surfaces (and any new ones) the first time, then reads today's people on each again
    /// whenever the counting changes.
    private func readSurfaces() async {
        guard project.posthog != nil else { return }
        if detected {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
        }
        do {
            let reading = try await model.provider.surfaces(for: project, detecting: !detected)
            guard !Task.isCancelled else { return }
            if !detected, reading.surfaces != surfaces {
                // Surfaces seen since they were found join the list where detection put them.
                project.metrics.surfaces = reading.surfaces
                project.metrics.excludedSurfaces = nil
            }
            detected = true
            surfacesFailed = false
            withAnimation(.snappy) { today = reading.today }
        } catch {
            guard !Task.isCancelled else { return }
            detected = true
            surfacesFailed = true
        }
    }

    // MARK: How

    private var howSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "怎么算"))
            CardGroup {
                if project.posthog != nil {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("一个算").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                            Text(project.metrics.unit == .install ? "按安装：每台设备、每个浏览器各算一个" : "按人：用了几端只算一次")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ChoiceBar<PeopleUnit>(
                            options: [(value: .person, label: "人"), (value: .install, label: "安装")],
                            selection: Binding(get: { project.metrics.unit }, set: { unit in change { $0.unit = unit } })
                        )
                        .frame(width: 124)
                    }
                    .frame(minHeight: 64)
                    RowDivider()
                    Button { choosingEvent = true } label: {
                        valueRow(String(localized: "用过一次是指"), value: project.metrics.activityEvent ?? String(localized: "任何事件"), mono: project.metrics.activityEvent != nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("activityEvent")
                    if project.metrics.activityEvent != nil {
                        Button(String(localized: "改回任何事件")) { change { $0.activityEvent = nil } }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    }
                    RowDivider()
                    NavigationLink(value: CountingKind.newUsers) {
                        valueRow(String(localized: "新增是指"), value: newUsersValue, mono: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("newUsersCounting")
                    RowDivider()
                }
                NavigationLink(value: CountingKind.revenue) {
                    valueRow(String(localized: "收入从哪来"), value: project.revenueSourceName, mono: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("revenueCounting")
            }
        }
    }

    private var newUsersValue: String {
        switch project.metrics.newUsers {
        case .firstSeen: String(localized: "第一次出现")
        case .event(let name): name == MetricSettings.signupEvent ? String(localized: "注册事件") : name
        }
    }


    // MARK: More

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "更多"))
            CardGroup {
                Button { addingCondition = true } label: {
                    valueRow(String(localized: "只算满足条件的"), value: project.metrics.conditions.isEmpty ? String(localized: "没有") : "\(project.metrics.conditions.count)", mono: false, symbol: "plus")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("addCondition")
                ForEach(Array(project.metrics.conditions.enumerated()), id: \.offset) { index, condition in
                    HStack(spacing: 10) {
                        Text(verbatim: condition)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(Palette.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            change { $0.conditions.remove(at: index) }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.controlIcon)
                                .foregroundStyle(Palette.ink2)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("去掉这个条件")
                    }
                }
                RowDivider()
                Button { choosingPlatform = true } label: {
                    valueRow(String(localized: "系统按哪个属性认"), value: project.metrics.platformProperty ?? "$os", mono: true)
                }
                .buttonStyle(.plain)
                RowDivider()
                SinceRow(project: project) { since in change { $0.since = since } }
            }
        }
    }

    private func valueRow(_ title: String, value: String, mono: Bool, symbol: String = "chevron.forward") -> some View {
        HStack(spacing: 12) {
            Text(verbatim: title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: value)
                .font(mono ? .system(size: 14, weight: .medium, design: .monospaced) : .system(size: 15))
                .foregroundStyle(Palette.ink2)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: symbol).font(.metaIcon).foregroundStyle(Palette.ink2)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

extension SurfaceRole {
    /// The group a surface of this role is listed under.
    var label: String {
        switch self {
        case .user: String(localized: "用户")
        case .alone: String(localized: "单独看")
        case .hidden: String(localized: "不看")
        }
    }
}

/// "照 PostHog 看板算": lists the project's dashboards, reads the chosen one's charts and takes their counting.
private struct DashboardRow: View {
    @Binding var project: Project
    @Binding var source: Analytics.CountingSource
    @Environment(AppModel.self) private var model
    @State private var dashboards: [DashboardSummary]?
    @State private var message: String?
    @State private var needsAccess = false
    @State private var picking = false
    @State private var reconnecting = false
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "照 PostHog 看板算"))
            CardGroup {
                Button { Task { await list() } } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: project.metrics.dashboard.map { String(localized: "照「\($0.name)」") } ?? String(localized: "不照"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if reading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.ink2)
                        }
                    }
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("readDashboard")
                if let message {
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                }
                if needsAccess {
                    Button(String(localized: "重新连 PostHog")) { reconnecting = true }
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.bottom, 10)
                }
            }
            Text("选一个看板，上面的规则都照它，算出来的数和看板一样。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .padding(.horizontal, 6)
        }
        .sheet(isPresented: $picking) {
            DashboardList(dashboards: dashboards ?? [], current: project.metrics.dashboard?.id) { summary in
                if let summary {
                    Task { await read(summary) }
                } else {
                    project.metrics.dashboard = nil
                    source = .manual
                    message = nil
                }
            }
        }
        .sheet(isPresented: $reconnecting) {
            ConnectSourceSheet(platform: .posthog, project: $project, signsInAgain: true)
        }
    }

    private func list() async {
        message = nil
        needsAccess = false
        reading = true
        defer { reading = false }
        do {
            dashboards = try await model.listDashboards(project)
            if dashboards?.isEmpty == true {
                message = String(localized: "这个 PostHog 项目里还没有看板。")
            } else {
                picking = true
            }
        } catch {
            show(error)
        }
    }

    private func read(_ summary: DashboardSummary) async {
        message = nil
        reading = true
        defer { reading = false }
        do {
            let detail = try await model.provider.dashboard(summary.ref, for: project)
            guard let counting = DashboardReading.counting(detail) else {
                message = String(localized: "「\(summary.name)」里没有数人的图，换一个看板试试。")
                return
            }
            project.metrics = counting.applied(to: project.metrics, timeZone: project.zone)
            source = .dashboard
            message = String(localized: "从 \(counting.sources.count) 张图里读到了口径。")
        } catch {
            show(error)
        }
    }

    /// Accounts connected before dashboards could be read need to sign in again to grant it.
    private func show(_ error: Error) {
        let kind = FailureKind(error)
        if kind == .forbidden || kind == .unauthorized {
            needsAccess = true
            message = String(localized: "读看板需要新的权限，重新连一次 PostHog 就好。")
        } else {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// The project's dashboards, pinned ones first, after "不照" to stop following one.
private struct DashboardList: View {
    var dashboards: [DashboardSummary]
    var current: Int?
    /// The chosen dashboard; nil for none.
    var choose: (DashboardSummary?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        PageTitle(title: String(localized: "选一个看板"), subtitle: String(localized: "选平时最常看的那个，Snuffle 会读里面数人的图。"))
                        RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    }
                    CardGroup {
                        if current != nil {
                            row(String(localized: "不照"), pinned: false, chosen: false) { choose(nil) }
                            RowDivider()
                        }
                        ForEach(Array(dashboards.enumerated()), id: \.element.id) { index, dashboard in
                            if index > 0 { RowDivider() }
                            row(dashboard.name, pinned: dashboard.pinned, chosen: dashboard.id == current) { choose(dashboard) }
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .sheetPage()
        }
    }

    private func row(_ name: String, pinned: Bool, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                if pinned { Image(systemName: "pin.fill").font(.metaIcon).foregroundStyle(Palette.ink2) }
                Text(verbatim: name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer()
                if chosen { Image(systemName: "checkmark").font(.rowIcon) }
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "加一个条件": a HogQL condition, checked against the last day's events before it is used.
struct ConditionSheet: View {
    var project: Project
    var subtitle = String(localized: "写一条 HogQL 条件，只有符合的事件才算。")
    var add: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var result: (kept: Int, total: Int)?
    @State private var error: String?
    @State private var checking = false

    private var condition: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        PageTitle(title: String(localized: "加一个条件"), subtitle: subtitle)
                        RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    }
                    TextField(text: $text, prompt: Text(verbatim: "properties.app_environment = 'release'"), axis: .vertical) {
                        Text("条件")
                    }
                    .font(.system(size: 15, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(2...5)
                    .padding(14)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityIdentifier("conditionField")
                    .onChange(of: text) { result = nil; error = nil }
                    if let result {
                        Text("最近一天 \(Format.number(result.total)) 个事件里，符合的有 \(Format.number(result.kept)) 个。")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(result.kept > 0 ? Palette.ink : Palette.bad)
                    }
                    ErrorText(text: error)
                    HStack(spacing: 10) {
                        Button {
                            Task { await check() }
                        } label: {
                            HStack(spacing: 6) {
                                if checking { ProgressView().controlSize(.small) }
                                Text("试一下")
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle(filled: false))
                        .disabled(condition.isEmpty || checking)
                        Button("加上") {
                            add(condition)
                            dismiss()
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(result == nil)
                    }
                    Text("写法和 PostHog 的 SQL 一样，比如 properties.app_platform IN ('ios', 'android')。先试一下，确认能算出数再加上。")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .sheetPage()
        }
    }

    private func check() async {
        checking = true
        defer { checking = false }
        do {
            result = try await model.provider.check(condition: condition, for: project)
            error = nil
            model.feedback.success()
        } catch {
            result = nil
            model.feedback.error()
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// "系统按哪个属性认": PostHog's own, or an event property the project sends.
private struct PlatformPropertySheet: View {
    var current: String?
    var choose: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        PageTitle(title: String(localized: "平台按什么分"), subtitle: String(localized: "平台占比和各平台的图按这里分。"))
                        RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    }
                    CardGroup {
                        Button {
                            choose(nil)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("PostHog 自带").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                                    Text("按 SDK 分出 iOS、Android、网页").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                                }
                                Spacer()
                                if current == nil { Image(systemName: "checkmark").font(.rowIcon) }
                            }
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    SectionLabel(String(localized: "或者按一个事件属性"))
                    TextField(text: $text, prompt: Text(verbatim: "app_platform")) { Text("属性名") }
                        .font(.system(size: 15, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(14)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Button("用这个属性") {
                        choose(text.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(16)
            }
            .sheetPage()
            .onAppear { text = current ?? "" }
        }
    }
}

/// "累计从": all history, or a first day.
private struct SinceRow: View {
    var project: Project
    var set: (Date?) -> Void
    @State private var day = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { project.metrics.since != nil }, set: { on in set(on ? Calendar.current.startOfDay(for: day) : nil) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("累计从某天算起").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(project.metrics.since == nil ? String(localized: "关着时算全部历史") : String(localized: "之前的人不算进累计，也不算新增"))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                }
            }
            .toggleStyle(InkToggleStyle())
            .padding(.vertical, 8)
            if let since = project.metrics.since {
                DatePicker(String(localized: "起始日"), selection: Binding(get: { since }, set: { set(startOfDay($0)) }), in: ...Date(), displayedComponents: .date)
                    .environment(\.timeZone, project.zone)
                    .padding(.bottom, 8)
            }
        }
        .onAppear { day = project.metrics.since ?? Date() }
    }

    private func startOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = project.zone
        return calendar.startOfDay(for: date)
    }
}
