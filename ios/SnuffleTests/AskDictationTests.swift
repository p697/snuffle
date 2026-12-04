import XCTest
@testable import Snuffle

@MainActor
final class AskDictationTests: XCTestCase {
    final class Session: DictationSession {
        var update: (@MainActor (String) -> Void)?
        var ended: (@MainActor (DictationIssue?) -> Void)?
        var startError: DictationIssue?
        var starts = 0
        var stops = 0
        var cancels = 0
        func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
            starts += 1
            if let startError { throw startError }
            self.update = update
            self.ended = ended
        }
        func finish() { stops += 1 }
        func cancel() { cancels += 1 }
    }

    private let session = Session()
    private var draft = ""
    private lazy var voice = AskDictation(finishTimeout: .milliseconds(10)) { self.session }
    private func start(_ prefix: String = "") async {
        draft = prefix
        voice.start(draft: prefix, locale: Locale(identifier: "en-US")) { self.draft = $0 }
        while voice.phase == .preparing { await Task.yield() }
    }

    func testPartialRevisionsAndFinalTailAreSentExactlyOnce() async {
        await start("Compare")
        session.update?("weak")
        session.update?("weekly revenue")
        XCTAssertEqual(draft, "Compare weekly revenue")
        var sent: [String] = []
        voice.finish { sent.append(self.draft) }
        voice.finish { XCTFail("second send") }
        XCTAssertEqual(session.stops, 1)
        XCTAssertTrue(sent.isEmpty)
        session.update?("weekly revenue by project")
        session.ended?(nil)
        session.ended?(nil)
        XCTAssertEqual(sent, ["Compare weekly revenue by project"])
        XCTAssertEqual(voice.phase, .idle)
    }

    func testStopLeavesFinalWordsEditable() async {
        await start()
        session.update?("today")
        voice.finish()
        session.update?("today's revenue")
        session.ended?(nil)
        XCTAssertEqual(draft, "today's revenue")
        XCTAssertNil(voice.issue)
    }

    func testTimeoutKeepsDraftAndIgnoresLateFinal() async throws {
        await start()
        session.update?("visible")
        voice.finish { XCTFail("unconfirmed tail") }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(voice.phase, .idle)
        XCTAssertEqual(voice.issue, .interrupted)
        session.update?("late")
        session.ended?(nil)
        XCTAssertEqual(draft, "visible")
    }

    func testOldSessionCannotOverwriteNewSession() async {
        let other = Session()
        var next = session
        let voice = AskDictation { next }
        voice.start(draft: "", locale: .current) { self.draft = $0 }
        while voice.phase == .preparing { await Task.yield() }
        voice.cancel()
        next = other
        voice.start(draft: "", locale: .current) { self.draft = $0 }
        while voice.phase == .preparing { await Task.yield() }
        other.update?("new")
        session.update?("stale")
        session.ended?(.interrupted)
        XCTAssertEqual(draft, "new")
        XCTAssertEqual(voice.phase, .listening)
        voice.cancel()
    }

    func testReachingComposerLimitStopsCaptureAndPreservesGraphemes() async {
        let prefix = String(repeating: "🐈", count: AskStore.maxQuestion - 3)
        await start(prefix)
        session.update?("four words")
        XCTAssertEqual(draft, prefix + " fo")
        XCTAssertEqual(voice.phase, .idle)
        XCTAssertEqual(session.cancels, 1)
    }

    func testFullDraftDoesNotRequestPermission() async {
        await start(String(repeating: "a", count: AskStore.maxQuestion))
        XCTAssertEqual(session.starts, 0)
    }

    func testInterruptedCaptureKeepsTheExistingWords() async {
        await start("Already typed")
        session.update?("and spoken")
        session.ended?(.interrupted)
        XCTAssertEqual(draft, "Already typed and spoken")
        XCTAssertEqual(voice.issue, .interrupted)
    }

    func testSilenceDoesNotSubmitAnExistingDraft() async {
        await start("already here")
        voice.finish { XCTFail("no speech") }
        session.ended?(nil)
        XCTAssertEqual(voice.issue, .noSpeech)
        XCTAssertEqual(draft, "already here")
    }

    func testDeniedOrUnsupportedDoesNotChangeText() async {
        for issue in [DictationIssue.permission, .unavailable] {
            session.startError = issue
            await start("original")
            XCTAssertEqual(voice.issue, issue)
            XCTAssertEqual(voice.phase, .idle)
            XCTAssertEqual(draft, "original")
        }
    }

    func testOnlyDictatedBrandTokensAreNormalized() {
        let locale = Locale(identifier: "zh-CN")
        XCTAssertEqual(AskDictation.join("posthok", "查Revenewcat和posthok", locale: locale), "posthok查RevenueCat和PostHog") // l10n-ignore
        XCTAssertEqual(AskDictation.join("", "post hoc, reposthog, posthog_id and Revenue Cat", locale: locale),
                       "post hoc, reposthog, posthog_id and RevenueCat")
    }

    func testWordBoundariesAndWhitespace() {
        for (prefix, words, lang, expected) in [
            ("上周", "收入", "zh-CN", "上周收入"), ("先週", "の売上", "ja", "先週の売上"),
            ("last", " week ", "en-US", "last week"), ("last ", "week", "en-GB", "last week"),
            ("", "  hello ", "en", "hello"), ("hello", " ", "en", "hello"),
            ("last\n", "week", "en", "last\nweek")
        ] {
            XCTAssertEqual(AskDictation.join(prefix, words, locale: Locale(identifier: lang)), expected)
        }
    }

    func testDuplicateStartDoesNotOpenASecondMicrophone() async {
        await start()
        voice.start(draft: "", locale: .current) { _ in XCTFail() }
        XCTAssertEqual(session.starts, 1)
        voice.cancel()
        voice.cancel()
        XCTAssertEqual(session.cancels, 1)
    }

    func testHundredsOfPartialRevisionsRemainBounded() async {
        await start("prefix")
        for i in 0..<600 {
            session.update?(String(repeating: "x", count: i))
            XCTAssertLessThanOrEqual(draft.count, 606)
        }
        XCTAssertEqual(draft.count, 606)
        voice.cancel()
    }
}
