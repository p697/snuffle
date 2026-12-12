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

}
