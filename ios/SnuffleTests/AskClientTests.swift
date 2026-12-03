import SnuffleKit
import XCTest
@testable import Snuffle

/// Reading the server's account and the providers' refusals (`server/PROTOCOL.md`).
@MainActor
final class AskClientTests: XCTestCase {
    func testTheAccountReadsTheWeekTheFeaturesAndBothDateForms() throws {
        let pro = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"pro","week":{"left":0.62,"today":0.08,"resetsAt":"2026-12-08T03:12:00.123Z"},"bonus":{"weeks":0.53},"pack":{"weeks":0.53},"state":"ok","proMultiple":10,"features":{"ask":{"protocol":"messages","arm":"default","searches":2},"brief":{"protocol":null,"arm":"rules","searches":0}},"tasks":10,"freeTasks":2,"proTasks":12,"byok":true,"testPacks":null,"redeemed":["2000000123456789"]}"#.utf8))
        XCTAssertEqual(pro.plan, .pro)
        XCTAssertEqual(pro.week.left, 0.62)
        XCTAssertEqual(pro.week.resetsAt.timeIntervalSince1970, 1_796_699_520.123, accuracy: 0.001)
        XCTAssertEqual(pro.officialAPI, .messages)
        XCTAssertNil(pro.features["brief"]?.protocol)
        XCTAssertEqual(pro.redeemed, ["2000000123456789"])
        XCTAssertFalse(pro.isFree)
        XCTAssertEqual(pro.freeTasks, 2)
        XCTAssertEqual(pro.proTasks, 12)

        // An API this build does not speak for official questions; no ask feature at all.
        let lifetime = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"lifetime","week":{"left":1,"today":0,"resetsAt":"2027-01-02T00:00:00Z"},"bonus":{"weeks":0},"pack":{"weeks":0.53},"state":"ok","proMultiple":10,"features":{"ask":{"protocol":"realtime","arm":"default","searches":2}},"tasks":10,"byok":true,"testPacks":null,"redeemed":[]}"#.utf8))
        XCTAssertNil(lifetime.officialAPI)
        XCTAssertNil(lifetime.proTasks, "a server from before the paywall's tasks")
        let free = try AskClient.decoder.decode(AskAccount.self, from: Data(#"{"plan":"free","week":{"left":0,"today":0.4,"resetsAt":"2027-01-02T00:00:00Z"},"bonus":{"weeks":5.333},"pack":{"weeks":5.333},"state":"ok","proMultiple":10,"features":{},"tasks":1,"byok":false,"testPacks":{"left":2},"redeemed":[]}"#.utf8))
        XCTAssertNil(free.officialAPI)
        XCTAssertEqual(free.testPacks?.left, 2)
        // The week is used up and the packs go on: the gauge shows them.
        XCTAssertTrue(free.onBonus)
        XCTAssertEqual(free.gauge, 1)

        // Kept between launches with the client's own encoder.
        let kept = try AskClient.decoder.decode(AskAccount.self, from: AskClient.encoder.encode(pro))
        XCTAssertEqual(kept.week.resetsAt.timeIntervalSince1970, pro.week.resetsAt.timeIntervalSince1970, accuracy: 1)
    }

    func testAQuotaRefusalSaysWhenTheWeekComesBack() throws {
        let failure = try AskClient.decoder.decode(AskFailure.self, from: Data(#"{"code":"quota","message":"no points left this week","resetsAt":"2026-12-08T03:12:00Z"}"#.utf8))
        XCTAssertEqual(failure.code, "quota")
        XCTAssertNotNil(failure.resetsAt)
        XCTAssertNil(try AskClient.decoder.decode(AskFailure.self, from: Data(#"{"code":"busy"}"#.utf8)).resetsAt)
    }

    func testSharesOfTheWeekReadAsWholePercents() {
        XCTAssertEqual(AskQuota.share(0.624), Format.percent(0.62))
        XCTAssertEqual(AskQuota.share(0), Format.percent(0))
        XCTAssertNotEqual(AskQuota.share(0.003), Format.percent(0))
        XCTAssertEqual(AskQuota.weeks(0.53), "+" + Format.percent(0.53))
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
