import Foundation
import Testing
@testable import SnuffleKit

struct AskMetricComparisonTests {
    @Test func anchorsUseProjectDatesBoundedOnBothSides() throws {
        func span(_ json: String, now: Date = AskToolsTests.now, zone: TimeZone = .gmt) throws -> AskSpan {
            let input = try AskToolsTests.read(MetricDailyTool(), json)
            return try AskSpan.resolve(input.range, defaultDays: 14, now: now, zone: zone)
        }
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(ISO8601.parse("2026-03-10T03:00:00Z")) // March 9 locally
        let crossing = try span(#"{"metric":"new_users","anchor_day":"2026-03-07"}"#, now: now, zone: zone)
        #expect(crossing.first.description == "2026-03-06" && crossing.last.description == "2026-03-08")
        #expect(crossing.partialDay == nil && crossing.end.timeIntervalSince(crossing.start) == 71 * 3600)
        let from = try span(#"{"metric":"new_users","anchor_day":"2026-11-02","from":"2026-10-31","to":"2026-11-07"}"#)
        #expect(from.first.description == "2026-10-31" && from.last.description == "2026-11-04")
        let to = try span(#"{"metric":"new_users","anchor_day":"2026-11-02","to":"2026-11-03"}"#)
        #expect(to.first.description == "2026-11-01" && to.last.description == "2026-11-03")
        #expect(try span(#"{"metric":"active_users","anchor_day":"2026-10-01"}"#).days == 15)
        #expect(try span(#"{"metric":"active_users","anchor_day":"2026-10-01","side_days":45}"#).days == 91)
        for extra in [#""from":"2026-11-03""#, #""to":"2026-11-02""#, #""whole_days":1"#,
                      #""side_days":0"#, #""side_days":46"#, #""side_days":1.5"#, #""side_days":true"#] {
            #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"new_users","anchor_day":"2026-11-02",\#(extra)}"#) != nil)
        }
        #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"new_users","anchor_day":"2026-02-30"}"#) != nil)
        #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"new_users","side_days":2}"#) != nil)
    }

    @Test func zeroBaselineCannotProduceAPercentAndAmountsKeepTheirCurrency() throws {
        let input = try AskToolsTests.read(MetricDailyTool(), #"{"metric":"revenue","anchor_day":"2026-11-12","side_days":1}"#)
        let span = try AskSpan.resolve(input.range, defaultDays: 14, now: AskToolsTests.now, zone: .gmt)
        var project = AskToolsTests.project(metrics: AskToolsTests.settings)
        project.posthog?.baseCurrency = "KWD"
        let result = AskOutput.daily(.init(total: [span.last: 25.125]), measure: input.measure, project: project,
                                     span: span, breakdown: .none, platform: nil, query: nil)
        let summary = try #require(JSONValue.parse(result.json.text)?["summary"])
        let comparison = try #require(summary["comparison"])
        #expect(comparison["before"]?["averageWholeDay"] == 0 && comparison["after"]?["averageWholeDay"] == 25.125)
        #expect(comparison["changePercent"] == nil && comparison["delta"] == 25.125)
        #expect(summary["sum"] == nil && summary["averageWholeDay"] == nil)
        let thread = AskEvidenceTests.thread([.init(callId: "a", name: "metric_daily", arguments: [:],
                                                    output: result.json.text, source: .posthog, projectId: project.id)])
        let answer = AskAnswer(answer: "Average", cards: [
            .init(label: "Average", value: 25.125, format: "money", previous: 0, previousLabel: "Wrong date", source: "posthog",
                  callId: "r1.summary.comparison.after.averageWholeDay", previousCallId: "r1.summary.comparison.before.averageWholeDay"),
            .init(label: "Delta", value: 25.125, format: "money", source: "posthog", callId: "r1.summary.comparison.delta"),
            .init(label: "Days", value: 1, source: "posthog", callId: "r1.summary.comparison.after.days")
        ])
        let cards = answer.verified(in: thread).cards
        #expect(cards.count == 2 && cards.last?.field == "summary.comparison.delta")
        #expect(cards.first?.currency == "KWD" && cards.first?.previous == 0)
        #expect(cards.first?.period?.from == "2026-11-13" && cards.first?.previousPeriod?.to == "2026-11-11")
        #expect(cards.first?.comparisonLabel == cards.first?.previousPeriod?.label)
    }

    @Test func truncatedGroupsHaveASignedGapAndUnknownMissingCount() throws {
        var read = AskOutput.Window(current: 31, previous: 19)
        read.rows = (1...16).map { ("v\($0)", 2, 2) }
        let measure = AskMeasure(.activeUsers)
        read.rank(measure)
        let check = try #require(read.groupCheck)
        #expect(check["truncated"] == true)
        #expect(check["current"]?["shownSum"] == 30 && check["current"]?["minusTotal"] == -1)
        #expect(check["previous"]?["minusTotal"] == 11 && check["current"]?["missing"] == .null)
        let body = AskJSON.obj(["rows": .array(read.rows.map { _ in .string(String(repeating: "x", count: 50)) }),
                                "groupCheck": check])
        let fitted = try #require(JSONValue.parse(body.fitted(to: 500)))
        #expect(fitted["truncated"] == true && fitted["groupCheck"] == nil)
    }
}

extension LiveProviderTests {
    @Test func oneReadExcludesTheAnchorFromBothMeansAndCountsSilentDays() async throws {
        let rows = #"{"results":[["2026-11-15","",10],["2026-11-15","ios",4],["2026-11-17","",2000],["2026-11-18","",8],["2026-11-19","",7]]}"#
        StubProtocol.reset([Self.query: (200, rows)])
        let result = await ask("metric_daily", #"{"metric":"active_users","breakdown":"platform","anchor_day":"2026-11-17","to":"2026-11-20"}"#)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_daily"])
        let output = try #require(JSONValue.parse(result.output))
        let lines = try #require(output["rows"]?.items)
        try #require(lines.count == 5)
        #expect(lines[1] == ["2026-11-16", 0, 0] && lines[2] == ["2026-11-17", 2000, 0])
        #expect(output["partialDay"] == nil && output["summary"]?["series"] == "total")
        let comparison = try #require(output["summary"]?["comparison"])
        #expect(comparison["excludedDay"] == "2026-11-17")
        #expect(comparison["before"] == ["from": "2026-11-15", "to": "2026-11-16", "days": 2, "averageWholeDay": 5])
        #expect(comparison["after"] == ["from": "2026-11-18", "to": "2026-11-19", "days": 2, "averageWholeDay": 7.5])
        #expect(comparison["delta"] == 2.5 && comparison["changePercent"] == 50)
    }

    @Test func comparisonRequiresAnElapsedDayAndValidDailyTotals() async throws {
        StubProtocol.reset([:])
        let tooSoon = await ask("metric_daily", #"{"metric":"active_users","anchor_day":"2026-11-19"}"#)
        #expect(JSONValue.parse(tooSoon.output)?["error"] == "invalid" && StubProtocol.seen.isEmpty)
        for rows in [#"["2026-11-18","ios",12]"#, #"["2026-11-18","",null]"#, #"["2026-11-18","",1],["2026-11-18","",2]"#,
                     #"["2026-11-18","",true]"#, #"["2026-11-18","",1.5]"#] {
            StubProtocol.reset([Self.query: (200, #"{"results":[\#(rows)]}"#)])
            let bad = await ask("metric_daily", #"{"metric":"active_users","breakdown":"platform","anchor_day":"2026-11-17"}"#)
            #expect(bad.failure != nil && bad.visual == nil)
        }
    }

    @Test func groupSumsCannotReplaceIndependentDistinctTotals() async throws {
        let rows = #"{"results":[["",11,10,50,25],["alpha",9,6,30,15],["beta",6,4,17,10],["(none)",2,0,3,0]]}"#
        StubProtocol.reset([Self.query: (200, rows)])
        let result = await ask("metric_window", #"{"metric":"event","event":"opened","breakdown":"app_version","order_by":"events"}"#)
        #expect(StubProtocol.seen.compactMap(StubProtocol.queryName) == ["snuffle_ask_window"])
        let output = try #require(JSONValue.parse(result.output))
        let check = try #require(output["groupCheck"])
        #expect(check["truncated"] == false && output["total"]?["current"] == 11)
        #expect(check["current"] == ["shownSum": 17, "minusTotal": 6, "missing": 2])
        #expect(check["previous"] == ["shownSum": 10, "minusTotal": 0, "missing": 0])
        #expect(output["note"]?.string?.contains("extra group memberships") == true)
        StubProtocol.reset([Self.query: (200, #"{"results":[["",11,10],["alpha",11,10]]}"#)])
        var first = project
        first.metrics.newUsers = .firstSeen
        let unique = await ask("metric_window", #"{"metric":"new_users","breakdown":"app_version"}"#, project: first)
        #expect(JSONValue.parse(unique.output)?["note"]?.string?.contains("first event") == true)
        let times = await ask("metric_window", #"{"metric":"pageviews","breakdown":"platform"}"#)
        #expect(JSONValue.parse(times.output)?["groupCheck"] == nil)
        StubProtocol.reset([Self.query: (200, #"{"results":[["",11,10],["alpha",11,null]]}"#)])
        let malformed = await ask("metric_window", #"{"metric":"active_users","breakdown":"platform"}"#)
        #expect(malformed.failure != nil && malformed.visual == nil)
    }
}
