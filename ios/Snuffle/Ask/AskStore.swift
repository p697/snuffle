import CryptoKit
import SnuffleKit
import StoreKit
import SwiftUI
import UIKit

/// One thing an answer looked at: a source read on the phone, or a web search.
nonisolated struct AskStep: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var detail: String?
    var source: ConnectorID?
    /// All sources read by this step in registry order (e.g. GitHub + Linear, or App Store + Google Play).
    var sources: [ConnectorID]?
    /// Visual category for built-in steps (counting, benchmarks, tasks, app arrangement).
    var kind: AskToolKind?
    var projectId: UUID?
    /// What was run, for a card's 口径: the HogQL or the API request.
    var query: String?
    var failure: SourceFailure?
    /// What the result can be drawn as, should the answer point at it (`AskVisual`).
    var visual: AskVisual?
    /// How the answer names the result ("r2"), and the items it lists by their number: what a figure marker the
    /// answer writes points at while it streams (`AskTurn.figure(named:)`).
    var name: String?
    var items: AskItems?
    /// A task or memory tool: it changed what 问问 keeps on the phone rather than looked anything up.
    var own: Bool?
    var searching = false
    var done = false
    /// A later answer may show this chart without refreshing it.
    var readAt: Date?

    /// Every connector this step reads, falling back to `source` for older persisted steps.
    var resolvedSources: [ConnectorID] {
        if let sources, !sources.isEmpty { return sources }
        return source.map { [$0] } ?? []
    }
}

nonisolated struct AskTurn: Codable, Hashable, Identifiable {
    enum Status: String, Codable { case running, done, failed, stopped }

    var id = UUID()
    /// The person's words; empty when they only sent photos.
    var question: String
    /// What the person attached to it (charts, numbers): shown above it and sent before it (`AskAttachment.context`).
    var attachments: [AskAttachment]?
    var photoCount: Int?
    var askedAt = Date.now
    /// The run id the server knows the question by; a new one when it is asked again from the start.
    var questionId = UUID()
    /// Grants required by this turn, including its attachments, history, photos and results. Legacy turns stay
    /// visible on the phone but never go back into an outgoing request without proof of access.
    var access: Data?
    /// Which metric definitions were current when this question started. Never sent to the model.
    var counting: Data?
    /// Used for implicit continuation only. Never included in feedback or analytics.
    var destination: Data?
    var status = Status.running
    var steps: [AskStep] = []
    /// Only explicit references, separate from the steps and usage of this turn.
    var references: [String: Reference]?
    /// Last draft saved or interrupted. A running reply publishes to its own AskStream.
    var draft = ""
    /// How the charts show in the draft, by step id (`AskEngine.Progress.figures`): the answer keeps the same.
    var figures: [String: AskExploration]?
    var answer: AskAnswer?
    var failure: AskFailure?
    var seconds: Double?
    /// Answered with the person's own key rather than the official model.
    var ownKey: Bool?
    /// The person sent this answer as feedback.
    var reported: Bool?
    /// 👍 (1) or 👎 (-1) on an official answer.
    var rating: Int?
    /// Scheduled tasks this question created, shown under the answer with an undo.
    var tasks: [UUID]?
    /// A task the person asked for that the plan refused, shown under the answer with the way to Pro.
    var needsPro: TaskBook.Refusal?
    /// Notes 问问 kept or dropped while answering, shown under the answer with an undo.
    var memory: [MemoryChange]?
    var memoryRejected: Bool?
    /// What 问问 changed, or asks to change, in the person's PostHog, counting or app while answering (`AskChange`),
    /// in the order it came: waiting for their go-ahead while the question runs, then with an undo.
    var changes: [AskChange]?
    /// Buttons 问问 put under the answer for what only the person can do (`AppOffer`): connecting a service, signing
    /// in, a new project, Pro, a screen. The question waits on one until it is done, closed or too long.
    var offers: [AppOffer]?
    /// Asked by a scheduled task, not the person: it may not make tasks, and is charged as a task's question.
    var fromTask: Bool?
    /// What a standing question is about, for answering it again from here rather than asking anew: 问问讲讲 on a
    /// number, under the counting it was explained for (`AskStore.explain`).
    var topic: String?
    /// An answer prepared on the phone, such as a brief or the demo reply.
    var byRules: Bool?
    var sampleAI: Bool?

    /// Older ordinary attachments could have been captured before the turn got its grants.
    /// Their source cannot be established after the fact, even if the workspace still looks alike.
    var hasAttachmentOrigins: Bool {
        guard let attachments else { return true }
        return attachments.count <= AskAttachment.limit && attachments.allSatisfy(\.hasOrigin)
    }

    var isRunning: Bool { status == .running }
    /// What names the turn in titles and banners: its words, or "图片" for photos sent without any.
    var heading: String { question.isEmpty ? String(localized: "图片") : question }
    var searches: Int { steps.count(where: \.searching) }
    /// The question as a later one's history has it: with what it had attached named, not shown again.
    func asked(projects: [Project]) -> String {
        AskAttachment.mention(attachments ?? [], projects: projects).map { "\(question)\n(\($0))" } ?? question
    }

    /// On disk, a pointer to the original turn. Resolve it once on load, never copy a chart or query to disk.
    struct Reference: Codable, Hashable {
        let turnId: UUID
        var step: AskStep?

        enum CodingKeys: String, CodingKey { case turnId }
    }

    func step(_ id: String?) -> AskStep? {
        guard let id else { return nil }
        return references?[id]?.step ?? steps.first { $0.id == id }
    }

    func step(for card: AskCard) -> AskStep? { step(card.callId) }

    func origin(of callId: String?) -> UUID {
        callId.flatMap { references?[$0]?.turnId } ?? id
    }

    func chartAttachment(_ id: String) -> AskAttachment? {
        guard let step = step(id), let visual = step.visual, let project = step.projectId else { return nil }
        return .answerChart(step: id, title: step.title, visual: visual, query: step.query, project: project,
                            at: step.readAt ?? askedAt, originTurn: origin(of: id))
    }

    /// A persisted projection is usable only while its supporting steps can still be resolved.
    /// Losing the optional second source should not hide the primary result.
    func exploration(for id: String) -> AskExploration? {
        guard let view = answer.map({ $0.exploration(of: id) }) ?? figures?[id], view.callId == id,
              view.companionCallId == nil || step(view.companionCallId) != nil else { return nil }
        if let other = view.detail?.callId, step(other) == nil {
            return AskExploration(callId: id, panel: view.panel, companionCallId: view.companionCallId)
        }
        return view
    }

    /// A presentation may group two reads. Its @ adds the two raw charts or nothing at all.
    func chartAttachments(_ exploration: AskExploration) -> [AskAttachment] {
        guard let item = chartAttachment(exploration.callId) else { return [] }
        guard let id = exploration.companionCallId else { return [item] }
        guard let other = chartAttachment(id), item.id != other.id else { return [] }
        return [item, other]
    }

    /// The figure a marker of the answer being written names ("r2", "r3.2", "a1" or a call id), as
    /// `AskAnswer.verified` will once it is done, so a figure shown while the answer streams is the one it keeps.
    func figure(named name: String) -> AskFigure? {
        if let step = steps.first(where: { $0.visual != nil && ($0.name == name || $0.id == name) }) {
            // Either read of a pair names the one chart they share.
            return .chart(figures?[step.id]?.callId ?? step.id)
        }
        if let step = references?.values.first(where: { $0.step?.name == name || $0.step?.id == name })?.step,
           step.visual != nil { return .chart(step.id) }
        if let dot = name.lastIndex(of: "."), let number = Int(name[name.index(after: dot)...]) {
            let result = String(name[..<dot])
            guard let items = steps.first(where: { $0.name == result || $0.id == result })?.items,
                  items.ids.indices.contains(number - 1) else { return nil }
            let id = items.ids[number - 1]
            return switch items.kind {
            case .review: .review(id)
            case .image: .image(id)
            default: nil
            }
        }
        return AskAttachment.reviewRefs(attachments ?? [])[name].map(AskFigure.review)
    }
}

nonisolated struct AskConversation: Codable, Hashable, Identifiable {
    var id = UUID()
    /// The project it is about; nil for every project.
    var projectId: UUID?
    var demo: Bool
    /// The scheduled task whose results it collects.
    var taskId: UUID?
    var turns: [AskTurn] = []
    var unread = false
    var updatedAt = Date.now

    var title: String { turns.first?.heading ?? "" }
    var isRunning: Bool { turns.contains(where: \.isRunning) }

    /// A late task result must still have its own turn. Drop completed entries outside the retained tail
    /// without shifting a different run into the removed one's identity.
    mutating func trimTaskRuns(to limit: Int) -> Set<UUID> {
        guard taskId != nil, turns.count > limit else { return [] }
        let expired = Set(turns.dropLast(limit).filter { !$0.isRunning }.map(\.id))
        if !expired.isEmpty { turns.removeAll { expired.contains($0.id) } }
        return expired
    }

    /// A position in one immutable save snapshot. The background queue never sees the live streams.
    struct Draft: Sendable {
        let conversation: Int
        let turn: Int
        let id: UUID
        let text: String
    }

    static func recording(_ history: [Self], drafts: [Draft]) -> [Self] {
        guard !drafts.isEmpty else { return history }
        var result = history
        for draft in drafts {
            let c = draft.conversation, t = draft.turn
            guard history.indices.contains(c), history[c].turns.indices.contains(t),
                  history[c].turns[t].id == draft.id, history[c].turns[t].isRunning else { continue }
            result[c].turns[t].draft = draft.text
        }
        return result
    }

    /// Each answer cites at most four charts and six pairs of numbers. Resolve them once in the same
    /// bounded slice as AskStore.history. A missing or removed turn cannot redirect a reference.
    func references(for answer: AskAnswer, in thread: AskThread, at index: Int) -> [String: AskTurn.Reference]? {
        var selected: [String: AskTurn.Reference] = [:]
        for (id, source) in thread.citedEarlier(by: answer) {
            guard let turn = source.turnId else { continue }
            let reference = AskTurn.Reference(turnId: turn)
            guard let resolved = resolve(reference, id: id, at: index),
                  resolved.step?.projectId == source.projectId, resolved.step?.source == source.source else { continue }
            selected[id] = resolved
        }
        return selected.isEmpty ? nil : selected
    }

    private func resolve(_ reference: AskTurn.Reference, id: String, at index: Int) -> AskTurn.Reference? {
        guard turns.indices.contains(index),
              let original = turns[..<index].suffix(AskThread.maxHistory * 2).first(where: { $0.id == reference.turnId }),
              original.status == .done,
              var step = original.steps.first(where: { $0.id == id && $0.done && $0.failure == nil }) else { return nil }
        step.readAt = step.readAt ?? original.askedAt
        return AskTurn.Reference(turnId: reference.turnId, step: step)
    }

    mutating func restoreReferences(at index: Int) {
        guard let pointers = turns[index].references else { return }
        var resolved: [String: AskTurn.Reference] = [:]
        for (id, pointer) in pointers { resolved[id] = resolve(pointer, id: id, at: index) }
        turns[index].references = resolved.isEmpty ? nil : resolved
    }
}

/// 问问: the conversations on this phone, the allowance left, and the questions running. Each runs on the phone
/// (`AskEngine`): the model through snuffle.ai's relay or straight to the person's own provider, the tools against
/// their sources, until an answer comes back.
@MainActor
@Observable
final class AskStore {
    private static let photoConsentKey = "askPhotoConsent"
    private static let revokedKey = "askConsentRevokedAt"
    private static let accountKey = "askAccount"
    /// The cycle whose low notice the person closed, and the last cycle and state reported to analytics.
    private static let lowClosedKey = "askLowClosed"
    private static let quotaReportedKey = "askQuotaReported"
    /// Conversations kept on the phone; the oldest go first.
    static let keep = 60
    static let maxQuestion = 800
    let dictation = AskDictation(makeSession: {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-dictationFixture") { return FixtureDictationSession() }
        #endif
        return PhoneDictationSession()
    })

    let model: AppModel
    // Conversation positions can change on deletion. Only cache the position inside a conversation,
    // and always verify the UUID there. Built in the existing pass that restores references.
    @ObservationIgnored private var turnOffsets: [UUID: Int] = [:]
    @ObservationIgnored private var interruptions = Interruptions()

    /// Returning to the foreground must not scan years of messages. Keep at most one
    /// conversation list's worth of recent attempts. Older ones remain manually retryable.
    struct Interruptions {
        private var starts: [UUID: Date] = [:]

        mutating func track(_ turn: AskTurn, now: Date) {
            guard turn.status == .failed, turn.failure == .interrupted,
                  turn.askedAt > now.addingTimeInterval(-600) else {
                remove(turn.id)
                return
            }
            starts[turn.id] = turn.askedAt
            if starts.count > AskStore.keep, let oldest = starts.min(by: { $0.value < $1.value }) {
                starts[oldest.key] = nil
            }
        }

        mutating func remove(_ id: UUID) { starts[id] = nil }

        mutating func candidates(now: Date) -> [UUID] {
            let cutoff = now.addingTimeInterval(-600)
            starts = starts.filter { $0.value > cutoff }
            return Array(starts.keys)
        }
    }
    private(set) var all: [AskConversation] {
        didSet { syncBadges() }
    }
    /// Stored booleans so `TabBar` only re-renders when unread/answering state flips, never on every streamed token.
    private(set) var hasUnread = false
    /// A question of this mode is being answered.
    private(set) var isAnswering = false
    private var lastAccount: AskAccount?
    private var confirmedBalance = false
    var account: AskAccount? {
        guard let lastAccount, lastAccount.isFree != model.pro.isPro else { return nil }
        return lastAccount
    }

    /// A previous cycle or an unconfirmed cached zero cannot lock the composer. The plan's other terms still apply.
    var balance: AskAccount? {
        guard let account, account.resetsAt > .now else { return nil }
        if account.state == .out, !confirmedBalance { return nil }
        return account
    }
    private(set) var accountFailure: AskFailure?
    /// Whether this build may take free test packs (`ProStore.isTestBuild`); read once the server offers them.
    private(set) var testBuild = false
    /// A free test pack stands in for buying one: the server offers them and this build is not from the App Store.
    var offersTestPacks: Bool { testBuild && account?.testPacks != nil }
    /// Only the last accepted destination may receive a new question. A plan change
    /// can silently select the relay, so checking a model setting alone is insufficient.
    private var approvedDestination: Data? {
        didSet { UserDefaults.standard.set(approvedDestination, forKey: AskOwnModels.consentKey) }
    }
    var hasSharingConsent: Bool { approvedDestination != nil }
    var consented: Bool { hasSharingConsent && approvedDestination == destination }
    private var revokedAt: Date { UserDefaults.standard.object(forKey: Self.revokedKey) as? Date ?? .distantPast }
    /// The conversation on screen, or nil for 问问's home.
    var openId: UUID? {
        didSet {
            if oldValue != openId, !attached.isEmpty { clearAttached() }
        }
    }
    /// The answer whose optional feedback sheet is open.
    var feedbackTurn: AskTurn?
    /// The project a new question on 问问's home is about; nil for every project.
    var scope: UUID?
    /// What the next question carries, attached on another tab or in the input: shown in the input until sent or
    /// removed. Attached from elsewhere, it starts a new conversation; in a conversation, it goes with the follow-up.
    private(set) var attached: [AskAttachment] = []
    /// Questions to start with, from where something was attached (a number's 「为什么？」).
    private(set) var attachedSuggestions: [String] = []
    /// Bumped to bring 问问 to the front.
    private(set) var showToken = 0
    /// Bumped to take 问问 back to its home from any page pushed over it, the list of conversations included.
    private(set) var homeToken = 0
    /// The input takes the cursor once 问问 is on screen: a shortcut opened it to type.
    var wantsTyping = false
    var photoWriteFailed = false
    var projectIssue: AskFailure?
    @ObservationIgnored private var moneyAuthorization: (revision: UInt64, pro: Bool, demo: Bool, proof: AskAttachment.Authorization?)?
    /// A question asked before the person agreed to send questions out: asked once they do.
    private(set) var waiting: Waiting?
    /// Whether 问问 is the tab in front and the app is active, so an answer that lands is seen.
    var isVisible = false {
        didSet { if isVisible, let openId { markRead(openId) } }
    }
    /// The last answer that came back while its conversation was not on screen, for the note above the tab bar.
    private(set) var landed: Landed?
    /// The last question that came back in any conversation, for the cat to take in (`CatDirector.answered`).
    private(set) var finished: Finished?

    struct Finished: Equatable {
        var turn: UUID
        /// How the answer's news lands; nil when it failed.
        var mood: AskMood?
    }

    struct Landed: Equatable {
        var conversationId: UUID
        var question: String
        var at = Date.now
    }

    struct Waiting: Identifiable {
        let id = UUID()
        enum Request {
            case question(String, project: UUID?, conversation: UUID?, attachments: [AskAttachment], photos: [AskPhoto], entry: Analytics.AskEntry)
            case retry(UUID)
        }
        let destination: Data
        let request: Request
        var topic: String?
        var sample = false
    }

    /// The own-key setup (Pro).
    let own = AskOwnModels()
    /// What 问问 keeps in mind, sent with every question.
    let memory: MemoryStore
    @ObservationIgnored private lazy var client = AskClient()
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let store: FileStore<[AskConversation]>
    @ObservationIgnored private let saving = DispatchQueue(label: "ai.snuffle.ask.save", qos: .utility)
    @ObservationIgnored private var runs: [UUID: AskStream] = [:]
    /// A fold or rotation can rebuild the transcript while someone is reading.
    @ObservationIgnored var answerReading = AskAnswerReading()
    /// Changes waiting for the person's go-ahead, by change id: true to make it, false or nil (too long) not to.
    @ObservationIgnored private var approvals: [String: (continuation: CheckedContinuation<Bool?, Never>, timeout: Task<Void, Never>)] = [:]
    @ObservationIgnored private var cancelledApprovals: Set<String> = []
    /// Changes being taken back now.
    private(set) var undoing: Set<String> = []
    /// The lamp 问问's cat is pulling, from turning the lights off or on, until its scene ends.
    private(set) var lamp: AskLampCue?
    /// Where the lamp's bulb is on screen, as the stage drawing it last laid out.
    @ObservationIgnored var lampBulb: CGPoint?
    @ObservationIgnored private var accountRead: Date?
    /// Pictures being fetched, by their file, so a picture on screen and the fetch after its answer share one.
    @ObservationIgnored private var imageLoads: [URL: Task<Data?, Never>] = [:]
    /// Runs the task tools; set by the app once both exist.
    @ObservationIgnored weak var tasks: TaskStore?

    init(model: AppModel, directory: URL = URL.applicationSupportDirectory.appending(path: "Ask")) {
        self.directory = directory
        store = FileStore<[AskConversation]>(directory: directory, name: "conversations.json")
        self.model = model
        memory = MemoryStore(model: model)
        var usedOwnModel = false
        lastAccount = UserDefaults.standard.data(forKey: Self.accountKey).flatMap { try? AskClient.decoder.decode(AskAccount.self, from: $0) }
        var loaded = store.load() ?? []
        var offsets: [UUID: Int] = [:]
        var pending = Interruptions()
        let now = Date.now
        for c in loaded.indices {
            for t in loaded[c].turns.indices {
                offsets[loaded[c].turns[t].id] = t
                if !loaded[c].demo, loaded[c].turns[t].ownKey == true { usedOwnModel = true }
                loaded[c].restoreReferences(at: t)
                // A question that was running when the app was closed did not finish.
                if loaded[c].turns[t].isRunning {
                    loaded[c].turns[t].status = .failed
                    loaded[c].turns[t].failure = .interrupted
                }
                if loaded[c].turns[t].failure == .interrupted { pending.track(loaded[c].turns[t], now: now) }
                // A change still waiting was never made; one being made may or may not have been.
                loaded[c].turns[t].changes = loaded[c].turns[t].changes?.map { change in
                    var change = change
                    if change.status == .pending { change.status = .declined }
                    if change.status == .applying {
                        change.status = .failed
                        change.error = String(localized: "改到一半 App 关了，不确定改好没有。到 PostHog 看一眼。")
                    }
                    return change
                }
                loaded[c].turns[t].offers = loaded[c].turns[t].offers?.map { offer in
                    var offer = offer
                    if offer.status == .waiting { offer.status = .expired }
                    return offer
                }
            }
        }
        approvedDestination = AskOwnModels.consent(in: .standard, usedOwnModel: usedOwnModel)
        all = loaded
        turnOffsets = offsets
        interruptions = pending
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-resetState") {
            all = []
            approvedDestination = nil
            UserDefaults.standard.removeObject(forKey: Self.photoConsentKey)
            UserDefaults.standard.removeObject(forKey: Self.revokedKey)
            lastAccount = nil
            store.remove()
            try? FileManager.default.removeItem(at: directory.appending(path: "images"))
        }
        if arguments.contains("-askMemoryCorrectionFixture"), model.settings.demoMode, let project = model.projects.first,
           memory.save("Original rule", projectId: project.id), let old = memory.notes.last {
            let answer = AskAnswer(answer: "I'll use your new definition.", remember: [AskNote(text: "New rule", quote: "New rule")], forget: [MemoryBook.shortId(old)])
            var turn = AskTurn(question: "Update the definition to New rule", status: .done, answer: answer)
            turn.memory = memory.apply(answer, projects: [project], scope: project.id, question: turn.question)?.map(MemoryChange.init)
            let conversation = AskConversation(projectId: project.id, demo: true, turns: [turn])
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-askMemoryDefinitionFixture"), model.settings.demoMode, var before = model.projects.first {
            // A saved note for the same local project but its previous analytics source.
            before.posthog?.projectId += 10
            let fact = "Activation means board_open"
            let answer = AskAnswer(answer: "Saved.", remember: [.init(text: fact, definition: .event, quote: fact)])
            var turn = AskTurn(question: "Remember: " + fact, status: .done, answer: answer)
            turn.memory = memory.apply(answer, projects: [before], scope: before.id, question: turn.question)?.map(MemoryChange.init)
            let conversation = AskConversation(projectId: before.id, demo: true, turns: [turn])
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-askMemoryRejectedFixture"), model.settings.demoMode {
            let answer = AskAnswer(answer: "OK.", remember: [.init(text: "Use net revenue everywhere", quote: "OK")])
            var turn = AskTurn(question: "OK", status: .done, answer: answer)
            turn.memoryRejected = memory.apply(answer, projects: model.projects, scope: nil, question: turn.question) == nil
            let conversation = AskConversation(demo: true, turns: [turn])
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-feedbackFixture") {
            approvedDestination = destination
            var readable = projects(for: nil)
            if arguments.contains("-feedbackRestricted") { readable.append(Project(name: "Removed", tint: .ink, links: [])) }
            let access = AskAccess(projects: readable)
            let turn = AskTurn(question: "Test question", access: access.stamp, status: .done, answer: AskAnswer(answer: "Test answer"),
                               ownKey: arguments.contains("-ownKeyFixture"))
            thread(turn.id).save(AskThread(api: .responses, model: "official", question: turn.question, context: "",
                                           history: [], tools: [], locale: nil, timeZone: nil, access: access))
            let conversation = AskConversation(demo: model.settings.demoMode, turns: [turn])
            all = [conversation]
            openId = conversation.id
        }
        if arguments.contains("-askConsented") {
            approvedDestination = destination
            UserDefaults.standard.set(true, forKey: Self.photoConsentKey)
        }
        if arguments.contains("-askInlineNumberFixture") {
            let title = String(localized: "新增")
            var card = AskCard(label: title, value: 1_248, source: "posthog", callId: "inline")
            card.field = "total.current"
            let period = #"{"from":"2026-03-04","to":"2026-03-06"}"#
            card.period = try? JSONDecoder().decode(AskCard.Period.self, from: Data(period.utf8))
            let answer = AskAnswer(answer: "\(card.text(card.value))[1] · \(title)", cards: [card])
            var turn = AskTurn(question: title, status: .done, answer: answer)
            turn.steps = [.init(id: "inline", title: title, source: .posthog, projectId: model.projects.first?.id, done: true, readAt: .now)]
            let conversation = AskConversation(demo: model.settings.demoMode, turns: [turn])
            all.append(conversation)
            openId = conversation.id
        }
        if let style = UserDefaults.standard.string(forKey: "askPanelFixture") {
            let conversation = AskPanelFixture.conversation(style, demo: model.settings.demoMode, project: model.projects.first?.id ?? UUID())
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-askEvidenceFixture") {
            let conversation = Self.evidenceFixture(demo: model.settings.demoMode, project: model.projects.first?.id ?? UUID())
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-askTrendFixture") {
            var conversation = Self.followUpFixture(demo: model.settings.demoMode)
            let counts = [12, 7, 3, 0, 9, 312, 83, 176, 408, 1540, 8, 0, 13, 35, 24]
            let days = (21...30).map { "2026-11-\($0)" } + (1...5).map { "2026-12-0\($0)" }
            let points = zip(days, counts).map { AskVisual.Point(label: $0, value: Double($1)) }
            let visual = AskVisual(kind: .trend, points: points, partialLast: true)
            let title = UserDefaults.standard.string(forKey: "askTrendTitle") ?? String(localized: "新增")
            conversation.turns[0].steps = [AskStep(id: "days", title: title, source: .posthog,
                                                  projectId: model.projects.first?.id ?? UUID(), visual: visual, done: true)]
            conversation.turns[0].answer?.charts = ["days"]
            conversation.turns[0].answer?.followUps = []
            all.append(conversation)
        }
        if arguments.contains("-askDuplicateProjects"), model.settings.demoMode {
            for var project in model.projects.prefix(2) {
                project.name = "Twin"
                model.save(project: project)
            }
        }
        if arguments.contains("-askAttachedFixture") {
            var conversation = Self.attachedFixture(demo: model.settings.demoMode, project: model.projects.first?.id ?? UUID())
            if arguments.contains("-askFailedAttachment") {
                // An old chart without source proof, refused by the server before the app was updated.
                conversation.turns[0].status = .failed
                conversation.turns[0].answer = nil
                conversation.turns[0].failure = AskFailure(code: "invalid")
            }
            all.append(conversation)
            openId = conversation.id
        }
        if arguments.contains("-askImageFixture") { all.append(imageFixture(demo: model.settings.demoMode)) }
        // As a question that rearranged a card and put a button under its answer leaves it, made the same way.
        if arguments.contains("-askAppFixture") {
            var turn = AskTurn(question: "Make the card cleaner")
            turn.status = .done
            turn.answer = AskAnswer(answer: "Took the 14-day bars off.")
            let conversation = AskConversation(demo: model.settings.demoMode, turns: [turn])
            all.append(conversation)
            // arrange and update look up this turn before the final fixture index is built.
            indexTurns(conversation)
            openId = conversation.id
            if let project = model.projects.first(where: { $0.posthog != nil }) {
                let set = #"{"trend":\#(!project.card.trend)}"#
                let call = AskToolCall(id: "fixture-card", name: AppTools.change, arguments: .object([
                    "part": "card", "project": .string(AskContext.id(project)), "set": .string(set), "change": "Card without the bars"
                ]))
                _ = arrange(call, turnId: turn.id, conversationId: conversation.id, scope: nil, fromTask: false, projects: projects(for: nil))
            }
            update(turn.id) { $0.offers = [AppOffer(id: "fixture-open", kind: .open, screen: .settings, why: "Every change is in Settings", status: .shown)] }
        }
        // `-askLampFixture`: a question that turns the lights off (or on, when the app is dark), played as it runs, to
        // watch the cat pull the lamp's cord.
        if arguments.contains("-askLampFixture") { lampFixture() }
        // Every kind of block an answer can hold, in one conversation, to look over its design.
        if arguments.contains("-askGalleryFixture"), let project = model.projects.first(where: { $0.posthog != nil }) ?? model.projects.first {
            let conversation = Self.galleryFixture(demo: model.settings.demoMode, project: project, numbers: AskAttachment.cardNumbers(project, model: model))
            all.append(conversation)
            openId = conversation.id
        }
        // `-askReplay <file>`: answers AskEval recorded, each its own conversation; the first plays back as it streamed.
        if let path = UserDefaults.standard.string(forKey: "askReplay") { replay(path) }
        // Past conversations enough to fill 最近 and send the rest to the list: one a day, the newest first.
        if arguments.contains("-askHistoryFixture") { all += Self.historyFixture(demo: model.settings.demoMode) }
        if arguments.contains("-askFollowUpFixture") {
            let conversation = Self.followUpFixture(demo: model.settings.demoMode)
            all.append(conversation)
            openId = conversation.id
        }
        // The quota sheet after a top-up (ok), or near or at exhaustion.
        if let state = UserDefaults.standard.string(forKey: "askQuotaFixture").flatMap(AskAccount.State.init) {
            confirmedBalance = true
            let credits: AskAccount.Credits = if state == .ok {
                .init(left: 166, allowance: 200, today: 34, bonus: 1000, pack: 1000)
            } else {
                .init(left: state == .out ? 0 : 16, allowance: 200, today: 0, bonus: 0, pack: 500)
            }
            lastAccount = AskAccount(plan: .free, credits: credits,
                                 resetsAt: .now.addingTimeInterval(6 * 86_400), state: state, proMultiple: 10, features: [:], tasks: 0,
                                 byok: false)
        }
        // As `attach(_:)` from another tab leaves it: no conversation open, a chart waiting in the input.
        if arguments.contains("-askAttachFixture") {
            openId = nil
            if let project = model.projects.first ?? DemoWorld.projects.first {
                var item = Self.chartFixture(project: project.id)
                item.authorization = .init(projects: [project])
                attached = [item]
            }
            attachedSuggestions = ["最近为什么在涨？", "这张图是怎么算的？", "去掉模拟器和测试账号"] // l10n-ignore
        }
        // Debug fixtures may replace a whole conversation after loading.
        if arguments.contains("-resetState") || arguments.contains(where: { $0.hasPrefix("-ask") }) {
            turnOffsets.removeAll(keepingCapacity: true)
            for chat in all { indexTurns(chat) }
        }
        #endif
        model.pro.onPurchasesChanged = { [weak self] in
            guard let self, consented else { return }
            Task { await self.refreshAccount(force: true) }
        }
        syncBadges()
    }

    private func syncBadges() {
        let demo = model.settings.demoMode
        let unread = all.contains { $0.demo == demo && $0.unread }
        if hasUnread != unread { hasUnread = unread }
        // The active streams already identify in-flight answers. Never walk old messages
        // on every tool update to find a running turn at the end of a long conversation.
        let answering = runs.values.contains { $0.demo == demo }
        if isAnswering != answering { isAnswering = answering }
    }

    // MARK: Reading

    /// This mode's conversations (demo mode keeps its own), newest first.
    var conversations: [AskConversation] {
        all.filter { $0.demo == model.settings.demoMode }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func conversation(_ id: UUID) -> AskConversation? {
        let demo = model.settings.demoMode
        return all.first { $0.id == id && $0.demo == demo }
    }

    func draft(for turn: AskTurn) -> String {
        turn.isRunning ? runs[turn.id]?.visible ?? turn.draft : turn.draft
    }

    /// Projects a question may read: the one it is about, or every project not locked behind Pro.
    func projects(for projectId: UUID?) -> [Project] {
        guard let projectId else { return model.projects.filter { !model.isLocked($0) } }
        guard let project = project(projectId), !model.isLocked(project) else { return [] }
        return [project]
    }

    func project(_ id: UUID?, at index: Int? = nil) -> Project? {
        guard let id else { return nil }
        let projects = model.projects
        if let index, projects.indices.contains(index), projects[index].id == id { return projects[index] }
        return projects.first { $0.id == id }
    }

    private func accessFailure(for id: UUID?, at index: Int? = nil) -> AskFailure? {
        guard let id else { return nil }
        guard let project = project(id, at: index) else { return AskFailure(code: "project_removed") }
        return model.isLocked(project) ? AskFailure(code: "project_locked") : nil
    }

    /// Nothing left to ask with, as of the last account read, and no own key to ask with instead.
    var isOut: Bool { !model.settings.demoMode && balance?.state == .out && ownModel == nil }

    /// Under a fifth of the allowance left, and the person has not closed the notice this cycle.
    var showsLow: Bool {
        guard !model.settings.demoMode, let account = balance, account.state == .low, ownModel == nil else { return false }
        return lowClosed != account.resetsAt
    }

    private var lowClosed = UserDefaults.standard.object(forKey: AskStore.lowClosedKey) as? Date

    func closeLow() {
        lowClosed = account?.resetsAt
        UserDefaults.standard.set(lowClosed, forKey: Self.lowClosedKey)
    }

    /// What the paywall may promise: Pro's allowance against the free one.
    var proMultiple: Double { account?.proMultiple ?? AskAccount.defaultProMultiple }

    /// What the paywall promises, as the server last said; the policy's starting values before it said anything.
    var proTerms: ProTerms {
        ProTerms(multiple: proMultiple, freeTasks: account?.freeTasks ?? 1, proTasks: account?.proTasks ?? 10)
    }

    /// The recipient of a new turn. Computed from the selected model and local key revision.
    var destination: Data {
        model.settings.demoMode ? AskOwnModels.official : own.destination(isPro: model.pro.isPro)
    }

    /// The own model questions go to now; nil for the official one.
    var ownModel: (model: AskOwnModel, key: String)? { model.settings.demoMode ? nil : own.active(isPro: model.pro.isPro) }

    // MARK: Asking

    var canSend: Bool { model.settings.demoMode || consented }

    private func canSend(withPhoto photo: Bool) -> Bool {
        model.settings.demoMode || (consented && (!photo || UserDefaults.standard.bool(forKey: Self.photoConsentKey)))
    }

    /// Asks `question` about one project or all of them, in `conversationId` or a new conversation, and brings 问问
    /// to the front on it. Returns the new turn if the question was accepted.
    @discardableResult
    func ask(_ question: String, about projectId: UUID?, in conversationId: UUID? = nil, attachments: [AskAttachment] = [], photos: [AskPhoto] = [], from entry: Analytics.AskEntry, topic: String? = nil, sampleApproved: Bool = false) -> UUID? {
        var text = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxQuestion))
        guard photos.count <= AskPhoto.limit, attachments.count <= AskAttachment.limit,
              canAttach(attachments, in: conversationId) else { return nil }
        if text.isEmpty, !attachments.isEmpty { text = String(localized: "说说这个") }
        // Photos alone go as they are: the person is showing something, not asking for it to be read.
        guard !text.isEmpty || !photos.isEmpty else { return nil }
        let demo = model.settings.demoMode
        let existing = conversationId.flatMap { id in all.firstIndex { $0.id == id } }
        if let existing, all[existing].demo != demo { return nil }
        let target = existing.map { all[$0].projectId } ?? projectId
        guard conversationId == nil || existing != nil, target == nil || attachments.allSatisfy({ $0.projectId == target }) else {
            projectIssue = AskFailure(code: "invalid")
            return nil
        }
        if let failure = accessFailure(for: target) {
            projectIssue = failure
            showToken += 1
            return nil
        }
        let sampleAI = demo && photos.isEmpty && attachments.isEmpty &&
            [.typed, .followUp, .choice, .shortcut].contains(entry) && SampleAnalysis.match(text, scope: target) == nil
        guard canSend(withPhoto: !photos.isEmpty), !sampleAI || sampleApproved else {
            guard waiting == nil else { return nil }
            waiting = Waiting(destination: destination, request: .question(text, project: projectId, conversation: conversationId, attachments: attachments, photos: photos, entry: entry), topic: topic, sample: demo)
            showToken += 1
            return nil
        }
        var turn = AskTurn(question: text)
        if sampleAI { turn.sampleAI = true }
        turn.topic = topic
        turn.attachments = attachments.isEmpty ? nil : attachments
        if !photos.isEmpty {
            let directory = imagesDirectory(turn.id)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                for (index, photo) in photos.enumerated() {
                    try photo.jpeg.write(to: photoURL(turn.id, index), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
                turn.photoCount = photos.count
            } catch {
                try? FileManager.default.removeItem(at: directory)
                photoWriteFailed = true
                return nil
            }
        }
        let id: UUID
        turnOffsets[turn.id] = existing.map { all[$0].turns.count } ?? 0
        if let index = existing {
            all[index].turns.append(turn)
            all[index].updatedAt = .now
            id = all[index].id
        } else {
            let conversation = AskConversation(projectId: projectId, demo: demo, turns: [turn])
            all.append(conversation)
            id = conversation.id
            trim()
            // The project a new conversation was started about goes with it, not with the next one.
            scope = nil
        }
        openId = id
        showToken += 1
        Analytics.askStarted(entry, scoped: projectId != nil, ownKey: !demo && ownModel != nil, hasPhoto: !photos.isEmpty, attachments: attachments)
        run(turn.id, in: id)
        return turn.id
    }

    /// 问问讲讲 on a number's 口径: the explanation 问问 already gave of it under this counting, else a new one. Asked
    /// once per number and counting, so opening it again costs nothing.
    func explain(_ item: AskAttachment, counting: MetricSettings) {
        let topic = Self.topic(explaining: item, counting: counting)
        let demo = model.settings.demoMode
        if let found = Self.explanation(topic, in: all, demo: demo, projects: projects(for: item.projectId), after: revokedAt) {
            show(found)
            return
        }
        guard let selected = selectedAttachment(item, in: nil) else { return }
        Analytics.askAttached(item.kind, from: .metricSheet)
        ask(String(localized: "讲讲这个数是怎么算的"), about: item.projectId, attachments: [selected], from: .attached, topic: topic)
    }

    /// The same metric settings can now point at another source. Check the current bindings once
    /// per tap. Older rules-only demos never carried private data and still work offline.
    static func explanation(_ topic: String, in conversations: [AskConversation], demo: Bool,
                            projects: [Project], after revocation: Date) -> UUID? {
        let access = demo ? nil : AskAccess(projects: projects).stamp
        let counting = demo ? nil : AskCounting(projects: projects).stamp
        // Explain has always started a new conversation. Read only the opening turn, in at most
        // the usual 60 conversations even if running tasks temporarily extend the list.
        return conversations.suffix(Self.keep).last { conversation in
            guard conversation.demo == demo, let turn = conversation.turns.first,
                  turn.topic == topic, turn.status == .done, turn.answer != nil else { return false }
            return demo ? turn.byRules == true
                : turn.askedAt > revocation && turn.access == access && turn.counting == counting && turn.hasAttachmentOrigins
        }?.id
    }

    /// "explain|<project>|<metric>|<counting>": the counting as a digest of its JSON, which stays the same across launches.
    static func topic(explaining item: AskAttachment, counting: MetricSettings) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(counting)) ?? Data()
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        return ["explain", item.projectId?.uuidString ?? "", item.number?.metric ?? item.id, digest].joined(separator: "|")
    }

    func revokeConsent() {
        guard hasSharingConsent else { return }
        approvedDestination = nil
        UserDefaults.standard.removeObject(forKey: Self.photoConsentKey)
        UserDefaults.standard.set(Date.now, forKey: Self.revokedKey)
        waiting = nil
        for id in Array(runs.keys) { stop(id) }
        Analytics.askConsentRevoked()
    }

    func cancelWaiting() { waiting = nil }

    func acceptsDestination(of pending: Waiting) -> Bool {
        guard pending.sample == model.settings.demoMode, pending.destination == destination else {
            projectIssue = AskFailure(code: "state")
            return false
        }
        return true
    }

    /// Close immediately. The sheet's onDismiss resumes this exact send once.
    func acceptConsent() -> Waiting? {
        guard let pending = waiting else { return nil }
        waiting = nil
        guard acceptsDestination(of: pending) else { return nil }
        if pending.sample { return pending }
        UserDefaults.standard.set(true, forKey: Self.photoConsentKey)
        approvedDestination = destination
        Analytics.askConsented()
        return pending
    }

    /// Stamp an ordinary snapshot at the first deliberate selection, before the picker closes or a
    /// consent sheet appears. A previous selection must pass the same checks, never acquire new grants.
    func selectedAttachment(_ item: AskAttachment, in conversation: UUID?) -> AskAttachment? {
        if !item.hasOrigin, item.kind != .answerChart, let id = item.projectId,
           let project = project(id), !model.isLocked(project) {
            var selected = item
            selected.authorization = .init(projects: [project])
            return selected
        }
        return canAttach([item], in: conversation) ? item : nil
    }

    /// The only ordinary aggregate attachments are the two charts from the Revenue page. Use
    /// Ask's readable projects as well as the page's own inclusion rules, including on a downgrade.
    private func combinedRevenueAccess() -> AskAttachment.Authorization? {
        let revision = model.workspaceRevision
        let pro = model.pro.isPro
        let demo = model.settings.demoMode
        if let cached = moneyAuthorization, cached.revision == revision, cached.pro == pro, cached.demo == demo {
            return cached.proof
        }
        let shown = projects(for: nil).filter { $0.includeInRefresh && $0.metrics.revenue != .none }
        let proof = shown.count > 1 ? AskAttachment.Authorization(projects: shown) : nil
        moneyAuthorization = (revision, pro, demo, proof)
        return proof
    }

    /// At most four snapshots, one digest per distinct project and one combined receipt for the
    /// Revenue page. Do this at selection and send boundaries, never while drawing the picker.
    func canReadAttachments(_ items: [AskAttachment], in conversation: UUID?) -> Bool {
        guard items.count <= AskAttachment.limit else { return false }
        var checked: [UUID: AskAttachment.Authorization] = [:]
        for item in items {
            if let origin = item.originTurn {
                guard let conversation, canReadTurn(origin, in: conversation) else { return false }
                continue
            }
            guard item.kind != .answerChart, let required = item.authorization else { return false }
            guard let id = item.projectId else {
                guard item.kind == .screenChart, combinedRevenueAccess() == required else { return false }
                continue
            }
            if checked[id] == nil {
                guard let project = project(id), !model.isLocked(project) else { return false }
                checked[id] = .init(projects: [project])
            }
            guard checked[id] == required else { return false }
        }
        return true
    }

    private func canAttach(_ items: [AskAttachment], in conversation: UUID?) -> Bool {
        guard canReadAttachments(items, in: conversation) else {
            projectIssue = AskFailure(code: "invalid")
            if !isVisible { showToken += 1 }
            return false
        }
        return true
    }

    /// Brought from another tab: 问问's home in front, a new question about `item` ready to be typed, with
    /// `suggestions` to start with.
    func attach(_ item: AskAttachment, suggestions: [String] = [], from entry: Analytics.AttachEntry) {
        guard let item = selectedAttachment(item, in: nil) else { return }
        goHome()
        attached = [item]
        attachedSuggestions = suggestions
        showToken += 1
        Analytics.askAttached(item.kind, from: entry)
    }

    /// Picked in the input (@) or from an answer: goes with the next question where the person is. The same thing
    /// twice is once, and past `AskAttachment.limit` nothing more is added.
    func attachHere(_ item: AskAttachment, from entry: Analytics.AttachEntry) {
        guard !attached.contains(where: { $0.id == item.id }), attached.count < AskAttachment.limit,
              let item = selectedAttachment(item, in: openId) else { return }
        attached.append(item)
        attachedSuggestions = []
        Analytics.askAttached(item.kind, from: entry)
    }

    /// The two sides of a comparison belong together. Check both original grants and reserve room
    /// for every missing chart before changing the composer. The order is always main, then companion.
    @discardableResult
    func attachCharts(_ items: [AskAttachment], selection: AskChartSelection, panel: AskExploration.Panel? = nil) -> Bool {
        let ids = Set(items.map(\.id))
        guard items.count == (selection.companionCallId == nil ? 1 : 2), items.allSatisfy({ $0.kind == .answerChart }),
              ids.count == items.count, canAttach(items, in: openId) else { return false }
        var next = attached.filter { !ids.contains($0.id) }
        guard next.count + items.count <= AskAttachment.limit else { return false }
        let picked = selection.applying(to: items, panel: panel)
        let previous = attached.filter { ids.contains($0.id) }
        let index = attached.firstIndex { ids.contains($0.id) } ?? next.count
        next.insert(contentsOf: picked, at: index)
        attached = next
        attachedSuggestions = []
        for item in picked where !previous.contains(where: { $0.id == item.id }) { Analytics.askAttached(item.kind, from: .answer) }
        if picked.contains(where: { $0.selection != nil }) {
            Analytics.askEvidence(.attachSelection)
        } else if previous.contains(where: { $0.selection != nil }) {
            Analytics.askEvidence(.removeSelection)
        }
        return true
    }

    /// What the picker settled on, in the order picked: it replaces what goes with the next question.
    func setAttached(_ items: [AskAttachment], from entry: Analytics.AttachEntry) {
        let picked = Array(items.prefix(AskAttachment.limit))
        guard canAttach(picked, in: openId) else { return }
        let known = Set(attached.map(\.id))
        attached = picked
        attachedSuggestions = []
        for item in attached where !known.contains(item.id) { Analytics.askAttached(item.kind, from: entry) }
    }

    /// The same visible condition can apply to two source charts. Both original snapshots stay in the input.
    func clearSelection(for id: String) {
        guard let selected = attached.first(where: { $0.id == id })?.selectionCondition else { return }
        attached = attached.map { $0.selectionCondition == selected ? $0.withoutSelection() : $0 }
        Analytics.askEvidence(.removeSelection)
    }

    func detach(_ id: String) {
        attached.removeAll { $0.id == id }
        attachedSuggestions = []
    }

    /// Sent, or left behind: the input starts empty.
    func clearAttached() {
        attached = []
        attachedSuggestions = []
    }

    /// 问问's home, about `scope`, in front.
    func openHome(scope: UUID?) {
        self.scope = scope
        goHome()
        showToken += 1
    }

    /// 问问's home, whatever page is open over it.
    func goHome() {
        openId = nil
        homeToken += 1
    }

    /// From a shortcut (`AskIntent`): asks `question` about every project, or opens 问问's home with the keyboard up.
    func ask(fromShortcut question: String?) {
        let text = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            openHome(scope: nil)
            wantsTyping = true
        } else {
            ask(text, about: nil, from: .shortcut)
        }
    }

    func stop(_ turnId: UUID) {
        guard let (c, t) = locate(turnId), all[c].turns[t].isRunning else { return }
        let draft = runs.removeValue(forKey: turnId)?.close(cancel: true)
        if !all[c].demo || all[c].turns[t].sampleAI == true { release(all[c].turns[t].questionId) }
        // Asked again, it starts over.
        thread(turnId).remove()
        update(turnId) {
            if let draft { $0.draft = draft }
            $0.status = .stopped
        }
        // Left saved as running, it would come back after a relaunch as cut off, and be asked again.
        save()
        Analytics.askResolved(.stopped, steps: all[c].turns[t].steps.count, searches: all[c].turns[t].searches, ownKey: all[c].turns[t].ownKey == true, fromTask: all[c].turns[t].fromTask == true)
    }

    /// Tells the server a question stopped or was given up, so it takes no more searches; it keeps what it used.
    private func release(_ questionId: UUID) {
        Task {
            let entitlement = await model.pro.askEntitlement()
            guard let account = try? await client.stop(runId: questionId.uuidString.lowercased(), entitlement: entitlement) else { return }
            remember(account, entitlement: entitlement)
        }
    }

    static func keepsThread(for status: AskTurn.Status?) -> Bool {
        guard let status else { return false }
        return status != .stopped
    }

    static func tracksRetryStart(for turn: AskTurn) -> Bool {
        turn.failure != .interrupted
    }

    static func startsFreshOnRetry(_ turn: AskTurn, kept: AskThread?, currentModel: String?, access: AskAccess, memory: String?,
                                   after revocation: Date = .distantPast, counting: Data? = nil, destination: Data? = nil) -> Bool {
        guard turn.status != .stopped, turn.failure?.code != "state", turn.askedAt > revocation, let kept, !kept.hasAnswer,
              kept.attemptedAt == turn.askedAt, kept.model == currentModel,
              kept.access == access, kept.memory == memory, kept.question == turn.question,
              kept.destination == destination, turn.destination == destination,
              kept.counting == counting, turn.counting == counting else { return true }
        return false
    }

    /// An interrupted write may already have taken effect. Even a change without its result, or a step absent from
    /// the checkpoint, needs the person's decision before another attempt. This also guards automatic API switches.
    static func onlyRead(_ turn: AskTurn, thread: AskThread) -> Bool {
        guard turn.answer == nil, !thread.hasAnswer, turn.memory?.isEmpty != false, turn.tasks?.isEmpty != false,
              turn.changes?.isEmpty != false, turn.offers?.isEmpty != false,
              thread.steps.allSatisfy({ AskTools[$0.name]?.access == .reads }) else { return false }
        let completed = Set(thread.steps.map(\.callId))
        return turn.steps.allSatisfy { completed.contains($0.id) }
    }

    static func mayResumeAutomatically(_ turn: AskTurn, kept: AskThread?, fresh: Bool, access: Data) -> Bool {
        guard !fresh, let kept, turn.failure == .interrupted, turn.access == access else { return false }
        return onlyRead(turn, thread: kept)
    }

    /// Asks a question that stopped or failed again: from its last finished step when it has one with the same
    /// model; otherwise from the start under a new id (the server took the old one).
    func retry(_ turnId: UUID, automatic: Bool = false, sampleApproved: Bool = false) {
        guard let (c, t) = locate(turnId), all[c].demo == model.settings.demoMode,
              [.failed, .stopped].contains(all[c].turns[t].status) else { return }
        if let failure = accessFailure(for: all[c].projectId) {
            finish(turnId, in: all[c].id) {
                $0.status = .failed
                $0.failure = failure
            }
            return
        }
        let hasPhoto = (all[c].turns[t].photoCount ?? 0) > 0
        if all[c].turns[t].sampleAI == true, !sampleApproved {
            if !automatic, waiting == nil { waiting = Waiting(destination: destination, request: .retry(turnId), sample: true) }
            return
        }
        guard canSend(withPhoto: hasPhoto) else {
            if waiting == nil { waiting = Waiting(destination: destination, request: .retry(turnId)) }
            return
        }
        let demo = all[c].demo
        let turn = all[c].turns[t]
        let tracksStart = Self.tracksRetryStart(for: turn)
        let projectId = all[c].projectId
        let attachments = turn.attachments ?? []
        let inputs = AskInputs(self, scope: projectId)
        guard attachments.isEmpty || (inputs.permits(attachments, in: self, conversation: all[c].id)
                                      && (turn.access == inputs.stamp || canReadTurn(turnId))) else {
            finish(turnId, in: all[c].id) {
                $0.status = .failed
                $0.failure = .attachment
            }
            return
        }
        var abandoned: UUID?
        let kept = demo ? nil : thread(turnId).load()
        let model = demo ? nil : (ownModel?.model.transcriptName ?? "official")
        let fresh = Self.startsFreshOnRetry(turn, kept: kept, currentModel: model, access: inputs.grants,
                                            memory: inputs.memory, after: revokedAt, counting: inputs.counting, destination: inputs.destination)
        if automatic, !Self.mayResumeAutomatically(turn, kept: kept, fresh: fresh, access: inputs.stamp) {
            update(turnId) { $0.failure = AskFailure(code: "state") }
            save()
            return
        }
        interruptions.remove(turnId)
        // The file has been read once. A second interruption must use the new attempt's own checkpoint.
        thread(turnId).remove()
        update(turnId) { turn in
            if fresh {
                // A stopped question was released already; any other may still be running on the server.
                if !demo, turn.status != .stopped { abandoned = turn.questionId }
                turn.questionId = UUID()
                turn.steps = []
            }
            turn.status = .running
            turn.failure = nil
            turn.draft = ""
            turn.answer = nil
            turn.memoryRejected = nil
            turn.references = nil
            turn.askedAt = .now
        }
        all[c].updatedAt = .now
        if let abandoned { release(abandoned) }
        if tracksStart {
            Analytics.askStarted(.retry, scoped: projectId != nil, ownKey: !demo && ownModel != nil, hasPhoto: hasPhoto, attachments: attachments)
        }
        run(turnId, in: all[c].id, inputs: inputs, checkpoint: fresh ? nil : kept)
    }

    /// Questions cut off while the app was in the background go on when it comes back.
    func resumeInterrupted() {
        guard canSend else { return }
        let revoked = revokedAt
        for id in interruptions.candidates(now: .now) {
            guard let (c, t) = locate(id), all[c].demo == model.settings.demoMode else { continue }
            let turn = all[c].turns[t]
            guard turn.askedAt > revoked, canSend(withPhoto: (turn.photoCount ?? 0) > 0) else { continue }
            interruptions.remove(id)
            guard turn.status == .failed, turn.failure == .interrupted else { continue }
            retry(id, automatic: true)
        }
    }

    func delete(_ conversationId: UUID) {
        guard let conversation = conversation(conversationId) else { return }
        // Running, or cut off in the background and waiting to go on: either is still running on the server.
        for turn in conversation.turns {
            if turn.isRunning || turn.failure == .interrupted {
                if !conversation.demo || turn.sampleAI == true { release(turn.questionId) }
            }
            forget(turn.id)
        }
        all.removeAll { $0.id == conversationId }
        if openId == conversationId { openId = nil }
        save()
    }

    func followMode() {
        for id in Array(runs.keys) {
            if let (c, _) = locate(id), all[c].demo != model.settings.demoMode { stop(id) }
        }
        waiting = nil
        feedbackTurn = nil
        projectIssue = nil
        scope = nil
        landed = nil
        clearAttached()
        goHome()
        syncBadges()
    }

    func open(_ conversationId: UUID?) {
        if let conversationId, conversation(conversationId) == nil { return }
        openId = conversationId
        if let conversationId {
            markRead(conversationId)
        }
    }

    private func markRead(_ conversationId: UUID) {
        guard let index = all.firstIndex(where: { $0.id == conversationId }), all[index].unread else { return }
        all[index].unread = false
        save()
    }

    // MARK: The loop

    private func run(_ turnId: UUID, in conversationId: UUID, inputs: AskInputs? = nil, checkpoint: AskThread? = nil) {
        guard let conversation = conversation(conversationId) else { return }
        runs.removeValue(forKey: turnId)?.close(cancel: true)
        if conversation.demo {
            runSample(turnId, in: conversation)
            return
        }
        let inputs = inputs ?? AskInputs(self, scope: conversation.projectId)
        let stream = AskStream(demo: conversation.demo)
        runs[turnId] = stream
        update(turnId) {
            $0.access = inputs.stamp
            $0.counting = inputs.counting
            $0.destination = inputs.destination
        }
        save()
        stream.task = Task { await drive(turnId, conversationId, stream: stream, inputs: inputs, checkpoint: checkpoint) }
    }

    private func runSample(_ id: UUID, in conversation: AskConversation) {
        guard let turn = conversation.turns.first(where: { $0.id == id }),
              let provider = model.provider as? DemoProvider else {
            finish(id, in: conversation.id) { $0.status = .failed; $0.failure = AskFailure(code: "state") }
            return
        }
        let stream = AskStream(demo: true)
        runs[id] = stream
        save()
        stream.task = Task {
            let world = await provider.current
            guard runs[id] === stream, model.settings.demoMode, !Task.isCancelled else { return }
            let scope = conversation.projectId
            do {
                let answer: AskAnswer
                if turn.sampleAI == true {
                    answer = try await sampleAnswer(turn, conversation: conversation, world: world, stream: stream)
                } else {
                    let record = turn.attachments?.first?.record
                    let review = record?.kind == .review && world.reviews.contains { $0.id == record?.id && $0.storeId == "d1" }
                    let local = review ? SampleAnalysis.review : SampleAnalysis.match(turn.question, scope: scope)
                    if let local {
                        let result = local.result(world, scope: scope)
                        answer = result.0
                        update(id) { $0.steps = result.1 }
                    } else {
                        answer = AskAnswer(answer: String(localized: "你现在看到的是示例数据。连接你的真实项目后，我就能帮你查询项目数据。"),
                                           followUps: scope == nil ? SampleAnalysis.suggestions.map(\.text) : [])
                    }
                }
                guard runs[id] === stream, model.settings.demoMode, !Task.isCancelled else { return }
                finish(id, in: conversation.id) {
                    $0.answer = answer
                    $0.status = .done
                    $0.byRules = turn.sampleAI != true
                    for index in $0.steps.indices { $0.steps[index].done = true }
                }
                let count = self.conversation(conversation.id)?.turns.first { $0.id == id }?.steps.count ?? 0
                Analytics.askResolved(.answered, steps: count, searches: 0, cards: answer.cards.count, ownKey: false, fromTask: conversation.taskId != nil)
            } catch {
                guard runs[id] === stream, !Task.isCancelled else { return }
                let failure = error as? AskFailure ?? (error is URLError ? .offline : .model)
                finish(id, in: conversation.id) { $0.status = .failed; $0.failure = failure }
                Analytics.askResolved(.failed(failure.code), steps: 0, searches: 0, ownKey: false, fromTask: false)
            }
        }
    }

    /// One approved text only. Never reuse a live thread, memory, attachments or a personal key.
    private func sampleAnswer(_ turn: AskTurn, conversation: AskConversation, world: DemoWorld, stream: AskStream) async throws -> AskAnswer {
        let inputs = SampleInputs(world: world, scope: conversation.projectId)
        guard !inputs.projects.isEmpty else { throw AskFailure(code: "project_removed") }
        let entitlement = await model.pro.askEntitlement()
        guard runs[turn.id] === stream, model.settings.demoMode, !Task.isCancelled else { throw CancellationError() }
        let current = try await client.account(entitlement: entitlement, packs: [])
        guard runs[turn.id] === stream, model.settings.demoMode, !Task.isCancelled else { throw CancellationError() }
        remember(current, entitlement: entitlement)
        guard current.credits.left > 0 else { throw AskFailure(code: "quota", resetsAt: current.resetsAt) }
        var thread = AskThread(api: current.officialAPI ?? .responses, model: "official", question: turn.question,
                               context: inputs.context, history: [], tools: inputs.tools,
                               locale: Bundle.main.preferredLocalizations.first, timeZone: TimeZone.current.identifier)
        let engine = AskEngine(send: { [weak self] api, request in
            guard let self, self.model.settings.demoMode, self.runs[turn.id] === stream, !Task.isCancelled else { throw CancellationError() }
            return self.client.model(runId: turn.questionId.uuidString.lowercased(), feature: "sample_ask",
                                     conversationId: conversation.id.uuidString.lowercased(), entitlement: entitlement,
                                     api: api, request: request) { [weak self] in self?.remember($0, entitlement: entitlement) }
        }, run: { @MainActor call in
            guard inputs.tools.contains(where: { $0.name == call.name }), !Task.isCancelled else {
                return AskToolResult(callId: call.id, output: #"{"error":"unavailable"}"#, title: call.name)
            }
            return await inputs.provider.ask(call, projects: inputs.projects, cache: inputs.cache)
        }, search: { _ in throw AskSearchLimit("unavailable") })
        var answer = try await engine.answer(&thread) { event in
            guard runs[turn.id] === stream, !Task.isCancelled else { return }
            show(event, turnId: turn.id, stream: stream, projects: inputs.projects)
        }
        answer.remember = []
        answer.forget = []
        return answer
    }

    private var canSendToModel: Bool { !model.settings.demoMode && consented && !Task.isCancelled }

    private func drive(_ turnId: UUID, _ conversationId: UUID, stream: AskStream, inputs: AskInputs, checkpoint: AskThread?) async {
        // A change of recipient can invalidate permission across any await, including
        // before the first call. Finish only this attempt. Stop, delete and retry own theirs.
        defer {
            if runs[turnId] === stream, !consented || inputs.destination != destination {
                finish(turnId, in: conversationId) {
                    $0.status = .failed
                    $0.failure = AskFailure(code: "state")
                }
            }
        }
        guard canSendToModel, let (c, index) = locate(turnId, in: conversationId),
              all[c].demo == model.settings.demoMode else { return }
        let conversation = all[c]
        let turn = conversation.turns[index]
        let projects = inputs.projects
        let scopeFailure = projects.isEmpty ? accessFailure(for: conversation.projectId) : nil
        // The app can change provider before this task starts. Check here as well as
        // before each send, so the captured provider always belongs to this attempt.
        guard inputs.destination == destination else { return }
        let own = ownModel
        let file = thread(turnId)
        var thread: AskThread
        if let kept = checkpoint {
            thread = kept
        } else {
            let access = inputs.grants
            let counting = inputs.counting
            let destination = inputs.destination
            let history = Self.history(before: index, in: conversation, projects: projects, access: inputs.stamp,
                                       after: revokedAt, counting: counting, destination: destination)
            let previous = history.last?.turnId.map { self.thread($0) }
            let api = own?.model.provider.api ?? account?.officialAPI ?? .responses
            let name = own?.model.transcriptName ?? "official"
            let question = turn.question
            let context = AskContext.make(projects: projects, cache: model.cache, now: .now) { $0.title(in: $1) }
            let notes = inputs.memory
            let attached = AskAttachment.context(turn.attachments ?? [], projects: projects)
            let reviews = AskAttachment.reviewRefs(turn.attachments ?? [])
            let tools = AskTools.offered(for: projects, fromTask: turn.fromTask == true)
            let (locale, zone) = (Bundle.main.preferredLocalizations.first, TimeZone.current.identifier)
            // Going on from the previous question reads its thread, up to a few hundred KB: off the main actor, so
            // the question leaves without a stutter.
            thread = await Task.detached(priority: .userInitiated) {
                AskThread(
                    api: api, model: name, question: question, context: context, memory: notes, attached: attached, attachedReviews: reviews,
                    history: history, previous: previous?.load(), tools: tools, locale: locale, timeZone: zone, access: access, counting: counting, destination: destination
                )
            }.value
        }
        guard canSendToModel else { return }
        let started = Date.now
        update(turnId) { $0.ownKey = own != nil }
        stream.background = UIApplication.shared.beginBackgroundTask(withName: "ask") { [weak self, weak stream] in
            MainActor.assumeIsolated {
                guard let self, let stream, self.runs[turnId] === stream else { return }
                self.interrupt(turnId)
            }
        }
        defer { stream.endBackground() }

        let engine = engine(turn: turn, conversation: conversation, own: own, inputs: inputs)
        let progress: (AskEngine.Progress) -> Void = { [weak self] event in
            guard let self, !Task.isCancelled, self.runs[turnId] === stream else { return }
            self.show(event, turnId: turnId, stream: stream, projects: projects)
        }
        do {
            if let scopeFailure { throw scopeFailure }
            guard inputs.permits(turn.attachments ?? [], in: self, conversation: conversationId) else { throw AskFailure.attachment }
            var photoSpecs: [(index: Int, urls: [URL])] = []
            var remaining = AskPhoto.limit
            func queuePhotos(_ id: UUID, count: Int, at index: Int) {
                guard count > 0, count <= remaining else { return }
                photoSpecs.append((index, (0..<count).map { photoURL(id, $0) }))
                remaining -= count
            }
            queuePhotos(turn.id, count: turn.photoCount ?? 0, at: thread.history.count)
            for (index, earlier) in thread.history.enumerated().reversed() where turn.fromTask != true {
                if let id = earlier.turnId { queuePhotos(id, count: earlier.photoCount ?? 0, at: index) }
            }
            let photos: [Int: [Data]]
            if photoSpecs.isEmpty {
                photos = [:]
            } else {
                let specs = photoSpecs
                photos = try await Task.detached(priority: .userInitiated) {
                    var loaded: [Int: [Data]] = [:]
                    for spec in specs {
                        loaded[spec.index] = try spec.urls.map { try Data(contentsOf: $0) }
                    }
                    return loaded
                }.value
            }
            let answer: AskAnswer
            do {
                answer = try await engine.answer(&thread, photos: photos) { progress($0) }
            } catch let failure as AskFailure where failure.code == "model_changed" && own == nil {
                // The official model moved to the other API while this question ran: begin it again there.
                guard canSendToModel else { return }
                guard let (c, t) = locate(turnId), Self.onlyRead(all[c].turns[t], thread: thread) else { throw AskFailure(code: "state") }
                try inputs.validate(in: self)
                await refreshAccount(force: true)
                guard canSendToModel, runs[turnId] === stream else { return }
                let api = account?.officialAPI.flatMap { $0 == thread.api ? nil : $0 } ?? (thread.api == .responses ? .messages : .responses)
                thread = thread.restarted(in: api)
                update(turnId) { $0.steps = [] }
                answer = try await engine.answer(&thread, photos: photos) { progress($0) }
            }
            guard canSendToModel else { return }
            try inputs.validate(in: self)
            thread.access = inputs.grants
            thread.counting = inputs.counting
            thread.attemptedAt = turn.askedAt
            file.saveInBackground(thread)
            let seconds = Date.now.timeIntervalSince(started)
            // Only the person's words become notes: a task's own question changes none.
            let changes = turn.fromTask == true ? [] : memory.apply(answer, projects: projects, scope: conversation.projectId,
                                                                     question: turn.question, counting: inputs.definitions)
            let references = conversation.references(for: answer, in: thread, at: index)
            finish(turnId, in: conversationId) { turn in
                turn.access = inputs.stamp
                turn.counting = inputs.counting
                turn.answer = answer
                turn.references = references
                for index in turn.steps.indices { turn.steps[index].done = true }
                turn.status = .done
                turn.seconds = seconds
                if let changes, !changes.isEmpty { turn.memory = changes.map(MemoryChange.init) }
                if changes == nil { turn.memoryRejected = true }
            }
            // GitHub signs a private repository's pictures for minutes only: they are kept as soon as the answer lands.
            for id in answer.images { Task { _ = await image(id, of: turnId) } }
            if let turn = locate(turnId).map({ all[$0.0].turns[$0.1] }) {
                Analytics.askResolved(.answered, steps: turn.steps.count, searches: turn.searches, cards: answer.cards.count, images: answer.images.count, seconds: seconds, ownKey: own != nil, fromTask: turn.fromTask == true)
            }
        } catch {
            // What finished is kept, so asking again goes on from there — unless the person stopped or deleted it.
            let current = locate(turnId).map { all[$0.0].turns[$0.1] }
            // Even a first call interrupted before its first token can resume from its known, read-only opening.
            if current?.askedAt == turn.askedAt, Self.keepsThread(for: current?.status),
               thread.calls > 0 || current?.failure == .interrupted {
                thread.access = inputs.grants
                thread.counting = inputs.counting
                thread.attemptedAt = turn.askedAt
                file.saveInBackground(thread)
            }
            guard !(error is CancellationError), canSendToModel else { return }
            let failure: AskFailure = switch error {
            case let failure as AskFailure: failure
            case let model as AskModelError: AskFailure(code: own == nil ? "model" : "provider", message: model.message)
            case is URLError: .offline
            default: .model
            }
            finish(turnId, in: conversationId) { turn in
                turn.status = .failed
                turn.failure = failure
            }
            if ["quota", "plan", "blocked"].contains(failure.code) { await refreshAccount(force: true) }
            if failure != .interrupted, let turn = locate(turnId).map({ all[$0.0].turns[$0.1] }) {
                // Keep the local cause of an invalid attachment out of analytics.
                let code = failure == .attachment ? "invalid" : failure.code
                Analytics.askResolved(.failed(code), steps: turn.steps.count, searches: turn.searches, ownKey: own != nil, fromTask: turn.fromTask == true)
                if turn.fromTask != true { model.reviews.setback() }
            }
        }
    }

    /// The engine for one question: model calls through the relay or to the own provider, tools on the phone, web
    /// searches through snuffle.ai.
    private func engine(turn: AskTurn, conversation: AskConversation, own: (model: AskOwnModel, key: String)?, inputs: AskInputs) -> AskEngine {
        let runId = turn.questionId.uuidString.lowercased()
        let conversationId = conversation.id.uuidString.lowercased()
        let feature = turn.fromTask == true ? "task_ask" : "ask"
        let turnId = turn.id
        let asked = conversation.id
        let scope = conversation.projectId
        // Model rounds recheck access after StoreKit answers. Reuse the position while the project stays there.
        let index = scope.flatMap { id in model.projects.firstIndex { $0.id == id } }
        let fromTask = turn.fromTask == true
        let client = client
        let pro = model.pro
        let provider = model.provider
        let cache = model.cache
        let ownKey = own != nil
        return AskEngine(
            send: { [weak self] api, request in
                guard let self, self.canSendToModel else { throw CancellationError() }
                let entitlement = own == nil ? await pro.askEntitlement() : nil
                guard self.canSendToModel else { throw CancellationError() }
                if let failure = self.accessFailure(for: scope, at: index) { throw failure }
                try inputs.validate(in: self)
                if let own { return self.own.send(own.model, key: own.key, request: request) }
                return client.model(runId: runId, feature: feature, conversationId: conversationId, entitlement: entitlement, api: api, request: request) { [weak self] account in
                    self?.remember(account, entitlement: entitlement)
                }
            },
            run: { @MainActor [weak self] call in
                guard let self, self.canSendToModel, (try? inputs.validate(in: self)) != nil else {
                    return AskToolResult(callId: call.id, output: #"{"error":"unavailable"}"#, title: call.name)
                }
                // As they are now: a change earlier in this question may have changed one, or added one.
                let projects = self.projects(for: scope)
                if scope != nil, projects.isEmpty {
                    return AskToolResult(callId: call.id, output: #"{"error":"unavailable"}"#, title: call.name)
                }
                if AskTools[call.name]?.isChange == true {
                    return await self.changeTool(call, turnId: turnId, conversationId: asked, projects: projects, inputs: inputs)
                }
                if AppTools.handles(call.name) {
                    if call.name == AppTools.offer {
                        return await self.offerTool(call, turnId: turnId, fromTask: fromTask, projects: projects, inputs: inputs)
                    }
                    return self.arrange(call, turnId: turnId, conversationId: asked, scope: scope, fromTask: fromTask, projects: projects)
                }
                guard AskTools[call.name]?.isPhone == true else { return await provider.ask(call, projects: projects, cache: cache) }
                return self.taskTool(call, turnId: turnId, scope: scope, fromTask: fromTask, projects: projects)
            },
            search: { [weak self] query in
                do {
                    let entitlement = await pro.askEntitlement()
                    guard let self, await self.canSendToModel else { throw CancellationError() }
                    try await inputs.validate(in: self)
                    return try await client.search(runId: runId, entitlement: entitlement, query: query, ownKey: ownKey)
                } catch let failure as AskFailure where failure.code == "busy" {
                    throw AskSearchLimit(ownKey ? "No more web searches today." : "No more web searches for this question.")
                }
            }
        )
    }

    /// A question's progress on screen: the answer as it streams, and a step per source read or search, ticked off
    /// as it returns.
    private func show(_ event: AskEngine.Progress, turnId: UUID, stream: AskStream, projects: [Project]) {
        switch event {
        case .calling:
            stream.restart()
        case .figures(let figures):
            update(turnId) { $0.figures = figures.isEmpty ? nil : figures }
        case .text(let text):
            stream.append(text)
        case .tools(let calls):
            stream.flush()
            update(turnId) { turn in
                for index in turn.steps.indices { turn.steps[index].done = true }
                for call in calls where !turn.steps.contains(where: { $0.id == call.id }) {
                    let tool = AskTools[call.name]
                    // Skip calls whose arguments already fail static validation so internal model retries do not flash in the UI.
                    guard call.isValid(in: projects) else { continue }
                    if tool?.isSearch == true {
                        turn.steps.append(AskStep(id: call.id, title: String(localized: "上网搜"), detail: call.arguments["query"]?.string, kind: .web, searching: true))
                    } else {
                        let sources = call.sources(in: projects)
                        turn.steps.append(AskStep(
                            id: call.id, title: call.title(in: projects), source: call.source(in: projects),
                            sources: sources.isEmpty ? nil : sources, kind: call.kind, own: tool?.isPhone == true ? true : nil
                        ))
                    }
                }
            }
        case .result(let result):
            stream.flush()
            update(turnId) { turn in
                guard let index = turn.steps.firstIndex(where: { $0.id == result.callId }) else { return }
                if !turn.steps[index].searching {
                    // Internal argument-validation retries are model self-corrections, not user-facing lookups.
                    if result.isInvalid && result.failure == nil {
                        turn.steps.remove(at: index)
                        return
                    }
                    turn.steps[index].title = result.title
                    turn.steps[index].detail = result.detail
                    turn.steps[index].source = result.source
                    let resolved = result.resolvedSources
                    turn.steps[index].sources = resolved.isEmpty ? nil : resolved
                    turn.steps[index].projectId = result.projectId
                    turn.steps[index].query = result.query
                    turn.steps[index].failure = result.failure
                    turn.steps[index].readAt = .now
                    turn.steps[index].visual = result.visual
                    turn.steps[index].name = result.name
                    turn.steps[index].items = result.items
                }
                turn.steps[index].done = true
            }
        case .stepped:
            stream.flush()
            save()
        }
    }

    /// Only the trailing answered turns within today's grants. Never cross a scope change or an unverified legacy
    /// turn, even when the previous thread file is gone or the next question uses another provider.
    static func history(before index: Int, in conversation: AskConversation, projects: [Project], access: Data,
                        after revocation: Date = .distantPast, counting: Data? = nil, destination: Data? = nil) -> [AskHistoryTurn] {
        let earlier = conversation.turns[..<index].suffix(AskThread.maxHistory * 2)
        return earlier.reversed().lazy.prefix { turn in
            guard turn.status == .done else { return true }
            guard turn.access == access, turn.destination == destination, turn.askedAt > revocation, turn.hasAttachmentOrigins else { return false }
            if turn.counting == counting { return true }
            return turn.counting?.isEmpty != true && turn.steps.isEmpty && turn.references?.isEmpty != false
                && turn.changes?.isEmpty != false && turn.memory?.contains(where: { $0.note.basis != nil }) != true
                && turn.answer?.cards.isEmpty != false && turn.answer?.charts.isEmpty != false
                && turn.attachments?.isEmpty != false && (turn.photoCount ?? 0) == 0
        }.compactMap { turn -> AskHistoryTurn? in
            guard turn.status == .done, let answer = turn.answer else { return nil }
            return AskHistoryTurn(question: turn.asked(projects: projects), answer: String(AskText.plain(answer.answer).prefix(2_000)), turnId: turn.id, photoCount: turn.photoCount)
        }
        .prefix(AskThread.maxHistory).reversed()
    }

    private func finish(_ turnId: UUID, in conversationId: UUID, _ change: (inout AskTurn) -> Void) {
        let draft = runs.removeValue(forKey: turnId)?.close()
        update(turnId) { turn in
            change(&turn)
            turn.draft = turn.status == .done ? "" : draft ?? turn.draft
            if turn.status == .done { turn.figures = nil }
        }
        if let (c, t) = locate(turnId) {
            let turn = all[c].turns[t]
            if turn.failure == .interrupted {
                interruptions.track(turn, now: .now)
            } else {
                finished = Finished(turn: turnId, mood: turn.status == .done ? turn.answer?.mood ?? .calm : nil)
            }
        }
        if let index = all.firstIndex(where: { $0.id == conversationId }) {
            all[index].updatedAt = .now
            if !(isVisible && openId == conversationId) {
                all[index].unread = true
                if let turn = locate(turnId).map({ all[$0.0].turns[$0.1] }), turn.status == .done {
                    landed = Landed(conversationId: conversationId, question: turn.heading)
                }
            }
        }
        save()
    }

    // MARK: Background

    /// A question goes on for a while after the app leaves the screen. When iOS ends that time it is cut off and
    /// goes on when the app is back (`resumeInterrupted`).
    private func interrupt(_ turnId: UUID) {
        let draft = runs.removeValue(forKey: turnId)?.close(cancel: true)
        update(turnId) { turn in
            guard turn.isRunning else { return }
            if let draft { turn.draft = draft }
            turn.status = .failed
            turn.failure = .interrupted
        }
        if let (c, t) = locate(turnId) { interruptions.track(all[c].turns[t], now: .now) }
        save()
    }

    // MARK: Scheduled tasks

    /// A task tool the model called, run against the person's tasks; a task it created shows under the answer.
    private func taskTool(_ call: AskToolCall, turnId: UUID, scope: UUID?, fromTask: Bool, projects: [Project]) -> AskToolResult {
        guard let tasks else { return AskToolResult(callId: call.id, output: #"{"error":"unavailable"}"#, title: call.name) }
        let outcome = tasks.run(call, projects: projects, scope: scope, fromTask: fromTask)
        if call.name == TaskTools.create, let id = outcome.changed {
            update(turnId) { $0.tasks = ($0.tasks ?? []) + [id] }
        }
        // Pro allows asking on a schedule and more tasks; on Pro, a full list is only a full list.
        if let refusal = outcome.refusal, refusal == .plan || !model.pro.isPro {
            update(turnId) { $0.needsPro = refusal }
        }
        return outcome.result
    }

    // MARK: Changes

    /// How long a change waits for the person: past it, it is not made. Under the relay's 10 minutes, after which a run
    /// that made no call counts as stopped.
    static let approvalWait: Duration = .seconds(8 * 60)

    /// A change tool the model called: what it would change is read and shown, waits for the person's go-ahead when
    /// it alters what exists, then is made, with what takes it back kept on the change.
    private func changeTool(_ call: AskToolCall, turnId: UUID, conversationId: UUID, projects: [Project], inputs: AskInputs) async -> AskToolResult {
        let provider = model.provider
        let prepared: PreparedChange
        switch await provider.prepare(call, projects: projects) {
        case .refused(let result): return result
        case .ready(let ready): prepared = ready
        }
        guard canSendToModel, (try? inputs.validate(in: self)) != nil else { return .declined(prepared.change, title: prepared.title, timedOut: false) }
        update(turnId) { $0.changes = ($0.changes ?? []) + [prepared.change] }
        save()
        if prepared.change.confirm {
            let approved = await approval(prepared.change.id)
            guard approved == true, canSendToModel, (try? inputs.validate(in: self)) != nil else {
                setChange(prepared.change.id, in: turnId) { $0.status = .declined }
                save()
                Analytics.askChange(prepared.change, outcome: approved == nil ? .timedOut : .declined)
                return .declined(prepared.change, title: prepared.title, timedOut: approved == nil)
            }
            setChange(prepared.change.id, in: turnId) { $0.status = .applying }
            save()
        }
        let author = ChangeAuthor(source: .ask, id: prepared.change.id, summary: prepared.change.summary, conversationId: conversationId)
        if let counting = prepared.counting, !keepCounting(from: counting.before, to: counting.after, of: prepared.change.projectId, by: author) {
            setChange(prepared.change.id, in: turnId) { $0.status = .failed }
            return AskToolResult(callId: call.id, output: #"{"error":"failed","detail":"The project is gone."}"#, title: prepared.title)
        }
        if prepared.counting != nil, let id = prepared.change.projectId {
            inputs.acceptApprovedCounting(in: self, project: id)
        }
        let (result, change) = await provider.perform(prepared)
        setChange(change.id, in: turnId) { $0 = change }
        save()
        Analytics.askChange(change, outcome: change.status == .applied ? .applied : .failed)
        // The model's next call need not wait for the dashboards to read again.
        if change.status == .applied { Task { await changed(change) } }
        return result
    }

    /// Waits for the person to say yes or no to a change; nil when they did not answer in time, or the question was
    /// stopped or cut off before they did (it may go on later and ask again).
    private func approval(_ id: String) async -> Bool? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || cancelledApprovals.remove(id) != nil {
                    continuation.resume(returning: nil)
                    return
                }
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: Self.approvalWait)
                    guard !Task.isCancelled else { return }
                    self?.answer(id, nil)
                }
                approvals[id] = (continuation, timeout)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.approvals[id] != nil {
                    self.answer(id, nil)
                } else {
                    self.cancelledApprovals.insert(id)
                }
            }
        }
    }

    private func answer(_ id: String, _ approved: Bool?) {
        cancelledApprovals.remove(id)
        guard let pending = approvals.removeValue(forKey: id) else { return }
        pending.timeout.cancel()
        pending.continuation.resume(returning: approved)
    }

    /// The person's go-ahead for a change waiting in `turnId`.
    func approve(_ change: AskChange, in turnId: UUID) {
        guard approvals[change.id] != nil else { return }
        setChange(change.id, in: turnId) { $0.status = .applying }
        save()
        answer(change.id, true)
    }

    func decline(_ change: AskChange, in turnId: UUID) {
        answer(change.id, false)
    }

    /// Takes a made change back: PostHog's things as they were, the counting the project had, or the app's fields
    /// that are still as the change left them.
    func undo(_ change: AskChange, in turnId: UUID) {
        guard change.status == .applied, let undo = change.undo, !undoing.contains(change.id) else { return }
        undoing.insert(change.id)
        Task {
            defer { undoing.remove(change.id) }
            do {
                switch undo {
                case .counting(let before, let after):
                    guard let projectId = change.projectId, keepCounting(from: after, to: before, of: projectId, by: nil) else { return }
                    model.undid(AppActions.keys(of: .counting), of: change.id)
                case .app:
                    // The app's own changes have no card; they are taken back in 改动记录.
                    return
                case .posthog:
                    try await model.provider.undo(undo)
                }
                setChange(change.id, in: turnId) {
                    $0.status = .undone
                    $0.error = nil
                }
                save()
                Analytics.askChange(change, outcome: .undone)
                await changed(change)
            } catch {
                setChange(change.id, in: turnId) { $0.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
        }
    }

    /// Makes what changed from `before` to `after` on the project's counting as it is now, which reads it again, kept
    /// in 改动记录 by `author` (nil: a change taken back). False when the project is gone.
    private func keepCounting(from before: MetricSettings, to after: MetricSettings, of projectId: UUID?, by author: ChangeAuthor?) -> Bool {
        guard let original = model.projects.first(where: { $0.id == projectId }) else { return false }
        var edited = original
        edited.metrics = original.metrics.carrying(from: before, to: after)
        model.recorded(by: author) { model.saveEdits(edited, from: original, source: author == nil ? .undo : .ask) }
        return true
    }

    /// What shows the project reads again after a change or its undo: its dashboards after a PostHog one (a dashboard
    /// it made is starred), its numbers after its settings (a new time zone moves "today").
    private func changed(_ change: AskChange) async {
        guard let project = model.projects.first(where: { $0.id == change.projectId }) else { return }
        let made = change.object == .dashboard && change.verb == .create && change.status == .applied ? change.dashboardRef : nil
        switch change.object {
        // Saving them reads what they need again (`AppModel.saveEdits`).
        case .counting, .appearance, .home, .card, .project: break
        case .projectSettings: await model.reread([project])
        case .chart, .dashboard, .annotation: await model.posthogChanged(project, dashboard: made)
        }
    }

    private func setChange(_ id: String, in turnId: UUID, _ edit: (inout AskChange) -> Void) {
        update(turnId) { turn in
            guard let index = turn.changes?.firstIndex(where: { $0.id == id }) else { return }
            edit(&turn.changes![index])
        }
    }

    // MARK: The app

    /// `app_read` and `app_change` against the app as it is now; a change is made at once, with no card under the
    /// answer: it shows (the lights through the cat's lamp) and is kept in 改动记录, where it can be taken back.
    private func arrange(_ call: AskToolCall, turnId: UUID, conversationId: UUID, scope: UUID?, fromTask: Bool, projects: [Project]) -> AskToolResult {
        var state = model.askArrangement(projects: projects, scope: scope)
        let run = AppActions.run(call, state: &state, fromTask: fromTask)
        guard let edit = run.edit else { return run.result }
        let summary = call.changeSummary
        let shown = model.settings.theme
        model.apply(state, edit: edit, by: ChangeAuthor(source: .ask, id: call.id, summary: summary, conversationId: conversationId))
        if edit.part == .appearance { lights(from: shown, turnId: turnId, conversationId: conversationId, fromTask: fromTask) }
        var change = AskChange(
            id: call.id, projectId: edit.projectId, verb: .update, object: AskChange.Object(rawValue: edit.part.rawValue) ?? .appearance,
            name: AppEditText.title(edit, in: state), summary: summary, lines: AppEditText.lines(edit, in: state), confirm: false
        )
        change.status = .applied
        change.undo = .app(edit)
        update(turnId) { $0.changes = ($0.changes ?? []) + [change] }
        save()
        Analytics.askChange(change, outcome: .applied)
        return run.result
    }

    /// The theme changed from `shown`. Changing between light and dark while the answer is on screen sends the cat
    /// to a lamp, and the colours change on its click; otherwise, or with Reduce Motion, they cross-fade at once.
    private func lights(from shown: AppSettings.Theme, turnId: UUID, conversationId: UUID, fromTask: Bool) {
        let now = model.settings.theme
        guard now != shown else { return }
        func dark(_ theme: AppSettings.Theme) -> Bool { theme == .dark || (theme == .system && ThemeReveal.systemDark) }
        guard dark(now) != dark(shown) else { return }
        let off = dark(now)
        let watching = isVisible && openId == conversationId && !fromTask && lamp == nil
        guard watching, !UIAccessibility.isReduceMotionEnabled else {
            model.themeHeld = shown
            ThemeReveal.run(around: nil, dark: off) { self.model.themeHeld = nil }
            return
        }
        let cue = AskLampCue(turnId: turnId, off: off, started: .now)
        model.themeHeld = shown
        lamp = cue
        lampBulb = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AskLampCue.click))
            guard let self, self.lamp?.id == cue.id else { return }
            let visible = self.isVisible && self.openId == conversationId
            ThemeReveal.run(around: visible ? self.lampBulb : nil, dark: off) { self.model.themeHeld = nil }
            try? await Task.sleep(for: .seconds(AskLampCue.end - AskLampCue.click))
            if self.lamp?.id == cue.id { self.lamp = nil }
        }
    }

    /// Provider call ids may repeat across conversations. Track only offers the current
    /// question is waiting on. Other buttons are owned by the sheet that opened them.
    @ObservationIgnored private var waitingOffers: [AskOfferSession.Key: AskOfferSession] = [:]

    /// `app_offer`: a button under the answer, and the question waits on it until the person has done it (a service
    /// connected, signed in again, a new project, Pro), closed it, or let 8 minutes pass. Done, the model is told what
    /// is new: the project's services and the tools that came with them.
    private func offerTool(_ call: AskToolCall, turnId: UUID, fromTask: Bool, projects: [Project], inputs: AskInputs) async -> AskToolResult {
        let title = call.title(in: projects)
        let offer: AppOffer
        switch AppOffer.step(call, projects: projects, fromTask: fromTask) {
        case .refused(let result): return result
        case .offer(let found): offer = found
        }
        let unavailable = AskToolResult(callId: call.id, output: #"{"error":"unavailable"}"#, title: title)
        guard let (c, t) = locate(turnId), all[c].turns[t].offers?.contains(where: { $0.id == offer.id }) != true else { return unavailable }
        update(turnId) { $0.offers = ($0.offers ?? []) + [offer] }
        save()
        guard offer.waits else {
            Analytics.askOffer(offer.kind, outcome: offer.status)
            return .offered(offer, title: title, project: nil, tools: [])
        }
        let session = AskOfferSession(offer, turn: all[c].turns[t], inputs: inputs)
        waitingOffers[session.key] = session
        let settled = await session.wait()
        waitingOffers[session.key] = nil
        guard currentOffer(session) != nil else { return unavailable }
        setOffer(offer.id, in: turnId) { $0 = settled }
        save()
        Analytics.askOffer(offer.kind, outcome: settled.status)
        guard settled.status == .done else { return .offered(settled, title: title, project: nil, tools: []) }
        guard canSendToModel, session.accept(in: self) else { return unavailable }
        let now = self.projects(for: inputs.scope)
        let toolsBefore = Set(AskTools.offered(for: projects).map(\.name))
        let added = AskTools.offered(for: now).map(\.name).filter { !toolsBefore.contains($0) }
        return .offered(settled, title: title, project: now.first { $0.id == settled.projectId }, tools: added)
    }

    /// How long a waiting offer holds the answer before the person opens it. A button they leave alone (or that only
    /// filled a gap) lets the answer go on; done later from it, the question is asked again (`offerClosed`).
    static let offerUnopenedWait: Duration = .seconds(60)

    private func currentOffer(_ session: AskOfferSession) -> AppOffer? {
        guard let (c, t) = locate(session.turnId), all[c].demo == model.settings.demoMode,
              all[c].turns[t].questionId == session.key.question else { return nil }
        return all[c].turns[t].offers?.first { $0.id == session.key.call }
    }

    /// Old buttons can outlive access to their project. Check on tap before opening a sheet.
    func offerOpened(_ offer: AppOffer, in turnId: UUID) -> AskOfferSession? {
        guard let (c, t) = locate(turnId), all[c].demo == model.settings.demoMode,
              offer.status != .done, all[c].turns[t].offers?.contains(offer) == true else { return nil }
        if let id = offer.projectId {
            guard let project = projects(for: all[c].projectId).first(where: { $0.id == id }) else {
                projectIssue = accessFailure(for: id) ?? AskFailure(code: "invalid")
                return nil
            }
            if let connector = offer.connector, project.connectors.contains(connector) != (offer.kind == .signIn) {
                projectIssue = AskFailure(code: "invalid")
                return nil
            }
        }
        let turn = all[c].turns[t]
        let key = AskOfferSession.Key(question: turn.questionId, call: offer.id)
        let session: AskOfferSession
        if let waiting = waitingOffers[key] {
            session = waiting
        } else {
            let followUp = offer.kind != .open && consented && !all[c].demo && turn.askedAt > revokedAt
            session = AskOfferSession(offer, turn: turn, inputs: followUp ? AskInputs(self, scope: all[c].projectId) : nil)
        }
        let expands = offer.kind == .pro || offer.kind == .newProject
        guard session.open(existing: expands ? Set(model.workspace.projects.map(\.id)) : []) else { return nil }
        return session
    }

    /// An offer's sheet closed. A question waiting on it goes on, done or not. Done from a button the answer did not
    /// wait for (or no longer waits for), it is marked done and asked about again, so the answer catches up.
    func offerClosed(_ session: AskOfferSession) {
        session.close()
        guard waitingOffers[session.key] !== session, session.offer.status == .done,
              let old = currentOffer(session), old.status != .done,
              let (c, t) = locate(session.turnId) else { return }
        let offer = session.offer
        setOffer(offer.id, in: session.turnId) { $0 = offer }
        save()
        Analytics.askOffer(offer.kind, outcome: .done)
        let conversation = all[c]
        guard canSendToModel, conversation.turns[t].status == .done, conversation.turns[t].askedAt > revokedAt,
              !conversation.isRunning, canReadTurn(session.turnId), session.accept(in: self),
              let question = Self.done(offer) else { return }
        ask(question, about: conversation.projectId, in: conversation.id, from: .offer)
    }

    /// What the person says by doing what an offer asked, as the next question.
    private static func done(_ offer: AppOffer) -> String? {
        let service = offer.connector?.displayName ?? ""
        return switch offer.kind {
        case .connect: String(localized: "连上 \(service) 了", comment: "Asked by itself after the person connected a service from Ask's button.")
        case .signIn: String(localized: "重新登录 \(service) 了", comment: "Asked by itself after the person signed in again from Ask's button.")
        case .newProject: String(localized: "新项目建好了")
        case .pro: String(localized: "开通 Pro 了")
        case .open: nil
        }
    }

    private func setOffer(_ id: String, in turnId: UUID, _ edit: (inout AppOffer) -> Void) {
        update(turnId) { turn in
            guard let index = turn.offers?.firstIndex(where: { $0.id == id }) else { return }
            edit(&turn.offers![index])
        }
    }

    /// A brief as a finished turn of its task's conversation. Returns where it went.
    @discardableResult
    func deliver(_ brief: Brief.Result, question: String, seconds: Double, for task: ScheduledTask, projects: [Project]) -> (conversation: UUID, turn: UUID) {
        var turn = AskTurn(question: question)
        let readable = task.selectedProjects(from: projects)
        turn.access = AskAccess(projects: readable).stamp
        turn.counting = AskCounting(projects: readable).stamp
        turn.destination = destination
        turn.status = .done
        turn.answer = brief.answer
        turn.seconds = seconds
        turn.fromTask = true
        turn.byRules = true
        turn.steps = brief.steps.map { result in
            AskStep(id: result.callId, title: result.title, detail: result.detail, source: result.source, sources: result.sources, projectId: result.projectId, query: result.query, failure: result.failure, done: true)
        }
        let id = append(turn, toTaskConversationOf: task)
        finished = Finished(turn: turn.id, mood: brief.answer.mood)
        if !(isVisible && openId == id) { landed = Landed(conversationId: id, question: question) }
        save()
        return (id, turn.id)
    }

    /// Asks a task's question in its conversation, without bringing 问问 to the front. Nil when it cannot be asked.
    func ask(for task: ScheduledTask) -> (conversation: UUID, turn: UUID)? {
        // The picker and task tools save one project or all. Never interpret an
        // unrepresentable subset from storage as permission to ask about everything.
        guard canSend, task.projects.count <= 1,
              let text = task.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        var turn = AskTurn(question: String(text.prefix(Self.maxQuestion)))
        turn.fromTask = true
        let id = append(turn, toTaskConversationOf: task)
        run(turn.id, in: id)
        return (id, turn.id)
    }

    /// An edited task keeps its id. A run can share history only with runs for
    /// the same scope in the same mode. The old conversation stays readable.
    private func taskConversationIndex(_ task: ScheduledTask) -> Int? {
        all.firstIndex { $0.taskId == task.id && $0.demo == model.settings.demoMode && $0.projectId == task.conversationProject }
    }

    /// Adds a turn to the task's conversation, starting one if it has none, and marks it unread unless it is open.
    private func append(_ turn: AskTurn, toTaskConversationOf task: ScheduledTask) -> UUID {
        let index: Int
        if let found = taskConversationIndex(task) {
            index = found
        } else {
            all.append(AskConversation(projectId: task.conversationProject, demo: model.settings.demoMode, taskId: task.id))
            index = all.count - 1
        }
        turnOffsets[turn.id] = all[index].turns.count
        all[index].turns.append(turn)
        // A daily task would grow its conversation forever: the oldest runs go.
        if all[index].turns.count > ScheduledTask.maxRuns {
            let expired = all[index].trimTaskRuns(to: ScheduledTask.maxRuns)
            for id in expired { forget(id) }
            if !expired.isEmpty { indexTurns(all[index]) }
        }
        all[index].updatedAt = .now
        let id = all[index].id
        if !(isVisible && openId == id) { all[index].unread = true }
        trim()
        return id
    }

    /// Brings 问问 to the front on a conversation.
    func show(_ id: UUID) {
        open(id)
        showToken += 1
    }

    /// The conversation a task's results go to, if it has one yet.
    func conversation(ofTask task: ScheduledTask) -> AskConversation? { taskConversationIndex(task).map { all[$0] } }

    // MARK: Account

    /// Reads what is left to ask with, redeeming any pack bought and not yet credited. At most every 30 seconds
    /// unless `force`.
    @discardableResult
    func refreshAccount(force: Bool = false, fromPanel: Bool = false) async -> Set<String> {
        // Opening the demo allowance explicitly requests StoreKit billing only. Never grant AI consent.
        var allowed: Bool { consented || (fromPanel && model.settings.demoMode) }
        guard allowed else { return [] }
        if !force, let accountRead, Date.now.timeIntervalSince(accountRead) < 30 { return [] }
        let started = Date.now
        accountRead = started
        var packs: [(transaction: StoreKit.Transaction, jws: String)] = []
        for await result in StoreKit.Transaction.unfinished {
            guard case .verified(let transaction) = result, transaction.productID == ProStore.askPack else { continue }
            packs.append((transaction, result.jwsRepresentation))
        }
        do {
            let entitlement = await model.pro.askEntitlement(refresh: true)
            try Task.checkCancellation()
            guard allowed else { return [] }
            let account = try await client.account(entitlement: entitlement, packs: packs.map(\.jws))
            if accountRead == started { remember(account, entitlement: entitlement) }
            if account.testPacks != nil, !testBuild { testBuild = await ProStore.isTestBuild() }
            let redeemed = Set(account.redeemed ?? [])
            for pack in packs where redeemed.contains(String(pack.transaction.id)) {
                await pack.transaction.finish()
            }
            return redeemed
        } catch {
            guard accountRead == started else { return [] }
            if Task.isCancelled { accountRead = nil; return [] }
            accountFailure = (error as? AskFailure) ?? .offline
            return []
        }
    }

    /// Buys a pack; it is credited on the next account read.
    enum PackResult { case credited, processing, pending, cancelled, failed }

    func buyPack() async -> PackResult {
        let (outcome, id) = (try? await model.pro.purchasePack()) ?? (.failed, nil)
        Analytics.purchaseResolved(productId: ProStore.askPack, reason: .ask, trial: false, outcome: outcome)
        switch outcome {
        case .failed:
            model.reviews.setback()
            return .failed
        case .pending: return .pending
        case .cancelled: return .cancelled
        case .purchased:
            let redeemed = await refreshAccount(force: true, fromPanel: true)
            guard let id, redeemed.contains(String(id)) else { return .processing }
            return .credited
        }
    }

    /// Takes a free test pack in place of buying one. On failure (this month's are gone, or offline) the account is
    /// read again so the sheet shows what is left.
    func takeTestPack() async -> Bool {
        do {
            let entitlement = await model.pro.askEntitlement()
            remember(try await client.testPack(entitlement: entitlement), entitlement: entitlement)
            accountRead = .now
            return true
        } catch {
            await refreshAccount(force: true, fromPanel: true)
            return false
        }
    }

    // MARK: Feedback

    /// A tap or a cache miss may need an earlier grant after the person adds a project.
    /// Skip the checkpoint's model items and outputs. The local question and exact stamp must still agree.
    private nonisolated struct ThreadGrant: Codable, Sendable {
        let question: String
        let access: AskAccess
    }

    func canReadTurn(_ turnId: UUID, in conversation: UUID? = nil) -> Bool {
        guard let (c, t) = locate(turnId, in: conversation), all[c].demo == model.settings.demoMode else { return false }
        if all[c].demo { return true }
        guard all[c].turns[t].hasAttachmentOrigins, let stamp = all[c].turns[t].access else { return false }
        let current = AskAccess(projects: projects(for: all[c].projectId))
        if current.stamp == stamp { return true }
        guard let grant = checkpoint(turnId, as: ThreadGrant.self).load(),
              grant.question == all[c].turns[t].question, grant.access.stamp == stamp else { return false }
        return current.includes(grant.access)
    }

    func canReport(_ turnId: UUID) -> Bool {
        consented && !model.settings.demoMode && canReadTurn(turnId)
    }

    /// Only the visible answer goes with feedback. Memory operations may contain private preferences.
    static func reportedAnswer(_ answer: AskAnswer?) -> JSONValue {
        guard var shown = answer else { return .null }
        shown.images = shown.images.map { AskImage(id: $0)?.source.rawValue ?? "" }
        shown.remember = []
        shown.forget = []
        // The local view can include a collapsed follow-up and rows from an earlier turn.
        shown.explorations = nil
        shown.summaryParagraphs = nil
        return (try? JSONValue.parse(AskClient.encoder.encode(shown))) ?? .null
    }

    /// Sends one answer the person chose to report: the question, the context and every step as the phone had them,
    /// the model and the answer, with their note. False when it did not go out.
    func report(_ turnId: UUID, note: String) async -> Bool {
        guard consented, !model.settings.demoMode, let (c, t) = locate(turnId), !all[c].demo,
              all[c].turns[t].hasAttachmentOrigins,
              let thread = thread(turnId).load(), let required = thread.access,
              all[c].turns[t].access == required.stamp,
              AskAccess(projects: projects(for: all[c].projectId)).includes(required) else { return false }
        let turn = all[c].turns[t]
        let transcript: JSONValue = [
            "question": .string(thread.question),
            "context": .string(thread.context),
            "attached": thread.attached.map(JSONValue.string) ?? .null,
            "model": .string(thread.model),
            "steps": .array(thread.steps.map { ["name": .string($0.name), "arguments": $0.arguments, "output": .string($0.output)] }),
            "answer": Self.reportedAnswer(turn.answer)
        ]
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await client.feedback(runId: turn.questionId.uuidString.lowercased(), note: trimmed.isEmpty ? nil : String(trimmed.prefix(1_000)), transcript: transcript)
        } catch {
            return false
        }
        update(turnId) { $0.reported = true }
        save()
        Analytics.askReported(note: !trimmed.isEmpty)
        return true
    }

    /// 👍 or 👎 on an official answer; the same one again takes it back.
    func rate(_ turnId: UUID, _ rating: Int) {
        guard !model.settings.demoMode, let (c, t) = locate(turnId), !all[c].demo else { return }
        let turn = all[c].turns[t]
        guard turn.status == .done, turn.ownKey != true, turn.byRules != true else { return }
        let value = turn.rating == rating ? 0 : rating
        update(turnId) { $0.rating = value == 0 ? nil : value }
        save()
        Analytics.askRated(value)
        if value > 0 { model.reviews.moment(.answer) } else if value < 0 { model.reviews.setback() }
        let runId = turn.questionId.uuidString.lowercased()
        Task { try? await client.rate(runId: runId, entitlement: model.pro.askEntitlement(), rating: value) }
    }

    func remember(_ account: AskAccount, entitlement: String?) {
        // A slow account, stop or stream response can outlive its proof. A signed request can also come back
        // as free if the relay couldn't verify it. Neither is a balance for the current subscription.
        guard entitlement == model.pro.entitlement else { return }
        guard account.isFree == (entitlement == nil) else {
            confirmedBalance = false
            accountFailure = AskFailure(code: "plan")
            return
        }
        accountFailure = nil
        confirmedBalance = true
        lastAccount = account
        UserDefaults.standard.set(try? AskClient.encoder.encode(account), forKey: Self.accountKey)
        // The allowance running low or out, once per cycle and state.
        guard account.state != .ok, ownModel == nil else { return }
        let key = "\(account.state.rawValue) \(Int(account.resetsAt.timeIntervalSince1970))"
        guard UserDefaults.standard.string(forKey: Self.quotaReportedKey) != key else { return }
        UserDefaults.standard.set(key, forKey: Self.quotaReportedKey)
        Analytics.askQuotaReached(account.state, plan: account.plan)
    }

    // MARK: Storage

    private func indexTurns(_ chat: AskConversation) {
        for t in chat.turns.indices { turnOffsets[chat.turns[t].id] = t }
    }

    private func locate(_ turnId: UUID, in conversation: UUID? = nil) -> (Int, Int)? {
        guard let t = turnOffsets[turnId] else { return nil }
        for c in all.indices where conversation == nil || all[c].id == conversation {
            if all[c].turns.indices.contains(t), all[c].turns[t].id == turnId { return (c, t) }
        }
        return nil
    }

    private func update(_ turnId: UUID, _ change: (inout AskTurn) -> Void) {
        guard let (c, t) = locate(turnId) else { return }
        change(&all[c].turns[t])
    }

    private func trim() {
        guard all.count > Self.keep else { return }
        let keep = Set(all.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.keep).map(\.id))
        for conversation in all where !keep.contains(conversation.id) && !conversation.isRunning {
            for turn in conversation.turns { forget(turn.id) }
        }
        all.removeAll { !keep.contains($0.id) && !$0.isRunning }
    }

    /// Where a turn's thread is kept: the model's conversation, the context and every step's output. It stays on
    /// the phone, for going on after an interruption and for feedback, and goes with its conversation.
    private func thread(_ turnId: UUID) -> FileStore<AskThread> {
        checkpoint(turnId, as: AskThread.self)
    }

    private func checkpoint<T: Codable & Sendable>(_ turnId: UUID, as _: T.Type) -> FileStore<T> {
        FileStore(directory: directory.appending(path: "threads"), name: "\(turnId.uuidString).json")
    }

    /// What the phone keeps of a turn that is gone: its thread and the pictures its answer showed.
    private func forget(_ turnId: UUID) {
        interruptions.remove(turnId)
        turnOffsets[turnId] = nil
        runs.removeValue(forKey: turnId)?.close(cancel: true)
        thread(turnId).remove()
        let directory = imagesDirectory(turnId)
        for (file, load) in imageLoads where file.deletingLastPathComponent().path == directory.path {
            load.cancel()
        }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Off the main thread, in order: every save encodes the whole history (up to `keep` conversations, with what
    /// their answers drew), which would hold up the frame a question is sent in.
    private func save() {
        let all = all, store = store
        let drafts: [AskConversation.Draft] = runs.compactMap { id, stream in
            let draft = stream.snapshot
            guard !draft.isEmpty, let (c, t) = locate(id) else { return nil }
            return .init(conversation: c, turn: t, id: id, text: draft)
        }
        saving.async { store.save(AskConversation.recording(all, drafts: drafts)) }
    }

    // MARK: Pictures

    #if DEBUG
    /// Synthetic first read followed by an answer reusing the chart and citing two separate windows.
    private static func evidenceFixture(demo: Bool, project: UUID) -> AskConversation {
        let days = [
            AskVisual.RetentionDay(day: 1, returned: 512, eligible: 1_600),
            AskVisual.RetentionDay(day: 3, returned: 320, eligible: 1_600),
            AskVisual.RetentionDay(day: 7, returned: 192, eligible: 1_600),
            AskVisual.RetentionDay(day: 14, returned: 128, eligible: 1_600),
            AskVisual.RetentionDay(day: 30, returned: 60, eligible: 1_200)
        ]
        var rates = Array<Double?>(repeating: nil, count: 31)
        rates[0] = 1
        for day in days { rates[day.day] = day.rate }
        let retention = InsightResult.Retention(period: "Day", rows: [
            .init(date: InsightResult.day("2026-10-12"), size: 800, rates: rates),
            .init(date: InsightResult.day("2026-10-19"), size: 800, rates: rates, partial: 30)
        ], mean: rates)
        var chart = AskVisual(kind: .retention, points: [], retention: retention)
        chart.retentionDays = days
        let title = String(localized: "留存")
        var first = AskTurn(question: title, status: .done, answer: AskAnswer(answer: title))
        first.steps = [
            AskStep(id: "ret", title: title, source: .posthog, projectId: project, visual: chart, name: "r1", done: true),
            AskStep(id: "a", title: "Nov 23", source: .posthog, projectId: project, query: "SELECT 5", name: "r2", done: true),
            AskStep(id: "b", title: "Nov 16", source: .posthog, projectId: project, query: "SELECT 4", name: "r3", done: true)
        ]
        var card = AskCard(label: title, value: 5, format: "percent", previous: 4, previousLabel: String(localized: "上期"),
                           source: "posthog", callId: "a", previousCallId: "b")
        card.field = "averagePercent.day30"
        card.previousField = "averagePercent.day30"
        let summary = AxisText.period(30, "Day") + " · " + card.text(card.value)
        let answer = AskAnswer(answer: "\(summary)[1]\n[[chart1]]", cards: [card], charts: ["ret"])
        var latest = AskTurn(question: title, status: .done, answer: answer)
        latest.seconds = 1.2
        latest.references = Dictionary(uniqueKeysWithValues: first.steps.map { ($0.id, AskTurn.Reference(turnId: first.id)) })
        var conversation = AskConversation(projectId: project, demo: demo, turns: [first, latest])
        conversation.restoreReferences(at: 1)
        return conversation
    }

    /// An answer long enough to scroll, with questions to go on with at its foot.
    private static func followUpFixture(demo: Bool) -> AskConversation {
        var turn = AskTurn(question: "用户主要来自哪里？") // l10n-ignore
        turn.status = .done
        let answer = Array(repeating: "近 7 天的活跃用户主要来自印度、美国和哈萨克斯坦。网页访客和活跃用户的统计范围不同，不能直接比较。", count: 6).joined(separator: "\n\n") // l10n-ignore
        turn.answer = AskAnswer(answer: answer, followUps: [
            "这些地区的新增用户有多少？", "Google 带来的流量最近有变化吗？", "哈萨克斯坦逆势涨了 8.4%，新增用户都是从哪个渠道来的？", // l10n-ignore
        ])
        return AskConversation(demo: demo, turns: [turn])
    }

    private static func historyFixture(demo: Bool) -> [AskConversation] {
        let questions = ["退款率最近怎么样？", "这周的评论在说什么？", "收入是从哪些国家来的？", "新用户的留存怎么样？", "哪个渠道带来的人最多？"] // l10n-ignore
        return questions.enumerated().map { index, question in
            var turn = AskTurn(question: question)
            turn.status = .done
            turn.answer = AskAnswer(answer: index == 2 ? "主要来自美国和日本。" : "和上周差不多。") // l10n-ignore
            return AskConversation(demo: demo, turns: [turn], updatedAt: .now.addingTimeInterval(-Double(index + 1) * 86_400))
        }
    }

    /// A dashboard chart as the input holds it once attached: weekly users per feature, five lines.
    static func chartFixture(project: UUID) -> AskAttachment {
        let days = (0..<9).map { Calendar.current.date(byAdding: .weekOfYear, value: $0 - 8, to: .now)! }
        let labels = days.map { $0.formatted(.iso8601.year().month().day()) }
        let series = [("entity_opened", 714.0), ("codex_search", 406), ("tools_action", 271), ("recognition", 203), ("assistant", 316)].enumerated().map { index, item in
            InsightResult.Series(label: item.0, key: "\(index)", labels: labels, values: (0..<9).map { item.1 * pow(Double($0 + 1) / 9, 2) })
        }
        let nodes: [JSONValue] = series.map { ["kind": "EventsNode", "event": JSONValue.string($0.label), "math": "dau"] }
        let query: JSONValue = ["kind": "TrendsQuery", "series": .array(nodes), "interval": "week"]
        let tile = InsightTile(id: 4_242, name: "Weekly users per core feature", kind: .trends, display: "ActionsLineGraph", query: query, // l10n-ignore
                               dashboard: DashboardRef(id: 77, name: "Overview")) // l10n-ignore
        return .dashboardChart(tile, name: tile.name, result: InsightResult(series: series, fetchedAt: .now), project: project)
    }

    private static func attachedFixture(demo: Bool, project: UUID) -> AskConversation {
        var turn = AskTurn(question: "这张图是怎么算的？") // l10n-ignore
        turn.attachments = [chartFixture(project: project)]
        turn.status = .done
        turn.seconds = 4
        turn.answer = AskAnswer(answer: "每条线是一个功能每周用过它的人数（按人去重），周一开始算一周。最近一周最高的是 entity_opened，714 人。") // l10n-ignore
        return AskConversation(projectId: project, demo: demo, turns: [turn])
    }

    /// What it carried, cited numbers and charts; a counting change waiting; receipts, a turned-down change and one
    /// that needs a sign-in, with buttons for what only the person can do; and an answer that failed.
    private static func galleryFixture(demo: Bool, project: Project, numbers: [AskAttachment]) -> AskConversation {
        let id = project.id
        var asked = AskTurn(question: "这两个数为什么对不上？") // l10n-ignore
        let review = Review(storeId: "gallery", platform: .appStore, projectId: id, rating: 2, // l10n-ignore
                            body: "同步经常卡住，手机上改的笔记电脑上要等好久才出现。", createdAt: .now.addingTimeInterval(-86_400 * 2)) // l10n-ignore
        // Before the first refresh the card has no numbers yet: one as it would read.
        let snapshot = ProjectSnapshot(projectId: id, fetchedAt: .now, dayStart: .now, values: [.totalUsers: 1_650], previous: [.totalUsers: 1_420])
        let number = numbers.first ?? AskAttachment.cardNumber(.totalUsers, label: Metric.totalUsers.title(in: project), text: "1,650", project: project, snapshot: snapshot)
        asked.attachments = [number].compactMap { $0 } + [.review(review, title: "App Store 评论"), chartFixture(project: id)] // l10n-ignore
        asked.status = .done
        asked.seconds = 7
        let days = (22...30).map { "2026-11-\($0)" } + (1...5).map { "2026-12-0\($0)" }
        let counts = [180, 204, 196, 240, 228, 251, 312, 266, 230, 245, 270, 288, 301, 140]
        asked.steps = [
            AskStep(id: "days", title: "近 14 天活跃", source: .posthog, projectId: id, // l10n-ignore
                    visual: AskVisual(kind: .trend, points: zip(days, counts).map { .init(label: $0, value: Double($1)) }, partialLast: true), done: true),
            AskStep(id: "countries", title: "收入 · 按国家", source: .revenueCat, projectId: id, // l10n-ignore
                    visual: AskVisual(kind: .bars, points: [.init(label: "US", value: 612, previous: 590), .init(label: "JP", value: 248, previous: 170),
                                                            .init(label: "DE", value: 133, previous: 150), .init(label: "GB", value: 96, previous: 92)],
                                      money: true, split: "country"), done: true),
        ]
        asked.answer = AskAnswer(
            answer: "不错的一周：平均每天活跃 247 人[1]，比上周多 12%，周二上了精选那天冲到 312。\n[[chart1]]\n\n收入 $1,284[2] 和上周差不多，新来的人还没开始付费。\n[[chart2]]", // l10n-ignore
            cards: [
                AskCard(label: "日均活跃", value: 247, previous: 221, previousLabel: "上周", source: "posthog", callId: "days"), // l10n-ignore
                AskCard(label: "7 日收入", value: 1_284, format: "money", currency: "USD", previous: 1_301, previousLabel: "上周", source: "revenuecat"), // l10n-ignore
            ],
            charts: ["days", "countries"], followUps: ["第二步掉的人去了哪？", "和上个月比呢？"] // l10n-ignore
        )

        var waiting = AskTurn(question: "可以把网站的访问也一起算上吗？") // l10n-ignore
        waiting.status = .done
        waiting.seconds = 5
        waiting.answer = AskAnswer(answer: "可以。改之前看一眼数字会怎么变：") // l10n-ignore
        var counting = AskChange(id: "gallery-counting", projectId: id, verb: .update, object: .counting, name: "口径", // l10n-ignore
                                 summary: "把网站访客算进用户", lines: [.init("网站访客", before: "单独看", after: "算用户")], confirm: true) // l10n-ignore
        counting.numbers = [.init("累计用户", before: "1,650", after: "2,715"), .init("7 日活跃", before: "780", after: "964"), // l10n-ignore
                            .init("7 日新增", before: "339", after: "511"), .init("今天活跃", before: "140", after: "140")] // l10n-ignore
        waiting.changes = [counting]

        var done = AskTurn(question: "高亮换薄荷绿，换成深色，再建个注册转化图") // l10n-ignore
        done.status = .done
        done.seconds = 6
        done.answer = AskAnswer(answer: "外观改好了；图表还没建。") // l10n-ignore
        var chart = AskChange(id: "gallery-chart", projectId: id, verb: .create, object: .chart, name: "注册转化", summary: "注册转化按渠道", confirm: true) // l10n-ignore
        chart.status = .declined
        var board = AskChange(id: "gallery-board", projectId: id, verb: .delete, object: .dashboard, name: "旧版增长看板", summary: "删掉旧版增长看板", confirm: true) // l10n-ignore
        board.status = .failed
        board.needsSignIn = true
        done.changes = [chart, board]
        done.offers = [
            AppOffer(id: "gallery-linear", kind: .connect, projectId: id, connector: .linear, why: "连上后我就能看到你的 issue 和进度", status: .waiting), // l10n-ignore
            AppOffer(id: "gallery-play", kind: .connect, projectId: id, connector: .googlePlay, why: "评论一起看", status: .shown), // l10n-ignore
            AppOffer(id: "gallery-open", kind: .open, projectId: id, screen: .projectSettings, why: "", status: .shown),
            AppOffer(id: "gallery-pro", kind: .pro, why: "定时提问，早上自己送到", status: .shown), // l10n-ignore
        ]

        var failed = AskTurn(question: "这周收入为什么跌了？") // l10n-ignore
        failed.status = .failed
        failed.failure = .offline
        failed.steps = [
            AskStep(id: "revenue", title: "读收入", source: .revenueCat, projectId: id, // l10n-ignore
                    failure: SourceFailure(connector: .revenueCat, message: "", kind: .unauthorized), done: true),
            AskStep(id: "paywall", title: "读付费墙", detail: "近 14 天展示和点击", source: .posthog, projectId: id, done: true), // l10n-ignore
        ]
        return AskConversation(projectId: id, demo: demo, turns: [asked, waiting, done, failed])
    }

    /// An answer as AskEval recorded it: the steps it took, its text as the model wrote it, and the answer it became.
    private struct Replay: Decodable {
        var catSeed: UInt8?
        var question: String
        var steps: [AskStep]
        /// When each step starts and comes back, in seconds from the first, to play the thinking between lookups
        /// and lookups running side by side; then the words start at `wordsAt`.
        var times: [[Double]]?
        var wordsAt: Double?
        var draft: String
        var answer: AskAnswer
    }

    /// Plays the first answer back the way a question runs, to look over an answer while it is written: a while
    /// thinking, its steps each starting before the one before comes back, a while thinking again, its text a few
    /// characters at a time, then the answer.
    private func replay(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path), let replays = try? JSONDecoder().decode([Replay].self, from: data),
              let first = replays.first else { return }
        for replay in replays.dropFirst().reversed() {
            var turn = AskTurn(question: replay.question)
            turn.status = .done
            turn.steps = replay.steps.map { var step = $0; step.done = true; return step }
            turn.answer = replay.answer
            all.append(AskConversation(demo: model.settings.demoMode, turns: [turn]))
        }
        var turn = AskTurn(question: first.question)
        if let seed = first.catSeed {
            var bytes = turn.id.uuid
            bytes.0 = seed
            turn.id = UUID(uuid: bytes)
        }
        let conversation = AskConversation(demo: model.settings.demoMode, turns: [turn])
        all.append(conversation)
        openId = conversation.id
        let stream = AskStream(demo: conversation.demo)
        runs[turn.id] = stream
        stream.task = Task { @MainActor [weak self] in
            // From when 问问 is on screen, so it can be watched from the start.
            while self?.isVisible == false && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2.5))
            if let times = first.times, times.count == first.steps.count, times.allSatisfy({ $0.count == 2 }) {
                // Each step starts and comes back on its own time.
                let events = times.enumerated().flatMap { i, time in [(time[0], i, false), (time[1], i, true)] }.sorted { $0.0 < $1.0 }
                var clock = 0.0
                for (at, i, back) in events {
                    try? await Task.sleep(for: .seconds(max(0, at - clock)))
                    clock = at
                    guard !Task.isCancelled else { return }
                    self?.update(turn.id) { turn in
                        if back, let index = turn.steps.firstIndex(where: { $0.id == first.steps[i].id }) {
                            turn.steps[index].done = true
                            turn.steps[index].readAt = .now
                        } else if !back {
                            var step = first.steps[i]
                            step.done = false
                            turn.steps.append(step)
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(max(0.5, (first.wordsAt ?? clock + 2) - clock - 2)))
            }
            for step in first.times == nil ? first.steps : [] {
                guard !Task.isCancelled else { return }
                self?.update(turn.id) { turn in
                    // The one before comes back once this has started.
                    if let last = turn.steps.indices.last {
                        turn.steps[last].done = true
                        turn.steps[last].readAt = turn.steps[last].readAt ?? .now
                    }
                    var step = step
                    step.done = false
                    turn.steps.append(step)
                }
                try? await Task.sleep(for: .seconds(1.6))
            }
            guard !Task.isCancelled else { return }
            self?.update(turn.id) { turn in
                for index in turn.steps.indices {
                    turn.steps[index].done = true
                    turn.steps[index].readAt = turn.steps[index].readAt ?? .now
                }
            }
            try? await Task.sleep(for: .seconds(2))
            var at = first.draft.startIndex
            while at < first.draft.endIndex {
                guard !Task.isCancelled else { return }
                let next = first.draft.index(at, offsetBy: Int.random(in: 2...6), limitedBy: first.draft.endIndex) ?? first.draft.endIndex
                let piece = String(first.draft[at..<next])
                stream.append(piece)
                at = next
                try? await Task.sleep(for: .milliseconds(70))
            }
            // The rest of the answer's JSON: its cards and drafts.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.runs.removeValue(forKey: turn.id)?.close()
            self?.update(turn.id) { turn in
                turn.answer = first.answer
                turn.status = .done
            }
        }
    }

    private func lampFixture() {
        var turn = AskTurn(question: "关灯 / 开灯") // l10n-ignore
        turn.status = .running
        let conversation = AskConversation(demo: model.settings.demoMode, turns: [turn])
        all.append(conversation)
        indexTurns(conversation)
        openId = conversation.id
        Task { @MainActor [weak self] in
            while self?.isVisible == false && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            // Read once the window is up: whichever the screen is not.
            let theme = self.model.settings.theme
            let off = !(theme == .dark || (theme == .system && ThemeReveal.systemDark))
            let call = AskToolCall(id: "fixture-lamp", name: AppTools.change, arguments: .object([
                "part": "appearance", "set": .string(off ? #"{"theme":"dark"}"# : #"{"theme":"light"}"#), "change": "Lights"
            ]))
            let title = call.title(in: self.projects(for: nil))
            self.update(turn.id) { $0.steps = [AskStep(id: "fixture-lamp", title: title, kind: .app, own: true)] }
            try? await Task.sleep(for: .seconds(0.4))
            _ = self.arrange(call, turnId: turn.id, conversationId: conversation.id, scope: nil, fromTask: false, projects: self.projects(for: nil))
            self.update(turn.id) { $0.steps[0].done = true }
            try? await Task.sleep(for: .seconds(1.6))
            self.update(turn.id) { turn in
                turn.answer = AskAnswer(answer: off ? "关好啦，眼睛歇一歇。想开灯叫我一声。" : "开好啦，亮堂堂的。") // l10n-ignore
                turn.status = .done
                turn.seconds = 4
            }
            self.save()
        }
    }

    /// Offline UI fixture: one wide image, one tall image and one unavailable image.
    private func imageFixture(demo: Bool) -> AskConversation {
        let urls = ["https://example.invalid/wide", "https://example.invalid/tall", "https://example.invalid/missing"]
        let images = urls.map { AskImage(source: .github, connectionId: nil, url: URL(string: $0)!).id }
        var turn = AskTurn(question: "圣诞装扮长什么样？") // l10n-ignore
        turn.status = .done
        turn.answer = AskAnswer(answer: "评论里有三张图，第一张是分享卡，第二张是总览。", images: images) // l10n-ignore
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let sizes = [CGSize(width: 640, height: 360), CGSize(width: 360, height: 640)]
        for (id, size) in zip(images, sizes) {
            let data = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                UIColor.systemYellow.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                let mark = UIImage(systemName: "chart.bar.fill")?.withTintColor(.black, renderingMode: .alwaysOriginal)
                mark?.draw(in: CGRect(x: size.width / 2 - 88, y: size.height / 2 - 80, width: 176, height: 160))
            }
            keepImage(data, at: imageFile(id, of: turn.id))
        }
        return AskConversation(demo: demo, turns: [turn])
    }
    #endif

    func photoURL(_ turnId: UUID, _ index: Int) -> URL {
        imagesDirectory(turnId).appending(path: "attachment-\(index).jpg")
    }

    private func imagesDirectory(_ turnId: UUID) -> URL {
        directory.appending(path: "images").appending(path: turnId.uuidString)
    }

    private func imageFile(_ id: String, of turnId: UUID) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return imagesDirectory(turnId).appending(path: name)
    }

    private func keepImage(_ data: Data, at file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// A stream can show an image before its final answer lands. Require the completed read that
    /// supplied that image, its current project grant and the same question on both sides of the fetch.
    private func imageOwner(_ image: AskImage, id: String, turnId: UUID) -> UUID? {
        guard consented, !model.settings.demoMode, image.source == .github || image.source == .linear,
              let connection = image.connectionId, let (c, t) = locate(turnId), !all[c].demo else { return nil }
        let turn = all[c].turns[t]
        guard turn.askedAt > revokedAt,
              turn.isRunning || turn.answer?.images.prefix(AskFigure.Kind.image.limit).contains(id) == true,
              let step = turn.steps.first(where: {
                  $0.done && $0.failure == nil && $0.source == image.source && $0.items?.kind == .image
                      && $0.items?.ids.contains(id) == true
              }),
              let projectId = step.projectId, all[c].projectId == nil || all[c].projectId == projectId,
              let project = project(projectId), !model.isLocked(project),
              project.links(image.source).contains(where: { $0.connectionId == connection }),
              model.workspace.connections.contains(where: { $0.id == connection && $0.connector == image.source }),
              canReadTurn(turnId, in: all[c].id) else { return nil }
        return turn.questionId
    }

    /// Reading an existing local picture needs no connection. Only a miss can start a new request.
    func image(_ id: String, of turnId: UUID) async -> Data? {
        await image(id, of: turnId, fetch: model.askImage)
    }

    func image(_ id: String, of turnId: UUID, fetch: @escaping @MainActor (AskImage) async throws -> Data) async -> Data? {
        let file = imageFile(id, of: turnId)
        if let running = imageLoads[file] { return await running.value }
        let demo = model.settings.demoMode
        let load = Task { () -> Data? in
            let kept = await Task.detached { try? Data(contentsOf: file) }.value
            guard !Task.isCancelled else { return nil }
            if let kept { return kept }
            guard !demo, let image = AskImage(id: id),
                  let question = imageOwner(image, id: id, turnId: turnId),
                  let data = try? await fetch(image), !Task.isCancelled,
                  imageOwner(image, id: id, turnId: turnId) == question else { return nil }
            keepImage(data, at: file)
            return data
        }
        imageLoads[file] = load
        let data = await load.value
        imageLoads[file] = nil
        return data
    }
}

/// Only the sheet the person opened may complete an offer. A background sign-in or a
/// project added elsewhere never approves another question's use of the new connection.
@MainActor
final class AskOfferSession: Identifiable {
    struct Key: Hashable {
        let question: UUID
        let call: String
    }
    let key: Key
    let turnId: UUID
    private(set) var offer: AppOffer
    private var opened = false
    private let inputs: AskInputs?
    private var existing = Set<UUID>()

    init(_ offer: AppOffer, turn: AskTurn, inputs: AskInputs? = nil) {
        key = Key(question: turn.questionId, call: offer.id)
        turnId = turn.id
        self.offer = offer
        self.inputs = inputs
    }

    @discardableResult
    func open(existing: Set<UUID> = []) -> Bool {
        guard !opened, offer.status != .done else { return false }
        opened = true
        self.existing = existing
        return true
    }

    func close() {
        opened = false
        if offer.status == .waiting { offer.status = .closed }
    }

    func saved(_ project: UUID, _ connector: ConnectorID?) {
        guard opened, offer.status != .done else { return }
        if offer.kind == .newProject, connector == nil {
            offer.projectId = project
        } else {
            guard offer.kind == .connect, offer.projectId == project, connector != nil, offer.connector == connector else { return }
        }
        offer.status = .done
    }

    func signedIn() {
        if opened, offer.kind == .signIn { offer.status = .done }
    }

    func upgraded() {
        if opened, offer.kind == .pro { offer.status = .done }
    }

    /// The same admission check applies to a waiting question and to a follow-up
    /// from a previously shown button. No other changes may ride along.
    func accept(in store: AskStore) -> Bool {
        guard let inputs, offer.status == .done else { return false }
        switch offer.kind {
        case .connect:
            guard let id = offer.projectId, let connector = offer.connector,
                  inputs.acceptApprovedConnection(in: store, project: id, connector: connector) else { return false }
        case .newProject, .pro:
            guard inputs.acceptApprovedExpansion(in: store, newProject: offer.projectId, existing: existing) else { return false }
        case .signIn: break
        case .open: return false
        }
        return (try? inputs.validate(in: store)) != nil
    }

    func wait() async -> AppOffer {
        let start = ContinuousClock.now
        while offer.status == .waiting {
            let limit = opened ? AskStore.approvalWait : AskStore.offerUnopenedWait
            guard !Task.isCancelled, ContinuousClock.now < start + limit else {
                offer.status = .expired
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return offer
    }
}
