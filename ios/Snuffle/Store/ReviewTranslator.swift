import SnuffleKit
import SwiftUI
// TranslationSession is not Sendable; each one is made and used on the main actor.
@preconcurrency import Translation

/// Translates store reviews written in another language into the app's language as they come on screen. iOS
/// translates on the phone when both languages are already downloaded (iOS 26 and later); otherwise Google Translate
/// does, so no language waits for a download. Where Google is out of reach the card offers the system's translation
/// sheet instead.
@MainActor @Observable
final class ReviewTranslator {
    enum Status: Equatable {
        /// Shown as written: in the reader's language, or too short to tell.
        case asWritten
        case translating
        case translated(title: String?, body: String)
        /// Google could not be reached: the system's translation sheet is a tap away.
        case unavailable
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

    /// Google requests in flight at once: a long list scrolled fast asks a few at a time.
    static let width = 4
    /// After Google fails, it is not asked again for this long: where it is blocked every request would hang.
    static let pause: TimeInterval = 600

    /// The language the app speaks.
    let reader = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    /// Reviews the person turned back to the original, by id.
    private(set) var showsOriginal: Set<String> = []

    private var statuses: [Key: Status] = [:]
    /// The language each translated review was written in.
    private var languages: [Key: Locale.Language] = [:]
    /// Whether iOS has each language pair downloaded, asked once per launch.
    private var installed: [String: Bool] = [:]
    private let google = GoogleTranslate()
    private var googleFailed: Date?
    private var inFlight = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func status(_ review: Review) -> Status { statuses[Key(review)] ?? .asWritten }

    /// The language of a review shown translated: a reply can go out in it.
    func language(of review: Review) -> Locale.Language? {
        guard case .translated = status(review) else { return nil }
        return languages[Key(review)]
    }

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

    /// A review came on screen: translated once, if it is in another language.
    func appeared(_ review: Review) async {
        let key = Key(review)
        guard statuses[key] == nil else { return }
        statuses[key] = .asWritten
        guard let source = ReviewLanguage.of(review), !ReviewLanguage.reads(source, as: reader) else { return }
        languages[key] = source
        statuses[key] = .translating
        do {
            var translatedTitle: String?
            if let title = review.title, !title.isEmpty { translatedTitle = try await translate(title, from: source, to: reader) }
            let body = try await translate(review.body, from: source, to: reader)
            statuses[key] = body == review.body ? .asWritten : .translated(title: translatedTitle, body: body)
        } catch {
            // Scrolled away: tried again when it comes back.
            statuses[key] = Task.isCancelled ? nil : .unavailable
        }
    }

    /// `text` in `target`: on the phone when iOS has both languages downloaded, otherwise through Google.
    func translate(_ text: String, from source: Locale.Language?, to target: Locale.Language) async throws -> String {
        #if DEBUG
        if Self.fakes {
            // Google Play reviews stand for the case where Google is out of reach.
            if source?.languageCode == "es" || source?.languageCode == "uk" { throw URLError(.notConnectedToInternet) }
            return Self.fake(text)
        }
        #endif
        if #available(iOS 26, *), let source, await isInstalled(source, target) {
            if let text = try? await TranslationSession(installedSource: source, target: target).translate(text).targetText {
                return text
            }
        }
        if let googleFailed, Date.now.timeIntervalSince(googleFailed) < Self.pause { throw URLError(.cannotConnectToHost) }
        await slot()
        defer { release() }
        do {
            return try await google.translate(text, to: target).text
        } catch {
            if !Task.isCancelled { googleFailed = .now }
            throw error
        }
    }

    private func isInstalled(_ source: Locale.Language, _ target: Locale.Language) async -> Bool {
        let pair = source.minimalIdentifier + ">" + target.minimalIdentifier
        if let known = installed[pair] { return known }
        let known = await LanguageAvailability().status(from: source, to: target) == .installed
        installed[pair] = known
        return known
    }

    private func slot() async {
        guard inFlight >= Self.width else {
            inFlight += 1
            return
        }
        // The slot passes straight from the request that ends.
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { inFlight -= 1 } else { waiters.removeFirst().resume() }
    }

    #if DEBUG
    /// UI tests: `-fakeTranslation` stands in for Google and iOS, so tests neither need the network nor depend on it.
    static let fakes = ProcessInfo.processInfo.arguments.contains("-fakeTranslation")

    static func fake(_ text: String) -> String { "[译] " + text } // l10n-ignore: a stand-in translation
    #endif
}

/// The small button under a review: 看原文 / 看译文, or 翻译 for the system's translation sheet when Google is out of
/// reach.
struct TranslationButton: View {
    var review: Review
    @Environment(ReviewTranslator.self) private var translator
    @State private var presenting = false

    var body: some View {
        switch translator.status(review) {
        case .asWritten:
            EmptyView()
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
        case .unavailable:
            pill(String(localized: "翻译"), outlined: true) { presenting = true }
                .accessibilityIdentifier("translate-\(review.storeId)")
                .translationPresentation(isPresented: $presenting, text: [review.title, review.body].compactMap { $0 }.joined(separator: "\n"))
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
