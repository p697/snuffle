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
    func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws
    func finish()
    func cancel()
}

@MainActor @Observable
final class AskDictation {
    enum Phase { case idle, preparing, listening, finishing }
    private(set) var phase = Phase.idle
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

    /// Keep the text already shown. Late audio, permission and final callbacks belong to the old session.
    func cancel() {
        let previous = session
        session = nil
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
    private var complete: (() -> Void)?
    func start(locale: Locale, update: @escaping @MainActor (String) -> Void, ended: @escaping @MainActor (DictationIssue?) -> Void) async throws {
        update("weekly")
        update("weekly revenue")
        complete = {
            update("weekly revenue trend")
            ended(nil)
        }
    }
    func finish() { complete?() }
    func cancel() { complete = nil }
}
#endif
