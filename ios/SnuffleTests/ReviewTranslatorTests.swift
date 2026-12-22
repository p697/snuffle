import SnuffleKit
import XCTest
@testable import Snuffle

/// How review translation rides out Google dropping requests.
@MainActor
final class ReviewTranslatorTests: XCTestCase {
    /// Google as the test scripts it: down or up, counting the requests it gets.
    private actor Google {
        var down: Bool
        var drops = 0
        private(set) var requests = 0

        init(down: Bool = false, drops: Int = 0) {
            self.down = down
            self.drops = drops
        }

        func translate(_ text: String) throws -> String {
            requests += 1
            if drops > 0 {
                drops -= 1
                throw URLError(.networkConnectionLost)
            }
            if down { throw URLError(.timedOut) }
            return "译文：" + text
        }

        func set(down: Bool) { self.down = down }
        func set(drops: Int) { self.drops = drops }
    }

    private func translator(_ google: Google) -> ReviewTranslator {
        ReviewTranslator(reader: Locale.Language(identifier: "zh-Hans"), retryDelay: .zero) { text, _ in
            try await google.translate(text)
        }
    }

    private func review(_ id: String, title: String? = nil, body: String = "The app keeps crashing whenever I open my notes on the iPad. Please fix this soon.") -> Review {
        Review(
            storeId: id, platform: .appStore, projectId: UUID(), rating: 2,
            title: title,
            body: body,
            language: "en", createdAt: .now
        )
    }

    private func isTranslated(_ status: ReviewTranslator.Status) -> Bool {
        if case .translated = status { return true }
        return false
    }

    /// Waits for translations started in the background.
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testADroppedRequestIsTriedAgainAtOnce() async {
        let google = Google(drops: 1)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        XCTAssertTrue(isTranslated(translator.status(review("a"))))
        let requests = await google.requests
        XCTAssertEqual(requests, 2)
    }

    func testGoogleOutOfReachIsNotAskedForEveryReview() async {
        let google = Google(down: true)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        await translator.appeared(review("b"))?.value
        XCTAssertEqual(translator.status(review("a")), .unavailable)
        XCTAssertEqual(translator.status(review("b")), .unavailable)
        // Two tries for the first review; the second waits for the pause to end.
        let requests = await google.requests
        XCTAssertEqual(requests, 2)
    }

    func testComingBackToTheAppTranslatesWhatGoogleMissed() async {
        let google = Google(down: true)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        await translator.appeared(review("b"))?.value
        await google.set(down: false)
        translator.resume()
        await eventually { isTranslated(translator.status(review("a"))) && isTranslated(translator.status(review("b"))) }
        XCTAssertTrue(isTranslated(translator.status(review("a"))))
        XCTAssertTrue(isTranslated(translator.status(review("b"))))
    }

    func testATapAsksGoogleAgainAndBringsBackTheOthers() async {
        let google = Google(down: true)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        await translator.appeared(review("b"))?.value
        XCTAssertTrue(translator.asksGoogleOnTap)
        await google.set(down: false)
        let translated = await translator.retry(review("a"))
        XCTAssertTrue(translated)
        await eventually { isTranslated(translator.status(review("b"))) }
        XCTAssertTrue(isTranslated(translator.status(review("b"))))
    }

    func testATapStillFailingLeavesTheReviewToTheSystemSheet() async {
        let google = Google(down: true)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        let translated = await translator.retry(review("a"))
        XCTAssertFalse(translated)
        XCTAssertEqual(translator.status(review("a")), .unavailable)
    }

    func testDraftInReadersLanguageDoesNotAskForTranslation() async throws {
        let google = Google()
        let translator = translator(google)
        let draft = "谢谢您告诉我们这件事。我们正在检查同步问题，建议您先保留手机上的笔记。"
        let visible = try await translator.previewDraft(draft, reviewer: Locale.Language(identifier: "en"))
        XCTAssertEqual(visible, draft)
        let requests = await google.requests
        XCTAssertEqual(requests, 0)
    }

    func testTitleAndBodyGoInOneRequest() async {
        let google = Google()
        let translator = ReviewTranslator(reader: Locale.Language(identifier: "zh-Hans"), retryDelay: .zero) { text, _ in
            _ = try await google.translate(text)
            return text.replacingOccurrences(of: "Great app", with: "很棒的应用")
                .replacingOccurrences(of: "The app keeps crashing", with: "应用总是崩溃")
        }
        let item = review("withTitle", title: "Great app", body: "The app keeps crashing whenever I open my notes.")
        await translator.appeared(item)?.value
        XCTAssertEqual(
            translator.status(item),
            .translated(title: "很棒的应用", body: "应用总是崩溃 whenever I open my notes.")
        )
        let requests = await google.requests
        XCTAssertEqual(requests, 1)
    }

    func testTranslatedTitleIsKeptWhenBodyIsUnchanged() async {
        let translator = ReviewTranslator(reader: Locale.Language(identifier: "zh-Hans"), retryDelay: .zero) { text, _ in
            text.replacingOccurrences(of: "Love it", with: "喜欢它")
        }
        let item = review("emojiBody", title: "Love it", body: "👍👍")
        await translator.appeared(item)?.value
        XCTAssertEqual(translator.status(item), .translated(title: "喜欢它", body: "👍👍"))
    }

    func testResumeRetriesTransientFailureAfterWake() async {
        let google = Google(down: true)
        let translator = translator(google)
        await translator.appeared(review("a"))?.value
        await translator.appeared(review("b"))?.value
        await google.set(down: false)
        await google.set(drops: 1)
        translator.resume()
        await eventually { isTranslated(translator.status(review("a"))) && isTranslated(translator.status(review("b"))) }
        XCTAssertTrue(isTranslated(translator.status(review("a"))))
        XCTAssertTrue(isTranslated(translator.status(review("b"))))
    }
}
