import SnuffleKit
import XCTest
@testable import Snuffle

/// Reading the server's events and account (`server/PROTOCOL.md`).
@MainActor
final class AskClientTests: XCTestCase {
    private func event(_ name: String, _ json: String) -> AskEvent? {
        AskClient.event(name, Data(json.utf8))
    }

    func testEventsBecomeWhatTheLoopActsOn() throws {
        guard case .progress(let kind, let query)? = event("progress", #"{"kind":"searching","query":"posthog retention benchmark"}"#) else {
            return XCTFail("progress")
        }
        XCTAssertEqual(kind, "searching")
        XCTAssertEqual(query, "posthog retention benchmark")
        guard case .delta(let text)? = event("delta", #"{"text":"主要是 "}"#) else { return XCTFail("delta") }
        XCTAssertEqual(text, "主要是 ")
        guard case .tools(let calls, let state)? = event("tools", #"{"calls":[{"id":"call_1","name":"metric_window","arguments":{"project":"5f2c9a1e","metric":"new_users","window":"last_7_days"}}],"state":"abc"}"#) else {
            return XCTFail("tools")
        }
        XCTAssertEqual(calls.map(\.name), ["metric_window"])
        XCTAssertEqual(calls.first?.arguments["window"]?.string, "last_7_days")
        XCTAssertEqual(state, "abc")
        guard case .answer(let answer)? = event("answer", #"{"answer":"58[1]","cards":[{"label":"7 日新增","value":58,"format":"count","source":"posthog","callId":"call_1"}],"followUps":["iOS 呢？"],"links":[]}"#) else {
            return XCTFail("answer")
        }
        XCTAssertEqual(answer.cards.first?.value, 58)
        guard case .failed(let failure)? = event("error", #"{"code":"model","message":"upstream 500"}"#) else { return XCTFail("error") }
        XCTAssertEqual(failure.code, "model")
        // A broken error is still an error.
        guard case .failed(let broken)? = event("error", "nope") else { return XCTFail("broken error") }
        XCTAssertEqual(broken, .model)
        XCTAssertNil(event("ping", "{}"))
    }

    func testTheAccountReadsBothDateForms() throws {
        let json = #"{"event":"x","account":{"plan":"subscription","trial":{"used":5,"limit":5},"allowance":{"used":12,"limit":50,"resetsAt":"2026-12-28T03:12:00.123Z"},"packs":{"left":30},"state":"ok","level":0.76,"redeemed":["2000000123456789"]}}"#
        guard case .done(let account?)? = event("done", json) else { return XCTFail("done") }
        XCTAssertEqual(account.plan, .subscription)
        XCTAssertEqual(account.allowance?.limit, 50)
        XCTAssertNotNil(account.allowance?.resetsAt)
        XCTAssertFalse(account.onTrial)
        XCTAssertEqual(account.redeemed, ["2000000123456789"])

        let lifetime = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"lifetime","trial":{"used":0,"limit":5},"allowance":{"used":3,"limit":100,"resetsAt":null},"packs":{"left":0},"state":"ok","level":0.97}"#.utf8))
        XCTAssertNil(lifetime.allowance?.resetsAt)
        let free = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","trial":{"used":2,"limit":5},"allowance":null,"packs":{"left":0},"state":"ok","level":0.6,"redeemed":[]}"#.utf8))
        XCTAssertTrue(free.onTrial)
        XCTAssertEqual(free.trialLeft, 3)
        // An older server sends no testPacks: none are offered.
        XCTAssertNil(free.testPacks)
        let testing = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","trial":{"used":5,"limit":5},"allowance":null,"packs":{"left":100},"testPacks":{"left":2},"state":"ok","level":0.1}"#.utf8))
        XCTAssertEqual(testing.testPacks?.left, 2)
        XCTAssertFalse(testing.onTrial)
        XCTAssertEqual(testing.trialLeft, 0)
    }
}
