import Foundation
import Testing
@testable import SnuffleKit

struct AskGroupedMetricsTests {
    private let project = AskToolsTests.project()
    private let now = AskToolsTests.now

    @Test func groupsAreDisjointBoundedAndLiteral() throws {
        func call(_ values: [String], label: String = "old", dimension: String = "app_version") -> String {
            let args: JSONValue = [
                "metric": "active_users", "breakdown": .string(dimension),
                "groups": [["label": .string(label), "values": .array(values.map(JSONValue.string))]]
            ]
            return args.json
        }
        for values in [[], [""], [" "], ["*"], ["a*b"], Array(repeating: "x", count: 13)] {
            #expect(AskToolsTests.refusal("metric_daily", call(values)) != nil)
        }
        for values in [["1.*", "1.2.*"], ["1.2", "1.*"]] {
            let family = try AskToolsTests.read(MetricDailyTool(), call(values)).measure.groups
            #expect(family == [AskGroup(label: "old", values: ["1.*"])])
        }
        #expect(AskToolsTests.refusal("metric_window", call(["3.*"], dimension: "platform")) != nil)
        for label in ["", " ", "total", "(none)", "(other)"] {
            #expect(AskToolsTests.refusal("metric_daily", call(["3.*"], label: label)) != nil)
        }
        #expect(AskToolsTests.refusal("metric_daily", #"{"metric":"active_users","breakdown":"app_version","groups":[{"label":"v","values":[3]}]}"#) != nil)
        let grouped = try AskToolsTests.read(MetricDailyTool(), call(["1.*", "2.1"], label: "L'été")).measure.groups
        #expect(AskGroup.name("1.23", groups: grouped) == "L'été")
        #expect(AskGroup.name("2.1", groups: grouped) == "L'été")
        #expect(AskGroup.name("2.10", groups: grouped) == AskQueries.other)
        #expect(AskGroup.name(AskQueries.missing, groups: grouped) == AskQueries.missing)
        #expect(AskGroup.expression("dim", groups: grouped).contains(PostHogQueries.literal("L'été")))
    }

    @Test func shareUsesAnIndependentDenominatorForOverlappingGroups() throws {
        var measure = AskMeasure(.event, event: "viewed")
        measure.order = .share
        let rows = AskOutput.Window(current: 3, previous: 0, rows: [("A", 2, 0), ("B", 2, 0)])
        let result = try window(rows, measure)
        let body = try #require(JSONValue.parse(result.json.text))
        #expect(body["columns"] == ["platform", "current", "previous", "changePercent", "currentSharePercent", "previousSharePercent"])
        #expect(body["rows"]?.items?.first == ["A", 2, 0, .null, 66.7, .null])
        #expect(body["rows"]?.items?.last == ["B", 2, 0, .null, 66.7, .null])
        #expect(result.visual?.unit == .percent && result.visual?.points.first?.value == 66.7)
        #expect(result.visual?.text(66.7) == Format.percent(0.667))
        let zero = try window(.init(current: 3, previous: 0, rows: [("A", 3, 0), ("B", 0, 0)]), measure)
        #expect(zero.visual?.points.map(\.value) == [100, 0])
    }

    @Test func theSameLabelCannotBridgeDifferentDefinitions() throws {
        let id = UUID()
        func reading(_ call: String, version: String, value: Int) -> AskThread.Step {
            let output: JSONValue = [
                "metric": "active_users", "breakdown": "app_version",
                "groups": [["label": "old", "values": [.string(version)]]],
                "summary": ["groups": [["label": "old", "averageWholeDay": .number(Double(value))]]]
            ]
            return .init(callId: call, name: "metric_daily", arguments: [:], output: output.json, source: .posthog, projectId: id)
        }
        var thread = AskEvidenceTests.thread([reading("a", version: "1.*", value: 10), reading("b", version: "2.*", value: 8)])
        let raw = #"{"answer":"10[1]","cards":[{"label":"old","format":"number","value":10,"previous":8,"source":"posthog","callId":"r1.summary.groups.0.averageWholeDay","previousCallId":"r2.summary.groups.0.averageWholeDay"}]}"#
        let answer = try #require(AskAnswer.read(raw, pages: [:]))
        let single = try #require(answer.verified(in: thread).cards.first)
        #expect(single.field == "summary.groups.0.averageWholeDay" && single.previous == nil)
        thread.steps[1] = reading("b", version: "1.*", value: 8)
        #expect(answer.verified(in: thread).cards.first?.previous == 8)
    }

    @Test func groupsAlsoApplyToTheEventPropertyBeforeRollup() throws {
        let args = try AskToolsTests.read(MetricWindowTool(), #"{"metric":"event","event":"completed","property":"source","groups":[{"label":"social","values":["share","social/*"]}],"order_by":"growth"}"#)
        let scan = try #require(AskQueries.scan(args.measure, settings: project.metrics))
        let pair = try AskWindowPair.resolve(.last7, range: AskRange(), clock: AskToolsTests.clock)
        let query = AskQueries.window(scan, settings: project.metrics, pair: pair, breakdown: args.breakdown, platform: nil, includeEventCounts: true)
        #expect(query.contains("multiIf(") && query.contains("'social/'") && query.contains("uniqExactIf(person_id"))
        #expect(query.contains("previous > 0 DESC") && query.contains("current / nullIf(previous, 0) DESC"))
        #expect(!query.contains("sum(current)") && query.hasSuffix("LIMIT 17"))
    }

    @Test func contributionsCanExceedOneHundredButCannotDivideByZero() throws {
        var measure = AskMeasure(.orders)
        measure.order = .increase
        var rows = AskOutput.Window(current: 120, previous: 100, rows: [("A", 100, 60), ("B", 20, 40)])
        let delivered = try window(rows, measure)
        let body = try #require(JSONValue.parse(delivered.json.text))
        #expect(body["total"]?["delta"] == 20)
        #expect(body["rows"]?.items?.first?.items?.suffix(2) == [40, 200])
        #expect(body["rows"]?.items?.last?.items?.suffix(2) == [-20, -100])
        rows.current = 100
        rows.rows[0].current = 80
        let flat = try window(rows, measure)
        #expect(JSONValue.parse(flat.json.text)?["rows"]?.items?.first?.items?.last == .null)
        measure = AskMeasure(.activeUsers)
        measure.order = .decrease
        #expect(try !window(rows, measure).json.text.contains("contributionPercent"))
    }

    @Test func ratesAreRankedBeforeLimitingAndCarryTheirSampleSize() throws {
        let property = EventProperty(name: "passed", kind: .boolean, sends: 1010, distinctValues: 2, rare: 0, top: [])
        let span = try AskToolsTests.span("2026-11-10", "2026-11-16")
        let query = AskQueries.propertyStats(event: "review", property: property, filters: [], by: "deck", span: span, order: .rate)
        #expect(query.contains("countIf(v = 'true') / nullIf(count(), 0) DESC"))
        #expect(query.hasSuffix("LIMIT 17"))
        let rows: [[JSONValue]] = [
            ["", 1010, 600, 0, 0, 0, 0, 0, 109, 0],
            ["big", 1000, 580, 0, 0, 0, 0, 0, 100, 0],
            ["small", 10, 8, 0, 0, 0, 0, 0, 9, 0]
        ]
        #expect(PropertyStats.read(rows, buckets: false).rows.first?.value == "big")
        let ranked = PropertyStats.read(rows, buckets: false, order: .rate)
        let result = AskOutput.propertyStats(ranked, event: "review", property: property, filters: [], by: "deck",
                                             project: project, span: span, query: query)
        #expect(JSONValue.parse(result.json.text)?["rows"]?.items?.first == ["small", 10, 8, 9, 90])
        #expect(result.visual?.unit == .percent && result.visual?.points.map(\.value) == [90, 10])
    }

    @Test func funnelUsesThePreviousStepAndChecksTheObservationHorizon() throws {
        func funnel(_ counts: [Int], last: String) throws -> JSONValue {
            let span = try AskToolsTests.span("2026-11-01", last)
            let value = AskOutput.funnel([(span.first, counts)], steps: ["opened", "started", "finished"], project: project,
                                         span: span, windowDays: 7, byWeek: false, mondays: true, now: now, query: nil)
            return try #require(JSONValue.parse(value.json.text))
        }
        let early = try funnel([50, 25, 5], last: "2026-11-07")
        #expect(early["observationComplete"] == true && early["note"] == nil)
        #expect(early["total"]?["stepBase"] == [50, 50, 25])
        #expect(early["total"]?["stepPercent"] == [100, 50, 20])
        #expect(early["total"]?["notYetReached"] == [0, 25, 20])
        #expect(early["total"]?["conversionPercent"] == 10)
        let recent = try funnel([5, 0, 0], last: "2026-11-19")
        #expect(recent["observationComplete"] == false && recent["note"] != nil)
        #expect(recent["total"]?["stepPercent"] == [100, 0, .null])
        let empty = try funnel([0, 0, 0], last: "2026-11-07")
        #expect(empty["total"]?["stepPercent"] == [.null, .null, .null])
        #expect(empty["total"]?["conversionPercent"] == .null)
    }

    private func window(_ rows: AskOutput.Window, _ measure: AskMeasure) throws -> AskOutcome {
        let pair = try AskWindowPair.resolve(.last7, range: AskRange(), clock: AskToolsTests.clock)
        return AskOutput.window(rows, measure: measure, project: project, window: .last7, pair: pair, breakdown: .platform,
                                platform: nil, now: now, query: nil)
    }
}

extension LiveProviderTests {
    @Test func revenueRanksProductsEvenWhenTheyLaunchedOrDisappeared() async throws {
        var shop = project
        shop.metrics.revenue = .posthogEvent(event: "paid", valueProperty: "amount")
        for order in ["increase", "decrease"] {
            let up = order == "increase"
            let rows = up ? #"["launch",70,0],["gone",0,50]"# : #"["gone",0,50],["launch",70,0]"#
            StubProtocol.reset([Self.query: (200, #"{"results":[["",70,50],\#(rows)]}"#)])
            let result = await ask("metric_window", #"{"metric":"revenue","breakdown":"product","order_by":"\#(order)"}"#, project: shop)
            let sql = try #require(result.query)
            #expect(sql.components(separatedBy: "ifNull(sumIf(toFloat(properties['amount'])").count == 3)
            #expect(sql.components(separatedBy: "AND isNull(toFloat(properties['amount']))").count == 3)
            #expect(sql.contains(up ? "toFloat(current) - toFloat(previous)" : "toFloat(previous) - toFloat(current)"))
            #expect(sql.hasSuffix("LIMIT 17") && StubProtocol.seen.count == 1)
            let body = try #require(JSONValue.parse(result.output))
            #expect(body["total"]?["delta"] == 20 && body["currency"] == .null)
            let expected: JSONValue = up ? ["launch", 70, 0, .null, 70, 350] : ["gone", 0, 50, -100, -50, -250]
            #expect(body["rows"]?.items?.first == expected)
        }
    }

    @Test func invalidPaymentAmountsCannotBecomeZero() async throws {
        var shop = project
        shop.metrics.revenue = .posthogEvent(event: "paid", valueProperty: "amount")
        let cases = [
            ("metric_window", #"{"metric":"revenue"}"#, #"[null,12]"#),
            ("metric_window", #"{"metric":"revenue","breakdown":"product"}"#, #"["",3,2],["bad",3,null]"#),
            ("metric_daily", #"{"metric":"revenue"}"#, #"["2026-11-19",null]"#),
            ("metric_daily", #"{"metric":"revenue","breakdown":"country"}"#, #"["2026-11-19","",2],["2026-11-19","bad","NaN"]"#),
            ("revenue_breakdown", #"{"days":1,"to":"2026-11-19"}"#, #"["2026-11-19","DE","Monthly",null,null,null,null,null,null,2,null]"#)
        ]
        for (tool, args, row) in cases {
            StubProtocol.reset([Self.query: (200, #"{"results":[\#(row)]}"#)])
            let result = await ask(tool, args, project: shop)
            #expect(result.failure != nil && result.visual == nil)
            #expect(result.output.contains("Missing or invalid payment amount"))
        }
        StubProtocol.reset([Self.query: (200, #"{"results":[]}"#)])
        let daily = await ask("metric_daily", #"{"metric":"revenue","breakdown":"country","whole_days":1}"#, project: shop)
        #expect(daily.query?.contains("if(countIf(isNull(value)) > 0, NULL, sum(value))") == true)
        #expect(JSONValue.parse(daily.output)?["rows"]?.items?.first == ["2026-11-19", 0])
        let ordinary = PostHogQueries.salesDays(event: "paid", valueProperty: "amount", clock: AskToolsTests.clock, days: 30)
        let onlyAsked = PostHogQueries.salesDays(event: "paid", valueProperty: "amount", clock: AskToolsTests.clock, comparing: (1..<2, 8..<9))
        #expect(!ordinary.contains("countIf(") && onlyAsked.contains("countIf(isNull(toFloat(properties['amount'])))"))
        #expect(onlyAsked.contains(" OR ") && onlyAsked.contains("timestamp >= \(PostHogQueries.at(AskToolsTests.clock.historyStart(days: 9)))"))
    }

    @Test func omittedPeopleAreNeverShownAsAnAddedRemainder() async throws {
        let rows: [[JSONValue]] = [["2026-11-19", "", 10]]
            + (1...9).map { ["2026-11-19", .string("v\($0)"), .number(Double($0))] }
        let response: JSONValue = ["results": .array(rows.map(JSONValue.array))]
        StubProtocol.reset([Self.query: (200, response.json)])
        let result = await ask("metric_daily", #"{"metric":"active_users","breakdown":"app_version","whole_days":1}"#)
        let body = try #require(JSONValue.parse(result.output))
        #expect(body["more"] == true)
        #expect(body["columns"] == ["day", "total", "v9", "v8", "v7", "v6", "v5", "v4", "v3", "v2"])
        #expect(body["rows"]?.items?.first == ["2026-11-19", 10, 9, 8, 7, 6, 5, 4, 3, 2])
        #expect(result.query?.contains("sum(value) AS value") == false)
        #expect(StubProtocol.seen.count == 1)
    }

    @Test func groupedWindowsPreserveEmptyGroupsWithoutRankingUndefinedGrowthFirst() async throws {
        let groups = #""groups":[{"label":"old","values":["1.*"]},{"label":"new","values":["2.*"]},{"label":"beta","values":["3.*"]}]"#
        func request(_ order: String) async -> AskToolResult {
            await ask("metric_window", #"{"metric":"active_users","breakdown":"app_version","order_by":"\#(order)",\#(groups)}"#)
        }
        let response = #"{"results":[["",101,4],["new",100,0],["old",3,2],["(none)",1,2]]}"#
        for order in ["current", "growth", "share"] {
            StubProtocol.reset([Self.query: (200, response)])
            let result = await request(order)
            let body = try #require(JSONValue.parse(result.output))
            #expect(body["total"]?["current"] == 101)
            let rows = try #require(body["rows"]?.items)
            #expect(rows.first?.items?.first?.string == (order == "growth" ? "old" : "new"))
            let empty = try #require(rows.first { $0.items?.first == "beta" }?.items)
            #expect(Array(empty.prefix(4)) == ["beta", 0, 0, .null])
            #expect(rows.contains { $0.items?.first == "(none)" })
            if order == "share" { #expect(rows.first?.items?.suffix(2) == [99, 0]) }
        }
        for invalid in [#"{"results":[["",6,0],["stray",6,0]]}"#, #"{"results":[["",6,0],["",6,0]]}"#] {
            StubProtocol.reset([Self.query: (200, invalid)])
            let result = await request("current")
            #expect(result.failure != nil && result.visual == nil)
        }
    }

    @Test func groupsVersionsBeforeDistinctCountingInOneQuery() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[["2026-11-19","",8],["2026-11-19","new",5],["2026-11-19","old",4],["2026-11-19","(none)",1]]}"#)])
        let result = await ask("metric_daily", #"{"metric":"active_users","breakdown":"app_version","whole_days":1,"groups":[{"label":"old","values":["1.*","2.*"]},{"label":"new","values":["3.*"]},{"label":"beta","values":["4.*"]}]}"#)
        let sql = try #require(result.query)
        #expect(sql.contains("multiIf(") && sql.contains("startsWith(") && sql.contains("'2.'"))
        #expect(sql.contains("uniqExact(") && sql.contains("GROUP BY ROLLUP(day, b)") && !sql.contains("sum(value)"))
        #expect(StubProtocol.seen.count == 1)
        let body = try #require(JSONValue.parse(result.output))
        #expect(body["columns"] == ["day", "total", "old", "new", "beta", "(none)"])
        #expect(body["rows"]?.items?.first == ["2026-11-19", 8, 4, 5, 0, 1])
        #expect(body["summary"]?["groups"]?.items?.compactMap { $0["averageWholeDay"]?.int } == [4, 5, 0])
    }

    @Test func noWindowTotalDoesNotMeanZeroPeople() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[["web",5,4],["ios",6,4]]}"#)])
        let result = await ask("metric_window", #"{"metric":"active_users","breakdown":"platform","order_by":"share"}"#)
        #expect(result.failure != nil && result.visual == nil)
    }

    @Test func eventFrequencyAndPeopleRankByDifferentQuantities() async throws {
        StubProtocol.reset([Self.query: (200, #"{"results":[["",10,5,25,10],["tiny",2,0,10,0],["large",9,5,15,10]]}"#)])
        let result = await ask("metric_window", #"{"metric":"event","event":"lesson_finished","breakdown":"platform","order_by":"events_per_person"}"#)
        let sql = try #require(result.query)
        #expect(sql.contains("current_events / nullIf(current, 0) DESC") && sql.hasSuffix("LIMIT 17"))
        let body = try #require(JSONValue.parse(result.output))
        #expect(body["rows"]?.items?.first == ["tiny", 2, 0, .null, 10, 0, 5, .null])
        #expect(body["rows"]?.items?.last?.items?.suffix(2) == [1.67, 2])
        #expect(result.visual?.points.map(\.value) == [5, 1.67])
        #expect(StubProtocol.seen.count == 1)
    }
}
