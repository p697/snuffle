import Foundation
import Testing
@testable import SnuffleKit

private let versionGroups = #""breakdown":"app_version","groups":[{"label":"old","values":["1.*","2.*"],"sdk":"posthog-react-native"},{"label":"new","values":["3.*"],"sdk":"posthog-ios"}]"#

struct AskGroupUnionTests {
    @Test func mixedLibrariesRequireAnExplicitPopulationOnlyWhenComparingVersions() throws {
        for shared in ["posthog-react-native", "posthog-flutter"] {
            for native in ["posthog-ios", "posthog-android"] {
                let groups = versionGroups.replacingOccurrences(of: "posthog-react-native", with: shared)
                    .replacingOccurrences(of: "posthog-ios", with: native)
                for tool in ["metric_daily", "metric_window"] {
                    for missing in ["", #","platform":null"#, #","platform":12"#] {
                        let failure = AskToolsTests.refusal(tool, #"{"metric":"active_users",\#(groups)\#(missing)}"#)
                        #expect(failure?.contains("app:ios") == true && failure?.contains("app:mobile") == true)
                    }
                }
            }
        }
        for platform in ["app:ios", "app:android", "app:mobile", "all", "configured"] {
            let args = try AskToolsTests.read(MetricWindowTool(), #"{"metric":"active_users","platform":"\#(platform)",\#(versionGroups)}"#)
            #expect(args.platform == platform)
        }
        for groups in [versionGroups.replacingOccurrences(of: "posthog-ios", with: "posthog-flutter"),
                       versionGroups.replacingOccurrences(of: "posthog-react-native", with: "posthog-android")] {
            #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"active_users",\#(groups)}"#) == nil)
        }
        let single = try AskToolsTests.read(MetricDailyTool(), #"{"metric":"active_users","breakdown":"app_version","groups":[{"label":"v2","values":["2.*"],"sdk":"posthog-react-native"}]}"#)
        #expect(single.platform == nil)
        var settings = AskToolsTests.settings
        settings.platformProperty = "client_os"
        #expect(AskQueries.platformExpression(settings, asked: "all").contains("client_os"))
        let ios = AskQueries.platformExpression(settings, asked: "app:ios")
        #expect(ios.contains("iPadOS") && !ios.contains("client_os"))
    }

    @Test func aPrefixAndItsOwnLiteralMeanOneFamilyInEitherOrder() throws {
        func input(_ values: [String]) -> String {
            let call: JSONValue = [
                "metric": "active_users", "breakdown": "app_version",
                "groups": [["label": "a", "values": .array(values.map(JSONValue.string))],
                           ["label": "b", "values": ["2.*"]]]
            ]
            return call.json
        }
        for values in [["1.*", "1.2", "1.2.*"], ["1.2", "1.2.*", "1.*"]] {
            let groups = try AskToolsTests.read(MetricDailyTool(), input(values)).measure.groups
            #expect(groups.first?.values == ["1.*"])
            #expect(AskGroup.name("1.2", groups: groups) == "a")
            #expect(AskGroup.name("12.3", groups: groups) == AskQueries.other)
        }
        #expect(AskToolsTests.refusal("metric_daily", input(["2.0", "2.*"])) != nil)
        #expect(AskToolsTests.refusal("metric_daily", input(Array(repeating: "1.*", count: 12))) != nil)
    }

    @Test func onlyOverlappingEventPredicatesConflict() throws {
        func input(_ sdk: JSONValue) -> String {
            let call: JSONValue = [
                "metric": "active_users", "breakdown": "app_version",
                "groups": [["label": "a", "values": ["2.*"], "sdk": "posthog-ios"],
                           ["label": "b", "values": ["2.1"], "sdk": sdk]]
            ]
            return call.json
        }
        for sdk: JSONValue in [.null, false, 42, "", " ", "*", "lib*", "posthog-ios", .string(String(repeating: "x", count: 65))] {
            #expect(AskToolsTests.refusal("metric_daily", input(sdk)) != nil)
        }
        let accepted = try AskToolsTests.read(MetricDailyTool(), input("posthog-android")).measure.groups
        #expect(AskGroup.name("2.1", groups: accepted, sdk: "posthog-ios") == "a")
        #expect(AskGroup.name("2.1", groups: accepted, sdk: "posthog-android") == "b")
        #expect(AskGroup.name("2.1", groups: accepted) == AskQueries.other)
        #expect(AskToolsTests.refusal("metric_window", #"{"metric":"active_users","groups_only":true}"#) != nil)
        #expect(AskToolsTests.refusal("metric_window", #"{"metric":"active_users","groups_only":"true",\#(versionGroups)}"#) != nil)
        #expect(AskToolsTests.refusal("metric_window", #"{"metric":"event","event":"x","property":"origin","groups":[{"label":"a","values":["2.*"],"sdk":"sdk"}]}"#) != nil)
        let property = try AskToolsTests.read(MetricWindowTool(), #"{"metric":"event","event":"x","property":"origin","groups":[{"label":"a","values":["web"],"sdk":null}],"groups_only":true}"#)
        #expect(property.measure.groupsOnly && property.measure.groups.first?.sdk == nil)
    }

    @Test func firstSeenSelectsOnTheOriginalFirstEventAfterTheLookback() throws {
        let settings = MetricSettings(newUsers: .firstSeen, revenue: .none)
        let args = try AskToolsTests.read(MetricDailyTool(), #"{"metric":"new_users","platform":"app:ios","groups_only":true,\#(versionGroups)}"#)
        let scan = try #require(AskQueries.scan(args.measure, settings: settings))
        let span = try AskToolsTests.span("2026-11-10", "2026-11-16")
        let sql = AskQueries.daily(scan, settings: settings, span: span, breakdown: args.breakdown, platform: args.platform, clock: AskToolsTests.clock)
        let parts = sql.components(separatedBy: "GROUP BY \(PeopleScope(settings).unit))")
        #expect(parts.count == 2)
        #expect(parts.first?.contains("argMin(multiIf(") == true)
        #expect(parts.first?.contains(" IN ('old', 'new')") == false)
        #expect(parts.last?.contains("p = 'app:ios' AND dim IN ('old', 'new')") == true)
    }

    @Test func demoIntersectsSDKAndPlatformEvenForTheSameVersion() async throws {
        let ferry = try #require(DemoWorld.projects.first { $0.id == DemoWorld.ferryId })
        let scoped = #""metric":"active_users","platform":"app:ios","breakdown":"app_version","groups":[{"label":"A","values":["2.4.1"],"sdk":"posthog-ios"},{"label":"B","values":["2.4.1"],"sdk":"posthog-android"}],"groups_only":true"#
        let day = await AskToolsTests.demo("metric_daily", #"{"whole_days":1,\#(scoped)}"#, project: ferry)
        let line = try #require(JSONValue.parse(day.output)?["rows"]?.items?.first?.items)
        try #require(line.count == 4)
        #expect(line[1] == line[2] && line[3] == 0)
        let window = await AskToolsTests.demo("metric_window", #"{"window":"yesterday",\#(scoped)}"#, project: ferry)
        #expect(JSONValue.parse(window.output)?["total"]?["current"] == line[1])
    }
}

extension LiveProviderTests {
    @Test func ambiguousLibraryComparisonDoesNotStartAQuery() async throws {
        StubProtocol.reset([:])
        let metric = #""metric":"event","event":"opened",\#(versionGroups)"#
        let invalid = await ask("metric_daily", #"{\#(metric)}"#)
        #expect(JSONValue.parse(invalid.output)?["error"] == "invalid")
        #expect(StubProtocol.seen.isEmpty)
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19","",8],["2026-11-19","old",4],["2026-11-19","new",5]]}"#)])
        let mobile = await ask("metric_daily", #"{"platform":"app:mobile","whole_days":1,\#(metric)}"#)
        let sql = try #require(mobile.query)
        #expect(sql.contains("iPadOS") && sql.contains("Android"))
        #expect(StubProtocol.seen.count == 1)
        let all = await ask("metric_daily", #"{"platform":"app:all","whole_days":1,\#(metric)}"#)
        let result = try #require(JSONValue.parse(all.output))
        #expect(result["platform"] == "app:all")
        #expect(result["definition"]?.text?.contains("no additional sender filter") == true)
        #expect(all.query?.contains("properties.$os") == false && all.query?.contains("app:all") == false)
        #expect(StubProtocol.seen.count == 2)
    }

    @Test func selectedGroupsUseAnIndependentUnionInBothTools() async throws {
        let metric = #""metric":"event","event":"opened","platform":"app:ios","groups_only":true,\#(versionGroups)"#
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19","",8],["2026-11-19","old",4],["2026-11-19","new",5]]}"#)])
        let daily = await ask("metric_daily", #"{"whole_days":1,\#(metric)}"#)
        let output = try #require(JSONValue.parse(daily.output))
        #expect(output["totalScope"] == "selected")
        #expect(output["groups"]?.items?.first?["sdk"] == "posthog-react-native")
        #expect(output["rows"]?.items?.first == ["2026-11-19", 8, 4, 5])
        let sql = try #require(daily.query)
        #expect(sql.contains("AND \(PostHogQueries.lib) = 'posthog-react-native'"))
        #expect(sql.contains(" IN ('old', 'new') GROUP BY ROLLUP(day, b)") && sql.contains("uniqExact(person_id)"))
        #expect(StubProtocol.seen.count == 1)
        StubProtocol.reset([Self.query: (200, #"{"results":[["",8,5,20,10],["old",4,4,8,7],["new",5,1,12,3]]}"#)])
        let window = await ask("metric_window", #"{"window":"yesterday","order_by":"share",\#(metric)}"#)
        let json = try #require(JSONValue.parse(window.output))
        #expect(json["rows"]?.items?.first == ["new", 5, 1, 400, 12, 3, 62.5, 20])
        #expect(json["rows"]?.items?.last == ["old", 4, 4, 0, 8, 7, 50, 80])
        #expect(window.query?.contains(" IN ('old', 'new') GROUP BY ROLLUP(b)") == true)
        #expect(StubProtocol.seen.count == 1)
    }

    @Test func defaultScopeKeepsUnmatchedEventsAndSelectedScopeRejectsThem() async throws {
        let broad = #"{"results":[["",11,0],["old",4,0],["new",5,0],["(other)",3,0]]}"#
        StubProtocol.reset([Self.query: (200, broad)])
        let result = await ask("metric_window", #"{"metric":"active_users","platform":"app:all",\#(versionGroups)}"#)
        let json = try #require(JSONValue.parse(result.output))
        #expect(json["totalScope"] == "all" && json["total"]?["current"] == 11)
        #expect(json["definition"]?.string?.contains("missing and unmatched") == true)
        #expect(result.query?.contains(" IN ('old', 'new')") == false)
        for invalid in [broad, #"{"results":[["",11,0],["old",4,0],["new",5,0]]}"#] {
            StubProtocol.reset([Self.query: (200, invalid)])
            let bad = await ask("metric_window", #"{"metric":"active_users","platform":"app:all","groups_only":true,\#(versionGroups)}"#)
            #expect(bad.failure != nil)
        }
    }
}
