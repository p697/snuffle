import Foundation

/// Something 问问 changed, or asks to change, outside the conversation: a chart, dashboard, annotation or setting in
/// the person's PostHog, how Snuffle counts a project, or how the app is arranged (`AppActions`). Each comes from one
/// tool call (`ChangeTool`, `app_change`) and is shown in the conversation as it happens: what changes, then the
/// person's go-ahead when it touches something that already exists, then what was done with a way to take it back.
public struct AskChange: Codable, Hashable, Sendable, Identifiable {
    public enum Verb: String, Codable, Sendable {
        case create, update, delete
    }

    /// What it changes: something in PostHog, how Snuffle counts, or a part of the app (`AppPart`).
    public enum Object: String, Codable, Sendable {
        case chart, dashboard, annotation, projectSettings, counting
        case appearance, home, card, project

        /// The part of the app an app change is to.
        public var appPart: AppPart? { AppPart(rawValue: rawValue) }
    }

    public enum Status: String, Codable, Sendable {
        /// Waits for the person's go-ahead.
        case pending
        /// Being made.
        case applying
        case applied
        /// The person said no, or did not answer in time.
        case declined
        case failed
        /// Taken back.
        case undone
    }

    /// One thing it changes: a field from what it was to what it becomes; nil on a side when there is none.
    public struct Line: Codable, Hashable, Sendable {
        public var label: String
        public var before: String?
        public var after: String?

        public init(_ label: String, before: String? = nil, after: String? = nil) {
            self.label = label
            self.before = before
            self.after = after
        }
    }

    /// The tool call's id.
    public var id: String
    /// The project it is to; nil for the app's appearance and 总览.
    public var projectId: UUID?
    public var verb: Verb
    public var object: Object
    /// What it changes, by its name ("日活"), or the project's for its settings and counting.
    public var name: String
    /// What the change does, in a line in the person's language, as the model put it.
    public var summary: String
    public var lines: [Line]
    /// A counting change: the project's main numbers now and as they would be counted after it, so the person sees
    /// what saying yes does to them.
    public var numbers: [Line]?
    /// Asks the person first: it changes or removes something that already exists.
    public var confirm: Bool
    public var status: Status
    /// Its page in PostHog, once made.
    public var url: URL?
    /// Its id in PostHog, once made: the chart's or dashboard's.
    public var objectId: Int?
    /// What takes it back, once made.
    public var undo: AskUndo?
    /// Why it failed, as the source said.
    public var error: String?
    /// It failed because the connection may not change anything (signed in before Snuffle asked to): signing in
    /// again grants it.
    public var needsSignIn: Bool?

    public init(id: String, projectId: UUID?, verb: Verb, object: Object, name: String, summary: String, lines: [Line] = [], confirm: Bool) {
        self.id = id
        self.projectId = projectId
        self.verb = verb
        self.object = object
        self.name = name
        self.summary = summary
        self.lines = lines
        self.confirm = confirm
        status = confirm ? .pending : .applying
    }

    /// The dashboard it made or changed, to open.
    public var dashboardRef: DashboardRef? {
        guard object == .dashboard, let objectId else { return nil }
        return DashboardRef(id: objectId, name: name)
    }
}

/// How a change is taken back: the PostHog requests that put things as they were, the counting before and after it
/// (what changed between them is changed back, `MetricSettings.carrying`), or the app's fields as they were
/// (`AppActions.undo`).
public enum AskUndo: Codable, Hashable, Sendable {
    case posthog(connectionId: UUID, requests: [PostHogRequest])
    case counting(before: MetricSettings, after: MetricSettings)
    case app(AppEdit)
}

/// A change checked and ready to make: what the person is shown, and how it is made.
public struct PreparedChange: Sendable {
    public var change: AskChange
    /// The step's title, as the timeline shows it.
    public var title: String
    var effect: Effect

    enum Effect: Sendable {
        /// Requests to PostHog, made in order by `perform`, which says what came of them.
        case posthog(connectionId: UUID, perform: @Sendable (PostHogClient) async throws -> Done)
        /// The project's counting becomes this; the app keeps it (`AppModel.saveEdits`).
        case counting(MetricSettings, previous: MetricSettings, result: AskJSON)
    }

    /// What a PostHog change did: what the model reads, what takes it back, and its page.
    struct Done: Sendable {
        var json: AskJSON
        var undo: [PostHogRequest]
        var url: URL?
        /// The object's name once made, when the change gave it one.
        var name: String?
        var id: Int?

        init(json: AskJSON, undo: [PostHogRequest], url: URL?, name: String? = nil, id: Int? = nil) {
            self.json = json
            self.undo = undo
            self.url = url
            self.name = name
            self.id = id
        }
    }

    /// The project's counting before and after, for the app to carry onto it as it is (`MetricSettings.carrying`);
    /// nil for a PostHog change.
    public var counting: (before: MetricSettings, after: MetricSettings)? {
        if case .counting(let after, let before, _) = effect { return (before, after) }
        return nil
    }
}

/// What preparing a change came to: the change to show and make, or why it cannot be made.
public enum ChangeStep: Sendable {
    case ready(PreparedChange)
    case refused(AskToolResult)
}

/// A tool that changes something outside the conversation (`ToolSpec.Access.changes`). It checks its arguments and
/// reads what it would change (`prepare`) before anything is changed, so the person sees the change first; the app
/// asks for their go-ahead when `AskChange.confirm`, then makes it (`LiveProvider.perform`). Never offered to a
/// scheduled task's own question: only the person's words change anything.
protocol ChangeTool: Sendable {
    associatedtype Arguments: Sendable
    var name: String { get }
    var summary: String { get }
    /// Its parameters after `project`.
    var parameters: [ToolParameter] { get }
    var doc: ToolDoc { get }
    func offered(to project: Project) -> Bool
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments
    /// The step as it runs: "改图表".
    func title(_ arguments: Arguments, project: Project?) -> String
    func prepare(_ arguments: Arguments, call: AskToolCall, project: Project, provider: LiveProvider) async throws(ToolInvalid) -> ChangePrep
}

/// What `ChangeTool.prepare` found: the change, or an outcome the model reads instead (not connected, not found).
enum ChangePrep: Sendable {
    case change(AskChange, PreparedChange.Effect)
    case outcome(AskOutcome)
}

/// A change tool's own parts, its arguments' type erased.
struct ChangeRunner: Sendable {
    var offered: @Sendable (Project) -> Bool
    var check: @Sendable (AskToolCall) throws(ToolInvalid) -> CheckedChange
}

struct CheckedChange: Sendable {
    var project: String?
    var title: @Sendable (Project?) -> String
    var prepare: @Sendable (Project, LiveProvider) async throws(ToolInvalid) -> ChangePrep
}

extension ToolSpec {
    /// A tool that changes something: `project` first, then the tool's own arguments, and `summary`, the line the
    /// person reads about what it does.
    init<Tool: ChangeTool>(change tool: Tool) {
        self.init(
            name: tool.name,
            summary: tool.summary,
            parameters: [ToolParameter.project] + tool.parameters + [ToolParameter.change],
            access: .changes,
            shapes: [],
            doc: tool.doc,
            runner: .change(ChangeRunner(offered: tool.offered(to:)) { call throws(ToolInvalid) in
                let read = ToolArguments(call.arguments)
                let project = try read.text(ToolParameter.project.name)
                let arguments = try tool.arguments(read)
                return CheckedChange(
                    project: project,
                    title: { tool.title(arguments, project: $0) },
                    prepare: { project, provider throws(ToolInvalid) in
                        try await tool.prepare(arguments, call: call, project: project, provider: provider)
                    }
                )
            })
        )
    }
}

extension ToolParameter {
    /// Every change tool's last: what it does, as the person reads it on the change.
    static let change = ToolParameter(
        "change",
        string("What this does, in a short line in the person's language, e.g. \"Filter simulators out of the DAU chart\", written in the language the person asks in."),
        optional: false
    )
}

extension AskToolCall {
    /// The change's line for the person (`ToolParameter.change`), cut to a line.
    public var changeSummary: String {
        String((arguments["change"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }
}

// MARK: Running

extension LiveProvider {
    /// Checks a change tool's call and reads what it would change: the change to show the person, or the result the
    /// model reads when it cannot be made.
    public func prepare(_ call: AskToolCall, projects: [Project]) async -> ChangeStep {
        let title = call.title(in: projects)
        guard let spec = AskTools[call.name], case .change(let runner) = spec.runner else {
            return .refused(AskToolResult(callId: call.id, output: AskRun.invalid("Unknown tool \"\(call.name)\".").text, title: title))
        }
        let checked: CheckedChange
        do {
            checked = try runner.check(call)
        } catch {
            return .refused(AskToolResult(callId: call.id, output: AskRun.invalid(error.detail).text, title: title))
        }
        guard let project = AskRun.project(checked.project, in: projects) else {
            let ids: AskJSON = .array(projects.map { .string(AskRun.id(of: $0)) })
            return .refused(AskToolResult(callId: call.id, output: AskRun.invalid("Say which project.", projects: ids).text, title: title))
        }
        let prep: ChangePrep
        do {
            prep = try await checked.prepare(project, self)
        } catch {
            return .refused(AskToolResult(callId: call.id, output: AskRun.invalid(error.detail).text, title: checked.title(project), projectId: project.id))
        }
        switch prep {
        case .outcome(let outcome):
            return .refused(AskToolResult(
                callId: call.id, output: outcome.json.text, title: checked.title(project), detail: outcome.detail,
                source: outcome.source, projectId: project.id, query: outcome.query, failure: outcome.failure
            ))
        case .change(let change, let effect):
            return .ready(PreparedChange(change: change, title: checked.title(project), effect: effect))
        }
    }

    /// Makes a prepared change in PostHog: the result for the model, and the change as it stands now (made, with what
    /// takes it back, or failed). A counting change is the app's to keep: it comes back made, its undo the counting
    /// before.
    public func perform(_ prepared: PreparedChange) async -> (result: AskToolResult, change: AskChange) {
        var change = prepared.change
        let result = { (json: AskJSON, detail: String?, failure: SourceFailure?) in
            AskToolResult(callId: change.id, output: json.fitted(), title: prepared.title, detail: detail, source: .posthog, projectId: change.projectId, failure: failure)
        }
        switch prepared.effect {
        case .counting(let after, let previous, let json):
            change.status = .applied
            change.undo = .counting(before: previous, after: after)
            return (AskToolResult(callId: change.id, output: json.text, title: prepared.title, projectId: change.projectId), change)
        case .posthog(let connectionId, let perform):
            do {
                let done = try await withPostHog(connectionId) { try await perform($0) }
                change.status = .applied
                change.url = done.url
                change.objectId = done.id ?? change.objectId
                if let name = done.name { change.name = name }
                if !done.undo.isEmpty { change.undo = .posthog(connectionId: connectionId, requests: done.undo) }
                return (result(done.json, nil, nil), change)
            } catch let refusal as PostHogRefusal where refusal.status == 403 {
                change.status = .failed
                change.needsSignIn = true
                change.error = String(localized: "这个 PostHog 连接还不能改东西。重新登录一次，允许 Snuffle 修改。", bundle: .module)
                let json = AskJSON.obj([
                    "error": "refused", "status": .int(refusal.status), "detail": .string(refusal.detail),
                    "next": "The connection may not change PostHog yet; the change shows a sign-in button. Tell the person to sign in to PostHog again, then ask again."
                ])
                return (result(json, String(localized: "PostHog 没给改动权限", bundle: .module), nil), change)
            } catch let refusal as PostHogRefusal {
                change.status = .failed
                change.error = refusal.detail
                return (result(refusal.json, String(localized: "PostHog 没接受", bundle: .module), nil), change)
            } catch {
                let failure = LiveProvider.failure(.posthog, error)
                change.status = .failed
                change.error = failure.message
                let outcome = AskRun.failed(.posthog, error)
                return (result(outcome.json, outcome.detail, failure), change)
            }
        }
    }

    /// Takes a PostHog change back: its undo requests, in order.
    public func undo(_ undo: AskUndo) async throws {
        guard case .posthog(let connectionId, let requests) = undo else { return }
        try await withPostHog(connectionId) { client in
            for request in requests { _ = try await client.send(request) }
        }
    }
}

extension AskToolResult {
    /// The model's answer when the person said no to a change, or let it wait too long.
    public static func declined(_ change: AskChange, title: String, timedOut: Bool) -> AskToolResult {
        let detail = timedOut ? "The person did not answer in time; nothing was changed." : "The person declined; nothing was changed."
        return AskToolResult(callId: change.id, output: AskJSON.obj(["declined": true, "detail": .string(detail)]).text, title: title, projectId: change.projectId)
    }
}
