import Foundation
import Testing
@testable import SnuffleKit

@Suite("Tool registry")
struct ToolRegistryTests {
    static let own = ["counting", "web_search", "benchmarks", "think", "task_create", "task_list", "task_update", "task_delete", "app_read", "app_change", "app_offer"]
    static let posthogChanges = ["insight_save", "dashboard_save", "annotation_save", "posthog_delete", "project_settings_update"]
    static let posthogReads = [
        "events", "event_properties", "metric_daily", "metric_window", "property_stats", "retention", "engagement", "funnel", "traffic_sources",
        "dashboards", "insight", "chart", "sql", "posthog_read"
    ]
    /// Snuffle's own with PostHog connected: its counting can be changed too.
    static let ownWithPostHog = ["counting", "counting_update"] + own.dropFirst()

    static func offered(_ projects: [Project]) -> [String] { AskTools.offered(for: projects).map(\.name) }

    @Test func listsEveryToolOnceInConnectorOrder() {
        #expect(AskTools.all.map(\.name) == Self.posthogReads + Self.posthogChanges + [
            "revenue", "revenue_breakdown", "subscription_health", "stripe_revenue", "stripe_subscriptions", "reviews", "app_store_release", "changes", "issues", "change_detail", "code"
        ] + Self.ownWithPostHog, "a tool's place keeps the cached prefix of every request with it")
        for connector in Connectors.all {
            for tool in (connector as? any ProvidesTools)?.tools ?? [] {
                #expect(AskTools[tool.name]?.readsSource == true || AskTools[tool.name]?.isChange == true, "\(connector.name) lists \(tool.name)")
            }
        }
    }

    @Test func offersOnlyWhatTheConnectionsCanRead() {
        func project(posthog: Bool = true, revenueCat: Bool = false, appStore: Bool = false, googlePlay: Bool = false, metrics: MetricSettings? = nil) -> Project {
            metrics.map { AskToolsTests.project(posthog: posthog, revenueCat: revenueCat, appStore: appStore, googlePlay: googlePlay, metrics: $0) }
                ?? AskToolsTests.project(posthog: posthog, revenueCat: revenueCat, appStore: appStore, googlePlay: googlePlay)
        }
        let posthog = Self.posthogReads + Self.posthogChanges
        #expect(Self.offered([project()]) == posthog + Self.ownWithPostHog)
        #expect(Self.offered([project(posthog: false, appStore: true)]) == ["reviews", "app_store_release"] + Self.own)
        let revenueCat = project(posthog: false, revenueCat: true, metrics: MetricSettings(newUsers: .firstSeen, revenue: .revenueCat))
        #expect(Self.offered([revenueCat]) == ["revenue", "revenue_breakdown", "subscription_health"] + Self.own)
        let event = project(metrics: MetricSettings(newUsers: .firstSeen, revenue: .posthogEvent(event: "purchase", valueProperty: "value")))
        #expect(Self.offered([event]) == posthog + ["revenue_breakdown"] + Self.ownWithPostHog, "a PostHog revenue event breaks down too")
        #expect(Self.offered([project(posthog: false)]) == Self.own)
        #expect(Self.offered([project(posthog: false, googlePlay: true), revenueCat]) == ["revenue", "revenue_breakdown", "subscription_health", "reviews"] + Self.own, "in registry order")
        let work = ["changes", "issues", "change_detail"]
        for connector in [ConnectorID.github, .linear] {
            var built = project(posthog: false)
            built.links.append(SourceLink(connector: connector, connectionId: UUID(), resourceId: "r", name: "n"))
            #expect(Self.offered([built]) == work + (connector == .github ? ["code"] : []) + Self.own, "\(connector.rawValue) reads the team's work")
        }
        #expect(Self.offered(DemoWorld.projects) == AskTools.all.map(\.name))
    }

    @Test func aTasksOwnQuestionIsGivenNoChangeTools() {
        let offered = AskTools.offered(for: DemoWorld.projects, fromTask: true).map(\.name)
        #expect(!offered.contains { (Self.posthogChanges + ["counting_update"]).contains($0) })
        #expect(offered.contains("insight") && offered.contains("counting"))
    }

    @Test func aTasksRunChangesNothing() {
        var tasks = TaskBook(tasks: [], limit: 10, kinds: Set(ScheduledTask.Kind.allCases))
        for tool in AskTools.all where tool.isPhone {
            let call = AskToolCall(id: "c", name: tool.name, arguments: [:])
            let output: String
            if tool.name == AppTools.offer {
                guard case .refused(let result) = AppOffer.step(call, projects: [], fromTask: true) else {
                    Issue.record("a task's question offers nothing")
                    continue
                }
                output = result.output
            } else if AppTools.handles(tool.name) {
                var state = AppState(settings: AppSettings(), projects: [], toDos: ToDoLayout())
                output = AppActions.run(call, state: &state, fromTask: true).result.output
            } else {
                output = tasks.run(call, projects: [], scope: nil, fromTask: true).result.output
            }
            #expect(output.contains("not_allowed") == (tool.access == .writes), "\(tool.name)")
        }
        #expect(AskTools.all.filter { !$0.isPhone && !$0.isChange }.allSatisfy { $0.access == .reads })
        #expect(AskTools.all.filter(\.isChange).allSatisfy { $0.access == .changes })
    }

    @Test(arguments: [
        ("events", "{}"), ("metric_daily", #"{"metric":"new_users","breakdown":"platform"}"#),
        ("metric_window", #"{"metric":"active_users"}"#), ("metric_window", #"{"metric":"new_users","breakdown":"country"}"#),
        ("retention", "{}"), ("funnel", #"{"steps":["paywall_viewed","route_saved"]}"#), ("traffic_sources", "{}"),
        ("revenue", "{}"), ("revenue_breakdown", "{}"), ("reviews", "{}"),
        ("changes", "{}"), ("issues", #"{"scope":"project"}"#), ("change_detail", #"{"ref":"LUM-212"}"#),
        ("event_properties", #"{"event":"review_finished"}"#), ("property_stats", #"{"event":"review_finished","property":"score"}"#),
        ("property_stats", #"{"event":"review_finished","property":"passed","by":"deck"}"#)
    ])
    func resultsComeInTheShapesTheToolDeclares(_ name: String, _ json: String) async throws {
        let tool = try #require(AskTools[name])
        let shapes: [AskVisual.Kind: ToolResultShape] = [.trend: .trend, .bars: .split, .funnel: .funnel, .retention: .retention, .ratings: .ratings, .insight: .chart]
        var read = false
        for project in DemoWorld.projects where tool.isOffered(to: [project]) {
            let result = await AskToolsTests.demo(name, json, project: project)
            guard !result.output.contains(#""error""#) else { continue }
            read = true
            if let kind = result.visual?.kind { #expect(tool.shapes.contains(shapes[kind]!), "\(name) on \(project.name) draws \(kind)") }
            if let items = result.items, !items.ids.isEmpty {
                #expect(tool.shapes.contains(items.kind == .image ? .images : .list), "\(name) lists \(items.kind.rawValue)s")
            }
        }
        #expect(read, "a demo project reads \(name)")
    }

    @Test func everyToolIsDocumented() {
        for tool in AskTools.all {
            #expect(!tool.summary.isEmpty && !tool.doc.result.isEmpty, "\(tool.name)")
            #expect(tool.outputCap == AskToolResult.maxOutput)
            for parameter in tool.parameters {
                #expect(tool.doc.arguments.contains("`\(parameter.name)`"), "\(tool.name) documents \(parameter.name)")
            }
        }
        for action in AskActions.all {
            #expect(!action.confirm().isEmpty && !action.fields.isEmpty, "\(action.name)")
        }
    }

    // MARK: server/PROTOCOL.md

    static let protocolURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("server/PROTOCOL.md")

    /// The protocol's tool tables, as the registry has them.
    static func tables() -> [(name: String, text: String)] {
        func cell(_ text: String) -> String { text.isEmpty ? "—" : text.replacingOccurrences(of: "|", with: "\\|") }
        let reads = AskTools.all.filter { !$0.isPhone && !$0.isChange }.map { tool in
            "| `\(tool.name)` | \(cell(tool.doc.arguments)) | \(cell(tool.shapes.map { "`\($0.rawValue)`" }.joined(separator: ", "))) | \(cell(tool.doc.result)) |"
        }
        let phone = AskTools.all.filter(\.isPhone).map { tool in
            "| `\(tool.name)` | \(cell(tool.doc.arguments)) | \(tool.access.rawValue) | \(cell(tool.doc.result)) |"
        }
        let changes = AskTools.all.filter(\.isChange).map { tool in
            "| `\(tool.name)` | \(cell(tool.doc.arguments)) | \(cell(tool.doc.result)) |"
        }
        return [
            ("change-tools", (["| Tool | Arguments | Does |", "| --- | --- | --- |"] + changes).joined(separator: "\n")),
            ("read-tools", (["| Tool | Arguments | Shape | Returns |", "| --- | --- | --- | --- |"] + reads).joined(separator: "\n")),
            ("phone-tools", (["| Tool | Arguments | Access | Does |", "| --- | --- | --- | --- |"] + phone).joined(separator: "\n"))
        ]
    }

    /// Fails when a table in the protocol is not the registry's. `SNUFFLE_UPDATE_PROTOCOL=1 swift test --filter
    /// ToolRegistryTests` writes them.
    @Test func protocolTablesAreTheRegistrys() throws {
        let original = try String(contentsOf: Self.protocolURL, encoding: .utf8)
        var text = original
        for table in Self.tables() {
            let begin = "<!-- \(table.name): generated from AskTools by ToolRegistryTests -->"
            let end = "<!-- /\(table.name) -->"
            let start = try #require(text.range(of: begin), "PROTOCOL.md marks the \(table.name) table")
            let stop = try #require(text.range(of: end, range: start.upperBound..<text.endIndex))
            text.replaceSubrange(start.upperBound..<stop.lowerBound, with: "\n" + table.text + "\n")
        }
        if ProcessInfo.processInfo.environment["SNUFFLE_UPDATE_PROTOCOL"] == "1" {
            try text.write(to: Self.protocolURL, atomically: true, encoding: .utf8)
        } else {
            #expect(text == original, "server/PROTOCOL.md's tool tables are out of date: SNUFFLE_UPDATE_PROTOCOL=1 swift test --filter ToolRegistryTests")
        }
    }
}
