import Foundation

/// An earlier question and answer of the conversation, for a follow-up.
public struct AskHistoryTurn: Codable, Hashable, Sendable {
    public var question: String
    public var answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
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
        /// The reviews the result lists (`Review.id`), so the answer may show them.
        public var reviews: [String]?
    }

    public var api: AskAPI
    /// `official`, or `<provider>:<model>` for an own key.
    public var model: String
    public var question: String
    public var context: String
    /// The person's notes (`MemoryTools.context`), sent after the context.
    public var memory: String?
    public var history: [AskHistoryTurn]
    public var locale: String?
    public var timeZone: String?
    public var items: [JSONValue]
    /// Model calls made so far.
    public var calls = 0
    public var steps: [Step] = []
    /// Pages web searches returned, by URL without tracking parameters: the only links an answer may give.
    public var pages: [String: String] = [:]

    public init(api: AskAPI, model: String, question: String, context: String, memory: String? = nil, history: [AskHistoryTurn], locale: String?, timeZone: String?) {
        self.api = api
        self.model = model
        self.question = question
        self.context = context
        self.memory = memory
        self.history = history
        self.locale = locale
        self.timeZone = timeZone
        items = AskDialect.start(api, history: history, opening: AskPrompt.opening(context: context, memory: memory, question: question, locale: locale, timeZone: timeZone))
    }

    /// The same question begun again in another API (the official model changed while it ran). Earlier steps are
    /// dropped with the conversation they were part of; the calls made still count.
    public func restarted(in api: AskAPI) -> AskThread {
        var thread = AskThread(api: api, model: model, question: question, context: context, memory: memory, history: history, locale: locale, timeZone: timeZone)
        thread.calls = calls
        return thread
    }

    /// Tool outputs by call id, to check the answer's cards against.
    public var outputs: [String: String] {
        Dictionary(steps.map { ($0.callId, $0.output) }, uniquingKeysWith: { _, last in last })
    }

    /// The calls the app can draw, by the names an answer may point at them with: "r2" (the step's place, which the
    /// result carries) and the call id.
    public var charts: [String: String] {
        var names: [String: String] = [:]
        for (index, step) in steps.enumerated() where step.visual != nil {
            names[Self.resultName(index)] = step.callId
            names[step.callId] = step.callId
        }
        return names
    }

    /// The reviews results list, by the names an answer may show them with: "r3.2" (the result's name and the
    /// review's `n`) and the same with the call id.
    public var reviews: [String: String] {
        var names: [String: String] = [:]
        for (index, step) in steps.enumerated() {
            for (n, id) in (step.reviews ?? []).enumerated() {
                names["\(Self.resultName(index)).\(n + 1)"] = id
                names["\(step.callId).\(n + 1)"] = id
            }
        }
        return names
    }

    /// How an answer names the result of the run's step at `index`: "r1" for the first.
    static func resultName(_ index: Int) -> String { "r\(index + 1)" }

    var characters: Int { items.reduce(0) { $0 + $1.wireData.count } }
}

/// Runs a question: calls the model, runs the tools it asks for on the phone, and goes on until it answers
/// (`server/PROTOCOL.md`, "The question on the phone"). Calls go out through `send`, which is the relay for the
/// official model and the provider itself for an own key.
public struct AskEngine {
    public static let maxCalls = 6
    public static let maxToolCalls = 8
    /// Past this the conversation is long enough: the next call answers.
    public static let finalCharacters = 200_000

    public enum Progress {
        /// A model call starts; whatever text the last one streamed was not the answer.
        case calling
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
    /// cancellation it can be run again from there.
    public func answer(
        _ thread: inout AskThread,
        isolation: isolated (any Actor)? = #isolation,
        progress: (Progress) -> Void
    ) async throws -> AskAnswer {
        while true {
            let final = thread.calls + 1 >= Self.maxCalls || thread.characters > Self.finalCharacters
            progress(.calling)
            let stream = try await send(thread.api, AskDialect.request(thread.api, items: thread.items, final: final))
            var reader = AskDialect.reader(thread.api)
            var text = AskAnswerText()
            for try await event in stream {
                let piece = try reader.read(event)
                guard !piece.isEmpty else { continue }
                let shown = text.push(piece)
                if !shown.isEmpty { progress(.text(shown)) }
            }
            let reply = try reader.reply()
            try Task.checkCancellation()
            thread.calls += 1
            thread.items += reply.items
            guard !reply.calls.isEmpty, !final else {
                guard let answer = AskAnswer.read(reply.message, pages: thread.pages) else { throw AskModelError("no answer") }
                return answer.verified(outputs: thread.outputs, context: thread.context, charts: thread.charts, reviews: thread.reviews)
            }
            progress(.tools(reply.calls))
            let results = await tools(reply.calls, progress: progress)
            try Task.checkCancellation()
            var outputs: [(String, String)] = []
            for (call, result) in zip(reply.calls, results) {
                // A result the app can draw, or whose reviews it can show, carries the name an answer points at it by.
                let name = AskThread.resultName(thread.steps.count)
                var output = result.output
                if result.reviews?.isEmpty == false { output = AskVisual.named(output, name, key: "ref") }
                if result.visual != nil { output = AskVisual.named(output, name, key: "chart") }
                thread.steps.append(.init(callId: call.id, name: call.name, arguments: call.arguments, output: output, visual: result.visual, reviews: result.reviews))
                outputs.append((call.id, output))
                if call.name == AskPrompt.webSearch, let pages = Self.pages(in: result.output) {
                    for page in pages { thread.pages[page.url] = page.title }
                }
            }
            thread.items += AskDialect.outputs(thread.api, outputs)
            progress(.stepped)
        }
    }

    /// The calls of one step at the same time, their results in the order they were made. Past
    /// `maxToolCalls`, calls are answered with an error without running.
    private func tools(_ calls: [AskToolCall], isolation: isolated (any Actor)? = #isolation, progress: (Progress) -> Void) async -> [AskToolResult] {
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
                    guard call.name == AskPrompt.webSearch else { return await run(call) }
                    return await Self.searched(call, search: search)
                }
            }
            for await result in group {
                var result = result
                if result.output.count > AskToolResult.maxOutput { result.output = String(result.output.prefix(AskToolResult.maxOutput)) }
                results[result.callId] = result
                progress(.result(result))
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

    static func pages(in output: String) -> [AskWebPage]? {
        guard let results = JSONValue.parse(output)?["results"]?.items else { return nil }
        return results.compactMap { result in
            guard let url = result["url"]?.string.flatMap({ AskAnswer.webURL($0) }) else { return nil }
            return AskWebPage(title: result["title"]?.string ?? "", url: url, text: "")
        }
    }
}

/// No more web searches now (this question's, or today's for an own key); the model is told and goes on.
public struct AskSearchLimit: Error, Sendable {
    public var detail: String
    public init(_ detail: String) { self.detail = detail }
}
