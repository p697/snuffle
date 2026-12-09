import Foundation

// How Snuffle counts a project (`MetricSettings`), read and changed from 问问: what "7 日活跃" means, which day "today"
// is, who is left out. The counting is the phone's own, so changing it is a change the person sees and takes back like
// a PostHog one; the app keeps it (`AppModel.saveEdits`) and reads the project again.

struct CountingTool: SourceTool {
    static let toolName = "counting"

    struct Arguments: Equatable, Sendable {}

    let name = CountingTool.toolName
    let summary = "How Snuffle counts the project in full: who counts as a user (unit, surfaces and their roles, conditions), what counts as using it (activity event), new users, revenue, the day counts start, its time zone, each card number's definition and the HogQL it runs; and the PostHog project's own settings (time zone, week start, test-account filters). Read it to explain a number or before counting_update or project_settings_update."
    let parameters: [ToolParameter] = []
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(
        arguments: "`project`",
        result: "The counting (`unit`, `activityEvent`, `newUsers`, `revenue`, `conditions`, `since`, `platformProperty`, `surfaces` with roles, the dashboard it follows), `definitions` of the card's numbers, the HogQL of today's and the last days' people and of new users, and with PostHog its project settings (`timezone`, `weekStart`, `testAccountFilters`, `filterTestAccountsByDefault`)."
    )

    func offered(to project: Project) -> Bool { true }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments { Arguments() }
    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "看口径", bundle: .module) }
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID? { nil }

    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        var json = Self.counting(project, now: provider.now())
        if let link = project.posthog, let settings = try? await provider.withPostHog(link.connectionId, { try await $0.get("api/projects/\(link.projectId)/") }) {
            json.append(.init(key: "posthogProject", value: .obj([
                "timezone": settings["timezone"]?.string.map(AskJSON.string),
                "weekStart": .string(settings["week_start_day"]?.int == 1 ? "monday" : "sunday"),
                "testAccountFilters": AskJSON(settings["test_account_filters"] ?? []),
                "filterTestAccountsByDefault": .bool(settings["test_account_filters_default_checked"] == .bool(true)),
                "baseCurrency": settings["base_currency"]?.string.map(AskJSON.string)
            ])))
        }
        return AskOutcome(json: .object(json))
    }

    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        AskOutcome(json: .object(Self.counting(project, now: world.now)))
    }

    static func counting(_ project: Project, now: Date) -> [AskJSON.Field] {
        let settings = project.metrics
        let zone = project.posthog?.timeZone
        let clock = ProjectClock(now: now, timeZoneIdentifier: zone)
        let scope = PeopleScope(settings.inEffect)
        let newUsers: String = switch settings.newUsers {
        case .event(let event): "people who sent \(event) that day"
        case .firstSeen: "people whose first counted event was that day (looked back \(PostHogQueries.firstSeenLookbackDays) days)"
        }
        let revenue: String = switch settings.revenue {
        case .posthogEvent(let event, let property): "sum of \(property) on \(event)"
        case .stripe: "Stripe payments less refunds, by UTC day"
        case .revenueCat: "RevenueCat's revenue, by UTC day"
        case .none: "none"
        }
        let surfaces: AskJSON? = settings.surfaces.map { list in
            .array(list.map { .obj(["id": .string($0.id), "name": .string($0.title), "role": .string($0.role.rawValue)]) })
        }
        let counting: AskJSON = .obj([
            "unit": .string(settings.unit == .install ? "install (distinct_id)" : "person (person_id)"),
            "activityEvent": .string(settings.activityEvent ?? "any event"),
            "newUsers": .string(newUsers), "revenue": .string(revenue),
            "conditions": .array(settings.conditions.map(AskJSON.string)),
            "since": settings.since.map { .string(AskContext.stamp($0)) },
            "platformProperty": settings.platformProperty.map(AskJSON.string),
            "surfaces": surfaces,
            "followsDashboard": settings.dashboard.map { .obj(["id": .int($0.id), "name": .string($0.name)]) }
        ])
        let days = "whole days from midnight in \(zone ?? "the phone's zone")"
        var fields: [AskJSON.Field] = [
            .init(key: "timeZone", value: .string(zone ?? TimeZone.current.identifier)),
            .init(key: "counting", value: counting),
            .init(key: "definitions", value: .obj([
                "active_today": .string("distinct \(scope.unit) with an activity event since midnight today; compared with yesterday by the same time"),
                "active_week": .string("distinct \(scope.unit) with an activity event in the last 7 days counting today (\(days)); compared with the 7 before"),
                "active_month": .string("distinct \(scope.unit) with an activity event in the last 30 days counting today"),
                "new_users": .string(newUsers + "; today since midnight"),
                "new_week": .string("new users over the last 7 days counting today"),
                "total_users": .string("distinct \(scope.unit) ever counted\(settings.since.map { " since \(AskContext.stamp($0))" } ?? "")"),
                "users": .string("only events of the surfaces with role user, and meeting every condition, count; \"alone\" surfaces show their own row, \"hidden\" ones nothing")
            ]))
        ]
        if project.posthog != nil {
            fields.append(.init(key: "queries", value: .obj([
                "peopleToday": .string(PostHogQueries.peopleToday(scope, clock: clock)),
                "peopleDays": .string(PostHogQueries.peopleDays(scope, clock: clock)),
                "firstSeen": .string(PostHogQueries.firstSeen(scope, clock: clock))
            ])))
        }
        return fields
    }
}

struct CountingUpdateTool: ChangeTool {
    static let toolName = "counting_update"

    struct Arguments: Sendable {
        var activityEvent: String??
        var newUsers: String?
        var unit: PeopleUnit?
        var conditions: [String]?
        var since: String?
        var platformProperty: String??
        var roles: [String: SurfaceRole]
    }

    let name = CountingUpdateTool.toolName
    let summary = "Changes how Snuffle counts the project, after the person says yes; only what is given: activity_event (\"any\" for any event), new_users (\"first_seen\" or an event), unit, conditions (the whole new list of HogQL conditions on events, e.g. properties.$device_type != 'Simulator'), since (YYYY-MM-DD or \"all\"), platform_property (\"none\" to split by surface), surfaces (a surface's role: user, alone, hidden). Each new condition is checked against yesterday's events first. The card and Ask's tools count the new way after."
    let parameters = [
        ToolParameter("activity_event", ToolParameter.string("The event that means someone used the product, or \"any\".")),
        ToolParameter("new_users", ToolParameter.string("\"first_seen\", or the event a new user sends (a sign-up).")),
        ToolParameter("unit", ToolParameter.string(nil, values: PeopleUnit.allCases.map(\.rawValue))),
        ToolParameter("conditions", ["type": "array", "items": ["type": "string"], "description": "The whole new list; [] clears it."]),
        ToolParameter("since", ToolParameter.string("The first day totals count from, YYYY-MM-DD, or \"all\".")),
        ToolParameter("platform_property", ToolParameter.string("The event property naming the platform, or \"none\".")),
        ToolParameter("surfaces", [
            "type": "array",
            "items": ["type": "object", "properties": ["id": ["type": "string"], "role": ["type": "string", "enum": ["user", "alone", "hidden"]]], "required": ["id", "role"], "additionalProperties": false],
            "description": "Surfaces (by id, from counting) whose role changes."
        ])
    ]
    let doc = ToolDoc(
        arguments: "`project`, `activity_event`, `new_users`, `unit` (`person`, `install`), `conditions`, `since`, `platform_property`, `surfaces` (`{id, role}`), `change`",
        result: "The counting as it now is, once the person said yes; the app reads the project's numbers again."
    )

    func offered(to project: Project) -> Bool { project.posthog != nil }

    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments {
        var arguments = Arguments(roles: [:])
        if let event = try read.text("activity_event") { arguments.activityEvent = .some(event.lowercased() == "any" ? nil : event) }
        arguments.newUsers = try read.text("new_users")
        if read.has("unit") { arguments.unit = try read.choice("unit", PeopleUnit.self, default: nil) }
        if read.has("conditions") {
            let conditions = try read.texts("conditions")
            arguments.conditions = conditions
        }
        if let since = try read.text("since") {
            guard since.lowercased() == "all" || AskDay(since) != nil else { throw ToolInvalid(detail: "\"since\" must be YYYY-MM-DD or \"all\".") }
            arguments.since = since.lowercased()
        }
        if let property = try read.text("platform_property") { arguments.platformProperty = .some(property.lowercased() == "none" ? nil : property) }
        for item in read.values["surfaces"]?.items ?? [] {
            guard let id = item["id"]?.string, let role = item["role"]?.string.flatMap(SurfaceRole.init(rawValue:)) else {
                throw ToolInvalid(detail: "\"surfaces\" items are {id, role} with role user, alone or hidden.")
            }
            arguments.roles[id] = role
        }
        return arguments
    }

    func title(_ arguments: Arguments, project: Project?) -> String { String(localized: "改口径", bundle: .module) }

    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep {
        let before = project.metrics
        if let unknown = arguments.roles.keys.first(where: { id in !(before.surfaces ?? []).contains { $0.id == id } }) {
            throw ToolInvalid(detail: "No surface \"\(unknown)\"; read counting for the ids.")
        }
        let zone = project.posthog.flatMap { TimeZone(identifier: $0.timeZone) } ?? .gmt
        // New conditions are checked on yesterday's events: one that keeps nothing, or does not parse, is no change.
        var checks: [String: (kept: Int, total: Int)] = [:]
        for condition in (arguments.conditions ?? []) where !before.conditions.contains(condition) {
            do {
                checks[condition] = try await provider.check(condition: condition, for: project)
            } catch let refusal as PostHogRefusal {
                throw ToolInvalid(detail: "PostHog cannot read the condition \(condition): \(refusal.detail)")
            } catch {
                return .outcome(AskRun.failed(.posthog, error, query: condition))
            }
            if checks[condition]?.kept == 0 { throw ToolInvalid(detail: "The condition \(condition) keeps none of yesterday's events; check the property and value with event_properties.") }
        }
        let after = before.edited { settings in
            if let event = arguments.activityEvent { settings.activityEvent = event }
            if let newUsers = arguments.newUsers { settings.newUsers = newUsers.lowercased() == "first_seen" ? .firstSeen : .event(newUsers) }
            if let unit = arguments.unit { settings.unit = unit }
            if let conditions = arguments.conditions { settings.conditions = conditions }
            if let since = arguments.since { settings.since = since == "all" ? nil : DashboardReading.Counting.dayStart(since, in: zone) }
            if let property = arguments.platformProperty { settings.platformProperty = property }
            if !arguments.roles.isEmpty {
                settings.surfaces = settings.surfaces?.map { surface in
                    var surface = surface
                    if let role = arguments.roles[surface.id] { surface.role = role }
                    return surface
                }
            }
        }
        let lines = before.lines(to: after, zone: zone, kept: checks)
        guard !lines.isEmpty else { return .outcome(AskOutcome(json: .obj(["note": "Nothing to change: the project already counts this way."]))) }
        var change = AskChange(id: call.id, projectId: project.id, verb: .update, object: .counting, name: project.name, summary: call.changeSummary, lines: lines, confirm: true)
        var changed = project
        changed.metrics = after
        change.numbers = await Self.numbers(before: project, after: changed, provider: provider)
        let moved: AskJSON? = change.numbers.map { lines in
            .array(lines.map { .obj(["number": .string($0.label), "before": $0.before.map(AskJSON.string), "after": $0.after.map(AskJSON.string)]) })
        }
        let result = AskJSON.obj([
            "saved": .bool(true), "counting": .object(CountingTool.counting(changed, now: provider.now()).filter { $0.key == "counting" }),
            "numbers": moved
        ])
        return .change(change, .counting(after, previous: before, result: result))
    }
}

extension CountingUpdateTool {
    /// The numbers a counting change moves, read both ways at once: the board's four, now and after. Nil when they
    /// cannot be read; the change is shown without them.
    static let moved: [Metric] = MetricsInUse.board

    static func numbers(before: Project, after: Project, provider: LiveProvider) async -> [AskChange.Line]? {
        let metrics = Set(moved.filter { $0.isAvailable(in: before) })
        async let was = try? provider.measure(before, metrics: metrics, previous: nil)
        async let will = try? provider.measure(after, metrics: metrics, previous: nil)
        guard let was = await was, let will = await will else { return nil }
        let lines = moved.compactMap { metric -> AskChange.Line? in
            guard let now = was[metric], let next = will[metric] else { return nil }
            return AskChange.Line(metric.title, before: Format.number(Int(now.rounded())), after: Format.number(Int(next.rounded())))
        }
        return lines.isEmpty ? nil : lines
    }
}

extension MetricSettings {
    /// These settings with what changed from `before` to `after` made on them, and nothing else: a change 问问 read
    /// earlier lands on the counting as it is now (the person may have edited it, a refresh found a surface), and
    /// taking it back (`after` to `before`) leaves what came after it alone.
    public func carrying(from before: MetricSettings, to after: MetricSettings) -> MetricSettings {
        edited { next in
            if before.activityEvent != after.activityEvent { next.activityEvent = after.activityEvent }
            if before.newUsers != after.newUsers { next.newUsers = after.newUsers }
            if before.unit != after.unit { next.unit = after.unit }
            if before.since != after.since { next.since = after.since }
            if before.platformProperty != after.platformProperty { next.platformProperty = after.platformProperty }
            next.conditions = next.conditions.filter { !before.conditions.contains($0) || after.conditions.contains($0) }
                + after.conditions.filter { !before.conditions.contains($0) && !next.conditions.contains($0) }
            next.surfaces = next.surfaces?.map { surface in
                var surface = surface
                let was = before.surfaces?.first { $0.id == surface.id }?.role
                if let now = after.surfaces?.first(where: { $0.id == surface.id })?.role, was != now { surface.role = now }
                return surface
            }
            if before.dashboard != after.dashboard { next.dashboard = after.dashboard }
        }
    }
}

extension MetricSettings {
    /// What changes from this counting to `after`, a line a field, as the person reads it: on a counting change and in
    /// the change log. `kept` says what share of yesterday's events a new condition keeps.
    public func lines(to after: MetricSettings, zone: TimeZone, kept checks: [String: (kept: Int, total: Int)] = [:]) -> [AskChange.Line] {
        let before = self
        var lines: [AskChange.Line] = []
        let any = String(localized: "任何事件", bundle: .module)
        if before.activityEvent != after.activityEvent {
            lines.append(.init(String(localized: "算活跃的事件", bundle: .module), before: before.activityEvent ?? any, after: after.activityEvent ?? any))
        }
        if before.newUsers != after.newUsers {
            let name = { (n: MetricSettings.NewUsers) -> String in
                if case .event(let event) = n { return event }
                return String(localized: "第一次出现", bundle: .module)
            }
            lines.append(.init(String(localized: "新增用户", bundle: .module), before: name(before.newUsers), after: name(after.newUsers)))
        }
        if before.unit != after.unit {
            let name = { (u: PeopleUnit) in u == .install ? String(localized: "按设备", bundle: .module) : String(localized: "按人", bundle: .module) }
            lines.append(.init(String(localized: "怎么数人", bundle: .module), before: name(before.unit), after: name(after.unit)))
        }
        for condition in before.conditions where !after.conditions.contains(condition) {
            lines.append(.init(String(localized: "去掉条件", bundle: .module), before: condition))
        }
        for condition in after.conditions where !before.conditions.contains(condition) {
            let kept = checks[condition].map { $0.total > 0 ? String(localized: "，留下昨天 \(Format.percent(Double($0.kept) / Double($0.total))) 的事件", bundle: .module) : "" } ?? ""
            lines.append(.init(String(localized: "加条件", bundle: .module), after: condition + kept))
        }
        if before.since != after.since {
            let day = { (d: Date?) -> String in d.map { Format.day($0, in: zone) } ?? String(localized: "全部历史", bundle: .module) }
            lines.append(.init(String(localized: "从哪天算起", bundle: .module), before: day(before.since), after: day(after.since)))
        }
        if before.platformProperty != after.platformProperty {
            let bySurface = String(localized: "按来源", bundle: .module)
            lines.append(.init(String(localized: "平台按", bundle: .module), before: before.platformProperty ?? bySurface, after: after.platformProperty ?? bySurface))
        }
        let roleName = { (role: SurfaceRole) -> String in
            switch role {
            case .user: String(localized: "算用户", bundle: .module)
            case .alone: String(localized: "单独看", bundle: .module)
            case .hidden: String(localized: "不看", bundle: .module)
            }
        }
        for surface in before.surfaces ?? [] {
            guard let next = after.surfaces?.first(where: { $0.id == surface.id }), next.role != surface.role else { continue }
            lines.append(.init(surface.title, before: roleName(surface.role), after: roleName(next.role)))
        }
        return lines
    }
}
