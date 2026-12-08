import Foundation

/// Every tool 问问's model may call: each connector's (`ProvidesTools`) in `Connectors.all` order, then Snuffle's own
/// (`SnuffleTools`). A question gets those its projects can use, in this order, so the same connections keep the same
/// cached prefix. A new service's tools are its folder and its line in `Connectors.all`.
public enum AskTools {
    public static let all: [ToolSpec] = {
        var seen = Set<String>()
        let connectors = Connectors.all.flatMap { ($0 as? any ProvidesTools)?.tools ?? [] }
        return (connectors + SnuffleTools.all).filter { seen.insert($0.name).inserted }
    }()

    private static let byName: [String: ToolSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    public static subscript(name: String) -> ToolSpec? { byName[name] }

    /// The tools for a question about `projects`: what their connected services can read and change, and Snuffle's
    /// own. A scheduled task's own question (`fromTask`) changes nothing outside the conversation.
    public static func offered(for projects: [Project], fromTask: Bool = false) -> [ToolSpec] {
        all.filter { $0.isOffered(to: projects) && !(fromTask && $0.isChange) }
    }

    /// `names` as the registry lists them; nil keeps every tool.
    static func named(_ names: [String]?) -> [ToolSpec] {
        guard let names else { return all }
        let wanted = Set(names)
        return all.filter { wanted.contains($0.name) }
    }

    /// The tools that read a project's source.
    static var sources: [ToolSpec] { all.filter(\.readsSource) }

    /// A source tool's call checked against its tool: the error the model reads when it is not one.
    static func check(_ call: AskToolCall) throws(ToolInvalid) -> CheckedCall {
        guard let spec = self[call.name], case .source(let source) = spec.runner else {
            throw ToolInvalid(detail: "Unknown tool \"\(call.name)\". Tools: \(sources.map(\.name).joined(separator: ", ")).")
        }
        try spec.validate(call.arguments)
        return try source.check(call)
    }

    /// The source a change tool changes: PostHog, or nil for Snuffle's own counting.
    static func changeSource(_ name: String) -> ConnectorID? {
        name == CountingUpdateTool.toolName ? nil : .posthog
    }

    /// The sources an answer's card may name: every connector's, the web and the context.
    static var cardSources: [String] {
        Connectors.all.map(\.wireName) + ["web", "context"]
    }
}

extension AskToolCall {
    /// The step as the person reads it while it runs: "7 日新增，对比上 7 天". With several projects in scope, the
    /// project's name comes first.
    public func title(in projects: [Project]) -> String {
        if case .phone(let title)? = AskTools[name]?.runner { return title(name) }
        if case .change(let runner)? = AskTools[name]?.runner {
            guard let checked = try? runner.check(self) else { return name }
            let project = AskRun.project(checked.project, in: projects)
            let title = checked.title(project)
            guard projects.count > 1, let project else { return title }
            return "\(project.name) · \(title)"
        }
        guard let checked = try? AskTools.check(self) else { return name }
        let project = AskRun.project(checked.project, in: projects)
        let title = checked.title(project)
        guard projects.count > 1, let project else { return title }
        return "\(project.name) · \(title)"
    }

    /// The source the step reads, for its line under the title.
    public func source(in projects: [Project]) -> ConnectorID? {
        if AskTools[name]?.isChange == true { return AskTools.changeSource(name) }
        guard let checked = try? AskTools.check(self) else { return nil }
        return checked.source(AskRun.project(checked.project, in: projects))
    }
}
