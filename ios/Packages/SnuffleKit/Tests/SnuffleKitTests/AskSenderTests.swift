import Foundation
import Testing
@testable import SnuffleKit

private let sender = #"{"property":"$lib","value":"posthog-ios"},{"property":"$app_version","op":"starts_with","value":"3."}"#

@Suite("Sender and event scopes")
struct AskSenderTests {
    @Test func eachFunnelStepKeepsItsOwnLibraryVersionAndPlatform() throws {
        let steps = ["opened", "read", "paid"].map { event in
            #"{"event":"\#(event)","where":[\#(sender)],"platform":"app:ios"}"#
        }.joined(separator: ",")
        let args = try AskToolsTests.read(FunnelTool(), #"{"steps":[\#(steps)],"through_end":true}"#)
        let sql = AskQueries.funnel(steps: args.steps, span: try AskToolsTests.span("2026-11-02", "2026-11-08"),
                                    windowDays: args.windowDays, mode: 1, clock: AskToolsTests.clock,
                                    settings: AskToolsTests.settings, throughEnd: args.throughEnd)
        let conditions = try #require(sql.components(separatedBy: " AS level,").first)
        for pattern in ["iPadOS", "toString(properties.$lib) = 'posthog-ios'", "startsWith(toString(properties.$app_version), '3.')"] {
            #expect(conditions.components(separatedBy: pattern).count - 1 == 3)
        }
    }

    @Test func acceptsOnlyTwoLiteralSenderFieldsAndChecksOtherNamesAgainstTheEvent() throws {
        for clause in [
            #"{"property":"$lib","value":3}"#, #"{"property":"$lib","value":" "}"#,
            #"{"property":"$lib","value":"posthog","op":"starts_with"}"#, #"{"property":"$lib","value":"ios","op":"!="}"#,
            #"{"property":"$app_version","value":"3.*"}"#, #"{"property":"$app_version","value":"3.x"}"#,
            #"{"property":"$app_version","value":3,"op":"starts_with"}"#, #"{"property":"$app_version","value":""}"#,
            #"{"property":"$person_id","value":"a"}"#, #"{"property":"deck","value":"","op":"starts_with"}"#,
            #"{"property":"deck","value":"x","starts_with":true}"#
        ] {
            #expect(throws: ToolInvalid.self) { try AskPropertiesTests.filters(#"{"where":[\#(clause)]}"#) }
        }
        let filters = try AskPropertiesTests.filters(#"{"where":[\#(sender)]}"#)
        #expect(!filters.needsCatalog)
        let catalog = AskPropertiesTests.catalog
        for name in ["score", "passed", "user_ref", "app_version"] {
            let clause = AskFilter(property: name, op: .startsWith, value: .text("1"))
            #expect(throws: ToolInvalid.self) { try catalog.check([clause]) }
        }
        let prefix = "a'b"
        let mixed = filters + [AskFilter(property: "deck", op: .startsWith, value: .text(prefix))]
        #expect(mixed.needsCatalog)
        let sql = AskQueries.sends(of: "a", try catalog.check(mixed))
        #expect(sql.contains("startsWith(toString(properties['deck']), \(PostHogQueries.literal(prefix)))"))
        #expect(sql.contains("startsWith(toString(properties.$app_version), '3.')"))
        #expect(sql.contains("toString(properties.$lib) = 'posthog-ios'"))
        #expect(AskToolsTests.refusal("funnel", #"{"steps":["a","b"],"through_end":"true"}"#) != nil)
        #expect(AskToolsTests.refusal("funnel", #"{"steps":["a",{"event":"b","platform":12}]}"#) != nil)
        #expect(AskToolsTests.refusal("funnel", #"{"steps":["a",{"event":"b","sdk":"other"}]}"#) != nil)
    }

    @Test func demoOnlyFiltersOnRecordedProperties() async throws {
        let project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        for (name, args) in [
            ("metric_daily", #"{"metric":"event","event":"review_finished","where":[\#(sender)]}"#),
            ("metric_window", #"{"metric":"new_users","where":[\#(sender)]}"#),
            ("property_stats", #"{"event":"review_finished","property":"score","where":[\#(sender)]}"#),
            ("retention", #"{"start_where":[\#(sender)],"use_activity":true}"#),
            ("funnel", #"{"steps":["a",{"event":"b","where":[\#(sender)]}]}"#),
            ("funnel", #"{"steps":["a",{"event":"b","platform":"app:ios"}]}"#),
            ("funnel", #"{"steps":["a","b"],"through_end":true}"#)
        ] {
            let result = await AskToolsTests.demo(name, args, project: project)
            #expect(JSONValue.parse(result.output)?["error"] == "invalid")
            #expect(result.query == nil && result.visual == nil)
        }
        let query = #""metric":"event","event":"review_finished","where":[{"property":"deck""#
        let prefix = await AskToolsTests.demo("metric_window", #"{\#(query),"op":"starts_with","value":"Kanji"}]}"#, project: project)
        let exact = await AskToolsTests.demo("metric_window", #"{\#(query),"value":"Kanji N4"}]}"#, project: project)
        let total = try #require(JSONValue.parse(prefix.output)?["total"])
        #expect(total == JSONValue.parse(exact.output)?["total"])
        #expect((total["current"]?.int ?? 0) > 0)
    }

    @Test(arguments: [MetricSettings.signupEvent, "note_created"])
    func implicitAndExplicitEntryCountTheSamePeople(_ event: String) async throws {
        var project = try #require(DemoWorld.projects.first { $0.id == DemoWorld.lumenId })
        project.metrics.newUsers = .event(event)
        func read(_ name: String, _ arguments: String) async throws -> JSONValue {
            let result = await AskToolsTests.demo(name, arguments, project: project)
            let value = try #require(JSONValue.parse(result.output))
            try #require(value["error"] == nil)
            return value
        }
        let implicit = try await read("retention", #"{"period":"day","use_activity":true}"#)
        let explicit = try await read("retention", #"{"period":"day","use_activity":true,"start":"\#(event)"}"#)
        #expect(implicit["rows"] == explicit["rows"])
        #expect(implicit["returnedPeople"] == explicit["returnedPeople"])
        #expect(implicit["averageOverPeople"] == explicit["averageOverPeople"])
        let people = #""metric":"event","event":"\#(event)","count":"people""#
        let times = #""metric":"event","event":"\#(event)","count":"times""#
        let daily = try await read("metric_daily", #"{"metric":"new_users","whole_days":5}"#)
        let named = try await read("metric_daily", #"{\#(people),"whole_days":5}"#)
        let sent = try await read("metric_daily", #"{\#(times),"whole_days":5}"#)
        #expect(daily["rows"] == named["rows"])
        #expect((named["rows"] == sent["rows"]) == (event == MetricSettings.signupEvent))
        for window in ["today", "last_7_days", "yesterday"] {
            let selected = #""window":"\#(window)","platform":"ios""#
            let baseline = try await read("metric_window", #"{"metric":"new_users",\#(selected)}"#)
            let users = try await read("metric_window", #"{\#(people),\#(selected)}"#)
            let sends = try await read("metric_window", #"{\#(times),\#(selected)}"#)
            for period in ["current", "previous"] {
                let total = try #require(users["total"]?[period]?.int)
                let count = try #require(sends["total"]?[period]?.int)
                #expect(total > 0 && total <= count)
                #expect((total == count) == (event == MetricSettings.signupEvent))
                #expect(baseline["total"]?[period]?.int == total)
                #expect(users["total"]?[period + "Events"]?.int == count)
            }
        }
    }
}

extension LiveProviderTests {
    @Test func senderOnlySkipsPropertySamplingButCustomAppVersionNeedsItsOwnCatalog() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19",17]]}"#)])
        let result = await ask("metric_daily", #"{"metric":"event","event":"clip_saved","whole_days":1,"where":[\#(sender)]}"#)
        let definition = try #require(JSONValue.parse(result.output)?["definition"]?.text)
        #expect(definition.contains("$lib") && !definition.contains("across reporting SDKs") && !definition.contains("no SDK filter"))
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_daily"])
        StubProtocol.reset([
            Self.query + "#snuffle_ask_property_names": (200, #"{"results":[{"property":"app_version","sample_count":3,"sample_values":["stable"]},{"property":"result","sample_count":2,"sample_values":["ok"]}]}"#),
            Self.query + "#snuffle_ask_properties": (200, #"{"results":[["app_version",10,3,0,[],10,0,0,0],["result",10,2,0,[],10,0,0,0]]}"#),
            Self.query: (200, #"{"results":[["",10,5,15,9],["ok",10,5,15,9]]}"#)
        ])
        let window = await ask("metric_window", #"{"metric":"event","event":"clip_saved","property":"result","platform":"app:ios","where":[\#(sender),{"property":"app_version","value":"stable"}]}"#)
        let sql = try #require(window.query)
        #expect(sql.contains("properties.$lib") && sql.contains("iPadOS") && sql.contains("properties['result']"))
        #expect(sql.contains("toString(properties['app_version']) = 'stable'"))
        #expect(sql.contains("startsWith(toString(properties.$app_version), '3.')"))
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_property_names", "snuffle_ask_properties", "snuffle_ask_window"])
    }

    @Test func eachStepHasIndependentSenderAndEntryEndCanCapAllSteps() async throws {
        let steps = #""steps":[{"event":"opened","where":[\#(sender)],"platform":"app:ios"},{"event":"read","where":[],"platform":null},"paid"]"#
        let end = try AskToolsTests.span("2026-11-12", "2026-11-18").end
        for cap in [true, false] {
            StubProtocol.reset([
                "us.posthog.com/api/projects/42/": (200, #"{"timezone":"UTC","week_start_day":1}"#),
                Self.query: (200, #"{"results":[["2026-11-16",10,8,6]]}"#)
            ])
            let result = await ask("funnel", #"{\#(steps),"from":"2026-11-12","to":"2026-11-18","through_end":\#(cap)}"#)
            let sql = try #require(result.query)
            #expect(sql.contains("windowFunnel(604800)(toDateTime(timestamp), (event = 'opened'"))
            #expect(sql.contains("iPadOS") && sql.contains("startsWith(toString(properties.$app_version), '3.')"))
            #expect(sql.contains(", event = 'read', event = 'paid')"))
            #expect(sql.contains("timestamp < \(PostHogQueries.at(cap ? end : AskToolsTests.now)) AND event IN"))
            let json = try #require(JSONValue.parse(result.output))
            #expect(json["steps"]?.items?.first?.text?.contains("platform = 'app:ios'") == true)
            #expect(json["observationComplete"] == .bool(cap) && json["throughEnd"] == .bool(cap))
            #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_funnel"])
        }
    }
}
