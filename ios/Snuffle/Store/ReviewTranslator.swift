import SnuffleKit
import SwiftUI
// TranslationSession is not Sendable; the session `translationTask` hands over is only used on the main actor.
@preconcurrency import Translation

/// Translates store reviews written in another language into the app's language, on the phone with Apple's Translation
/// framework: nothing is sent anywhere. A language already on the phone is translated as its reviews come on screen; one
/// that needs downloading waits for the person to ask, and the system asks before downloading.
@MainActor @Observable
final class ReviewTranslator {
    enum Status: Equatable {
        /// Shown as written: in the reader's language, a language the phone cannot translate, or too short to tell.
        case asWritten
        /// The phone can translate it once its language is downloaded.
        case downloadable
        case translating
        case translated(title: String?, body: String)
    }

    /// A review as it reads: an edited review is translated again.
    private struct Key: Hashable {
        var id: String
        var title: String?
        var body: String

        init(_ review: Review) {
            id = review.id
            title = review.title
            body = review.body
        }
    }

    /// The language the app speaks.
    let reader = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    /// Reviews the person turned back to the original, by id.
    private(set) var showsOriginal: Set<String> = []
    /// The language being translated, for `translationTask`; nil when nothing waits.
    private(set) var configuration: TranslationSession.Configuration?

    private var statuses: [Key: Status] = [:]
    /// The language of each review the phone can translate.
    private var languages: [Key: Locale.Language] = [:]
    /// Waiting for a session in their language, and waiting for their language to be downloaded.
    private var waiting: [Key: Review] = [:]
    private var held: [Key: Review] = [:]
    /// Languages the person asked to download, until the download ends.
    private var asked: Set<Locale.Language> = []

    func status(_ review: Review) -> Status { statuses[Key(review)] ?? .asWritten }

    /// The language a review is written in, when the phone can translate it.
    func language(of review: Review) -> Locale.Language? { languages[Key(review)] }

    /// What a card shows: the translation, unless the person turned back to the original.
    func shown(_ review: Review) -> (title: String?, body: String) {
        if case .translated(let title, let body) = status(review), !showsOriginal.contains(review.id) {
            return (title ?? review.title, body)
        }
        return (review.title, review.body)
    }

    func toggleOriginal(_ review: Review) {
        if showsOriginal.remove(review.id) == nil { showsOriginal.insert(review.id) }
    }

    /// A review came on screen: works out its language once, and translates it when the language is on the phone.
    func appeared(_ review: Review) async {
        let key = Key(review)
        guard statuses[key] == nil else { return }
        statuses[key] = .asWritten
        guard let source = ReviewLanguage.of(review), !ReviewLanguage.reads(source, as: reader) else { return }
        #if DEBUG
        if Self.fakes {
            languages[key] = source
            // A Google Play review shows the download step; the others are translated straight away.
            statuses[key] = review.platform == .googlePlay ? .downloadable : Self.fake(review)
            return
        }
        #endif
        switch await LanguageAvailability().status(from: source, to: reader) {
        case .installed:
            languages[key] = source
            enqueue(review)
        case .supported:
            languages[key] = source
            statuses[key] = .downloadable
            held[key] = review
        default:
            break
        }
    }

    /// The person asked for a translation, which downloads the language first.
    func translate(_ review: Review) {
        let key = Key(review)
        guard let source = languages[key] else { return }
        #if DEBUG
        if Self.fakes { statuses[key] = Self.fake(review); return }
        #endif
        asked.insert(source)
        held[key] = nil
        enqueue(review)
    }

    private func enqueue(_ review: Review) {
        let key = Key(review)
        guard let source = languages[key] else { return }
        statuses[key] = .translating
        waiting[key] = review
        if configuration == nil { configuration = .init(source: source, target: reader) }
    }

    /// The `translationTask` of `configuration`: translates every review waiting in its language, then moves on to
    /// the next language.
    func run(_ session: TranslationSession) async {
        guard let source = configuration?.source else { return }
        while true {
            let batch = waiting.filter { languages[$0.key] == source }
            if batch.isEmpty { break }
            for key in batch.keys { waiting[key] = nil }
            do {
                try await translate(Array(batch.values), with: session)
            } catch {
                // Leaving the tab ends the task; it runs again when the tab is back.
                if Task.isCancelled {
                    waiting.merge(batch) { old, _ in old }
                    return
                }
                await failed(Array(batch.values), in: source, session: session)
                break
            }
            if asked.remove(source) != nil { Analytics.reviewTranslationResolved(downloaded: true) }
            // The language is on the phone now: its other reviews follow without asking.
            for (key, review) in held where languages[key] == source {
                held[key] = nil
                enqueue(review)
            }
        }
        let next = waiting.keys.first.flatMap { languages[$0] }
        configuration = next.map { .init(source: $0, target: reader) }
    }

    #if DEBUG
    /// The simulator cannot translate: `-fakeTranslation` stands in for it in UI tests and screenshots.
    static let fakes = ProcessInfo.processInfo.arguments.contains("-fakeTranslation")

    static func fake(_ text: String) -> String { "[译] " + text } // l10n-ignore: a stand-in translation

    private static func fake(_ review: Review) -> Status {
        .translated(title: review.title.map(fake), body: fake(review.body))
    }
    #endif

    /// One piece of text, as a reply in the reviewer's language.
    func translate(_ text: String, with session: TranslationSession) async throws -> String {
        try await session.translate(text).targetText
    }

    private func translate(_ reviews: [Review], with session: TranslationSession) async throws {
        var requests: [TranslationSession.Request] = []
        for review in reviews {
            if let title = review.title, !title.isEmpty {
                requests.append(.init(sourceText: title, clientIdentifier: "title\n\(review.id)"))
            }
            requests.append(.init(sourceText: review.body, clientIdentifier: "body\n\(review.id)"))
        }
        let responses = try await session.translations(from: requests)
        let texts = Dictionary(responses.compactMap { response in response.clientIdentifier.map { ($0, response.targetText) } }) { first, _ in first }
        for review in reviews {
            guard let body = texts["body\n\(review.id)"] else { statuses[Key(review)] = .asWritten; continue }
            statuses[Key(review)] = .translated(title: texts["title\n\(review.id)"], body: body)
        }
    }

    /// A batch that failed: the download was turned down, so the button comes back; or the language is there and some
    /// text could not be translated, so each review is tried alone and shown as written if it fails again.
    private func failed(_ reviews: [Review], in source: Locale.Language, session: TranslationSession) async {
        guard await LanguageAvailability().status(from: source, to: reader) == .installed else {
            if asked.remove(source) != nil { Analytics.reviewTranslationResolved(downloaded: false) }
            for review in reviews {
                statuses[Key(review)] = .downloadable
                held[Key(review)] = review
            }
            return
        }
        for review in reviews {
            if (try? await translate([review], with: session)) == nil { statuses[Key(review)] = .asWritten }
        }
    }
}

/// The small button under a review: 翻译 for a language still to download, then 看原文 / 看译文.
struct TranslationButton: View {
    var review: Review
    /// Off on a sheet: the download prompt belongs to the 商店 tab, whose task asks for it.
    var offersDownload = true
    @Environment(ReviewTranslator.self) private var translator

    var body: some View {
        switch translator.status(review) {
        case .asWritten:
            EmptyView()
        case .downloadable where !offersDownload:
            EmptyView()
        case .downloadable:
            pill(String(localized: "翻译"), outlined: true) { translator.translate(review) }
                .accessibilityIdentifier("translate-\(review.storeId)")
        case .translating:
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 44)
                .accessibilityLabel(Text("正在翻译"))
        case .translated:
            let original = translator.showsOriginal.contains(review.id)
            pill(original ? String(localized: "看译文") : String(localized: "看原文"), filled: original) {
                translator.toggleOriginal(review)
            }
            .accessibilityIdentifier("original-\(review.storeId)")
        }
    }

    private func pill(_ title: String, outlined: Bool = false, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "translate").font(.system(size: 12, weight: .bold))
                Text(verbatim: title)
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(filled ? Palette.paper : Palette.ink)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(filled ? Palette.ink : outlined ? Color.clear : Palette.pill, in: Capsule())
            .overlay { if outlined { Capsule().strokeBorder(Palette.ink, lineWidth: 1.5) } }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
