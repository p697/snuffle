import CryptoKit
import Foundation

/// 问问's three tools for the app itself: read how it is arranged (`app_read`), change that at once, kept in 改动记录
/// (`app_change`), and put a button in the conversation for what only the person can do, waiting for them
/// (`app_offer`). The app runs them (`AskStore`); reading and changing go through the table (`AppActions`), so the
/// same call does the same thing on any phone and in tests.
public enum AppTools {
    public static let read = "app_read"
    public static let change = "app_change"
    public static let offer = "app_offer"

    public static func handles(_ name: String) -> Bool { [read, change, offer].contains(name) }

    /// A service as the context names it (`notConnected`) or as the tools do (`app_store`).
    public static func connector(_ id: String) -> ConnectorID? {
        let id = id.trimmingCharacters(in: .whitespaces).lowercased()
        return Connectors.all.first { $0.id.rawValue.lowercased() == id || $0.wireName == id }?.id
    }

    private static func fieldList(_ part: AppPart) -> String {
        AppActions.fields(of: part).map { "\($0.key) (\($0.help))" }.joined(separator: "; ")
    }

    static let tools: [ToolSpec] = [
        ToolSpec(
            name: read,
            summary: "Cards and project settings in this question's scope. All-project conversations also have appearance and home. Read before changing a list, not before a plain switch, theme or colour.",
            parameters: [
                ToolParameter("part", ToolParameter.string("One part; leave out for all.", values: AppPart.changeable.map(\.rawValue))),
                ToolParameter("project", ToolParameter.string("A project id, for its card and details only."))
            ],
            access: .reads,
            shapes: [],
            doc: ToolDoc(arguments: "`part` (`appearance`, `home`, `card`, `project`), `project`", result: "The app as arranged: appearance, 总览's order and 待你处理's cells, each project's card (with the numbers it can show) and details."), // l10n-ignore
            runner: .phone(title: title)
        ),
        ToolSpec(
            name: change,
            summary: """
            Changes how the app is arranged, on the phone, at once and with no card to confirm, so never ask first; to put it back, change it again. Only what they asked, or for a vague wish ("cleaner", "the numbers I care about") your best concrete pick. set holds only the fields to change.
            Only in an all-project conversation: appearance and home. Never replace a list missing from app_read.
            appearance: \(fieldList(.appearance)).
            home: \(fieldList(.home)).
            card (with project): \(fieldList(.card)).
            project (with project): \(fieldList(.project)).
            How a project counts its people is counting_update, never this.
            """,
            parameters: [
                ToolParameter("part", ToolParameter.string(nil, values: AppPart.changeable.map(\.rawValue)), optional: false),
                ToolParameter("project", ToolParameter.string("Project id, for card and project.")),
                ToolParameter("set", ToolParameter.string("JSON text: an object of the fields to change and their new values."), optional: false),
                ToolParameter.change
            ],
            access: .writes,
            shapes: [],
            doc: ToolDoc(
                arguments: "`part` (`appearance`, `home`, `card`, `project`), `project`, `set` (JSON text), `change`",
                result: "Changes the fields given at once, all or none, and returns the part as it now is; the change shows at once and is kept in 改动记录, where it can be taken back." // l10n-ignore
            ),
            runner: .phone(title: title)
        ),
        ToolSpec(
            name: offer,
            summary: """
            Puts a button under your answer (there is none unless you call this) for what only the person can do: connect a service to a project (connect, with service and project), sign in to one again (sign_in), start a new project (new_project), get Pro (pro), or open a screen to do it themselves (open with screen: project_settings, card_editor, counting_editor, settings, connections; for deleting, keys and anything you cannot change). Never for what app_change can do.
            wait true when doing it is what they asked ("connect Linear", "upgrade"): the question waits while they do it, and when it comes back done you go on at once with what it lists (a new service's tools) and tell them what you see. wait false when it only fills a gap in what they asked: the button goes under the answer and you answer now with what you can read; if they do it from the button, they are asked again. Offer to connect a service only when their data shows they use it.
            """,
            parameters: [
                ToolParameter("do", ToolParameter.string(nil, values: AppOffer.Kind.allCases.map(\.rawValue)), optional: false),
                ToolParameter("service", ToolParameter.string("For connect and sign_in: the service as notConnected names it.")),
                ToolParameter("project", ToolParameter.string("Project id, for connect, sign_in and a project's screen.")),
                ToolParameter("screen", ToolParameter.string("For open.", values: AppOffer.Screen.allCases.map(\.rawValue))),
                ToolParameter("wait", ["type": "boolean", "description": "For connect, sign_in, new_project and pro: true when doing it is what they asked."]),
                ToolParameter("why", ToolParameter.string("One short line on the button's card, in their language: what it gets them."), optional: false)
            ],
            access: .writes,
            shapes: [],
            doc: ToolDoc(
                arguments: "`do` (`connect`, `sign_in`, `new_project`, `pro`, `open`), `service`, `project`, `screen`, `wait`, `why`",
                result: "Shows the button. With `wait`, waits for the person (a minute to open it, then up to 8 minutes): `{\"done\": true}` with what is new (the project, its services, the tools now offered), or `{\"done\": false}` when they closed it or let it wait. Otherwise returns at once; done later from the button, the app asks again."
            ),
            runner: .phone(title: title)
        )
    ]

    /// A step's title while it runs; its result gives the exact one.
    static let title: @Sendable (String) -> String = { name in
        switch name {
        case read: String(localized: "看看 App 怎么摆的", bundle: .module)
        case change: String(localized: "改 App", bundle: .module)
        default: String(localized: "等你操作", bundle: .module)
        }
    }
}

// MARK: Reading and changing

/// What an app tool did: the result for the model and the step, and the change it made.
public struct AppRun: Sendable {
    public var result: AskToolResult
    public var edit: AppEdit?
}

extension AppActions {
    /// Runs `app_read` or `app_change` against `state`, which a change leaves changed. A scheduled task's own question
    /// changes nothing.
    public static func run(_ call: AskToolCall, state: inout AppState, fromTask: Bool) -> AppRun {
        func done(_ json: AskJSON, title: String, detail: String? = nil, projectId: UUID? = nil, edit: AppEdit? = nil) -> AppRun {
            AppRun(result: AskToolResult(callId: call.id, output: json.fitted(), title: title, detail: detail, projectId: projectId), edit: edit)
        }
        let read = ToolArguments(call.arguments)
        let ids = AskJSON.array(state.projects.map { .string(AskContext.id($0)) })
        do throws(ToolInvalid) {
            let part = try read.text("part").map { raw throws(ToolInvalid) -> AppPart in
                guard let part = AppPart(rawValue: raw), AppPart.changeable.contains(part) else {
                    throw ToolInvalid(detail: "part is one of \(AppPart.changeable.map(\.rawValue).joined(separator: ", ")).")
                }
                guard state.scope != .project || part.isProject else {
                    throw ToolInvalid(detail: "Appearance and home require an all-project conversation.")
                }
                return part
            }
            let projectArgument = try read.text("project")
            let project = try projectArgument.map { id throws(ToolInvalid) -> Project in
                guard let project = AskRun.project(id, in: state.projects) else { throw ToolInvalid(detail: "Use a project in this conversation.") }
                return project
            }
            if call.name == AppTools.read {
                // Read in the middle of a change, the model may take the read for the change and say it is done.
                var read = Self.read(part, project: project, in: state)
                if case .object(let fields) = read { read = .object(fields + [AskJSON.Field(key: "next", value: "Only read: nothing has changed. A change they asked for still needs app_change.")]) }
                return done(read, title: AppTools.title(AppTools.read), projectId: project?.id)
            }
            guard !fromTask else { return done(.obj(["error": "not_allowed", "detail": "A scheduled task's question changes nothing."]), title: AppTools.title(call.name)) }
            guard let part else { throw ToolInvalid(detail: "Say which part.") }
            // The only readable project needs no id.
            let target = part.isProject ? (project ?? (state.projects.count == 1 ? state.projects[0] : nil)) : nil
            if part.isProject, target == nil { throw ToolInvalid(detail: "Say which project.") }
            guard let text = try read.text("set"), var set = JSONValue.parse(text)?.fields else {
                throw ToolInvalid(detail: "set is JSON text of an object, e.g. {\"accent\":\"mint\"}.")
            }
            if part == .home, state.scope == .all { try homeInput(&set, in: state) }
            let edit = try change(part, projectId: target?.id, set: set, in: &state)
            let now = Self.read(part, project: target.flatMap { state.project($0.id) }, in: state, choices: false)
            guard !edit.fields.isEmpty else {
                return done(.obj(["changed": false, "note": "Already so; nothing changed.", "now": now]), title: AppTools.title(call.name), projectId: target?.id)
            }
            // A number that left the card is easy to lose without saying so (a new big number pushing the old one out).
            let gone = target.map { before in before.card.metrics.filter { !(state.project(before.id)?.card.metrics.contains($0) ?? true) } } ?? []
            var fields: [(String, AskJSON)] = [("changed", true), ("fields", .array(edit.fields.map { .string($0.key) })), ("now", now)]
            if !gone.isEmpty {
                fields.append(("offCard", .array(gone.map { .string($0.id) })))
                fields.append(("note", "Done, and these numbers are no longer on the card. Unless they asked for that, put them back in a row; then say in a line what changed."))
            } else {
                fields.append(("note", "Done; it already shows. Say in a line what changed."))
            }
            return done(
                .object(fields.map { AskJSON.Field(key: $0.0, value: $0.1) }),
                title: AppTools.title(call.name), projectId: target?.id, edit: edit
            )
        } catch {
            return done(AskRun.invalid(error.detail, projects: ids), title: AppTools.title(call.name))
        }
    }

    /// The app as `app_read` gives it: one part, or all; for one project, or every one. The numbers a card can show
    /// come with a single project's card (or the only project's).
    static func read(_ part: AppPart?, project: Project?, in state: AppState, choices: Bool = true) -> AskJSON {
        var fields: [(String, AskJSON?)] = []
        if state.scope != .project, part == nil || part == .appearance {
            fields.append(("appearance", AskJSON(.object(values(.appearance, project: nil, in: state)))))
        }
        if state.scope != .project, part == nil || part == .home {
            fields.append(("home", homeOutput(in: state)))
        }
        if part == nil || part == .card || part == .project {
            let projects = project.map { [$0] } ?? state.projects
            let detailed = choices && projects.count == 1
            fields.append(("projects", .array(projects.map { item in
                var entry: [(String, AskJSON?)] = [("id", .string(AskContext.id(item))), ("name", .string(item.name))]
                if part != .project { entry.append(("card", card(item, in: state, choices: detailed))) }
                if part != .card {
                    var details = values(.project, project: item, in: state)
                    details["name"] = nil
                    if item.posthog != nil, let shelf = state.shelves[item.id] { details["dashboards"] = boards(shelf) }
                    entry.append(("details", AskJSON(.object(details))))
                }
                return .object(entry.map { AskJSON.Field(key: $0.0, value: $0.1 ?? .null) })
            })))
            if !detailed, part != .project { fields.append(("note", "Read one project for the numbers its card can show.")) }
        }
        return .object(fields.map { AskJSON.Field(key: $0.0, value: $0.1 ?? .null) })
    }

    /// Local cell keys contain project or connection UUIDs. Only live cells get an opaque
    /// token, shared by the list, labels and subsequent edits. Deleted cells keep their
    /// preferences on the phone, outside both the model input and its error messages.
    private static func cellToken(_ cell: ToDo) -> String {
        SHA256.hash(data: Data(cell.id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func homeOutput(in state: AppState) -> AskJSON {
        var home = [String: JSONValue]()
        for key in homeSwitches { home[key] = value(.home, key, projectId: nil, in: state) }
        if state.scope == .all {
            home["order"] = value(.home, "order", projectId: nil, in: state)
            let arranged = state.toDos.arrange(state.cells)
            var names = [String: JSONValue]()
            var shown = [JSONValue]()
            func cell(_ item: ToDo, on: Bool) -> JSONValue {
                let token = cellToken(item)
                if on { shown.append(.string(token)) }
                if let name = state.toDos.names[item.id] { names[token] = .string(name) }
                return ["id": .string(token), "title": .string(item.title), "on": .bool(on)]
            }
            home["cells"] = .array(arranged.card.map { cell($0, on: true) } + arranged.more.map { cell($0, on: false) })
            home["todo_cells"] = .array(shown)
            home["todo_names"] = .object(names)
        }
        return AskJSON(.object(home))
    }

    private static func homeInput(_ set: inout [String: JSONValue], in state: AppState) throws(ToolInvalid) {
        guard set["todo_cells"] != nil || set["todo_names"] != nil else { return }
        let cells = Dictionary(grouping: state.cells, by: cellToken)
        func local(_ token: String) throws(ToolInvalid) -> String {
            guard let matches = cells[token], matches.count == 1 else {
                throw ToolInvalid(detail: "Use the current cell ids from app_read part home.")
            }
            return matches[0].id
        }
        if let items = set["todo_cells"]?.items {
            var ids = [JSONValue]()
            for item in items { ids.append(.string(try local(item.text ?? ""))) }
            set["todo_cells"] = .array(ids)
        }
        if let names = set["todo_names"]?.fields {
            var updates = [String: JSONValue]()
            for (token, value) in names { updates[try local(token)] = value }
            set["todo_names"] = .object(updates)
        }
    }

    /// A project's card as drawn, with its numbers' names, and what it can show.
    private static func card(_ project: Project, in state: AppState, choices: Bool) -> AskJSON {
        let drawn = project.card.visible(in: project)
        func named(_ metric: Metric) -> AskJSON { .obj(["id": .string(metric.id), "title": .string(state.title(metric, project))]) }
        var fields: [(String, AskJSON)] = [
            ("big", .array(drawn.big.map(named))),
            ("rows", .array(drawn.rows.map { .array($0.map(named)) })),
            ("trend", .bool(drawn.trend)), ("split", .bool(drawn.split)), ("per_surface", .string(drawn.perSurface.id)),
            ("names", AskJSON(.object(drawn.names.mapValues(JSONValue.string))))
        ]
        if project.posthog == nil { fields.append(("note", "trend and split need PostHog.")) }
        if choices {
            let shown = Set(drawn.metrics)
            let more = Metric.library.filter { $0.isAvailable(in: project) && !shown.contains($0) }
            fields.append(("canShow", .array(more.map(named))))
            if project.posthog != nil {
                fields.append(("events", "Any PostHog event too: event_people:<event> (people who sent it today) or event_count:<event> (times), names from the events tool."))
            }
        }
        return .object(fields.map { AskJSON.Field(key: $0.0, value: $0.1) })
    }
}

// MARK: Offers

/// A button 问问 put in the conversation for what only the person can do (`app_offer`), and how it went.
public struct AppOffer: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case connect
        case signIn = "sign_in"
        case newProject = "new_project"
        case pro
        case open
    }

    /// Screens the person can be taken to.
    public enum Screen: String, Codable, CaseIterable, Sendable {
        case projectSettings = "project_settings"
        case cardEditor = "card_editor"
        case countingEditor = "counting_editor"
        case settings
        case connections

        public var needsProject: Bool { [.projectSettings, .cardEditor, .countingEditor].contains(self) }
    }

    public enum Status: String, Codable, Sendable {
        /// The button waits; the question waits with it.
        case waiting
        case done
        /// Closed without doing it.
        case closed
        /// Not done in time; the button still takes them there.
        case expired
        /// A screen to go to: nothing to wait for.
        case shown
    }

    /// The tool call's id.
    public var id: String
    public var kind: Kind
    public var projectId: UUID?
    public var connector: ConnectorID?
    public var screen: Screen?
    /// What it gets them, in their language, as the model put it.
    public var why: String
    public var status: Status
    /// Whether the question waits for the person: what they asked for. One that only fills a gap in an answer
    /// leaves the question to go on, and asks again if they do it later from the button.
    public var waits: Bool

    /// The offer a call asks for, checked against the projects: the service is one Snuffle connects, the project has
    /// it (to sign in again) or lacks it (to connect), and a project's screen names the project.
    public static func read(_ call: AskToolCall, projects: [Project]) throws(ToolInvalid) -> AppOffer {
        let read = ToolArguments(call.arguments)
        let kind = try read.choice("do", Kind.self, default: nil)
        // Only the card's line: a blank one leaves it out rather than failing the call.
        let why = String((call.arguments["why"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let projectId = try read.text("project")
        let project = AskRun.project(projectId, in: projects)
        if projectId != nil, project == nil { throw ToolInvalid(detail: "Use a project in this conversation.") }
        let wait = kind != .open && call.arguments["wait"].map { $0 == .bool(true) || $0 == .string("true") } == true
        var offer = AppOffer(id: call.id, kind: kind, why: why, status: wait ? .waiting : .shown, waits: wait)
        switch kind {
        case .connect, .signIn:
            guard let name = try read.text("service"), let connector = AppTools.connector(name) else {
                throw ToolInvalid(detail: "service is one of \(Connectors.ids.map(\.rawValue).joined(separator: ", ")).")
            }
            guard let project else { throw ToolInvalid(detail: "Say which project.") }
            let has = project.connectors.contains(connector)
            if kind == .connect, has { throw ToolInvalid(detail: "\(project.name) already has \(connector.rawValue).") }
            if kind == .signIn, !has { throw ToolInvalid(detail: "\(project.name) has no \(connector.rawValue) to sign in to; connect it.") }
            offer.connector = connector
            offer.projectId = project.id
        case .open:
            let screen = try read.choice("screen", Screen.self, default: nil)
            if screen.needsProject {
                guard let project else { throw ToolInvalid(detail: "Say which project.") }
                offer.projectId = project.id
            }
            offer.screen = screen
        case .newProject, .pro:
            break
        }
        return offer
    }

    /// What an `app_offer` call comes to: the button to show, or what the model reads instead.
    public enum Step: Sendable {
        case offer(AppOffer)
        case refused(AskToolResult)
    }

    /// Checks an `app_offer` call: a scheduled task's own question has nobody to wait for.
    public static func step(_ call: AskToolCall, projects: [Project], fromTask: Bool) -> Step {
        let title = AppTools.title(AppTools.offer)
        guard !fromTask else {
            return .refused(AskToolResult(callId: call.id, output: AskJSON.obj(["error": "not_allowed", "detail": "A scheduled task's question has nobody to wait for."]).text, title: title))
        }
        do {
            return .offer(try read(call, projects: projects))
        } catch {
            let ids = AskJSON.array(projects.map { .string(AskContext.id($0)) })
            return .refused(AskToolResult(callId: call.id, output: AskRun.invalid(error.detail, projects: ids).text, title: title))
        }
    }

    public init(id: String, kind: Kind, projectId: UUID? = nil, connector: ConnectorID? = nil, screen: Screen? = nil, why: String, status: Status, waits: Bool = false) {
        self.id = id
        self.kind = kind
        self.projectId = projectId
        self.connector = connector
        self.screen = screen
        self.why = why
        self.status = status
        self.waits = waits
    }
}

extension AskToolResult {
    /// What the model reads once an offer is settled: done with what is new, or not.
    public static func offered(_ offer: AppOffer, title: String, project: Project?, tools: [String]) -> AskToolResult {
        let json: AskJSON
        switch offer.status {
        case .done:
            var fields: [(String, AskJSON)] = [("done", true)]
            if let project {
                fields.append(("project", .obj(["id": .string(AskContext.id(project)), "name": .string(project.name), "services": .array(project.connectors.map { .string($0.rawValue) })])))
            }
            if !tools.isEmpty { fields.append(("tools", .array(tools.map(AskJSON.string)))) }
            fields.append(("next", .string(tools.isEmpty ? "Go on with what they asked." : "Go on at once: read with these tools and tell them what you see.")))
            json = .object(fields.map { AskJSON.Field(key: $0.0, value: $0.1) })
        case .shown where offer.kind == .open:
            json = .obj(["shown": true, "detail": "The button is under your answer; say in a line what to do there."])
        case .shown:
            json = .obj(["shown": true, "detail": "The button is under your answer: answer now with what you can read, and say in a line what it adds."])
        case .closed:
            json = .obj(["done": false, "detail": "They closed it without finishing; say in a line they can do it any time."])
        case .expired, .waiting:
            json = .obj(["done": false, "detail": "They did not finish in time; the button stays under your answer."])
        }
        let projectId = offer.kind == .newProject ? project?.id : offer.projectId
        return AskToolResult(callId: offer.id, output: json.text, title: title, projectId: projectId, addsTools: tools.isEmpty ? nil : tools)
    }
}
