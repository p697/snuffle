import SnuffleKit
import XCTest
@testable import Snuffle

/// Reading the server's account and the providers' refusals (`server/PROTOCOL.md`).
@MainActor
final class AskClientTests: XCTestCase {
    func testTheAccountReadsBothDateFormsAndTheOfficialAPI() throws {
        let subscription = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"subscription","trial":{"used":5,"limit":5},"allowance":{"used":12,"limit":50,"resetsAt":"2026-12-28T03:12:00.123Z"},"packs":{"left":20},"state":"ok","level":0.76,"redeemed":["2000000123456789"],"official":{"protocol":"messages"}}"#.utf8))
        XCTAssertEqual(subscription.plan, .subscription)
        XCTAssertEqual(subscription.allowance?.limit, 50)
        XCTAssertNotNil(subscription.allowance?.resetsAt)
        XCTAssertFalse(subscription.onTrial)
        XCTAssertEqual(subscription.redeemed, ["2000000123456789"])
        XCTAssertEqual(subscription.officialAPI, .messages)

        let lifetime = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"lifetime","trial":{"used":0,"limit":5},"allowance":{"used":3,"limit":50,"resetsAt":"2027-01-02T00:00:00Z"},"packs":{"left":0},"state":"ok","level":0.94,"official":{"protocol":"realtime"}}"#.utf8))
        XCTAssertNotNil(lifetime.allowance?.resetsAt)
        // An API this build does not speak for official questions.
        XCTAssertNil(lifetime.officialAPI)
        let free = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","trial":{"used":2,"limit":5},"allowance":null,"packs":{"left":0},"testPacks":null,"state":"ok","level":0.6,"redeemed":[],"official":null}"#.utf8))
        XCTAssertTrue(free.onTrial)
        XCTAssertEqual(free.trialLeft, 3)
        XCTAssertNil(free.testPacks)
        XCTAssertNil(free.officialAPI)
        let testing = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","trial":{"used":5,"limit":5},"allowance":null,"packs":{"left":20},"testPacks":{"left":2},"state":"ok","level":1}"#.utf8))
        XCTAssertEqual(testing.testPacks?.left, 2)
        XCTAssertFalse(testing.onTrial)
        XCTAssertEqual(testing.trialLeft, 0)
    }

    func testAProvidersRefusalSaysWhatToFix() {
        let refused = AskOwnModels.failure(status: 401, Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8))
        XCTAssertEqual(refused, AskFailure(code: "key", message: "Incorrect API key provided"))
        // Gemini wraps its error in a list.
        let limited = AskOwnModels.failure(status: 429, Data(#"[{"error":{"code":429,"message":"Quota exceeded"}}]"#.utf8))
        XCTAssertEqual(limited, AskFailure(code: "limit", message: "Quota exceeded"))
        XCTAssertEqual(AskOwnModels.failure(status: 500, Data("oops".utf8)), AskFailure(code: "provider", message: "HTTP 500"))
    }

    func testAnOwnModelNeedsAnEndpoint() {
        XCTAssertEqual(AskOwnModel(provider: .deepseek, model: "deepseek-chat").baseURL?.absoluteString, "https://api.deepseek.com")
        XCTAssertNil(AskOwnModel(provider: .custom, model: "m", base: "ftp://x").baseURL)
        XCTAssertEqual(AskOwnModel(provider: .custom, model: "m", base: " http://192.168.1.2:11434/v1 ").baseURL?.absoluteString, "http://192.168.1.2:11434/v1")
        XCTAssertEqual(AskOwnModel(provider: .openrouter, model: "x/y").transcriptName, "openrouter:x/y")
    }
}
