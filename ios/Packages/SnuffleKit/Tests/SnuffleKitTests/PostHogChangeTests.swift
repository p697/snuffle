import Foundation
import Testing
@testable import SnuffleKit

@Suite("PostHog changes")
struct PostHogChangeTests {
    @Test func aQueryIsUnwrappedToTheNodePostHogRuns() throws {
        let wrapped = #"{"kind":"InsightVizNode","source":{"kind":"TrendsQuery","series":[{"kind":"EventsNode","event":"$pageview"}]}}"#
        let node = try PostHogQuery.source(.string(wrapped))
        #expect(node["kind"]?.string == "TrendsQuery")
        #expect(PostHogQuery.saved(node)["kind"]?.string == "InsightVizNode")

        #expect(throws: ToolInvalid.self) { try PostHogQuery.source(.string(#"{"kind":"ActorsQuery"}"#)) }
        #expect(throws: ToolInvalid.self) { try PostHogQuery.source(.string(#"{"kind":"HogQLQuery"}"#)) }
        #expect(throws: ToolInvalid.self) { try PostHogQuery.source(.string("not json")) }
    }

    @Test func aQueryReadsAsALine() {
        let node = JSONValue.parse(#"""
        {"kind":"TrendsQuery","series":[{"kind":"EventsNode","event":"$pageview","math":"dau",
          "properties":[{"key":"$os","operator":"exact","value":["Android"],"type":"event"}]}],
         "filterTestAccounts":true,"breakdownFilter":{"breakdown":"$browser"},"dateRange":{"date_from":"-7d"},"interval":"day"}
        """#)
        #expect(PostHogQuery.describe(node) == "Trends: $pageview (dau) [$os = Android] · filterTestAccounts · by $browser · -7d · day")
        #expect(PostHogQuery.describe(.null) == "—")
        #expect(PostHogQuery.describe(JSONValue.parse(#"{"kind":"HogQLQuery","query":"SELECT 1"}"#)) == "SELECT 1")
    }

    @Test func reorderedTilesFlowOnTheGridKeepingTheirSizes() {
        let tiles = JSONValue.parse(#"""
        [{"id":1,"layouts":{"sm":{"x":0,"y":0,"w":6,"h":5}}},
         {"id":2,"layouts":{"sm":{"x":6,"y":0,"w":6,"h":5}}},
         {"id":3,"text":{"body":"note"},"layouts":{}}]
        """#)?.items ?? []
        let layouts = DashboardSaveTool.layouts(tiles, order: [3, 2])
        #expect(layouts.map(\.0) == [3, 2, 1])
        let small = layouts.map { $0.1["sm"] }
        #expect(small[0] == ["x": 0, "y": 0, "w": 12, "h": 2])
        #expect(small[1] == ["x": 0, "y": 2, "w": 6, "h": 5])
        #expect(small[2] == ["x": 6, "y": 2, "w": 6, "h": 5])
        #expect(layouts.map { $0.1["xs"]?["y"]?.int } == [0, 2, 7])
    }

    @Test func aReadNeverCarriesACredential() throws {
        let project = JSONValue.parse(#"""
        {"id":1,"name":"p","api_token":"phc_x","secret_api_token":"phs_x","timezone":"UTC",
         "integrations":[{"kind":"slack","config":{"access_token":"x","team":"t"}}],"test_account_filters":[{"key":"$host"}]}
        """#)!
        let clean = project.withoutCredentials
        #expect(clean["api_token"] == nil)
        #expect(clean["secret_api_token"] == nil)
        #expect(clean["integrations"]?.items?.first?["config"] == ["team": "t"])
        #expect(clean["timezone"]?.string == "UTC")
        #expect(clean["test_account_filters"] == project["test_account_filters"])

        // Only the project's analytics are read by path: not its settings, integrations or destinations.
        let tool = PostHogReadTool()
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "?"])) }
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "hog_functions/"])) }
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "cohorts/../integrations/"])) }
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "cohorts/%2e%2e/integrations/"])) }
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "cohorts/%252e%252e/integrations/"])) }
        #expect(throws: ToolInvalid.self) { try tool.arguments(ToolArguments(["path": "cohorts/..\\integrations/"])) }
        #expect(try tool.arguments(ToolArguments(["path": "/api/projects/1/annotations/?limit=20"])).path == "annotations/?limit=20")
    }

    @Test func aCountingChangeLandsOnTheCountingAsItIsNowAndComesBackAlone() {
        let ios = ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"]))
        let site = ProjectSurface(id: "site", rule: .web(hosts: ["acme.com"], visitors: true))
        let start = MetricSettings(newUsers: .firstSeen, revenue: .none, surfaces: [ios, site])
        // 问问 adds a condition; meanwhile the person picks an activity event by hand.
        let asked = start.edited { $0.conditions = ["properties.$device_type != 'Simulator'"] }
        let byHand = start.edited { $0.activityEvent = "app_opened" }
        let landed = byHand.carrying(from: start, to: asked)
        #expect(landed.conditions == ["properties.$device_type != 'Simulator'"])
        #expect(landed.activityEvent == "app_opened")

        // A later change hides the site; taking back the first leaves both the hand edit and the later change.
        var hidden = site
        hidden.role = .hidden
        let later = landed.edited { $0.surfaces = [ios, hidden] }
        let undone = later.carrying(from: asked, to: start)
        #expect(undone.conditions.isEmpty)
        #expect(undone.activityEvent == "app_opened")
        #expect(undone.surfaces?.last?.role == .hidden)
    }
}
