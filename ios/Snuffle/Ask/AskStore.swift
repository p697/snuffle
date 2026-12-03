import SnuffleKit
import StoreKit
import SwiftUI
import UIKit

/// One thing an answer looked at: a source read on the phone, or a web search.
nonisolated struct AskStep: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var detail: String?
    var source: Platform?
    var projectId: UUID?
    /// What was run, for a card's 口径: the HogQL or the API request.
    var query: String?
    var failure: SourceFailure?
    var searching = false
    var done = false
}

nonisolated struct AskTurn: Codable, Hashable, Identifiable {
    enum Status: String, Codable { case running, done, failed, stopped }

    /// The server's state and the tool outputs of the step a question is on, so it can continue after an
    /// interruption without asking the model again.
    struct Pending: Codable, Hashable {
        var state: String
        var outputs: [AskClient.Output]
    }

    var id = UUID()
    var question: String
    var askedAt = Date.now
    /// The id the server knows the question by; a new one when it is asked again from the start.
    var questionId = UUID()
    var status = Status.running
    var steps: [AskStep] = []
    /// The answer text as it streams in, markers and all.
    var draft = ""
    var answer: AskAnswer?
    var failure: AskFailure?
    var seconds: Double?
    var pending: Pending?
    /// Kept while the question runs, so a continued question can still check its cards; dropped when it ends.
    var context: String?
    var outputs: [String: String] = [:]

    var isRunning: Bool { status == .running }
    var searches: Int { steps.count(where: \.searching) }

    func step(for card: AskCard) -> AskStep? {
        card.callId.flatMap { id in steps.first { $0.id == id } }
    }
}

nonisolated struct AskConversation: Codable, Hashable, Identifiable {
    var id = UUID()
    /// The project it is about; nil for every project.
    var projectId: UUID?
    var demo: Bool
    var turns: [AskTurn] = []
    var unread = false
    var updatedAt = Date.now

    var title: String { turns.first?.question ?? "" }
    var isRunning: Bool { turns.contains(where: \.isRunning) }
}

/// 问问: the conversations on this phone, the questions left, and the loop that answers a question: the server streams
/// the model's work, the phone runs the tools it asks for, until an answer comes back.
@MainActor
@Observable
final class AskStore {
    private static let consentKey = "askConsent"
    private static let accountKey = "askAccount"
    /// Conversations kept on the phone; the oldest go first.
    static let keep = 60
    static let maxQuestion = 800
    /// What the server gives (`server/PROTOCOL.md`), for the paywall before an account was read.
    static let monthlyQuestions = 50
    static let trialQuestions = 5
    static let packQuestions = 100
    static let lifetimeQuestions = 100

    let model: AppModel
    private(set) var all: [AskConversation]
    private(set) var account: AskAccount?
    private(set) var accountFailure: AskFailure?
    /// Whether this build may take free test packs (`ProStore.isTestBuild`); read once the server offers them.
    private(set) var testBuild = false
    /// A free test pack stands in for buying one: the server offers them and this build is not from the App Store.
    var offersTestPacks: Bool { testBuild && account?.testPacks != nil }
    var consented: Bool {
        didSet { UserDefaults.standard.set(consented, forKey: Self.consentKey) }
    }
    /// The conversation on screen, or nil for 问问's home.
    var openId: UUID?
    /// The project a new question on 问问's home is about; nil for every project.
    var scope: UUID?
    /// Bumped to bring 问问 to the front.
    private(set) var showToken = 0
    /// A question asked before the person agreed to send questions out: asked once they do.
    private(set) var waiting: Waiting?
    /// Whether 问问 is the tab in front and the app is active, so an answer that lands is seen.
    var isVisible = false {
        didSet { if isVisible, let openId { markRead(openId) } }
    }

    struct Waiting: Equatable {
        var question: String
        var projectId: UUID?
        var entry: Analytics.AskEntry
    }

    @ObservationIgnored private let client = AskClient()
    @ObservationIgnored private let store = FileStore<[AskConversation]>(directory: URL.applicationSupportDirectory.appending(path: "Ask"), name: "conversations.json")
    @ObservationIgnored private var runs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    @ObservationIgnored private var accountRead: Date?

    init(model: AppModel) {
        self.model = model
        consented = UserDefaults.standard.bool(forKey: Self.consentKey)
        account = UserDefaults.standard.data(forKey: Self.accountKey).flatMap { try? AskClient.decoder.decode(AskAccount.self, from: $0) }
        var loaded = store.load() ?? []
        // A question that was running when the app was closed did not finish.
        for c in loaded.indices {
            for t in loaded[c].turns.indices where loaded[c].turns[t].isRunning {
                loaded[c].turns[t].status = .failed
                loaded[c].turns[t].failure = .interrupted
            }
        }
        all = loaded
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-resetState") {
            all = []
            consented = false
            account = nil
            store.remove()
        }
        if arguments.contains("-askConsented") { consented = true }
        #endif
        model.pro.onPackBought = { [weak self] in
            Task { await self?.refreshAccount(force: true) }
        }
    }

    // MARK: Reading

    /// This mode's conversations (demo mode keeps its own), newest first.
    var conversations: [AskConversation] {
        all.filter { $0.demo == model.settings.demoMode }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func conversation(_ id: UUID) -> AskConversation? { all.first { $0.id == id } }

    var hasUnread: Bool { conversations.contains(where: \.unread) }

    /// Projects a question may read: the one it is about, or every project not locked behind Pro.
    func projects(for projectId: UUID?) -> [Project] {
        let open = model.projects.filter { !model.isLocked($0) }
        guard let projectId else { return open }
        return open.filter { $0.id == projectId }
    }

    func project(_ id: UUID?) -> Project? { id.flatMap { id in model.projects.first { $0.id == id } } }

    /// Nothing left to ask with, as of the last account read.
    var isOut: Bool { account?.state == .out }

    // MARK: Asking

    /// Asks `question` about one project or all of them, in `conversationId` or a new conversation, and brings 问问
    /// to the front on it.
    func ask(_ question: String, about projectId: UUID?, in conversationId: UUID? = nil, from entry: Analytics.AskEntry) {
        let text = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxQuestion))
        guard !text.isEmpty else { return }
        guard consented else {
            waiting = Waiting(question: text, projectId: projectId, entry: entry)
            openId = nil
            showToken += 1
            return
        }
        let turn = AskTurn(question: text)
        let id: UUID
        if let conversationId, let index = all.firstIndex(where: { $0.id == conversationId }) {
            all[index].turns.append(turn)
            all[index].updatedAt = .now
            id = conversationId
        } else {
            let conversation = AskConversation(projectId: projectId, demo: model.settings.demoMode, turns: [turn])
            all.append(conversation)
            id = conversation.id
            trim()
        }
        openId = id
        showToken += 1
        save()
        Analytics.askStarted(entry, scoped: projectId != nil)
        run(turn.id, in: id)
    }

    /// The person agreed to send questions out; a question that waited for it goes now.
    func consent() {
        consented = true
        Analytics.askConsented()
        Task { await refreshAccount(force: true) }
        if let waiting {
            self.waiting = nil
            ask(waiting.question, about: waiting.projectId, from: waiting.entry)
        }
    }

    func dropWaiting() { waiting = nil }

    /// 问问's home, about `scope`, in front.
    func openHome(scope: UUID?) {
        self.scope = scope
        openId = nil
        showToken += 1
    }

    func stop(_ turnId: UUID) {
        guard let (c, t) = locate(turnId), all[c].turns[t].isRunning else { return }
        runs[turnId]?.cancel()
        runs[turnId] = nil
        release(all[c].turns[t].questionId)
        update(turnId) { turn in
            turn.status = .stopped
            turn.pending = nil
            turn.context = nil
            turn.outputs = [:]
        }
        // Left saved as running, it would come back after a relaunch as cut off, and be asked again.
        save()
        Analytics.askResolved(.stopped, steps: all[c].turns[t].steps.count, searches: all[c].turns[t].searches)
    }

    /// Tells the server a question stopped or was given up, so its unit is back at once and the dots show it.
    private func release(_ questionId: UUID) {
        let entitlement = model.pro.entitlement
        Task {
            guard let account = try? await client.stop(questionId: questionId.uuidString.lowercased(), entitlement: entitlement) else { return }
            remember(account)
        }
    }

    /// Asks a question that stopped or failed again: where its tools had run, from that step on; otherwise from the
    /// start under a new id (the server took the old one).
    func retry(_ turnId: UUID) {
        guard let (c, _) = locate(turnId) else { return }
        var abandoned: UUID?
        update(turnId) { turn in
            if turn.pending == nil || turn.failure?.code == "state" || turn.failure?.code == "duplicate" {
                // A stopped question was released already; any other may still hold a unit on the server.
                if turn.status != .stopped { abandoned = turn.questionId }
                turn.pending = nil
                turn.questionId = UUID()
                turn.steps = []
                turn.outputs = [:]
            }
            turn.status = .running
            turn.failure = nil
            turn.draft = ""
            turn.answer = nil
            turn.askedAt = .now
        }
        all[c].updatedAt = .now
        if let abandoned { release(abandoned) }
        run(turnId, in: all[c].id)
    }

    /// Questions cut off while the app was in the background go on when it comes back.
    func resumeInterrupted() {
        for conversation in all where conversation.demo == model.settings.demoMode {
            for turn in conversation.turns where turn.status == .failed && turn.failure == .interrupted && turn.askedAt.timeIntervalSinceNow > -600 {
                retry(turn.id)
            }
        }
    }

    func delete(_ conversationId: UUID) {
        guard let conversation = conversation(conversationId) else { return }
        // Running, or cut off in the background and waiting to go on: either still holds a question on the server.
        for turn in conversation.turns where turn.isRunning || turn.failure == .interrupted {
            runs[turn.id]?.cancel()
            release(turn.questionId)
        }
        all.removeAll { $0.id == conversationId }
        if openId == conversationId { openId = nil }
        save()
    }

    func open(_ conversationId: UUID?) {
        openId = conversationId
        if let conversationId { markRead(conversationId) }
    }

    private func markRead(_ conversationId: UUID) {
        guard let index = all.firstIndex(where: { $0.id == conversationId }), all[index].unread else { return }
        all[index].unread = false
        save()
    }

    // MARK: The loop

    private func run(_ turnId: UUID, in conversationId: UUID) {
        runs[turnId]?.cancel()
        runs[turnId] = Task { await drive(turnId, conversationId) }
    }

    private func drive(_ turnId: UUID, _ conversationId: UUID) async {
        guard let conversation = conversation(conversationId), let turn = conversation.turns.first(where: { $0.id == turnId }) else { return }
        let projects = projects(for: conversation.projectId)
        let context = turn.context ?? AskContext.make(projects: projects, cache: model.cache, now: .now) { $0.title(in: $1) }
        let started = Date.now
        update(turnId) { $0.context = context }
        beginBackground(turnId)
        defer { endBackground(turnId) }

        let questionId = turn.questionId.uuidString.lowercased()
        var outputs = turn.outputs
        var next: any Encodable = if let pending = turn.pending {
            AskClient.Continue(questionId: questionId, entitlement: model.pro.entitlement, state: pending.state, outputs: pending.outputs)
        } else {
            AskClient.Start(
                questionId: questionId,
                entitlement: model.pro.entitlement,
                question: turn.question,
                history: history(before: turnId, in: conversation),
                context: context,
                locale: Bundle.main.preferredLocalizations.first ?? "en",
                timeZone: TimeZone.current.identifier
            )
        }
        var searches = 0
        do {
            while true {
                var calls: [AskToolCall] = []
                var state: String?
                var answered = false
                // The server repeats the last progress to keep a quiet stream open: one search is one step.
                var searching: String??
                update(turnId) { $0.draft = "" }
                for try await event in client.ask(next) {
                    switch event {
                    case .progress(let kind, let query):
                        guard kind == "searching", searching != .some(query) else { continue }
                        searching = .some(query)
                        searches += 1
                        let id = "search-\(searches)"
                        update(turnId) { turn in
                            for index in turn.steps.indices where turn.steps[index].searching { turn.steps[index].done = true }
                            turn.steps.append(AskStep(id: id, title: String(localized: "上网搜"), detail: query, searching: true))
                        }
                    case .delta(let text):
                        update(turnId) { $0.draft += text }
                    case .tools(let list, let nextState):
                        calls = list
                        state = nextState
                    case .answer(let answer):
                        answered = true
                        update(turnId) { turn in
                            turn.answer = answer.verified(outputs: outputs, context: context)
                            for index in turn.steps.indices { turn.steps[index].done = true }
                        }
                    case .done(let account):
                        answered = true
                        if let account { remember(account) }
                    case .failed(let failure):
                        throw failure
                    }
                }
                try Task.checkCancellation()
                if let state, !calls.isEmpty {
                    let results = await runTools(calls, turnId: turnId, projects: projects)
                    try Task.checkCancellation()
                    for result in results { outputs[result.callId] = result.output }
                    let sent = results.map { AskClient.Output(callId: $0.callId, output: $0.output) }
                    update(turnId) { turn in
                        turn.outputs = outputs
                        turn.pending = AskTurn.Pending(state: state, outputs: sent)
                    }
                    // Kept on disk, a question the app was closed in goes on from here, under the unit it holds.
                    save()
                    next = AskClient.Continue(questionId: questionId, entitlement: model.pro.entitlement, state: state, outputs: sent)
                    continue
                }
                guard answered else { throw AskFailure.model }
                break
            }
            let seconds = Date.now.timeIntervalSince(started)
            finish(turnId, in: conversationId) { turn in
                turn.status = .done
                turn.seconds = seconds
            }
            if let turn = locate(turnId).map({ all[$0.0].turns[$0.1] }) {
                Analytics.askResolved(.answered, steps: turn.steps.count, searches: turn.searches, cards: turn.answer?.cards.count ?? 0, seconds: seconds)
            }
        } catch is CancellationError {
            // Stopped by the person or cut off in the background: whoever cancelled has set the turn already.
        } catch {
            let failure = (error as? AskFailure) ?? (error is URLError ? .offline : .model)
            guard !Task.isCancelled else { return }
            finish(turnId, in: conversationId) { turn in
                turn.status = .failed
                turn.failure = failure
            }
            if ["quota", "trial_over"].contains(failure.code) { await refreshAccount(force: true) }
            if failure != .interrupted {
                Analytics.askResolved(.failed(failure.code), steps: locate(turnId).map { all[$0.0].turns[$0.1].steps.count } ?? 0, searches: searches)
            }
        }
    }

    /// The tool calls of one step, at the same time, each shown as a step that ticks off when it returns.
    private func runTools(_ calls: [AskToolCall], turnId: UUID, projects: [Project]) async -> [AskToolResult] {
        update(turnId) { turn in
            for index in turn.steps.indices { turn.steps[index].done = true }
            for call in calls where !turn.steps.contains(where: { $0.id == call.id }) {
                turn.steps.append(AskStep(id: call.id, title: call.title(in: projects), source: call.source(in: projects)))
            }
        }
        let provider = model.provider
        let cache = model.cache
        return await withTaskGroup(of: AskToolResult.self) { group in
            for call in calls {
                group.addTask { await provider.ask(call, projects: projects, cache: cache) }
            }
            var results: [AskToolResult] = []
            for await result in group {
                var result = result
                if result.output.count > AskToolResult.maxOutput {
                    result.output = String(result.output.prefix(AskToolResult.maxOutput))
                }
                results.append(result)
                update(turnId) { turn in
                    guard let index = turn.steps.firstIndex(where: { $0.id == result.callId }) else { return }
                    turn.steps[index].title = result.title
                    turn.steps[index].detail = result.detail
                    turn.steps[index].source = result.source
                    turn.steps[index].projectId = result.projectId
                    turn.steps[index].query = result.query
                    turn.steps[index].failure = result.failure
                    turn.steps[index].done = true
                }
            }
            // In the order the model asked, so a continued question sends the same outputs.
            return calls.compactMap { call in results.first { $0.callId == call.id } }
        }
    }

    /// The last four answered turns before `turnId`, for a follow-up.
    private func history(before turnId: UUID, in conversation: AskConversation) -> [AskClient.Turn] {
        let earlier = conversation.turns.prefix { $0.id != turnId }
        return earlier.compactMap { turn in
            guard turn.status == .done, let answer = turn.answer else { return nil }
            return AskClient.Turn(question: turn.question, answer: String(AskText.plain(answer.answer).prefix(2_000)))
        }
        .suffix(4)
    }

    private func finish(_ turnId: UUID, in conversationId: UUID, _ change: (inout AskTurn) -> Void) {
        runs[turnId] = nil
        update(turnId) { turn in
            change(&turn)
            turn.draft = turn.status == .done ? "" : turn.draft
            turn.context = nil
            turn.outputs = [:]
            if turn.status == .done { turn.pending = nil }
        }
        if let index = all.firstIndex(where: { $0.id == conversationId }) {
            all[index].updatedAt = .now
            if !(isVisible && openId == conversationId) { all[index].unread = true }
        }
        save()
    }

    // MARK: Background

    /// A question goes on for a while after the app leaves the screen. When iOS ends that time it is cut off and
    /// goes on when the app is back (`resumeInterrupted`).
    private func beginBackground(_ turnId: UUID) {
        backgroundTasks[turnId] = UIApplication.shared.beginBackgroundTask(withName: "ask") { [weak self] in
            MainActor.assumeIsolated { self?.interrupt(turnId) }
        }
    }

    private func endBackground(_ turnId: UUID) {
        guard let task = backgroundTasks.removeValue(forKey: turnId) else { return }
        UIApplication.shared.endBackgroundTask(task)
    }

    private func interrupt(_ turnId: UUID) {
        runs[turnId]?.cancel()
        runs[turnId] = nil
        update(turnId) { turn in
            guard turn.isRunning else { return }
            turn.status = .failed
            turn.failure = .interrupted
        }
        save()
        endBackground(turnId)
    }

    // MARK: Account

    /// Reads what is left to ask with, redeeming any pack bought and not yet credited. At most every 30 seconds
    /// unless `force`.
    func refreshAccount(force: Bool = false) async {
        if !force, let accountRead, Date.now.timeIntervalSince(accountRead) < 30 { return }
        accountRead = .now
        var packs: [(transaction: StoreKit.Transaction, jws: String)] = []
        for await result in StoreKit.Transaction.unfinished {
            guard case .verified(let transaction) = result, transaction.productID == ProStore.askPack else { continue }
            packs.append((transaction, result.jwsRepresentation))
        }
        do {
            let account = try await client.account(entitlement: model.pro.entitlement, packs: packs.map(\.jws))
            accountFailure = nil
            remember(account)
            if account.testPacks != nil, !testBuild { testBuild = await ProStore.isTestBuild() }
            let redeemed = Set(account.redeemed ?? [])
            for pack in packs where redeemed.contains(String(pack.transaction.id)) {
                await pack.transaction.finish()
            }
        } catch {
            accountFailure = (error as? AskFailure) ?? .offline
        }
    }

    /// Buys a pack of questions; it is credited on the next account read.
    func buyPack() async -> Analytics.PurchaseOutcome {
        let outcome = (try? await model.pro.purchasePack(for: client.installId)) ?? .failed
        Analytics.purchaseResolved(productId: ProStore.askPack, reason: .ask, trial: false, outcome: outcome)
        if outcome == .purchased { await refreshAccount(force: true) }
        return outcome
    }

    /// Takes a free test pack in place of buying one. On failure (this month's are gone, or offline) the account is
    /// read again so the sheet shows what is left.
    func takeTestPack() async -> Bool {
        do {
            remember(try await client.testPack(entitlement: model.pro.entitlement))
            accountRead = .now
            return true
        } catch {
            await refreshAccount(force: true)
            return false
        }
    }

    private func remember(_ account: AskAccount) {
        self.account = account
        UserDefaults.standard.set(try? AskClient.encoder.encode(account), forKey: Self.accountKey)
    }

    // MARK: Storage

    private func locate(_ turnId: UUID) -> (Int, Int)? {
        for c in all.indices {
            if let t = all[c].turns.firstIndex(where: { $0.id == turnId }) { return (c, t) }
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
        all.removeAll { !keep.contains($0.id) && !$0.isRunning }
    }

    private func save() {
        store.save(all)
    }
}
