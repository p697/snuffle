import Foundation
import SnuffleKit
import Synchronization

/// A model under test: `openai/<model>:<effort>` and `anthropic/<model>:<effort>` are called the way the relay calls
/// the official model (`server/src/relay/providers.ts`); without an effort, and for `chat/<model>` (any
/// OpenAI-compatible endpoint), the way the app calls an own key (`AskOwnModel.swift`).
struct Config: Hashable, Sendable {
    var api: AskAPI
    var model: String
    var effort: String?

    var id: String { "\(provider)/\(model)" + (effort.map { ":\($0)" } ?? "") }

    private var provider: String {
        switch api {
        case .responses: "openai"
        case .messages: "anthropic"
        case .chat: "chat"
        }
    }

    init?(_ spec: String) {
        let parts = spec.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "openai": api = .responses
        case "anthropic": api = .messages
        case "chat": api = .chat
        default: return nil
        }
        let model = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
        guard let name = model.first, !name.isEmpty else { return nil }
        self.model = name
        effort = model.count == 2 ? model[1] : nil
    }

    /// USD per million tokens, as seeded in `models` (`server/migrations/0001_ask.sql`); unknown models cost nil.
    private static let prices: [String: (input: Double, cached: Double, written: Double, output: Double)] = [
        "gpt-6.1-terra": (1, 0.05, 0, 5),
        "gpt-6-luna": (0.1, 0.01, 0, 0.5),
        "claude-sonnet-5-5": (2, 0.1, 2.5, 10),
        "claude-sonnet-5-6": (2, 0.1, 2.5, 10),
        "claude-haiku-5-5": (0.1, 0.01, 0.125, 0.5)
    ]

    func cost(_ usage: Usage) -> Double? {
        guard let price = Self.prices[model] else { return nil }
        let millions = Double(usage.input) * price.input + Double(usage.cached) * price.cached
            + Double(usage.written) * price.written + Double(usage.output) * price.output
        return millions / 1_000_000
    }

    /// The request as it leaves for the provider.
    func body(_ request: JSONValue) -> JSONValue {
        var body = AskDialect.direct(api, request, model: model)
        switch api {
        case .responses:
            if let effort {
                body.set("reasoning", ["effort": .string(effort)])
                body.set("max_output_tokens", 8_000)
            }
        case .messages:
            if let effort {
                var output = body["output_config"] ?? [:]
                output.set("effort", .string(effort))
                body.set("output_config", output)
            }
        case .chat:
            if let effort { body.set("reasoning_effort", .string(effort)) }
            // Only for counting: the app does not ask for usage.
            body.set("stream_options", ["include_usage": true])
        }
        return body
    }

    func endpoint(_ environment: [String: String]) throws -> (url: URL, headers: [String: String]) {
        func key(_ name: String) throws -> String {
            guard let key = environment[name], !key.isEmpty else { throw EvalError("\(id) needs \(name)") }
            return key
        }
        switch api {
        case .responses:
            return (URL(string: "https://api.openai.com/v1/responses")!, ["Authorization": "Bearer \(try key("OPENAI_API_KEY"))"])
        case .messages:
            return (URL(string: "https://api.anthropic.com/v1/messages")!, ["x-api-key": try key("ANTHROPIC_API_KEY"), "anthropic-version": "2026-10-21"])
        case .chat:
            let base = URL(string: environment["CHAT_BASE_URL"] ?? "https://api.openai.com/v1")!
            return (base.appending(path: "chat/completions"), ["Authorization": "Bearer \(try key("CHAT_API_KEY"))"])
        }
    }
}

struct EvalError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// Tokens as the providers report them; `input` is uncached input, `output` includes reasoning.
struct Usage: Codable, Sendable {
    var input = 0
    var cached = 0
    var written = 0
    var output = 0
    var reasoning = 0

    static func + (lhs: Usage, rhs: Usage) -> Usage {
        Usage(input: lhs.input + rhs.input, cached: lhs.cached + rhs.cached, written: lhs.written + rhs.written,
              output: lhs.output + rhs.output, reasoning: lhs.reasoning + rhs.reasoning)
    }

    /// One call's usage from its events, read the way the relay meters it.
    mutating func observe(_ api: AskAPI, _ event: AskEvent) {
        guard let data = JSONValue.parse(event.data) else { return }
        func int(_ value: JSONValue?) -> Int? { value?.int }
        switch api {
        case .responses:
            guard ["response.completed", "response.incomplete", "response.failed"].contains(data["type"]?.text ?? ""),
                  let usage = data["response"]?["usage"] else { return }
            let cached = int(usage["input_tokens_details"]?["cached_tokens"]) ?? 0
            self = Usage(input: (int(usage["input_tokens"]) ?? 0) - cached, cached: cached, output: int(usage["output_tokens"]) ?? 0,
                         reasoning: int(usage["output_tokens_details"]?["reasoning_tokens"]) ?? 0)
        case .messages:
            // message_start carries the input, message_delta the output so far.
            guard let usage = data["type"]?.text == "message_start" ? data["message"]?["usage"] : data["usage"] else { return }
            input = int(usage["input_tokens"]) ?? input
            cached = int(usage["cache_read_input_tokens"]) ?? cached
            written = int(usage["cache_creation_input_tokens"]) ?? written
            output = int(usage["output_tokens"]) ?? output
        case .chat:
            guard let usage = data["usage"], usage != .null else { return }
            let cached = int(usage["prompt_tokens_details"]?["cached_tokens"]) ?? 0
            self = Usage(input: (int(usage["prompt_tokens"]) ?? 0) - cached, cached: cached, output: int(usage["completion_tokens"]) ?? 0,
                         reasoning: int(usage["completion_tokens_details"]?["reasoning_tokens"]) ?? 0)
        }
    }
}

/// A question's model calls, added up as their streams end.
final class Meter: Sendable {
    private let calls = Mutex([Usage]())

    func add(_ usage: Usage) { calls.withLock { $0.append(usage) } }
    var total: Usage { calls.withLock { $0.reduce(Usage(), +) } }
    var first: Usage? { calls.withLock { $0.first } }
}

/// The provider's stream as events, counted into `meter`.
func events(_ config: Config, url: URL, headers: [String: String], body: Data, meter: Meter) -> AsyncThrowingStream<AskEvent, Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                var request = URLRequest(url: url, timeoutInterval: 90)
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    var data = Data()
                    for try await byte in bytes { data.append(byte) }
                    throw EvalError("HTTP \(status): \(String(decoding: data, as: UTF8.self).prefix(300))")
                }
                var parser = AskEventParser()
                var usage = Usage()
                for try await byte in bytes {
                    guard let event = parser.push(byte) else { continue }
                    usage.observe(config.api, event)
                    continuation.yield(event)
                }
                if let event = parser.finish() {
                    usage.observe(config.api, event)
                    continuation.yield(event)
                }
                meter.add(usage)
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

/// The web search the server runs (`server/src/search.ts`), straight to Parallel: up to three pages, 4,000
/// characters each. Without a key every search fails, and the model is told so.
func parallelSearch(_ query: String, key: String?) async throws -> [AskWebPage] {
    guard let key else { throw EvalError("no PARALLEL_API_KEY") }
    var request = URLRequest(url: URL(string: "https://api.parallel.ai/v1/search")!, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.httpBody = ([
        "mode": "fast", "objective": .string(query), "search_queries": [.string(query)], "max_chars_total": 12_000,
        "advanced_settings": ["max_results": 3, "excerpt_settings": ["max_chars_per_result": 4_000]]
    ] as JSONValue).wireData
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw EvalError("search HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
    let rows = JSONValue.parse(data)?["results"]?.items ?? []
    return rows.prefix(3).compactMap { row in
        guard let url = row["url"]?.string, let excerpts = row["excerpts"]?.items else { return nil }
        let text = excerpts.compactMap(\.string).joined(separator: "\n")
        return AskWebPage(title: row["title"]?.string ?? url, url: url, text: String(text.prefix(4_000)))
    }
}
