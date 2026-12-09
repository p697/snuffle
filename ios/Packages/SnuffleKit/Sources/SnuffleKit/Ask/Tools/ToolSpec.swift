import Foundation

/// One function 问问's model may call (`server/PROTOCOL.md`, "Tools"): what it is called and told, what it takes,
/// whether it changes anything, what comes back, and how it runs. Every tool is one of these, and the registry
/// (`AskTools`) is the only list of them: the request, the checks, the steps' titles and the protocol's table all
/// read it.
public struct ToolSpec: Sendable, Identifiable {
    /// Its name on the wire; never changes once shipped.
    public let name: String
    /// What it does, for the model.
    public let summary: String
    public let parameters: [ToolParameter]
    public let access: Access
    /// The shapes its results come in.
    public let shapes: [ToolResultShape]
    /// The most characters of output the model reads; past it a list keeps its first rows (`"truncated": true`).
    public let outputCap: Int
    /// Its row in `server/PROTOCOL.md`.
    public let doc: ToolDoc
    let runner: Runner

    public var id: String { name }

    public enum Access: String, Sendable {
        /// Reads; nothing changes.
        case reads
        /// Changes what the phone keeps (tasks, memory) at once, with an undo. A scheduled task's own question may
        /// not: only the person's words change anything.
        case writes
        /// Changes something outside the conversation: the person's PostHog, or how Snuffle counts a project
        /// (`ChangeTool`). Shown as a change the person can take back, asked about first when it alters what exists;
        /// never offered to a scheduled task's own question.
        case changes
    }

    enum Runner: Sendable {
        /// Reads one project's source, live or from the demo world.
        case source(SourceRunner)
        /// Searches the web through snuffle.ai (`AskEngine.Search`).
        case search
        /// Runs nothing: a step the model takes to think before going on, answered by `AskEngine` and never shown.
        case think
        /// Changes what the phone keeps; the app runs it (`TaskBook`). Titled by its name.
        case phone(title: @Sendable (String) -> String)
        /// Changes something outside the conversation (`ChangeTool`); the app runs it, asking first when it must.
        case change(ChangeRunner)
    }

    /// A source tool's own parts, its arguments' type erased.
    struct SourceRunner: Sendable {
        var offered: @Sendable (Project) -> Bool
        var check: @Sendable (AskToolCall) throws(ToolInvalid) -> CheckedCall
    }

    /// Reads a project's source: `project` is read first, then the tool's own arguments.
    init<Tool: SourceTool>(_ tool: Tool) {
        name = tool.name
        summary = tool.summary
        parameters = [ToolParameter.project] + tool.parameters
        access = .reads
        shapes = tool.shapes
        outputCap = AskToolResult.maxOutput
        doc = tool.doc
        runner = .source(SourceRunner(offered: tool.offered(to:)) { call throws(ToolInvalid) in
            let read = ToolArguments(call.arguments)
            let project = try read.text(ToolParameter.project.name)
            let arguments = try tool.arguments(read)
            return CheckedCall(
                project: project,
                title: { tool.title(arguments, project: $0) },
                source: { tool.source(arguments, project: $0) },
                sources: { tool.sources(arguments, project: $0) },
                live: { project, provider, cache in
                    do throws(ToolInvalid) { return try await tool.live(arguments, project: project, provider: provider, cache: cache) } catch { return AskRun.invalid(error) }
                },
                demo: { project, world, cache in
                    do throws(ToolInvalid) { return try tool.demo(arguments, project: project, world: world, cache: cache) } catch { return AskRun.invalid(error) }
                }
            )
        })
    }

    init(name: String, summary: String, parameters: [ToolParameter], access: Access, shapes: [ToolResultShape], doc: ToolDoc, runner: Runner) {
        self.name = name
        self.summary = summary
        self.parameters = parameters
        self.access = access
        self.shapes = shapes
        outputCap = AskToolResult.maxOutput
        self.doc = doc
        self.runner = runner
    }

    /// Whether it reads a project's source (rather than the web or the phone's own things).
    public var readsSource: Bool {
        if case .source = runner { true } else { false }
    }

    public var isSearch: Bool {
        if case .search = runner { true } else { false }
    }

    public var isThink: Bool {
        if case .think = runner { true } else { false }
    }

    /// Whether it changes 问问's own things on the phone, which the app runs.
    public var isPhone: Bool {
        if case .phone = runner { true } else { false }
    }

    /// Whether it changes something outside the conversation (`ChangeTool`).
    public var isChange: Bool {
        if case .change = runner { true } else { false }
    }

    /// Whether the model is given it for a question about `projects`: a source tool when one of them can use it,
    /// the rest always.
    func isOffered(to projects: [Project]) -> Bool {
        switch runner {
        case .source(let source): projects.contains(where: source.offered)
        case .change(let change): projects.contains(where: change.offered)
        default: true
        }
    }

    /// The parameters as a JSON schema. Strict (OpenAI Structured Outputs) lists every property as required and
    /// lets optional ones be null, which the phone reads as absent; otherwise optional ones are left out of
    /// `required`.
    func schema(strict: Bool) -> JSONValue {
        var properties: [String: JSONValue] = [:]
        for parameter in parameters {
            properties[parameter.name] = strict && parameter.optional ? Self.nullable(parameter.schema) : parameter.schema
        }
        let required = parameters.filter { strict || !$0.optional }.map { JSONValue.string($0.name) }
        return ["type": "object", "properties": .object(properties), "required": .array(required), "additionalProperties": false]
    }

    /// Enforce the declared top-level arguments even when a model provider does not enforce its schema.
    func validate(_ arguments: JSONValue) throws(ToolInvalid) {
        guard case .object(let fields) = arguments else { throw ToolInvalid(detail: "Arguments must be an object.") }
        let unknown = fields.keys.filter { key in !parameters.contains { $0.name == key } }.sorted()
        guard unknown.isEmpty else {
            throw ToolInvalid(detail: "Unsupported argument(s): " + unknown.joined(separator: ", ") + ". Accepted: " + parameters.map(\.name).joined(separator: ", "))
        }

    }

    private static func nullable(_ schema: JSONValue) -> JSONValue {
        var schema = schema
        if let type = schema["type"] { schema.set("type", [type, "null"]) }
        if let values = schema["enum"]?.items { schema.set("enum", .array(values + [.null])) }
        return schema
    }
}

/// One parameter of a tool, as the model is told it.
public struct ToolParameter: Sendable {
    public let name: String
    public let schema: JSONValue
    public let optional: Bool

    init(_ name: String, _ schema: JSONValue, optional: Bool = true) {
        self.name = name
        self.schema = schema
        self.optional = optional
    }

    static func string(_ description: String? = nil, values: [String]? = nil) -> JSONValue {
        var schema: JSONValue = ["type": "string"]
        if let values { schema.set("enum", .array(values.map(JSONValue.string))) }
        if let description { schema.set("description", .string(description)) }
        return schema
    }

    static func integer(_ description: String) -> JSONValue {
        ["type": "integer", "description": .string(description)]
    }

    /// Every source tool's first: which project it reads.
    static let project = ToolParameter("project", string("Project id from the context; not needed when only one project is in scope."))
}

/// What a tool's result is, which decides how the app can show it under an answer. A tool may return more than one
/// (an overview with a trend), and a connector's new tool picks from these rather than adding its own card.
public enum ToolResultShape: String, Sendable, CaseIterable {
    /// Totals, each against the period before.
    case numbers
    /// One value a day, drawn as a line.
    case trend
    /// A total's parts (by platform, country, plan, source…), each against the period before; drawn as bars.
    case split
    /// Items numbered `n` that the answer may show by "rN.k" (reviews; issues and pull requests later).
    case list
    /// Pictures marked "[image k]" in the text that the answer may show by "rN.k".
    case images
    /// Dated happenings, newest first (releases, deploys, new crashes), citable as a list's items are.
    case events
    /// A funnel's steps, drawn as a dashboard's funnel is.
    case funnel
    /// Weekly cohorts and who came back, drawn as a dashboard's retention is.
    case retention
    /// Each store's rating, drawn as the 商店 tab draws it.
    case ratings
    /// A PostHog chart of any kind, drawn as the project's dashboards draw it.
    case chart
}

/// A tool's row in `server/PROTOCOL.md`'s tables, in Markdown.
public struct ToolDoc: Sendable {
    public let arguments: String
    /// What it returns, or for a phone tool what it does.
    public let result: String

    init(arguments: String, result: String) {
        self.arguments = arguments
        self.result = result
    }
}

/// A tool that reads one project's source for 问问. Each lives in its connector's folder, which lists it
/// (`ProvidesTools`); the registry offers it when a project in scope can use it. Live and demo read the same way, so
/// the same call gives the same JSON, steps and queries in both.
protocol SourceTool: Sendable {
    /// A call's arguments, checked.
    associatedtype Arguments: Sendable
    var name: String { get }
    var summary: String { get }
    /// Its parameters after `project`, which every source tool takes first.
    var parameters: [ToolParameter] { get }
    var shapes: [ToolResultShape] { get }
    var doc: ToolDoc { get }
    /// Whether `project` has what it reads.
    func offered(to project: Project) -> Bool
    /// Checks a call's own arguments.
    func arguments(_ read: ToolArguments) throws(ToolInvalid) -> Arguments
    /// The step as the person reads it while it runs: "7 日新增，对比上 7 天".
    func title(_ arguments: Arguments, project: Project?) -> String
    /// The source the step reads, for its line under the title.
    func source(_ arguments: Arguments, project: Project?) -> ConnectorID?
    /// All sources the step reads in registry order; multi-source tools (work, reviews) override this.
    func sources(_ arguments: Arguments, project: Project?) -> [ConnectorID]
    func live(_ arguments: Arguments, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome
    func demo(_ arguments: Arguments, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome
}

extension SourceTool {
    func sources(_ arguments: Arguments, project: Project?) -> [ConnectorID] {
        source(arguments, project: project).map { [$0] } ?? []
    }
}

/// A connector whose sources 问问 can read. Its tools join the registry in `Connectors.all` order; a tool two
/// connectors list (the stores' `reviews`) is there once, where it first appears.
public protocol ProvidesTools: Connector {
    var tools: [ToolSpec] { get }
}

/// A source tool's call with its arguments checked: what its step says, what it reads, and how it runs.
struct CheckedCall: Sendable {
    /// The project argument as given; nil when the model left it out.
    var project: String?
    var title: @Sendable (Project?) -> String
    var source: @Sendable (Project?) -> ConnectorID?
    var sources: @Sendable (Project?) -> [ConnectorID]
    var live: @Sendable (Project, LiveProvider, RefreshCache) async -> AskOutcome
    var demo: @Sendable (Project, AskDemo, RefreshCache) -> AskOutcome
}
