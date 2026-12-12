import Foundation
import Testing
@testable import SnuffleKit

@Suite("Ask history access")
struct AskAccessTests {
    static let ferry = ScheduledTaskTests.ferry
    static let lumen = ScheduledTaskTests.lumen

    @Test func grantsTrackProjectResourcesAndAccounts() throws {
        var project = Self.ferry
        let grants = AskAccess(projects: [project, Self.lumen])
        project.name = "Renamed"
        project.links.reverse()
        #expect(grants.stamp == AskAccess(projects: [Self.lumen, project]).stamp)
        let smaller = AskAccess(projects: [Self.lumen])
        #expect(grants.includes(smaller))
        #expect(!smaller.includes(grants))
        #expect(smaller.stamp != grants.stamp)
        let index = try #require(project.links.indices.first)
        project.links[index].connectionId = UUID()
        #expect(!AskAccess(projects: [project, Self.lumen]).includes(grants))
        project = Self.ferry
        project.links[index].resourceId += "-another"
        #expect(!AskAccess(projects: [project, Self.lumen]).includes(grants))
    }

    @Test(arguments: [AskAPI.responses, .messages, .chat])
    func deletingOrCorrectingMemoryRebuildsFromVisibleWords(_ api: AskAPI) throws {
        let history = [AskHistoryTurn(question: "First question", answer: "Visible answer", turnId: UUID())]
        let stamp = AskAccess(projects: [Self.ferry])
        var first = AskThread(api: api, model: "test", question: history[0].question, context: "{}",
                              memory: "ONLY_IN_OLD_NOTES", attached: "ONLY_IN_OLD_ATTACHMENT", history: [], tools: [], locale: nil, timeZone: nil, access: stamp)
        first.earlier = ["old": "ONLY_IN_OLD_TOOL"]
        first.bound = "old"
        first = try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode(first))
        for notes: String? in [nil, "CURRENT_NOTES"] {
            let next = AskThread(api: api, model: "test", question: "Next", context: "{}", memory: notes, history: history,
                                 previous: first, tools: [], locale: nil, timeZone: nil, access: stamp)
            let sent = String(decoding: try JSONEncoder().encode(next.items), as: UTF8.self)
            #expect(!sent.contains("ONLY_IN_OLD"))
            #expect(sent.contains("First question") && sent.contains("Visible answer"))
            #expect(sent.contains("CURRENT_NOTES") == (notes != nil))
            #expect(next.earlier == nil && next.boundBefore == nil)
            #expect(next.restarted(in: .messages).access == stamp)
        }
    }

    @Test func aSmallerScopeAndLegacyCheckpointsKeepNoOldTurnOrPhoto() throws {
        let context = AskContext.make(projects: [Self.ferry, Self.lumen], cache: RefreshCache(), now: .now)
        let first = AskThread(api: .messages, model: "test", question: "PRIVATE_QUESTION", context: context,
                              history: [], tools: [], locale: nil, timeZone: nil)
        let history = [AskHistoryTurn(question: first.question, answer: "PRIVATE_ANSWER", turnId: UUID(), photoCount: 2)]
        let restricted = AskContext.make(projects: [Self.ferry], cache: RefreshCache(), now: .now)
        var legacy = first
        legacy.access = nil
        let decoded = try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode(legacy))
        for (previous, current) in [(first, restricted), (decoded, context)] {
            let next = AskThread(api: .messages, model: "test", question: "Next", context: current, history: history,
                                 previous: previous, tools: [], locale: nil, timeZone: nil)
            #expect(next.history.isEmpty)
            #expect(next.items.count == 1)
            let sent = String(decoding: try JSONEncoder().encode(next.items), as: UTF8.self)
            #expect(!sent.contains("PRIVATE_"))
        }
    }

    @Test(arguments: [AskAPI.responses, .messages, .chat])
    func aFinishedAnswerCannotBeAnInterruptedOpening(_ api: AskAPI) throws {
        var first = AskThread(api: api, model: "test", question: "Hello", context: "{}", history: [], tools: [], locale: nil, timeZone: nil)
        first.attemptedAt = .now
        let opening = try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode(first))
        #expect(!opening.hasAnswer)
        #expect(opening.attemptedAt == first.attemptedAt)
        #expect(opening.restarted(in: .messages).attemptedAt == first.attemptedAt)
        first.items.append(["role": "assistant", "type": "message", "content": "Done"])
        #expect(first.hasAnswer)
    }
}
