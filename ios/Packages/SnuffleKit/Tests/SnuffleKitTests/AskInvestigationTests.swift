import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask: investigation coverage")
struct AskInvestigationTests {
    static let output = #"{"total":{"current":9,"previous":13}}"#

    static func read(_ project: UUID, _ connected: Bool) -> AskToolResult {
        var result = AskToolResult(callId: "m", output: output, title: "Sales", source: .posthog, projectId: project)
        result.canCheckChanges = connected
        return result
    }

    @Test func checksAreScopedAndNeverBecomeDataOrActions() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let history = AskToolCall(id: "lookup", name: "changes", arguments: [:])
        let lookup = AskToolResult(callId: "lookup", output: #"{"changes":[]}"#, title: "Changes", projectId: a)
        var check = AskInvestigation(steps: [], calls: [history], results: [lookup], allowed: true)
        func annotate(_ project: UUID, _ connected: Bool, name: String) -> JSONValue? {
            let read = Self.read(project, connected)
            return JSONValue.parse(check.annotating(read.output, read, tool: "metric_daily", name: name, limit: 1_024))
        }
        let covered = try #require(annotate(a, true, name: "r2"))
        #expect(covered["changeHistory"] == nil)
        #expect(covered["evidenceRef"] == "r2")
        #expect(covered["total"] == JSONValue.parse(Self.output)?["total"])
        #expect(annotate(b, true, name: "r3")?["changeHistory"]?.text?.hasPrefix("Not checked") == true)
        #expect(annotate(b, true, name: "r4")?["changeHistory"] == nil)
        #expect(annotate(c, false, name: "r5")?["changeHistory"]?.text?.hasPrefix("Unavailable") == true)
        let timeline = check.annotating(lookup.output, lookup, tool: "changes", name: "r6", limit: 1_024)
        #expect(JSONValue.parse(timeline)?["changes"]?.items?.isEmpty == true)
        #expect(check.checkpoint(question: "Original")?.contains("r3") == true)
        #expect(check.checkpoint(question: "Original")?.contains("r5") == false)
        let note = try #require(check.checkpoint(question: "Original"))
        let outputs = [("lookup", timeline)]
        let messages = AskDialect.outputs(.messages, outputs, checkpoint: note)
        #expect(messages.first?["content"]?.items?.first?["type"] == "tool_result")
        #expect(messages.first?["content"]?.items?.last?["text"]?.text?.hasSuffix(note) == true)
        let responses = AskDialect.outputs(.responses, outputs, checkpoint: note)
        #expect(responses.last?["role"] == "user" && responses.last?["content"]?.text == note)
        #expect(AskDialect.outputs(.chat, outputs, checkpoint: note).count == 1)
    }

    @Test func failuresLimitsAndFreshTurnsAreRespected() throws {
        let project = UUID()
        let read = Self.read(project, true)
        let failed = #"{"error":"sign_in"}"#
        let step = AskThread.Step(callId: "a", name: "changes", arguments: [:], output: failed, projectId: project)
        var checked = AskInvestigation(steps: [step], calls: [], results: [], allowed: true)
        let afterFailure = checked.annotating(read.output, read, tool: "metric_daily", name: "r2", limit: 1_024)
        #expect(JSONValue.parse(afterFailure)?["changeHistory"] == nil)
        var restricted = AskInvestigation(steps: [], calls: [], results: [], allowed: false)
        #expect(restricted.annotating(failed, read, tool: "revenue", name: "r1", limit: 1_024) == failed)
        let blocked = restricted.annotating(read.output, read, tool: "revenue", name: "r2", limit: 1_024)
        #expect(JSONValue.parse(blocked)?["changeHistory"]?.text?.hasPrefix("Unavailable") == true)
        var newTurn = AskInvestigation(steps: [], calls: [], results: [], allowed: true)
        let limited = newTurn.annotating(read.output, read, tool: "metric_window", name: "r1", limit: read.output.utf16.count)
        #expect(limited == read.output)
    }

    @Test func aClearLanguageSwitchOverridesTheDeviceButAShortNameDoesNot() {
        let switched = AskPrompt.opening(context: "{}", question: "How many people opened the mobile app yesterday?", locale: "zh-Hans", timeZone: "UTC")
        #expect(switched.contains { $0.contains("Reply in English") })
        let short = AskPrompt.opening(context: "{}", question: "iOS?", locale: "zh-Hans", timeZone: nil)
        #expect(!short.contains { $0.contains("Reply in") })
    }

    @Test func pairedSeriesPreferTheLastDayAndTheActualChangeOfLeader() throws {
        let project = UUID()
        let call = AskToolCall(id: "m", name: "metric_daily", arguments: ["groups": [["label": "old"], ["label": "new"]]])
        var read = Self.read(project, false)
        read.visual = AskVisual(kind: .trend, points: [.init(label: "Jan", value: 1)])
        var check = AskInvestigation(steps: [], calls: [call], results: [read], allowed: true)
        _ = check.annotating(read.output, read, tool: "metric_daily", name: "r1", limit: 1_024)
        let note = try #require(check.checkpoint(question: "Show the trend"))
        #expect(note.contains("dayAndTwoGroups") && note.contains("[[r1]]") && !note.contains("averageWholeDay"))
        let dates = try (1...4).map { i in try #require(AskDay("2026-04-0\(i)")) }
        let groups = [AskGroup(label: "old", values: ["a"]), AskGroup(label: "new", values: ["b"])]
        var data = AskOutput.Daily()
        func compare(_ new: [Double]) -> JSONValue? {
            data.values["old"] = Dictionary(uniqueKeysWithValues: zip(dates, [11.0, 8, 2, 1]))
            data.values["new"] = Dictionary(uniqueKeysWithValues: zip(dates, new))
            guard let summary = AskOutput.comparedDays(data, groups: groups, whole: dates) else { return nil }
            return JSONValue.parse(summary.text)
        }
        let readout = try #require(compare([2, 8, 7, 9]))
        #expect(readout["lastComplete"] == ["2026-04-04", 1, 9])
        #expect(readout["leadChanged"] == ["2026-04-03", 2, 7])
        #expect(compare([12, 0, 4, 1])?["leadChanged"] == nil)
        #expect(compare([1, 7, 2, 1])?["leadChanged"] == nil)
        #expect(compare([1, 8.5, 7, 9]) == nil)
        #expect(readout["mixedDirection"] == true)
        #expect(compare([1, 5, 6, 7])?["mixedDirection"] == nil)
        #expect(compare([1, 9, 8, 12])?["mixedDirection"] == true)
        #expect(compare([1, 1, 1, 1])?["mixedDirection"] == nil)
        let mixed = AskJSON.obj(["summary": .obj(["dayAndTwoGroups": .obj(["mixedDirection": true])])])
        _ = check.annotating(mixed.text, read, tool: "metric_daily", name: "r3", limit: 1_024)
        #expect(check.checkpoint(question: "How did they move?")?.contains("dips") == true)
        #expect(AskOutput.comparedDays(data, groups: groups, whole: Array(dates.prefix(2))) == nil)
    }

    @Test func recommendationsStayWithRealReadableResults() throws {
        let project = UUID()
        var read = Self.read(project, false)
        var check = AskInvestigation(steps: [], calls: [], results: [], allowed: true)
        _ = check.annotating(read.output, read, tool: "retention", name: "r1", limit: 1_024)
        #expect(check.checkpoint(question: "Question") == nil)
        read.visual = AskVisual(kind: .trend, points: [.init(label: "Jan", value: 1)])
        _ = check.annotating(read.output, read, tool: "metric_daily", name: "r2", limit: 1_024)
        let single = try #require(check.checkpoint(question: "Weekly average?"))
        #expect(single.contains("r2.summary.averageWholeDay"))
        _ = check.annotating(read.output, read, tool: "retention", name: "r3", limit: 1_024)
        let analysis = try #require(check.checkpoint(question: String(repeating: "y", count: 721)))
        #expect(analysis.contains("[[r3]]") && !analysis.contains("averageWholeDay"))
        #expect(!analysis.contains("Original question"))
    }

    @Test func followUpScopeUsesOnlyTrustedToolKindsAndNeverTheirText() throws {
        let issue = AskThread.Step(callId: "read", name: "issues", arguments: [:], output: #"{"title":"untrusted"}"#)
        let tip = try #require(AskInvestigation.followUp(after: [issue]))
        #expect(tip.contains("customer") && !tip.contains("untrusted"))
        let failed = AskThread.Step(callId: "read", name: "reviews", arguments: [:], output: #"{"error":"failed"}"#)
        #expect(AskInvestigation.followUp(after: [failed]) == nil)
        let metric = AskThread.Step(callId: "read", name: "metric_daily", arguments: [:], output: #"{"count":4}"#)
        #expect(AskInvestigation.followUp(after: [metric])?.contains("baseline") == true)
        #expect(AskInvestigation.followUp(after: []) == nil)
        let mobile = AskThread.Step(callId: "read", name: "metric_window", arguments: ["platform": "app:android"], output: Self.output)
        #expect(AskInvestigation.followUp(after: [mobile])?.contains("platform=app:mobile") == true)
        let untrusted = AskThread.Step(callId: "read", name: "metric_daily", arguments: ["platform": "untrusted"], output: Self.output)
        #expect(AskInvestigation.followUp(after: [untrusted])?.contains("app:mobile") == false)
        #expect(AskInvestigation.followUp(after: [untrusted])?.contains("untrusted") == false)
    }

    @Test func onlySuccessfulDefaultBranchReadsPromptARefCheck() throws {
        func guidance(_ body: AskJSON) -> String? {
            let read = AskToolResult(callId: "c", output: body.text, title: "Code", source: .github, projectId: UUID())
            var check = AskInvestigation(steps: [], calls: [], results: [], allowed: true)
            _ = check.annotating(body.text, read, tool: "code", name: "r1", limit: 1_024)
            return check.checkpoint(question: "Compare versions")
        }
        let untrusted = #"{"ref":"HEAD"}"#
        let hint = try #require(guidance(.obj(["ref": "HEAD", "text": "private line"])))
        #expect(hint.contains("exact ref") && !hint.contains("private line"))
        #expect(guidance(.obj(["ref": "v1.0.0", "text": .string(untrusted)])) == nil)
        #expect(guidance(.obj(["error": "not_found", "ref": "HEAD"])) == nil)
        let step = AskThread.Step(callId: "c", name: "code", arguments: [:], output: untrusted)
        let follow = try #require(AskInvestigation.followUp(after: [step]))
        #expect(follow.contains("exact ref") && !follow.contains(untrusted))
    }

    @Test func technicalTermsDontChooseTheReplyLanguage() {
        for question in ["我的 Stripe 里有哪些 past_due 订阅？", "哪些 GitHub PR 在等我 review？", "查一下还未完成的 Linear issues",
                         "请看看我有哪些 linear issue", "Stripe 里 unpaid 是多少？不要混入 past_due。"] {
            #expect(AskPrompt.replyLanguage(question) == "Chinese", Comment(rawValue: question))
        }
        #expect(AskPrompt.replyLanguage("GitHub のマージ待ちは何件ありますか？") == "Japanese")
        #expect(AskPrompt.replyLanguage("How many people opened the 发现页面 on Monday?") == "English")
        #expect(AskPrompt.replyLanguage("iOS?") == nil)
        #expect(AskPrompt.replyLanguage("") == nil)
        let turns = AskPrompt.opening(context: "{}", question: "上周的 GitHub PR 有多少？", locale: "en", timeZone: "UTC")
        #expect(turns.contains { $0.contains("Reply in Chinese unless asked otherwise") })
    }

    @Test func incidentGuidanceDependsOnProjectAvailabilityAndActualReads() {
        let here = UUID(), there = UUID()
        let call = AskToolCall(id: "lookup", name: "issues", arguments: [:])
        let lookup = AskToolResult(callId: "lookup", output: #"{"issues":[]}"#, title: "Issues", projectId: here)
        var check = AskInvestigation(steps: [], calls: [call], results: [lookup], allowed: true, issuesAllowed: true)
        func store(_ project: UUID, _ connected: Bool, _ alias: String) {
            _ = check.annotating(Self.output, Self.read(project, connected), tool: "reviews", name: alias, limit: 1_024)
        }
        store(here, true, "r1")
        store(UUID(), false, "r2")
        #expect(check.checkpoint(question: "Versions?")?.contains("Read issues") == false)
        store(there, true, "r3")
        store(there, true, "r4")
        let checkpoint = check.checkpoint(question: "Versions?") ?? ""
        #expect(checkpoint.contains("r3") && !checkpoint.contains("r4") && checkpoint.contains("Read issues"))
        #expect(!checkpoint.contains("r1") && !checkpoint.contains("r2"))
        var missing = AskInvestigation(steps: [], calls: [], results: [], allowed: true)
        _ = missing.annotating(Self.output, Self.read(there, true), tool: "reviews", name: "r5", limit: 1_024)
        #expect(missing.checkpoint(question: "Which version?")?.contains("Read issues") == false)
        let attempted = AskThread.Step(callId: "a", name: "issues", arguments: [:], output: #"{"error":"sign_in"}"#, projectId: there)
        var tried = AskInvestigation(steps: [attempted], calls: [], results: [], allowed: true, issuesAllowed: true)
        _ = tried.annotating(Self.output, Self.read(there, true), tool: "reviews", name: "r6", limit: 1_024)
        #expect(tried.checkpoint(question: "Which version?")?.contains("Read issues") == false)
    }

    @Test func senderCountsDoNotProveAttribution() throws {
        let project = AskToolsTests.project()
        let event = "plan_activated"
        let call = AskToolCall(id: "m", name: "metric_daily", arguments: ["event": .string(event), "platform": "web"])
        let read = Self.read(project.id, false)
        let lookup = AskToolCall(id: "catalog", name: "event_properties", arguments: ["event": .string(event)])
        let catalog = AskToolResult(callId: "catalog", output: #"{"sampled":0}"#, title: "Properties", projectId: project.id)
        let body = AskJSON.object(AskOutput.header(project, AskMeasure(.event, event: event), breakdown: .none, platform: "web"))
        func tip(_ steps: [AskThread.Step], enabled: Bool = true, parallel: Bool = false, wire: AskJSON? = nil) -> String {
            var check = AskInvestigation(steps: steps, calls: parallel ? [call, lookup] : [call],
                                         results: parallel ? [read, catalog] : [read], allowed: true, propertiesAllowed: enabled)
            _ = check.annotating((wire ?? body).text, read, tool: call.name, name: "r3", limit: 1_024)
            return check.checkpoint(question: "Origins?") ?? ""
        }
        let note = tip([])
        #expect(note.contains("event_properties") && note.contains("r3") && !note.contains(event))
        #expect(!tip([], enabled: false).contains("event_properties"))
        #expect(!tip([], parallel: true).contains("event_properties"))
        #expect(!tip([], wire: .obj(["label": .string(body.text)])).contains("event_properties"))
        #expect(tip([], wire: .obj(["error": "expired"])).isEmpty)
        func attempt(_ project: UUID, _ name: String) -> AskThread.Step {
            .init(callId: "a", name: lookup.name, arguments: ["event": .string(name)], output: #"{"error":"failed"}"#, projectId: project)
        }
        #expect(!tip([attempt(project.id, event)]).contains("event_properties"))
        #expect(tip([attempt(UUID(), event), attempt(project.id, "other")]).contains("event_properties"))
    }

    @Test func clientVersionsAndConfiguredPlatformsKeepTheirScope() {
        var project = AskToolsTests.project()
        func header(_ measure: AskMeasure, _ by: AskBreakdown = .none) -> AskJSON {
            .object(AskOutput.header(project, measure, breakdown: by, platform: "app:ios"))
        }
        let client = AskMeasure(.event, event: "screen_opened", filters: [.init(property: "$lib", op: .equals, value: .text("ios"))])
        let sale = AskMeasure(.event, event: "subscription_purchased")
        #expect(header(client)["platformScope"] == nil)
        #expect(header(.init(.activeUsers))["platformScope"] == nil)
        #expect(header(sale, .appVersion)["platformScope"] == nil)
        #expect(header(sale)["platformScope"] != nil)
        #expect(header(sale)["paymentScope"] != nil)
        #expect(header(.init(.event, event: "recording_created"))["paymentScope"] == nil)
        project.metrics.platformProperty = "origin"
        #expect(header(sale)["platformScope"] == nil)
    }

    @Test func reportedPaymentsAndTwoMeasureBreakdownsGetNarrowHints() {
        func guidance(_ tool: String, _ body: AskJSON) -> String {
            var read = Self.read(UUID(), false)
            read.visual = AskVisual(kind: .trend, points: [.init(label: "Group", value: 1)])
            var check = AskInvestigation(steps: [], calls: [], results: [], allowed: true)
            _ = check.annotating(body.text, read, tool: tool, name: "r2", limit: 1_024)
            return check.checkpoint(question: "Details?") ?? ""
        }
        let sample: AskJSON = .obj(["paymentScope": "private text"])
        let category = guidance("property_stats", .obj(["type": "text"]))
        #expect(category.contains("total.sends") && category.contains("automatic") && category.contains("[[r2]]"))
        #expect(!guidance("property_stats", .obj(["type": "number"])).contains("total.sends"))
        let catalog = guidance("event_properties", sample)
        #expect(catalog.contains("processor") && !catalog.contains("private text"))
        #expect(catalog.contains("plan mix") && catalog.contains("time zones"))
        #expect(!guidance("metric_window", .obj(["metric": "active"])).contains("plan mix"))
        #expect(!guidance("sql", sample).contains("processor"))
        let fields: AskJSON = .obj(["columns": ["current", "previous", "currentEvents", "previousEvents"]])
        #expect(guidance("metric_window", fields).contains("both values"))
        #expect(!guidance("sql", fields).contains("both values"))
        #expect(!guidance("metric_window", sample).contains("both values"))
        #expect(guidance("revenue_breakdown", .obj(["partialDay": "2026-12-02"])).contains("partial"))
        #expect(!guidance("revenue_breakdown", .obj(["label": "partialDay"])).contains("partial"))
        let read = AskThread.Step(callId: "a", name: "revenue_breakdown", arguments: [:], output: Self.output)
        #expect(AskInvestigation.followUp(after: [read])?.contains("pre-change baseline") == true)
    }

    @Test func statusAndReleaseHintsMatchOnlyObservedScopes() throws {
        let project = AskToolsTests.project()
        func tip(_ tool: String, _ json: AskJSON) -> String {
            var check = AskInvestigation(steps: [], calls: [], results: [], allowed: false)
            _ = check.annotating(json.text, Self.read(project.id, false), tool: tool, name: "r1", limit: 2_048)
            return check.checkpoint(question: "Numbers?") ?? ""
        }
        let status = AskMeasure(.event, event: "finished", property: "private_field")
        let groups = AskJSON.object(AskOutput.breakdownFields(.property, measure: status))
        let check = tip("metric_window", groups)
        #expect(check.contains("automatic") && !check.contains("private_field"))
        #expect(!tip("metric_daily", .obj(["label": .string(groups.text)])).contains("automatic"))
        #expect(!tip("sql", groups).contains("automatic"))
        #expect(!tip("metric_window", .obj(["breakdown": "country"])).contains("automatic"))
        var event = AskMeasure(.event, event: "opened", filters: [.init(property: "$app_version", op: .startsWith, value: .text("2."))])
        func scope(_ platform: String?) -> String {
            let output = AskJSON.object(AskOutput.header(project, event, breakdown: .none, platform: platform))
            return tip("metric_daily", output)
        }
        #expect(scope(nil).contains("verify the sender"))
        #expect(!scope("app:ios").contains("verify the sender"))
        event.filters.append(.init(property: "$lib", op: .equals, value: .text("posthog-ios")))
        #expect(!scope(nil).contains("verify the sender"))
        let listed: AskJSON = .obj(["rows": [["untrusted", 12, 14]]])
        let list = tip("events", listed)
        #expect(list.contains("breakdown=app_version") && !list.contains("untrusted"))
        #expect(!tip("events", .obj(["rows": []])).contains("breakdown=app_version"))
    }

    @Test func comparisonHintsNeedTheCorrespondingFieldsOnTheWire() {
        func note(_ name: String, _ fields: AskJSON) -> String {
            var check = AskInvestigation(steps: [], calls: [], results: [], allowed: false)
            _ = check.annotating(fields.text, Self.read(UUID(), false), tool: name, name: "r1", limit: 1_024)
            return check.checkpoint(question: "Compare") ?? ""
        }
        let group: AskJSON = .obj(["groupCheck": .obj(["current": .obj(["minusTotal": 0])])])
        #expect(note("metric_window", group).contains("current.minusTotal"))
        #expect(!note("metric_daily", group).contains("minusTotal"))
        #expect(!note("metric_window", .obj(["label": .string(group.text)])).contains("minusTotal"))
        #expect(!note("metric_window", .obj(["trimmedList": true])).contains("minusTotal"))
        let anchor: AskJSON = .obj(["summary": .obj(["comparison": .obj(["delta": 2])])])
        #expect(note("metric_daily", anchor).contains("summary.comparison"))
    }
}
