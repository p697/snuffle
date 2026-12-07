import Foundation
import Observation

enum DictationIssue: Error, Identifiable {
    case permission, unavailable, interrupted, noSpeech

    var id: Self { self }

    var message: String {
        switch self {
        case .permission: String(localized: "请在设置中允许语音输入。")
        case .unavailable: String(localized: "此设备暂时无法识别当前语言。")
        case .interrupted: String(localized: "听写中断，请检查草稿。")
        case .noSpeech: String(localized: "没有听清，请再试一次。")
        }
    }
}

/// A session reports the complete current hypothesis. A replacement never appends the same words twice.
@MainActor
protocol DictationSession: AnyObject {
    var level: Double { get }
    var provisional: String { get }
    func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws
    func finish()
    func cancel()
}

@MainActor @Observable
final class AskDictation {
    enum Phase { case idle, preparing, listening, finishing }
    private(set) var phase = Phase.idle
    private(set) var tentativeCount = 0
    private(set) var levels = [Double](repeating: 0, count: 5)
    private var restoreDraft: (() -> Void)?
    var issue: DictationIssue?
    private var session: (any DictationSession)?
    private var startup: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var afterFinal: (() -> Void)?
    private var heard = false
    private let makeSession: () -> any DictationSession
    private let finishTimeout: Duration

    init(finishTimeout: Duration = .milliseconds(1200), makeSession: @escaping () -> any DictationSession = { PhoneDictationSession() }) {
        self.finishTimeout = finishTimeout
        self.makeSession = makeSession
    }

    func start(draft: String, locale: Locale, update: @escaping @MainActor (String) -> Void) {
        guard phase == .idle, draft.count < AskStore.maxQuestion else { return }
        let current = makeSession()
        restoreDraft = { update(draft) }
        session = current
        phase = .preparing
        heard = false
        issue = nil
        startup = Task { [self, current] in
            do {
                try Task.checkCancellation()
                try await current.start(locale: locale) { [weak self, weak current] words in
                    guard let self, let current, self.session === current else { return }
                    self.heard = !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let joined = Self.join(draft, words, locale: locale)
                    let tail = Self.join("", current.provisional, locale: locale).suffix(10)
                    self.tentativeCount = joined.hasSuffix(tail) ? min(tail.count, max(0, joined.count - draft.count)) : 0
                    update(String(joined.prefix(AskStore.maxQuestion)))
                    if joined.count >= AskStore.maxQuestion || words.utf8.count >= Self.maxHypothesisBytes { self.cancel() }
                } ended: { [weak self, weak current] error in
                    guard let self, let current, self.session === current else { return }
                    let action = error == nil && self.heard ? self.afterFinal : nil
                    self.issue = error ?? (self.heard ? nil : .noSpeech)
                    self.cancel()
                    action?()
                }
                guard session === current else { return }
                phase = .listening
                Analytics.askDictationStarted()
                deadline = Task {
                    try? await Task.sleep(for: .seconds(120))
                    if !Task.isCancelled { finish() }
                }
            } catch {
                guard session === current else { return }
                issue = error as? DictationIssue ?? .interrupted
                cancel()
            }
        }
    }

    // Only distinctive Latin spellings observed in mixed-language dictation. Adjacent Han characters are common.
    // Never rewrite a typed prefix, longer identifiers, or real phrases such as "post hoc".
    private static let productSpellings = [
        (pattern: try! NSRegularExpression(pattern: #"(?i)(?<![a-z0-9_])reven(?:ue|ew) ?cat(?![a-z0-9_])"#), name: "RevenueCat"),
        (pattern: try! NSRegularExpression(pattern: #"(?i)(?<![a-z0-9_])post ?ho[gk](?![a-z0-9_])"#), name: "PostHog")
    ]

    // Leave room for recognition whitespace and spelling corrections before applying the visible character limit.
    private static let maxHypothesisBytes = AskStore.maxQuestion * 16
    private static let spaceBeforePunctuation = try! NSRegularExpression(pattern: #"[ \t]+(?=[，。！？；：、])"#) // l10n-ignore

    static func join(_ draft: String, _ words: String, locale: Locale) -> String {
        let bounded = String(decoding: words.utf8.prefix(maxHypothesisBytes), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuated = spaceBeforePunctuation.stringByReplacingMatches(
            in: bounded, range: NSRange(bounded.startIndex..., in: bounded), withTemplate: ""
        )
        let words = productSpellings.reduce(punctuated) { text, spelling in
            spelling.pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: spelling.name)
        }
        guard !draft.isEmpty, !words.isEmpty else { return draft + words }
        let spaced = !["zh", "ja", "th"].contains(locale.language.languageCode?.identifier ?? "")
        return draft + (spaced && draft.last?.isWhitespace == false ? " " : "") + words
    }

    func finish(then action: (() -> Void)? = nil) {
        guard phase == .listening else { return }
        phase = .finishing
        afterFinal = action
        deadline?.cancel()
        deadline = Task {
            try? await Task.sleep(for: finishTimeout)
            guard !Task.isCancelled else { return }
            // A stalled recognizer may still owe us the last words. Keep the visible draft for review.
            issue = .interrupted
            cancel()
        }
        session?.finish()
    }

    /// Only the perch and stop button observe these five samples.
    func sampleLevel() {
        guard phase == .listening, let session else { return }
        let next = Array(levels.dropFirst()) + [session.level]
        if levels != next { levels = next }
    }

    func discard() {
        let restore = restoreDraft
        cancel()
        restore?()
    }

    /// Keep the text already shown. Late audio, permission and final callbacks belong to the old session.
    func cancel() {
        let previous = session
        session = nil
        restoreDraft = nil
        tentativeCount = 0
        levels = Array(repeating: 0, count: 5)
        startup?.cancel()
        startup = nil
        deadline?.cancel()
        deadline = nil
        afterFinal = nil
        phase = .idle
        previous?.cancel()
    }
}

#if DEBUG
/// UI tests drive the same stop/send callbacks without requiring a microphone or downloaded assets.
final class FixtureDictationSession: DictationSession {
    private let silent = ProcessInfo.processInfo.arguments.contains("-silentDictation")
    var level: Double { silent ? 0 : 0.55 + 0.43 * sin(Date.timeIntervalSinceReferenceDate * 17) }
    var provisional = "revenue"
    private var revision: Task<Void, Never>?
    private var complete: (() -> Void)?
    func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
        if silent {
            complete = { ended(nil) }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-fullDictation") {
            let end = "\nREVENUE"
            update(String(repeating: "a", count: AskStore.maxQuestion - end.count) + end)
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-arabicDictation") {
            // Use an all-capitals marker so the screenshot test can read it under the live underline.
            let tail = "REVENUE"
            provisional = tail
            update(String(repeating: "قارن عدد المستخدمين الجدد هذا الأسبوع بالأسبوع الماضي. ", count: 10) + "\n" + tail)
            complete = { ended(nil) }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("-longDictation") {
            let paragraph = String(repeating: "帮我比较这周和上周的新增用户，看看哪个项目增长最快。", count: 23) // l10n-ignore
            revision = Task {
                for length in stride(from: 4, through: 96, by: 4) {
                    guard !Task.isCancelled else { return }
                    let words = String(paragraph.prefix(length))
                    provisional = String(words.suffix(6))
                    update(words)
                    try? await Task.sleep(for: .milliseconds(125))
                }
                guard !Task.isCancelled else { return }
                provisional = "REVENUE"
                update(paragraph + "\nREVENUE")
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                provisional = "PostHog"
                update(String(paragraph.prefix(400)) + "。\n我还想知道，这次增长主要来自哪些地区？请按新增用户数排序，列出前三名，再核对一下 PostHog") // l10n-ignore
            }
            complete = {
                update(paragraph + "\nRevenueCat")
                ended(nil)
            }
            return
        }
        update("weekly")
        update("weekly revenue")
        complete = {
            update("weekly revenue trend")
            ended(nil)
        }
    }
    func finish() { complete?() }
    func cancel() { revision?.cancel(); complete = nil }
}
#endif
