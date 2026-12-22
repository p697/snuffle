import SnuffleKit
import SwiftUI
import Translation

/// Translates store reviews written in another language into the app's language as they come on screen, always
/// through Google Translate so every language behaves consistently without waiting for system language packs.
/// Where Google is out of reach the card offers the system's translation sheet, and Google is tried again later,
/// so a dropped request does not leave reviews untranslated.
@MainActor @Observable
final class ReviewTranslator {
    enum Status: Equatable {
        /// Shown as written: in the reader's language, or too short to tell.
        case asWritten
        case translating
        case translated(title: String?, body: String)
        /// Google could not be reached: tried again later, and the system's translation sheet is a tap away.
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

    typealias Fetch = @Sendable (_ text: String, _ target: Locale.Language) async throws -> String

    /// Google requests in flight at once: gentle enough to avoid per-IP throttling while translating a screenful together.
    static let width = 3
    /// After Google fails, it is left alone this long before reviews it missed try again: short at first, since a
    /// dropped request is usually a blip, and longer while it stays out of reach, where every request would hang.
    static let pauses: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(600)]
    /// Failed pauses in a row after which a tap on 翻译 opens the system sheet without asking Google first.
    static let givesUpAfter = 3

    /// Isolated per-review translation state so translating one review never invalidates sibling cards while scrolling.
    @MainActor @Observable
    fileprivate final class Cell {
        var status: Status = .asWritten
    }

    @MainActor @Observable
    fileprivate final class OriginalCell {
        var showsOriginal = false
    }

    /// The language the app speaks.
    let reader: Locale.Language
    /// Reviews the person turned back to the original, by id. Kept as a computed view over per-id cells for tests/callers.
    var showsOriginal: Set<String> {
        Set(originalCells.compactMap { $0.value.showsOriginal ? $0.key : nil })
    }

    @ObservationIgnored private var cells: [Key: Cell] = [:]
    @ObservationIgnored private var originalCells: [String: OriginalCell] = [:]
    /// Reviews already checked on screen (including ones in the reader's language, so scrolling does not re-detect them).
    @ObservationIgnored private var checked: Set<Key> = []
    /// The language each translated review was written in.
    @ObservationIgnored private var languages: [Key: Locale.Language] = [:]
    /// Reviews that could not be translated, being tried again.
    @ObservationIgnored private var retrying: Set<Key> = []
    private let google: Fetch
    private let retryDelay: Duration
    /// Pauses in a row that ended with Google still failing.
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var pausedUntil: ContinuousClock.Instant?
    @ObservationIgnored private var wakeUp: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        reader: Locale.Language = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en"),
        retryDelay: Duration = .seconds(1),
        google: @escaping Fetch = { try await GoogleTranslate().translate($0, to: $1).text }
    ) {
        self.reader = reader
        self.retryDelay = retryDelay
        self.google = google
    }

    private func cell(for key: Key) -> Cell {
        if let existing = cells[key] { return existing }
        let created = Cell()
        cells[key] = created
        return created
    }

    private func originalCell(for id: String) -> OriginalCell {
        if let existing = originalCells[id] { return existing }
        let created = OriginalCell()
        originalCells[id] = created
        return created
    }

    func status(_ review: Review) -> Status { cell(for: Key(review)).status }

    func isShowingOriginal(_ review: Review) -> Bool { originalCell(for: review.id).showsOriginal }

    /// The language of a review shown translated: a reply can go out in it.
    func language(of review: Review) -> Locale.Language? {
        guard case .translated = status(review) else { return nil }
        return languages[Key(review)]
    }

    /// What a card shows: the translation, unless the person turned back to the original.
    func shown(_ review: Review) -> (title: String?, body: String) {
        if case .translated(let title, let body) = status(review), !isShowingOriginal(review) {
            return (title ?? review.title, body)
        }
        return (review.title, review.body)
    }

    func toggleOriginal(_ review: Review) {
        originalCell(for: review.id).showsOriginal.toggle()
    }

    /// Whether a tap on 翻译 asks Google once more before the system sheet: not once it has kept failing.
    var asksGoogleOnTap: Bool { failures < Self.givesUpAfter }

    /// A review came on screen: translated once, if it is in another language. The translation runs on its own,
    /// so a card redrawn by a refresh or scrolled past does not leave its review half done.
    @discardableResult
    func appeared(_ review: Review) -> Task<Void, Never>? {
        let key = Key(review)
        guard checked.insert(key).inserted else { return nil }
        let cell = cell(for: key)
        guard let source = ReviewLanguage.of(review), !ReviewLanguage.reads(source, as: reader) else {
            cell.status = .asWritten
            return nil
        }
        languages[key] = source
        if let demo = Self.demoTranslation(review) {
            cell.status = demo
            return nil
        }
        cell.status = .translating
        return Task { await translate(key, tries: 2) }
    }

    /// Lumen Notes' fictional review is also used in demos of Ask. Its "notebooks" are collections of notes.
    private static func demoTranslation(_ review: Review) -> Status? {
        #if DEBUG
        guard !fakes else { return nil }
        #endif
        guard review.projectId == DemoWorld.lumenId, review.platform == .appStore, review.storeId == "d1" else { return nil }
        return .translated(
            title: String(localized: "同步后，我的笔记不见了", comment: "Title of the fictional Lumen Notes App Store review, shown as a translation. The original stays in English."),
            body: String(localized: "上次更新后，我的 iPad 上有两个笔记本不见了，手机上还能看到。我付了费，请把同步问题修好。", comment: "Fictional Lumen Notes review. Notebooks are digital collections of notes, not computers. The reviewer already pays for the app.")
        )
    }

    /// The person tapped 翻译: Google is asked once more, now. False when it still fails.
    func retry(_ review: Review) async -> Bool {
        let key = Key(review)
        let cell = cell(for: key)
        guard cell.status == .unavailable, !retrying.contains(key) else { return cell.status != .unavailable }
        cell.status = .translating
        pausedUntil = nil
        await translate(key, tries: 1)
        return cell.status != .unavailable
    }

    /// The app came back to the screen, or the person pulled to refresh: Google is asked again from the start.
    func resume() {
        let hasMissed = cells.values.contains { $0.status == .unavailable }
        guard failures > 0 || pausedUntil != nil || hasMissed else { return }
        failures = 0
        pausedUntil = nil
        wakeUp?.cancel()
        // Give mobile / VPN sockets one retry right after waking up instead of re-pausing on the first blip.
        retryMissed(tries: 2)
    }

    private func translate(_ key: Key, tries: Int) async {
        guard let source = languages[key] else { return }
        let cell = cell(for: key)
        do {
            let title: String?
            let body: String
            if let original = key.title, !original.isEmpty {
                if !original.contains("\n") {
                    // Send title and body in one Google request to halve request count and keep language context together.
                    let combined = try await translate(original + "\n\n" + key.body, from: source, to: reader, tries: tries)
                    if let split = Self.splitCombined(combined) {
                        title = split.title
                        body = split.body
                    } else {
                        title = try await translate(original, from: source, to: reader, tries: tries)
                        body = try await translate(key.body, from: source, to: reader, tries: tries)
                    }
                } else {
                    title = try await translate(original, from: source, to: reader, tries: tries)
                    body = try await translate(key.body, from: source, to: reader, tries: tries)
                }
            } else {
                title = nil
                body = try await translate(key.body, from: source, to: reader, tries: tries)
            }
            let unchanged = body == key.body && (title == nil || title == key.title)
            cell.status = unchanged ? .asWritten : .translated(title: title, body: body)
        } catch {
            cell.status = .unavailable
        }
    }

    private static func splitCombined(_ text: String) -> (title: String, body: String)? {
        let range = text.range(of: "\n\n") ?? text.range(of: "\n")
        guard let range else { return nil }
        let title = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !body.isEmpty else { return nil }
        return (title, body)
    }

    /// Reviews Google missed try again, keeping their 翻译 button meanwhile so nothing flickers where Google stays
    /// out of reach.
    private func retryMissed(tries: Int) {
        for (key, cell) in cells where cell.status == .unavailable && !retrying.contains(key) {
            retrying.insert(key)
            Task {
                await translate(key, tries: tries)
                retrying.remove(key)
            }
        }
    }

    /// `text` in `target` through Google Translate.
    func translate(_ text: String, from source: Locale.Language?, to target: Locale.Language, tries: Int = 2) async throws -> String {
        #if DEBUG
        if Self.fakes {
            // Google Play reviews stand for the case where Google is out of reach.
            if source?.languageCode == "es" || source?.languageCode == "uk" { throw URLError(.notConnectedToInternet) }
            return Self.fake(text)
        }
        #endif
        return try await askGoogle(text, to: target, tries: tries)
    }

    /// The model usually drafts in the reviewer's language, but can also answer in the reader's when asked.
    func previewDraft(_ draft: String, reviewer: Locale.Language) async throws -> String {
        let source = ReviewLanguage.recognized(draft) ?? reviewer
        guard !ReviewLanguage.reads(source, as: reader) else { return draft }
        return try await translate(draft, from: source, to: reader)
    }

    /// One request to Google. Tried twice when it comes from the screen on its own: a single dropped request is
    /// common on a phone.
    private func askGoogle(_ text: String, to target: Locale.Language, tries: Int) async throws -> String {
        guard !paused else { throw URLError(.cannotConnectToHost) }
        await slot()
        defer { release() }
        var tried = 0
        while true {
            // Another request found Google out of reach while this one waited.
            guard !paused else { throw URLError(.cannotConnectToHost) }
            do {
                let result = try await google(text, target)
                reached()
                return result
            } catch {
                // A reply being typed moved on: not Google's fault.
                if Task.isCancelled { throw error }
                tried += 1
                if tried < tries, (try? await Task.sleep(for: retryDelay)) != nil { continue }
                missed()
                throw error
            }
        }
    }

    private var paused: Bool { pausedUntil.map { ContinuousClock.now < $0 } ?? false }

    private func reached() {
        guard failures > 0 || pausedUntil != nil else { return }
        failures = 0
        pausedUntil = nil
        wakeUp?.cancel()
        // The reviews it missed need not wait for the pause to end.
        retryMissed(tries: 2)
    }

    private func missed() {
        // Requests that ran together fail together: one pause for all of them.
        guard !paused else { return }
        let pause = Self.pauses[min(failures, Self.pauses.count - 1)]
        failures += 1
        pausedUntil = .now + pause
        wakeUp?.cancel()
        wakeUp = Task { [weak self] in
            guard (try? await Task.sleep(for: pause)) != nil, let self else { return }
            pausedUntil = nil
            retryMissed(tries: 1)
        }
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
    /// UI tests: `-fakeTranslation` stands in for Google, so tests neither need the network nor depend on it.
    static let fakes = ProcessInfo.processInfo.arguments.contains("-fakeTranslation")

    static func fake(_ text: String) -> String {
        text.components(separatedBy: "\n\n").map { "[译] " + $0 }.joined(separator: "\n\n") // l10n-ignore: a stand-in translation
    }
    #endif
}

/// The small button under a review: 看原文 / 看译文, or 翻译 when Google could not be reached.
struct TranslationButton: View {
    var review: Review
    @Environment(ReviewTranslator.self) private var translator
    @Environment(AppModel.self) private var model: AppModel?
    @State private var presenting = false

    var body: some View {
        switch translator.status(review) {
        case .asWritten:
            EmptyView()
        case .translating:
            ProgressView()
                .controlSize(.small)
                .frame(width: 44, height: 32)
                .padding(.vertical, -4)
                .accessibilityLabel(Text("正在翻译"))
        case .translated:
            let original = translator.isShowingOriginal(review)
            pill(original ? String(localized: "看译文") : String(localized: "看原文"), filled: original) {
                model?.feedback.select()
                withAnimation(.snappy(duration: 0.2)) { translator.toggleOriginal(review) }
            }
            .accessibilityIdentifier("original-\(review.storeId)")
        case .unavailable:
            // Google first, unless it has kept failing; the system's sheet when it still cannot be reached.
            pill(String(localized: "翻译"), outlined: true) {
                model?.feedback.tap()
                guard translator.asksGoogleOnTap else { return presenting = true }
                Task { if !(await translator.retry(review)) { presenting = true } }
            }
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
            .frame(height: 30)
            .background(filled ? Palette.ink : outlined ? Color.clear : Palette.pill, in: Capsule())
            .overlay { if outlined { Capsule().strokeBorder(Palette.ink, lineWidth: 1.5) } }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.94))
        .padding(.vertical, -7)
    }
}
