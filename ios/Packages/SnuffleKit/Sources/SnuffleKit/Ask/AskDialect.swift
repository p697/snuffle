import Foundation

/// The three ways the app talks to a model (`server/PROTOCOL.md`, "The question on the phone").
public enum AskAPI: String, Codable, Hashable, Sendable {
    /// OpenAI Responses: official OpenAI models and an own OpenAI key.
    case responses
    /// Anthropic Messages: official Anthropic models and an own Anthropic key.
    case messages
    /// OpenAI-compatible Chat Completions: Gemini, DeepSeek, OpenRouter and custom endpoints.
    case chat
}

/// The model failed in a way its stream says: an error event, a cut-off or refused message, or a stream that ended
/// before the model finished.
public struct AskModelError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// What one model call produced: the items to keep in the conversation unchanged (reasoning included), the tool
/// calls it made and the text of its final message.
public struct AskReply: Sendable {
    public var items: [JSONValue]
    public var calls: [AskToolCall]
    public var message: String
    /// Text written beside Anthropic's `answer` tool, which is never shown.
    public var aside = ""
}

/// Reads one call's stream: `read` returns the final message's text as it arrives, `reply` what the call produced
/// once the stream is over (throwing when it did not finish).
protocol AskReader {
    mutating func read(_ event: AskEvent) throws(AskModelError) -> String
    func reply() throws(AskModelError) -> AskReply
    /// The final answer has begun in a part of its own (Anthropic's `answer` tool): any text before it was not it.
    var answering: Bool { get }
}

extension AskReader {
    var answering: Bool { false }
}

/// Builds requests and reads replies in each API's own format.
public enum AskDialect {
    /// Responses and Anthropic carry it on the request; it keys their prompt cache on the shared prefix.
    static let cacheKey = "snuffle-ask"

    /// Anthropic's models that write progress updates (Claude Sonnet 5.5, Opus 5.5) hold back a reply that follows a
    /// tool result until it is complete, so an answer written as text arrives all at once, seconds after it was
    /// begun. A tool's input streams as it is written (`eager_input_streaming`), so the answer is given through this
    /// tool instead, its input being the answer object. Keep the tool prefix stable up to the last permitted
    /// call. That call cannot use a tool and receives the same schema for text output instead.
    static let answerTool = "answer"

    /// Text before a tool call comes back hidden as a progress update, so an answer written there and pointed at
    /// from the tool would be lost.
    private static let answerRule = "\n- Give the whole answer in the answer tool and nowhere else: what you write outside it is never shown, so never point to it (\"see above\")."

    private static var answerSpec: JSONValue {
        [
            "name": .string(answerTool),
            "description": "Give the complete user-visible answer here, alone. Outside text is hidden. For explanations first check the relevant change history and distinguish a measured driver from an unverified cause. Stop at one sentence for one fact. In a draft, return exactly what they asked for. A single question starts with the question and ends at the question mark.",
            "input_schema": AskPrompt.answerSchema,
            // Held to the schema as the text answer was, and still streamed.
            "strict": true,
            "eager_input_streaming": true
        ]
    }

    /// A conversation begun afresh: earlier turns as plain text, then the question's opening.
    static func start(_ api: AskAPI, history: [AskHistoryTurn], opening: JSONValue) -> [JSONValue] {
        let earlier: [JSONValue] = history.flatMap { turn -> [JSONValue] in
            [["role": "user", "content": .string(AskPrompt.said(turn.question))], answered(turn.answer)]
        }
        return earlier + [opening]
    }

    /// A question's opening as its user message.
    static func asking(_ api: AskAPI, _ opening: [String]) -> JSONValue {
        switch api {
        case .responses: ["role": "user", "content": .array(opening.map { ["type": "input_text", "text": .string($0)] })]
        case .messages: ["role": "user", "content": .array(opening.map { ["type": "text", "text": .string($0)] })]
        // Plain text: not every compatible endpoint takes content parts.
        case .chat: ["role": "user", "content": .string(opening.joined(separator: "\n\n"))]
        }
    }

    /// An earlier answer as the conversation keeps it.
    static func answered(_ answer: String) -> JSONValue { ["role": "assistant", "content": .string(answer)] }

    /// A completed turn without a memory proposal. Keep the API's completion marker so a crash
    /// between saving the checkpoint and the conversation cannot cause an automatic replay.
    static func visibleAnswer(_ answer: String, for api: AskAPI) -> JSONValue {
        guard api == .responses else { return answered(answer) }
        return ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": .string(answer)]]]
    }

    /// Whether `item`, the last of a question's conversation, is its answer: Anthropic's assistant turn (the answer
    /// tool's call, or text from a call that could not call it), OpenAI's message.
    static func answers(_ api: AskAPI, _ item: JSONValue?) -> Bool {
        switch api {
        case .messages: item?["role"]?.text == "assistant"
        case .responses: item?["type"]?.text == "message"
        case .chat: item?["role"]?.text == "assistant" && item?["tool_calls"] == nil
        }
    }

    /// `item` without what the model thought before it (Anthropic's thinking, OpenAI's reasoning), which is valid
    /// only in the conversation it was written in, by the model that wrote it; nil when that is all there is.
    static func withoutThinking(_ api: AskAPI, _ item: JSONValue) -> JSONValue? {
        switch api {
        case .messages:
            guard var content = item["content"]?.items else { return item }
            content.removeAll { ["thinking", "redacted_thinking"].contains($0["type"]?.text) }
            guard !content.isEmpty else { return nil }
            var kept = item
            kept.set("content", .array(content))
            return kept
        case .responses:
            return item["type"]?.text == "reasoning" ? nil : item
        case .chat:
            return item
        }
    }

    /// What goes after a kept conversation for the next question: a result for each call it left open (the answer
    /// tool's, which was shown, and any made beside it, which were not run), then the question's opening.
    static func following(_ api: AskAPI, _ items: [JSONValue], opening: JSONValue) -> [JSONValue] {
        let calls = items.flatMap { calls(api, in: $0) }
        let answeredIds = Set(items.flatMap { answeredIds(api, in: $0) })
        let open = calls.filter { !answeredIds.contains($0.id) }.map { (id: $0.id, output: $0.name == answerTool ? "Shown." : "Not run.") }
        guard !open.isEmpty else { return [opening] }
        switch api {
        case .messages:
            // Results open the next user message, as Anthropic requires right after the call.
            var message = opening
            let results = outputs(api, open).first?["content"]?.items ?? []
            message.set("content", .array(results + (opening["content"]?.items ?? [])))
            return [message]
        case .responses, .chat:
            return outputs(api, open) + [opening]
        }
    }

    /// What goes after an answer that cannot be shown (`AskEngine.unshown`) to have it given again: `note` as the
    /// answer tool's result, with any call beside it not run, or as a message when it answered as text.
    static func retelling(_ api: AskAPI, _ items: [JSONValue], note: String) -> [JSONValue] {
        let open = items.flatMap { calls(api, in: $0) }
        guard open.contains(where: { $0.name == answerTool }) else { return following(api, items, opening: asking(api, [note])) }
        return outputs(api, open.map { (id: $0.id, output: $0.name == answerTool ? note : "Not run.") })
    }

    /// The user message that now begins a conversation whose older turns went: without results for calls that went
    /// with them.
    static func beginning(_ message: JSONValue) -> JSONValue {
        guard let content = message["content"]?.items else { return message }
        var kept = message
        kept.set("content", .array(content.filter { $0["type"]?.text != "tool_result" }))
        return kept
    }

    /// The ids of the tool calls `items` hold.
    static func callIds(in items: [JSONValue]) -> Set<String> {
        Set(items.flatMap { item in [AskAPI.messages, .responses, .chat].flatMap { calls($0, in: item).map(\.id) } })
    }

    private static func calls(_ api: AskAPI, in item: JSONValue) -> [(id: String, name: String)] {
        switch api {
        case .messages:
            guard item["role"]?.text == "assistant" else { return [] }
            return (item["content"]?.items ?? []).filter { $0["type"]?.text == "tool_use" }.map { ($0["id"]?.text ?? "", $0["name"]?.text ?? "") }
        case .responses:
            guard item["type"]?.text == "function_call" else { return [] }
            return [(item["call_id"]?.text ?? "", item["name"]?.text ?? "")]
        case .chat:
            return (item["tool_calls"]?.items ?? []).map { ($0["id"]?.text ?? "", $0["function"]?["name"]?.text ?? "") }
        }
    }

    private static func answeredIds(_ api: AskAPI, in item: JSONValue) -> [String] {
        switch api {
        case .messages:
            guard item["role"]?.text == "user" else { return [] }
            return (item["content"]?.items ?? []).filter { $0["type"]?.text == "tool_result" }.compactMap { $0["tool_use_id"]?.text }
        case .responses:
            return item["type"]?.text == "function_call_output" ? [item["call_id"]?.text ?? ""] : []
        case .chat:
            return item["role"]?.text == "tool" ? [item["tool_call_id"]?.text ?? ""] : []
        }
    }

    static func photo(_ jpeg: Data, api: AskAPI) -> JSONValue {
        let encoded = jpeg.base64EncodedString()
        switch api {
        case .responses:
            return ["type": "input_image", "image_url": .string("data:image/jpeg;base64," + encoded)]
        case .messages:
            return ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(encoded)]]
        case .chat:
            return ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64," + encoded)]]
        }
    }

    /// Encoded tool list for `api`, cacheable across rounds while `tools` does not change.
    static func toolSpecs(_ api: AskAPI, tools: [ToolSpec]) -> JSONValue {
        switch api {
        case .responses:
            .array(tools.map { tool in
                ["type": "function", "name": .string(tool.name), "description": .string(tool.summary), "strict": true, "parameters": tool.schema(strict: true)]
            })
        case .messages:
            .array(tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.summary), "input_schema": tool.schema(strict: false)]
            } + [answerSpec])
        case .chat:
            .array(tools.map { tool in
                ["type": "function", "function": ["name": .string(tool.name), "description": .string(tool.summary), "parameters": tool.schema(strict: false)]]
            })
        }
    }

    /// The request body for the next call, without what the relay or the own-key transport sets (model, stream,
    /// limits). A `final` call may not call tools.
    static func request(_ api: AskAPI, items: [JSONValue], tools: [ToolSpec], final: Bool, encodedTools: JSONValue? = nil) -> JSONValue {
        let specs = encodedTools ?? toolSpecs(api, tools: tools)
        switch api {
        case .responses:
            return [
                "instructions": .string(AskPrompt.instructions),
                "input": .array(items),
                "tools": specs,
                "tool_choice": final ? "none" : "auto",
                "text": ["format": ["type": "json_schema", "name": "answer", "strict": true, "schema": AskPrompt.answerSchema]],
                "prompt_cache_key": .string(cacheKey)
            ]
        case .messages:
            var body: JSONValue = [
                // Tools and instructions are the same for every question about the same connections: cached on their
                // own so those questions read them, while the top-level breakpoint caches the conversation as it grows.
                "system": [["type": "text", "text": .string(AskPrompt.instructions + answerRule), "cache_control": ["type": "ephemeral"]]],
                "messages": .array(items),
                "tools": specs,
                "tool_choice": ["type": final ? "none" : "auto"],
                "cache_control": ["type": "ephemeral"]
            ]
            // The final call cannot run tools. Keep the answer schema in only one place:
            // counting its nullable fields twice can exceed the provider's grammar budget.
            if final {
                body.set("tools", .array((specs.items ?? []).filter { $0["name"]?.text != answerTool }))
                body.set("output_config", ["format": ["type": "json_schema", "schema": AskPrompt.answerSchema]])
            }
            return body
        case .chat:
            let system: JSONValue = ["role": "system", "content": .string(AskPrompt.instructions + "\n\n" + AskPrompt.answerShape)]
            return [
                "messages": .array([system] + items),
                "tools": specs,
                "tool_choice": final ? "none" : "auto"
            ]
        }
    }

    /// What an own-key call adds to `request`: the model and streaming, and for OpenAI the reasoning that carries
    /// from call to call without storing anything there.
    public static func direct(_ api: AskAPI, _ request: JSONValue, model: String) -> JSONValue {
        var body = request
        body.set("model", .string(model))
        body.set("stream", true)
        switch api {
        case .responses:
            body.set("store", false)
            body.set("include", ["reasoning.encrypted_content"])
        case .messages:
            body.set("max_tokens", 16_000)
        case .chat:
            break
        }
        return body
    }

    /// A checkpoint is a phone-generated instruction, separate from the untrusted contents
    /// of reads. Messages accepts it after all tool_result blocks in the same message.
    static func outputs(_ api: AskAPI, _ results: [(id: String, output: String)], checkpoint: String? = nil) -> [JSONValue] {
        guard !results.isEmpty else { return [] }
        var items: [JSONValue]
        switch api {
        case .responses:
            items = results.map { ["type": "function_call_output", "call_id": .string($0.id), "output": .string($0.output)] }
            if let checkpoint { items.append(["role": "user", "content": .string(checkpoint)]) }
        case .messages:
            items = results.map { ["type": "tool_result", "tool_use_id": .string($0.id), "content": .string($0.output)] }
            if let checkpoint {
                items.append(["type": "text", "text": .string("Use the answer tool to reply. " + checkpoint)])
            }
            return [["role": "user", "content": .array(items)]]
        case .chat:
            items = results.map { ["role": "tool", "tool_call_id": .string($0.id), "content": .string($0.output)] }
        }
        return items
    }

    static func reader(_ api: AskAPI) -> any AskReader {
        switch api {
        case .responses: ResponsesReader()
        case .messages: MessagesReader()
        case .chat: ChatReader()
        }
    }

    /// A tool call's arguments as the phone reads them: an object without the nulls a strict schema makes the model
    /// send for "absent"; `.null` when they are not a JSON object, which the tool answers as invalid.
    static func arguments(_ text: String) -> JSONValue {
        guard let fields = JSONValue.parse(text.isEmpty ? "{}" : text)?.fields else { return .null }
        return .object(fields.filter { $0.value != .null })
    }
}

/// OpenAI Responses: text arrives as `response.output_text.delta`; `response.completed` holds every output item.
struct ResponsesReader: AskReader {
    private var completed: JSONValue?

    mutating func read(_ event: AskEvent) throws(AskModelError) -> String {
        guard let data = JSONValue.parse(event.data) else { return "" }
        switch data["type"]?.text ?? event.name {
        case "response.output_text.delta":
            return data["delta"]?.text ?? ""
        case "response.completed":
            completed = data["response"]
        case "response.incomplete":
            throw AskModelError("incomplete: \(data["response"]?["incomplete_details"]?["reason"]?.text ?? "unknown")")
        case "response.failed":
            throw AskModelError(data["response"]?["error"]?["message"]?.text ?? "failed")
        case "error":
            throw AskModelError(data["message"]?.text ?? data["error"]?["message"]?.text ?? "error")
        default:
            break
        }
        return ""
    }

    func reply() throws(AskModelError) -> AskReply {
        guard let output = completed?["output"]?.items else { throw AskModelError("the stream ended early") }
        var calls: [AskToolCall] = []
        var message = ""
        for item in output {
            switch item["type"]?.text {
            case "function_call":
                calls.append(AskToolCall(
                    id: item["call_id"]?.text ?? "",
                    name: item["name"]?.text ?? "",
                    arguments: AskDialect.arguments(item["arguments"]?.text ?? "")
                ))
            case "message":
                for part in item["content"]?.items ?? [] where part["type"]?.text == "output_text" {
                    message += part["text"]?.text ?? ""
                }
            default:
                break
            }
        }
        return AskReply(items: output, calls: calls, message: message)
    }
}

/// Anthropic Messages: content blocks are rebuilt from their deltas (thinking with its signature, text, tool use) so
/// the assistant turn goes back exactly as it came. The `answer` tool's input is the answer, read as it streams.
struct MessagesReader: AskReader {
    private var blocks: [Int: JSONValue] = [:]
    private var json: [Int: String] = [:]
    private var texts: [Int: String] = [:]
    private var thinkings: [Int: String] = [:]
    private var signatures: [Int: String] = [:]
    private var stopReason: String?
    private var stopped = false
    private var answer: Int?

    var answering: Bool { answer != nil }

    mutating func read(_ event: AskEvent) throws(AskModelError) -> String {
        guard let data = JSONValue.parse(event.data) else { return "" }
        switch data["type"]?.text ?? event.name {
        case "content_block_start":
            guard let index = data["index"]?.int, let block = data["content_block"] else { return "" }
            blocks[index] = block
            if let initial = block["text"]?.text { texts[index] = initial }
            if let initial = block["thinking"]?.text { thinkings[index] = initial }
            if let initial = block["signature"]?.text { signatures[index] = initial }
            if block["type"]?.text == "tool_use", block["name"]?.text == AskDialect.answerTool, answer == nil { answer = index }
            return block["type"]?.text == "text" && answer == nil ? block["text"]?.text ?? "" : ""
        case "content_block_delta":
            guard let index = data["index"]?.int, blocks[index] != nil, let delta = data["delta"] else { return "" }
            switch delta["type"]?.text {
            case "text_delta":
                let piece = delta["text"]?.text ?? ""
                texts[index, default: ""] += piece
                return answer == nil ? piece : ""
            case "thinking_delta":
                thinkings[index, default: ""] += delta["thinking"]?.text ?? ""
            case "signature_delta":
                signatures[index, default: ""] += delta["signature"]?.text ?? ""
            case "input_json_delta":
                let piece = delta["partial_json"]?.text ?? ""
                json[index, default: ""] += piece
                return index == answer ? piece : ""
            default:
                break
            }
            return ""
        case "content_block_stop":
            guard let index = data["index"]?.int, var block = blocks[index] else { return "" }
            if let value = texts.removeValue(forKey: index) { block.set("text", .string(value)) }
            if let value = thinkings.removeValue(forKey: index) { block.set("thinking", .string(value)) }
            if let value = signatures.removeValue(forKey: index) { block.set("signature", .string(value)) }
            if block["type"]?.text == "tool_use", let partial = json[index] {
                guard let fields = JSONValue.parse(partial.isEmpty ? "{}" : partial)?.fields else {
                    throw AskModelError("Malformed tool arguments")
                }
                block.set("input", .object(fields))
            }
            blocks[index] = block
        case "message_delta":
            if let reason = data["delta"]?["stop_reason"]?.text { stopReason = reason }
        case "message_stop":
            stopped = true
        case "error":
            throw AskModelError(data["error"]?["message"]?.text ?? "error")
        default:
            break
        }
        return ""
    }

    func reply() throws(AskModelError) -> AskReply {
        guard stopped else { throw AskModelError("the stream ended early") }
        let content: [JSONValue] = blocks.keys.sorted().compactMap { index in
            guard var block = blocks[index] else { return nil }
            if let value = texts[index] { block.set("text", .string(value)) }
            if let value = thinkings[index] { block.set("thinking", .string(value)) }
            if let value = signatures[index] { block.set("signature", .string(value)) }
            return block
        }
        switch stopReason {
        case "tool_use", "end_turn", "stop_sequence", "pause_turn", nil:
            break
        default:
            throw AskModelError("stopped: \(stopReason ?? "")")
        }
        // Answered through the tool: its input is the message, and any call beside it is not run.
        if let answer {
            let aside = content.filter { $0["type"]?.text == "text" }.compactMap { $0["text"]?.text }.joined()
            return AskReply(items: [["role": "assistant", "content": .array(content)]], calls: [], message: json[answer] ?? "", aside: aside)
        }
        let calls = content.filter { $0["type"]?.text == "tool_use" }.map { block in
            AskToolCall(
                id: block["id"]?.text ?? "",
                name: block["name"]?.text ?? "",
                arguments: block["input"]?.fields.map { .object($0.filter { $0.value != .null }) } ?? .null
            )
        }
        let message = content.filter { $0["type"]?.text == "text" }.compactMap { $0["text"]?.text }.joined()
        return AskReply(items: [["role": "assistant", "content": .array(content)]], calls: calls, message: message)
    }
}

/// OpenAI-compatible Chat Completions: deltas of text, reasoning and tool calls (assembled by index) until
/// `[DONE]`. Reasoning goes back under the field the provider sent it in (DeepSeek's `reasoning_content`,
/// OpenRouter's `reasoning`), which it needs between tool calls.
struct ChatReader: AskReader {
    private struct Call {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private var text = ""
    private var reasoning: [String: String] = [:]
    private var calls: [Int: Call] = [:]
    private var finishReason: String?
    private var done = false

    mutating func read(_ event: AskEvent) throws(AskModelError) -> String {
        if event.data.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            done = true
            return ""
        }
        guard let data = JSONValue.parse(event.data) else { return "" }
        if let error = data["error"] {
            throw AskModelError(error["message"]?.text ?? error.text ?? "error")
        }
        guard let choice = data["choices"]?.items?.first else { return "" }
        if let reason = choice["finish_reason"]?.text { finishReason = reason }
        guard let delta = choice["delta"] else { return "" }
        for field in ["reasoning_content", "reasoning"] {
            if let piece = delta[field]?.text, !piece.isEmpty { reasoning[field, default: ""] += piece }
        }
        for (position, call) in (delta["tool_calls"]?.items ?? []).enumerated() {
            let index = call["index"]?.int ?? position
            var current = calls[index] ?? Call()
            if let id = call["id"]?.text, !id.isEmpty { current.id = id }
            if let name = call["function"]?["name"]?.text, !name.isEmpty { current.name = name }
            current.arguments += call["function"]?["arguments"]?.text ?? ""
            calls[index] = current
        }
        let piece = delta["content"]?.text ?? ""
        text += piece
        return piece
    }

    func reply() throws(AskModelError) -> AskReply {
        guard done || finishReason != nil else { throw AskModelError("the stream ended early") }
        if let finishReason, finishReason == "length" || finishReason == "content_filter" {
            throw AskModelError("stopped: \(finishReason)")
        }
        let ordered = calls.keys.sorted().compactMap { index in
            calls[index].map { call in (index, call) }
        }
        let toolCalls = ordered.map { index, call in
            AskToolCall(id: call.id.isEmpty ? "call_\(index)" : call.id, name: call.name, arguments: AskDialect.arguments(call.arguments))
        }
        var message: JSONValue = ["role": "assistant", "content": text.isEmpty ? .null : .string(text)]
        if !toolCalls.isEmpty {
            message.set("tool_calls", .array(zip(ordered, toolCalls).map { entry, call in
                ["id": .string(call.id), "type": "function", "function": ["name": .string(entry.1.name), "arguments": .string(entry.1.arguments.isEmpty ? "{}" : entry.1.arguments)]]
            }))
        }
        for (field, value) in reasoning { message.set(field, .string(value)) }
        return AskReply(items: [message], calls: toolCalls, message: text)
    }
}
