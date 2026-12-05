import AVFoundation
import Speech
import XCTest
@testable import Snuffle

@MainActor
final class AskDictationTests: XCTestCase {
    final class Session: DictationSession {
        var update: (@MainActor (String) -> Void)?
        var ended: (@MainActor (DictationIssue?) -> Void)?
        var startError: DictationIssue?
        var provisional = ""
        var level = 0.0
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

    func testPunctuationCleanupDoesNotTruncateTheEndBeforeTheLimit() async {
        await start()
        let spoken = String(repeating: "A ，", count: 270) + "tail"
        session.update?(spoken)
        XCTAssertTrue(draft.hasSuffix("tail"))
        XCTAssertEqual(draft.count, 544)
        XCTAssertEqual(voice.phase, .listening)
        voice.cancel()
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
            ("last\n", "week", "en", "last\nweek"),
            ("", "本周 ，收入如何 ？", "zh-CN", "本周，收入如何？")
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

    func testDiscardWhileFinishingRestoresPrefixAndCannotSend() async {
        await start("original")
        session.update?("more words")
        voice.finish { XCTFail("cancelled send") }
        voice.discard()
        session.update?("late")
        session.ended?(nil)
        XCTAssertEqual(draft, "original")
        XCTAssertEqual(voice.phase, .idle)
    }

    func testOnlyTheUnconfirmedTailIsMarkedAndCancellationClearsTheMeter() async {
        await start("typed")
        session.provisional = "post hok"
        session.update?("confirmed post hok")
        XCTAssertEqual(String(draft.suffix(voice.tentativeCount)), "PostHog")
        session.provisional = ""
        session.update?("confirmed PostHog")
        XCTAssertEqual(voice.tentativeCount, 0)
        session.level = 0.75
        for _ in 0..<100 { voice.sampleLevel() }
        XCTAssertEqual(voice.levels, Array(repeating: 0.75, count: 5))
        voice.cancel()
        XCTAssertEqual(voice.levels, Array(repeating: 0, count: 5))
    }

    func testMeterRespondsToLoudnessAndReturnsToSilence() {
        for format in [AVAudioCommonFormat.pcmFormatInt16, .pcmFormatFloat32] {
            let pcm = AVAudioFormat(commonFormat: format, sampleRate: 48_000, channels: 2, interleaved: true)!
            let meter = DictationMeter()
            for length in [1, 127, 128, 129, 2048, 4800] {
                let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: UInt32(length))!
                buffer.frameLength = UInt32(length)
                func feed(_ value: Float) {
                    for frame in 0..<length {
                        buffer.floatChannelData?[0][frame * 2] = value
                        buffer.int16ChannelData?[0][frame * 2] = Int16(value * 32767)
                    }
                    meter.receive(buffer)
                }
                feed(0.01)
                let quiet = meter.level
                XCTAssertGreaterThan(quiet, 0)
                feed(0.8)
                XCTAssertGreaterThan(meter.level, quiet)
                XCTAssertLessThanOrEqual(meter.level, 1)
                for _ in 0..<20 { feed(0) }
                XCTAssertEqual(meter.level, 0)
            }
        }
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

@available(iOS 27, *)
@MainActor
final class DictationAudioBridgeTests: XCTestCase {
    private let source = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)!

    func testStereoMicrophoneInputBecomesMonoAtTheAnalyzerRate() async throws {
        let (stream, sink) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        let bridge = try DictationAudioBridge(source: source, target: target, continuation: sink)
        let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800)!
        buffer.frameLength = 4800
        for channel in 0..<2 {
            for frame in 0..<4800 { buffer.floatChannelData![channel][frame] = 0.25 }
        }
        for _ in 0..<10 { bridge.receive(buffer, at: AVAudioTime(sampleTime: 0, atRate: 48_000)) }
        bridge.finish()
        var frames = 0
        for try await input in stream {
            XCTAssertEqual(input.bufferFormat, target)
            frames += Int((input.bufferDuration.seconds * target.sampleRate).rounded())
        }
        XCTAssertEqual(frames, 16_000, accuracy: 2)
    }

    func testOverloadEndsRecognitionWithoutSilentlySkippingAudio() async throws {
        let (stream, sink) = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let bridge = try DictationAudioBridge(source: source, target: target, continuation: sink)
        let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800)!
        buffer.frameLength = 4800
        for _ in 0..<2 { bridge.receive(buffer, at: AVAudioTime(sampleTime: 0, atRate: 48_000)) }
        var frames = 0
        do {
            for try await input in stream { frames += Int((input.bufferDuration.seconds * target.sampleRate).rounded()) }
            XCTFail("Dropped audio must interrupt the session")
        } catch let error as DictationIssue {
            XCTAssertEqual(error, .interrupted)
        }
        XCTAssertGreaterThan(frames, 0)
    }
}
