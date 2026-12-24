import CryptoKit
import Foundation

/// An earlier question and answer of the conversation, for a follow-up.
public struct AskHistoryTurn: Codable, Hashable, Sendable {
    public var question: String
    public var answer: String
    /// The turn it was: where its photos are, and what a kept conversation is checked against (`AskThread.continuing`).
    public var turnId: UUID?
    public var photoCount: Int?

    public init(question: String, answer: String, turnId: UUID? = nil, photoCount: Int? = nil) {
        self.question = question
        self.answer = answer
        self.turnId = turnId
        self.photoCount = photoCount
    }
}

/// A web page a `web_search` result returned.
public struct AskWebPage: Codable, Hashable, Sendable {
    public var title: String
    public var url: String
    public var text: String

    public init(title: String, url: String, text: String) {
        self.title = title
        self.url = url
        self.text = text
    }
}

/// One question as the model sees it: the conversation in its API's own format, and what the phone needs to check
/// the answer (the tool outputs, the context, the pages searched). Kept on disk while it runs, so a question the app
/// was closed in goes on from its last finished step; and after, for the person to send with feedback.
public struct AskThread: Codable, Sendable {
    public struct Step: Codable, Hashable, Sendable {
        public var callId: String
        public var name: String
        public var arguments: JSONValue
        public var output: String
        /// What the app can draw of the result, so the answer may point at it.
        public var visual: AskVisual?
        /// The items the result lists (reviews by `Review.id`), so the answer may show them.
        public var listed: AskItems?
        /// Local provenance. Neither the model nor text inside a result decides what the phone read.
        public var source: ConnectorID?
        public var sources: [ConnectorID]?
        public var projectId: UUID?
    }

    public var api: AskAPI
    /// `official`, or `<provider>:<model>` for an own key.
    public var model: String
    public var question: String
    public var context: String
    /// The person's notes (`MemoryBook.context`), sent after the context.
    public var memory: String?
    /// Local proof that earlier turns and their tools are still readable. Never sent to a model or the relay.
    public var access: AskAccess?
    /// Separate from source permissions. A change of counting invalidates old reads without making
    /// the old answer inaccessible to its author.
    public var counting: Data?
    /// Local recipient proof. A compatible API does not give another service permission
    /// to read this question, prior photos or tool results.
    public var destination: Data?
    /// The phone's start time of this attempt. A retry of the same turn must not reuse a file from before it.
    public var attemptedAt: Date?

    /// A finished reply is kept for history and feedback. Sending it again could repeat a memory operation.
    public var hasAnswer: Bool { AskDialect.answers(api, items.last) }
    /// What they attached to the question (`AskAttachment.context`), sent just before it.
    public var attached: String?
    /// The reviews they attached, by the name an answer may show them with ("a1"; `AskAttachment.reviewRefs`).
    public var attachedReviews: [String: String]?
    public var history: [AskHistoryTurn]
    public var locale: String?
    public var timeZone: String?
    /// The tools the model is given, by name (`AskTools.offered`); nil for every tool.
    public var tools: [String]?
    public var items: [JSONValue]
    /// Model calls made so far.
    public var calls = 0
    public var steps: [Step] = []
    /// Pages web searches returned, by URL without tracking parameters: the only links an answer may give.
    public var pages: [String: String] = [:]
    /// Where each turn's question opens in `items`, earlier turns first; nil in threads from before follow-ups kept
    /// what earlier questions read, where every turn was a question and its answer.
    public var openings: [Int]?
    /// The tool outputs of the earlier turns whose reads the conversation still holds, by call id: an answer may cite
    /// them, as they are there for the model to read.
    public var earlier: [String: String]?
    /// Only the earlier reads still in the model's conversation. No copies of outputs or charts.
    public var origins: [String: Origin]?
    /// How many results the conversation named before this question's, so its own go on from there ("r4" after
    /// "r3") and never name an earlier one.
    public var namedBefore: Int?
    /// What the thinking in `items` was written against besides the conversation itself (`binding`); nil when it is
    /// not known or changed within the question (a service connected), so a follow-up goes on without it.
    public var bound: String?
    /// What the thinking kept from earlier turns was written against, until this question's first call checks it.
    public var boundBefore: String?
    /// The answer was asked for again once, as the first showed nothing (`AskEngine.unshown`).
    public var retold: Bool?

    /// `history` is the conversation's answered turns before this one, oldest first (at most `maxHistory` are
    /// read), and `previous` the thread of the last of them: a follow-up goes on from the conversation it sent, so
    /// the provider reads all of it from its cache (`continuing`).
    public init(
        api: AskAPI, model: String, question: String, context: String, memory: String? = nil, attached: String? = nil,
        attachedReviews: [String: String]? = nil, history: [AskHistoryTurn], previous: AskThread? = nil, tools: [ToolSpec],
        locale: String?, timeZone: String?, access: AskAccess? = nil, counting: Data? = nil, destination: Data? = nil
    ) {
        self.api = api
        self.model = model
        self.question = question
        self.context = context
        self.memory = memory
        let access = access ?? AskAccess.inferred(from: context)
        self.access = access
        self.counting = counting
        self.destination = destination
        self.attached = attached
        self.attachedReviews = attachedReviews?.isEmpty == false ? attachedReviews : nil
        self.tools = tools.map(\.name)
        self.locale = locale
        self.timeZone = timeZone
        // A different scope invalidates even plain answers and photos. A change to memory drops every cached
        // opening (including older injected notes), result and thinking block, but keeps the visible exchange.
        let compatible = previous.map { $0.access == access && $0.destination == destination } ?? true
        let history = compatible ? history : []
        let kept = previous.flatMap {
            compatible && $0.memory == memory && $0.counting == counting
                ? Self.continuing($0, history: history, api: api, model: model) : nil
        }
        self.history = kept?.history ?? Array(history.suffix(Self.keptHistory))
        // What the kept conversation already says is not said again; after a cut it may no longer be there.
        let opening = AskDialect.asking(api, AskPrompt.opening(
            context: context, memory: memory, attached: attached, question: question, locale: locale, timeZone: timeZone,
            since: kept?.cut == false ? previous : nil
        ))
        if let kept {
            items = kept.items + AskDialect.following(api, kept.items, opening: opening)
            openings = kept.openings + [items.count - 1]
            earlier = kept.earlier.isEmpty ? nil : kept.earlier
            if let previous, !kept.earlier.isEmpty { origins = previous.retainedOrigins(in: kept) }
            namedBefore = kept.named == 0 ? nil : kept.named
            boundBefore = kept.bound
        } else {
            items = AskDialect.start(api, history: self.history, opening: opening)
            openings = (0...self.history.count).map { $0 * 2 }
        }
    }

    /// A follow-up keeps at most this many earlier turns, and at most `historyCharacters` of them.
    public static let maxHistory = 12
    static let historyCharacters = 100_000
    /// The newest turns a conversation keeps when it passes either bound (and at most half `historyCharacters`), or
    /// begins without the previous question's: the older ones go together rather than one a question, so the
    /// conversation stays the start of the requests after it, which the provider reads from its cache.
    static let keptHistory = 6

    /// What a follow-up goes on from: the conversation `previous` sent, kept as it was so the provider reads it from
    /// its cache, with the turns `history` names (the conversation's answered turns, ending with `previous`'s own).
    struct Kept {
        var items: [JSONValue]
        var history: [AskHistoryTurn]
        var openings: [Int]
        var earlier: [String: String]
        var named: Int
        /// Older turns went (past `maxHistory` or `historyCharacters`).
        var cut: Bool
        /// What the thinking it keeps was written against; nil when it keeps none.
        var bound: String?
    }

    /// `previous`'s whole conversation, the reads and the answer of each of its turns included, so a follow-up sees
    /// what was read rather than answers it cannot trace and reads again. What the model thought goes on only while
    /// the conversation is sent exactly as it was, with the same instructions, tools, model and photos: it is bound
    /// to that (Anthropic rejects it otherwise), and goes all at once on a cut or a change (`binding`). A thread holding
    /// no answer of its own (a brief written by rules), and any thread on an OpenAI-compatible endpoint, whose
    /// providers vary in what they take back, go on from their question with the answer as plain text. Past
    /// `maxHistory` turns or `historyCharacters` the oldest turns go together (`cut`); a last turn longer than that
    /// on its own begins the conversation afresh. Nil when it cannot go on from there: another API, a turn answered
    /// in between, or a thread from before turns were named.
    static func continuing(_ previous: AskThread, history: [AskHistoryTurn], api: AskAPI, model: String) -> Kept? {
        let openings = previous.openings ?? (0...previous.history.count).map { $0 * 2 }
        guard previous.api == api, let answered = history.last, let opening = openings.last, openings.count == previous.history.count + 1,
              previous.items.indices.contains(opening), previous.items[opening]["role"]?.text == "user" else { return nil }
        let whole = api != .chat && AskDialect.answers(api, previous.items.last) && previous.items.count > opening + 1
        var items = whole ? previous.items : Array(previous.items[...opening]) + [AskDialect.answered(answered.answer)]
        var starts = openings
        var turns = previous.history + [answered]
        var earlier = (previous.earlier ?? [:]).merging(whole ? previous.outputs : [:]) { _, new in new }
        var cut = false
        let sizes = items.map(\.wireData.count)
        func size(from turn: Int) -> Int { sizes[starts[turn]...].reduce(0, +) }
        if turns.count > maxHistory || size(from: 0) > historyCharacters {
            // Down to half the characters, so the next few questions go on from here before another cut.
            var drop = max(turns.count - keptHistory, 0)
            while drop < turns.count - 1, size(from: drop) > historyCharacters / 2 { drop += 1 }
            guard size(from: drop) <= historyCharacters else { return nil }
            let first = starts[drop]
            items = Array(items[first...])
            items[0] = AskDialect.beginning(items[0])
            starts = starts[drop...].map { $0 - first }
            turns.removeFirst(drop)
            let calls = AskDialect.callIds(in: items)
            earlier = earlier.filter { calls.contains($0.key) }
            cut = true
        }
        let bound = whole && !cut && previous.model == model ? previous.bound : nil
        if bound == nil { (items, starts) = Self.withoutThinking(api, items, openings: starts) }
        let ids = turns.map(\.turnId)
        guard !ids.contains(nil), ids == history.suffix(turns.count).map(\.turnId), history.count >= turns.count else { return nil }
        let named = (previous.namedBefore ?? 0) + (whole ? previous.steps.count : 0)
        return Kept(items: items, history: turns, openings: starts, earlier: earlier, named: named, cut: cut, bound: bound)
    }

    /// What thinking is bound to besides the conversation: the instructions and tools as sent, the model, and how
    /// many photos each of the first `turns` turns sends.
    func binding(photos: [Int: [Data]], turns: Int, shell: Data? = nil) -> String {
        var data = shell ?? AskDialect.request(api, items: [], tools: offered, final: false).wireData
        data.append(Data((model + (0..<turns).map { " \(photos[$0]?.count ?? 0)" }.joined()).utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Drops the thinking kept from earlier turns when this question sends them differently from how it was written.
    mutating func checkBinding(photos: [Int: [Data]]) {
        guard boundBefore != nil || calls == 0 else { return }
        let shell = AskDialect.request(api, items: [], tools: offered, final: false).wireData
        if let before = boundBefore, before != binding(photos: photos, turns: history.count, shell: shell) {
            let starts = openings ?? (0...history.count).map { $0 * 2 }
            let stripped = Self.withoutThinking(api, items, openings: starts)
            items = stripped.0
            openings = stripped.1
        }
        boundBefore = nil
        if calls == 0 { bound = binding(photos: photos, turns: history.count + 1, shell: shell) }
    }

    /// `items` without any thinking, and where each turn opens in what is left.
    private static func withoutThinking(_ api: AskAPI, _ items: [JSONValue], openings: [Int]) -> ([JSONValue], [Int]) {
        var kept: [JSONValue] = []
        var starts: [Int] = []
        for (index, item) in items.enumerated() {
            // An opening is a user message, which holds no thinking.
            if openings.contains(index) { starts.append(kept.count) }
            if let item = AskDialect.withoutThinking(api, item) { kept.append(item) }
        }
        return (kept, starts)
    }

    /// Where turn `turn` (earlier turns first, this question last) opens in `items`.
    func opening(of turn: Int) -> Int? {
        let starts = openings ?? (0...history.count).map { $0 * 2 }
        return starts.indices.contains(turn) ? starts[turn] : nil
    }

    /// The same question begun again in another API (the official model changed while it ran). Earlier steps are
    /// dropped with the conversation they were part of; the calls made still count.
    public func restarted(in api: AskAPI) -> AskThread {
        var thread = AskThread(api: api, model: model, question: question, context: context, memory: memory, attached: attached, attachedReviews: attachedReviews, history: history, tools: offered, locale: locale, timeZone: timeZone, access: access, counting: counting, destination: destination)
        thread.calls = calls
        thread.attemptedAt = attemptedAt
        return thread
    }

    /// The tools the model is given, in registry order.
    public var offered: [ToolSpec] { AskTools.named(tools) }

    /// This question's tool outputs by call id.
    public var outputs: [String: String] {
        Dictionary(steps.map { ($0.callId, $0.output) }, uniquingKeysWith: { _, last in last })
    }

    /// The items of `kind` results list, by the names an answer may show them with: "r3.2" (the result's name and
    /// the item's `n`) and the same with the call id.
    public func listed(_ kind: AskItems.Kind) -> [String: String] {
        var names: [String: String] = kind == .review ? attachedReviews ?? [:] : [:]
        for (index, step) in steps.enumerated() where step.listed?.kind == kind {
            for (n, id) in (step.listed?.ids ?? []).enumerated() {
                names["\(resultName(index)).\(n + 1)"] = id
                names["\(step.callId).\(n + 1)"] = id
            }
        }
        return names
    }

    /// How an answer names the result of this question's step at `index`: "r1" for the conversation's first.
    func resultName(_ index: Int) -> String { "r\((namedBefore ?? 0) + index + 1)" }

    var characters: Int { items.reduce(0) { $0 + $1.wireData.count } }
}

/// Runs a question: calls the model, runs the tools it asks for on the phone, and goes on until it answers
/// (`server/PROTOCOL.md`, "The question on the phone"). Calls go out through `send`, which is the relay for the
/// official model and the provider itself for an own key.
public struct AskEngine {
    /// As the relay's `callsMax`: room for work that builds on what it read. Simple questions still take one or two
    /// calls; the instructions keep them there.
    public static let maxCalls = 16
    public static let maxToolCalls = 10
    /// Past this the conversation is long enough: the next call answers.
    public static let finalCharacters = 300_000

    public enum Progress {
        /// A model call starts; whatever text the last one streamed was not the answer.
        case calling
        /// How the charts read so far show, by call id (`AskProjection.figures`), before the answer's first word.
        case figures([String: AskExploration])
        /// More of the answer's text.
        case text(String)
        /// The model asked for these tools; each comes back as a `.result`.
        case tools([AskToolCall])
        case result(AskToolResult)
        /// A step finished and is in the thread: a good time to keep it.
        case stepped
    }

    /// Opens a model call with a request body; the stream yields the provider's events. Throws before the stream
    /// when the call is refused.
    public typealias Send = (_ api: AskAPI, _ request: JSONValue) async throws -> AsyncThrowingStream<AskEvent, Error>
    public typealias Run = @Sendable (AskToolCall) async -> AskToolResult
    public typealias Search = @Sendable (_ query: String) async throws -> [AskWebPage]

    var send: Send
    var run: Run
    var search: Search

    public init(send: @escaping Send, run: @escaping Run, search: @escaping Search) {
        self.send = send
        self.run = run
        self.search = search
    }

    /// Goes on with `thread` until the model answers. The thread holds every finished step, so after an error or a
    /// cancellation it can be run again from there. Photos are keyed by turn position: history first, then this question.
    public func answer(
        _ thread: inout AskThread,
        photos: [Int: [Data]] = [:],
        isolation: isolated (any Actor)? = #isolation,
        progress: (Progress) -> Void
    ) async throws -> AskAnswer {
        var offered = thread.offered
        // Encode only once per run. Checkpoints and the text/tool budget contain no image bytes.
        let api = thread.api
        var encodedTools = AskDialect.toolSpecs(api, tools: offered)
        let photoParts = photos.mapValues { images in images.map { AskDialect.photo($0, api: api) } }
        thread.checkBinding(photos: photos)
        while true {
            let final = thread.calls + 1 >= Self.maxCalls || thread.characters > Self.finalCharacters
            progress(.calling)
            var items = thread.items
            for (turn, images) in photoParts {
                guard let index = thread.opening(of: turn) else { throw AskModelError("Missing photo turn") }
                guard items.indices.contains(index), items[index]["role"]?.text == "user",
                      let content = items[index]["content"] else { throw AskModelError("Missing photo message") }
                let textType: JSONValue = thread.api == .responses ? "input_text" : "text"
                let parts = content.items ?? [["type": textType, "text": content]]
                items[index].set("content", .array(parts + images))
            }
            let stream = try await send(thread.api, AskDialect.request(thread.api, items: items, tools: offered, final: final, encodedTools: encodedTools))
            var reader = AskDialect.reader(thread.api)
            var text = AskAnswerText()
            var answering = false
            var figures: [String: AskExploration]?
            for try await event in stream {
                let piece = try reader.read(event)
                if reader.answering, !answering {
                    // What streamed before the answer began was a remark on the way to it.
                    answering = true
                    text = AskAnswerText()
                    figures = nil
                    progress(.calling)
                }
                guard !piece.isEmpty else { continue }
                let shown = text.push(piece)
                guard !shown.isEmpty else { continue }
                if figures == nil {
                    let shows = AskProjection.figures(text.plans, in: thread)
                    figures = shows
                    progress(.figures(shows))
                }
                progress(.text(shown))
            }
            let reply = try reader.reply()
            try Task.checkCancellation()
            thread.calls += 1
            guard !reply.calls.isEmpty, !final else {
                let raw = AskAnswer.read(reply.message, pages: thread.pages)
                // A note's supporting quote is transient. Save only the visible answer for these
                // turns so no later request or on-device checkpoint carries the model's proposal.
                let items: [JSONValue]
                if let raw, raw.memoryRejected || !raw.remember.isEmpty || !raw.forget.isEmpty {
                    items = [AskDialect.visibleAnswer(raw.answer, for: api)]
                    thread.bound = nil
                } else {
                    items = reply.items
                }
                thread.items += items
                var answer = raw?.verified(in: thread, shown: figures)
                if let raw, answer?.hasContent == false,
                   raw.reviews.count == 1, let draft = thread.draftFromHistory(raw.reviews[0]) {
                    answer = AskAnswer(answer: draft, mood: raw.mood)
                }
                // Check what remains visible after removing invalid references. An unknown marker
                // alone must never resolve successfully to an empty bubble.
                if thread.retold == nil, thread.calls < Self.maxCalls, Self.unshown(answer, aside: reply.aside) {
                    thread.retold = true
                    thread.items += AskDialect.retelling(api, items, note: Self.retell)
                    continue
                }
                guard let answer, !Self.unshown(answer, aside: "") else { throw AskModelError("no answer") }
                return answer
            }
            thread.items += reply.items
            let repeats = Self.repeats(reply.calls, after: thread.steps, offered: offered)
            let given = Dictionary(uniqueKeysWithValues: offered.map { ($0.name, $0) })
            let shown = reply.calls.enumerated().compactMap { index, call -> AskToolCall? in
                guard index < Self.maxToolCalls, !repeats.contains(call.id),
                      let tool = given[call.name], !tool.isThink,
                      (try? tool.validate(call.arguments)) != nil
                else { return nil }
                return call
            }
            if !shown.isEmpty { progress(.tools(shown)) }
            // Every call gets its result into the thread before a stop is heeded: a thread kept with a call and no
            // result is one no model takes up again (`resumeInterrupted`).
            let results = await tools(reply.calls, names: reply.calls.indices.map { thread.resultName(thread.steps.count + $0) }, offered: offered, repeats: repeats, progress: progress)
            var checks = AskInvestigation(steps: thread.steps, calls: reply.calls, results: results, allowed: given["changes"] != nil,
                                          issuesAllowed: given["issues"] != nil, propertiesAllowed: given["event_properties"] != nil)
            var outputs: [(String, String)] = []
            for (call, result) in zip(reply.calls, results) {
                // A result the app can draw, or whose items it can show, carries the name an answer points at it by.
                let name = thread.resultName(thread.steps.count)
                var output = result.output
                if result.items?.ids.isEmpty == false { output = AskVisual.named(output, name, key: "ref") }
                if result.visual != nil { output = AskVisual.named(output, name, key: "chart") }
                thread.steps.append(.init(callId: call.id, name: call.name, arguments: call.arguments, output: output,
                                          visual: result.visual, listed: result.items, source: result.source,
                                          sources: result.sources, projectId: result.projectId))
                let sent = checks.annotating(output, result, tool: call.name, name: name, limit: given[call.name]?.outputCap ?? AskToolResult.maxOutput)
                outputs.append((call.id, sent))
                for page in Self.pages(in: result.output) { thread.pages[page.url] = page.title }
            }
            let readOnly = reply.calls.allSatisfy { given[$0.name]?.access == .reads }
            let reminder = readOnly ? checks.checkpoint(question: thread.question) : nil
            thread.items += AskDialect.outputs(thread.api, outputs, checkpoint: reminder)
            // A service connected while the question waited brings its tools to the calls after.
            let added = results.flatMap { $0.addsTools ?? [] }
            if !added.isEmpty, let tools = thread.tools {
                thread.tools = AskTools.named(tools + added).map(\.name)
                offered = thread.offered
                encodedTools = AskDialect.toolSpecs(api, tools: offered)
                // The thinking so far was written with the tools before.
                thread.bound = nil
            }
            try Task.checkCancellation()
            progress(.stepped)
        }
    }

    /// An answer that would show the person nothing: none, a placeholder, or a few words standing in for what the
    /// model wrote beside the answer tool, which is never shown. Claude Sonnet did each now and then: once in about
    /// 500 answers it wrote the whole answer as text and called the tool with "placeholder".
    static func unshown(_ answer: AskAnswer?, aside: String) -> Bool {
        guard let answer else { return true }
        let text = answer.answer
        if text.isEmpty, answer.hasContent { return false }
        let words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if words.isEmpty || placeholders.contains(words) { return true }
        return text.count < 80 && aside.trimmingCharacters(in: .whitespacesAndNewlines).count >= 200
    }

    // What a model writes, matched as written.
    private static let placeholders: Set<String> = ["placeholder", "todo", "tbd", "answer", "see above", "占位", "见上", "见上文", "如上", "同上"] // l10n-ignore

    static let retell = "Not shown: the answer was empty or a placeholder, and nothing outside it is ever shown. Give the whole answer again as plain words in the answer field, without an unavailable figure. For an earlier review give the draft itself."

    /// The reads (a source or the web) this question already made with the same arguments, earlier or in the same
    /// step: they are not made again, so a model that repeats itself costs no source quota. One that failed may be
    /// tried again, and so may any read made before a change, which may read differently since.
    static func repeats(_ calls: [AskToolCall], after steps: [AskThread.Step], offered: [ToolSpec]) -> Set<String> {
        let reads = Set(offered.filter { $0.readsSource || $0.isSearch }.map(\.name))
        let changes = Set(offered.filter(\.isChange).map(\.name))
        let since = steps.lastIndex { changes.contains($0.name) }.map { steps.index(after: $0) } ?? steps.startIndex
        var made = Set(steps[since...].filter { !$0.output.hasPrefix(#"{"error""#) }.map { AskToolCall(id: "", name: $0.name, arguments: $0.arguments) })
        return Set(calls.filter { call in
            reads.contains(call.name) && !made.insert(AskToolCall(id: "", name: call.name, arguments: call.arguments)).inserted
        }.map(\.id))
    }

    static let repeated = #"{"note":"This exact call was already made for this question; use its result above."}"#

    /// The calls of one step at the same time, their results in the order they were made, each named for the answer
    /// by `names` (its place among the conversation's results). A tool the model was not given, and calls past
    /// `maxToolCalls`, are answered with an error without running; `repeats` with a note.
    private func tools(
        _ calls: [AskToolCall], names: [String], offered: [ToolSpec], repeats: Set<String>, isolation: isolated (any Actor)? = #isolation, progress: (Progress) -> Void
    ) async -> [AskToolResult] {
        let resultNames = Dictionary(zip(calls.map(\.id), names), uniquingKeysWith: { first, _ in first })
        let given = Dictionary(uniqueKeysWithValues: offered.map { ($0.name, $0) })
        let names = offered.map(\.name).joined(separator: ", ")
        // A thought, a repeat, or a rejected/over-cap call is no step the person sees.
        let unseen = repeats.union(calls.enumerated().compactMap { index, call in
            guard index < Self.maxToolCalls, let tool = given[call.name], !tool.isThink,
                  (try? tool.validate(call.arguments)) != nil
            else { return call.id }
            return nil
        })
        let run = run
        let search = search
        var results: [String: AskToolResult] = [:]
        await withTaskGroup(of: AskToolResult.self) { group in
            // The body runs on the caller's actor (where `progress` must be called) only when it captures the
            // isolated parameter (SE-0420); without this it resumes off the actor after each `for await`.
            _ = isolation
            for (index, call) in calls.enumerated() {
                group.addTask {
                    guard index < Self.maxToolCalls else {
                        return AskToolResult(callId: call.id, output: AskRun.invalid("At most \(Self.maxToolCalls) calls at once.").text, title: call.name)
                    }
                    guard let tool = given[call.name] else {
                        return AskToolResult(callId: call.id, output: AskRun.invalid("Unknown tool \"\(call.name)\". Tools: \(names).").text, title: call.name)
                    }
                    do throws(ToolInvalid) { try tool.validate(call.arguments) } catch {
                        return AskToolResult(callId: call.id, output: AskRun.invalid(error.detail).text, title: call.name)
                    }
                    guard !tool.isThink else { return AskToolResult(callId: call.id, output: "{}", title: call.name) }
                    guard !repeats.contains(call.id) else { return AskToolResult(callId: call.id, output: Self.repeated, title: call.name) }
                    var result = tool.isSearch ? await Self.searched(call, search: search) : await run(call)
                    let room = AskVisual.contentLimit(tool.outputCap, visual: result.visual, items: result.items, name: resultNames[call.id])
                    if result.output.utf16.count > room {
                        result.output = #"{"error":"too_large","detail":"Narrow the request; the result exceeded the output limit."}"#
                        result.items = nil
                        result.visual = nil
                    }
                    return result
                }
            }
            for await var result in group {
                result.name = resultNames[result.callId]
                results[result.callId] = result
                if !unseen.contains(result.callId) { progress(.result(result)) }
            }
        }
        return calls.map { call in results[call.id] ?? AskToolResult(callId: call.id, output: AskRun.invalid("No result.").text, title: call.name) }
    }

    /// A web search as a tool result: the pages, or why there are none. Its title is the query.
    static func searched(_ call: AskToolCall, search: Search) async -> AskToolResult {
        let query = call.arguments["query"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard (2...300).contains(query.count) else {
            return AskToolResult(callId: call.id, output: AskRun.invalid("query must be 2–300 characters.").text, title: query)
        }
        let output: AskJSON
        do {
            let pages = try await search(query)
            output = .obj(["results": .array(pages.map { page in
                .obj(["title": .string(page.title), "url": .string(page.url), "text": .string(page.text)])
            })])
        } catch let error as AskSearchLimit {
            output = .obj(["error": "limit", "detail": .string(error.detail)])
        } catch {
            output = .obj(["error": "failed", "detail": "Web search did not answer; go on without it."])
        }
        return AskToolResult(callId: call.id, output: output.text, title: query)
    }

    /// The pages a result names, which the answer may link to: a web search's, and the pull requests and issues the
    /// work tools read (`AskWork`), titled by their ref.
    static func pages(in output: String) -> [AskWebPage] {
        guard output.contains("\"url\""), let json = JSONValue.parse(output) else { return [] }
        return ([json] + ["results", "changes", "items"].flatMap { json[$0]?.items ?? [] }).compactMap { entry in
            guard let url = entry["url"]?.string.flatMap({ AskAnswer.webURL($0) }) else { return nil }
            let title = [entry["ref"]?.string, entry["title"]?.string].compactMap { $0 }.joined(separator: " ")
            return AskWebPage(title: title, url: url, text: "")
        }
    }
}

/// No more web searches now (this question's, or today's for an own key); the model is told and goes on.
public struct AskSearchLimit: Error, Sendable {
    public var detail: String
    public init(_ detail: String) { self.detail = detail }
}
