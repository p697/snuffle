import Foundation
import Testing
@testable import SnuffleKit

@Suite("问问: the question loop on the phone")
struct AskEngineTests {
    // MARK: Streams

    @Test func readsServerSentEvents() {
        let text = ": keepalive\r\nevent: response.output_text.delta\r\ndata: {\"delta\":\"a\"}\r\n\r\ndata: one\ndata: two\n\nevent: snuffle.done\ndata: {}"
        let events = AskEventParser.events(in: Array(text.utf8))
        #expect(events == [
            AskEvent(name: "response.output_text.delta", data: #"{"delta":"a"}"#),
            AskEvent(data: "one\ntwo"),
            AskEvent(name: "snuffle.done", data: "{}")
        ])
    }

    @Test func streamsTheAnswerFieldAsItIsWritten() {
        var text = AskAnswerText()
        let pieces = [#"{"ans"#, #"wer": "新增 58[1]\n"#, #"- 主要是 \"Andr"#, #"oid\" \ud83d"#, #"\ude00 中"#, #"\"#, #"n完", "cards":[{"label":"x"}]}"#]
        let shown = pieces.map { text.push($0) }
        #expect(shown.joined() == "新增 58[1]\n- 主要是 \"Android\" 😀 中\n完")
        // Nothing past the closing quote.
        #expect(shown.last == "\n完")
    }

    @Test func streamsAFencedOrPlainAnswerToo() {
        var fenced = AskAnswerText()
        #expect(["```json\n{\"answer\":\"hi", "\"}"].map { fenced.push($0) }.joined() == "hi")
        var plain = AskAnswerText()
        #expect(["  Users are ", "up.", "\n\n{\"answer\":\"Users"].map { plain.push($0) }.joined() == "Users are up.\n\n")
    }

    /// An `answer` call Claude wrote out as text shows only the answer inside it while it streams, as the message or
    /// inside the answer, however the stream is cut; text that only looks like the start of one shows whole.
    @Test func streamsOnlyTheAnswerOfACallWrittenOutAsText() throws {
        func streamed(_ message: String, by size: Int) -> String {
            var text = AskAnswerText()
            return stride(from: 0, to: message.count, by: size).map { text.push(String(message.dropFirst($0).prefix(size))) }.joined()
        }
        let calls = [
            "answer\n<invoke name=\"answer\">\n<parameter name=\"answer\">我想要微焦的。你呢？</parameter>\n<parameter name=\"followUps\">[\"辣的\"]</parameter>\n</invoke>\nal",
            "<answer>我想要微焦的。你呢？</answer>\n<parameter name=\"followUps\">[\"辣的\"]</parameter>"
        ]
        for call in calls {
            let inside = String(decoding: try JSONEncoder().encode(["answer": call]), as: UTF8.self)
            for message in [call, inside] {
                for size in [1, 4, 64] { #expect(streamed(message, by: size) == "我想要微焦的。你呢？") }
            }
        }
        for plain in ["answers vary by store.", "<3 thanks!"] {
            for size in [1, 4, 64] { #expect(streamed(plain, by: size) == plain) }
        }
    }

    @Test func dropsAnEmptyCodeBlockTheAnswerEndsWith() throws {
        func message(_ answer: String) throws -> String {
            String(decoding: try JSONEncoder().encode(["answer": answer]), as: UTF8.self)
        }
        func streamed(_ message: String, by size: Int) -> String {
            var text = AskAnswerText()
            return stride(from: 0, to: message.count, by: size).map { text.push(String(message.dropFirst($0).prefix(size))) }.joined()
        }
        let offer = "要不要我按天拆开看看？"
        for ending in ["```cards\n[{\"value\":12.8}]\n```", "```panels\n[{\"ref\":\"r2\"}]\n```", "```cards\n```", "```json\n{}\n```", " \n```\n[ ]\n```\n"] {
            let raw = try message(offer + "\n\n" + ending)
            #expect(AskAnswer.read(raw, pages: [:])?.answer == offer)
            // Never on screen, however the stream is cut.
            for size in [1, 4, 64] { #expect(streamed(raw, by: size) == offer) }
        }
        // Any other block, an empty one with text after it, and inline code stay.
        for kept in ["看这段：\n```swift\nlet a = 1\n```", "A\n```\n```\nB", "A\n\n`b`\n\nC"] {
            let raw = try message(kept)
            #expect(AskAnswer.read(raw, pages: [:])?.answer == kept)
            for size in [1, 4, 64] { #expect(streamed(raw, by: size) == kept) }
        }
    }

    // MARK: Answers

    @Test func readsTheFinalMessage() throws {
        let message = """
        ```json
        {"answer":"新增 **58**[1]，见 [这里](https://a.com)，另 77[2]，收入 12[3]。","cards":[
          {"label":"新增","value":58,"format":"count","currency":null,"previous":94,"previousLabel":"上 7 天","note":null,"source":"posthog","callId":"c1"},
          {"label":"","value":77,"format":"count","source":"posthog"},
          {"label":"收入","value":12,"format":"number","currency":"USD","source":"context","callId":"c9"}],
         "followUps":["a","","b","c","d"],
         "links":[{"title":"A","url":"https://a.com/x?utm_source=openai&id=1"},{"title":"B","url":"https://b.com"}]}
        ```
        """
        let answer = try #require(AskAnswer.read(message, pages: ["https://a.com/x?id=1": "Page A"]))
        #expect(answer.answer == "新增 58[1]，见 这里，另 77，收入 12[2]。")
        #expect(answer.cards.map(\.label) == ["新增", "收入"])
        #expect(answer.cards[1].format == "money")
        #expect(answer.cards[1].callId == "c9") // Preserve invalid context references for rejection during verification.
        #expect(answer.followUps == ["a", "b", "c"])
        #expect(answer.links == [AskLink(title: "A", url: "https://a.com/x?id=1")])
    }

    @Test func aMessageThatIsNotTheShapeIsAPlainAnswerOrNone() {
        #expect(AskAnswer.read("Users are up 12%.", pages: [:])?.answer == "Users are up 12%.")
        #expect(AskAnswer.read(#"{"answer":"cut o"#, pages: [:]) == nil)
        #expect(AskAnswer.read(#"{"answer":""}"#, pages: [:]) == nil)
        #expect(AskAnswer.read("  ", pages: [:]) == nil)
        // Text of its own, then the object.
        let both = AskAnswer.read("Mostly Android.\n\n{\"answer\":\"Android fell 29[1].\",\"cards\":[{\"label\":\"Android\",\"value\":29,\"format\":\"count\",\"source\":\"posthog\",\"callId\":\"c\"}],\"followUps\":[],\"links\":[]}", pages: [:])
        #expect(both?.answer == "Android fell 29[1].")
        #expect(both?.cards.count == 1)
    }

    // MARK: Requests

    @Test func eachAPIGetsItsOwnRequest() throws {
        let thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [AskHistoryTurn(question: "q0", answer: "a0")], tools: AskTools.all, locale: "zh-Hans", timeZone: "Asia/Tokyo")
        let responses = AskDialect.request(.responses, items: thread.items, tools: AskTools.all, final: false)
        #expect(responses["tool_choice"] == "auto")
        #expect(responses["input"]?.items?.count == 3)
        #expect(responses["input"]?.items?.last?["content"]?.items?.map { $0["text"]?.text ?? "" } == ["<context>\n{}\n</context>", "Locale zh-Hans. Device time zone Asia/Tokyo.", "Q"])
        let window = try #require(responses["tools"]?.items?.first { $0["name"] == "metric_window" })
        #expect(window["strict"] == true)
        #expect(window["parameters"]?["properties"]?["project"]?["type"] == ["string", "null"])
        #expect(window["parameters"]?["properties"]?["metric"]?["type"] == "string")
        let required = try #require(window["parameters"]?["required"]?.items).compactMap(\.text)
        let properties = try #require(window["parameters"]?["properties"]?.fields)
        #expect(Set(required) == Set(properties.keys))
        #expect(required.contains("groups") && required.contains("order_by"))
        #expect(window["parameters"]?["properties"]?["breakdown"]?["enum"]?.items?.last == .null)

        let messages = AskDialect.request(.messages, items: [], tools: AskTools.all, final: true)
        #expect(messages["tool_choice"] == ["type": "none"])
        let search = try #require(messages["tools"]?.items?.first { $0["name"] == "web_search" })
        #expect(search["input_schema"]?["required"] == ["query"])
        #expect(messages["output_config"]?["format"]?["schema"]?["properties"]?["answer"] != nil)
        #expect(messages["tools"]?.items?.contains { $0["name"]?.text == AskDialect.answerTool } == false)
        // The ordinary path keeps the streamed answer tool.
        let asking = AskDialect.request(.messages, items: [], tools: AskTools.all, final: false)
        #expect(asking["output_config"] == nil && asking["tool_choice"] == ["type": "auto"])
        let answerTool = try #require(asking["tools"]?.items?.last)
        #expect(answerTool["name"] == "answer" && answerTool["eager_input_streaming"] == true && answerTool["strict"] == true)
        #expect(asking["tools"]?.items?.dropLast().map { $0 } == messages["tools"]?.items)
        #expect(answerTool["input_schema"] == messages["output_config"]?["format"]?["schema"])
        // The provider validates this tool even on turns that do not change any notes.
        func checkType(_ schema: JSONValue) {
            if schema["enum"] != nil { #expect(schema["type"]?.items == nil) }
            if let fields = schema.fields { for value in fields.values { checkType(value) } }
            if let children = schema.items { for child in children { checkType(child) } }
        }
        checkType(try #require(answerTool["input_schema"]))
        let definition = try #require(answerTool["input_schema"]?["properties"]?["remember"]?["items"]?["properties"]?["definition"])
        #expect(definition["type"] == "string" && definition["enum"] == ["note", "event", "revenue"])
        #expect(answerTool["input_schema"]?["properties"]?["remember"]?["items"]?["properties"]?["quote"]?["type"] == "string")
        #expect(answerTool["input_schema"]?["properties"]?["remember"]?["items"]?["properties"]?["text"] == nil)
        let preference = #"{"answer":"OK","remember":[{"project":"all","definition":"note","quote":"use short replies"}]}"#
        let note = try #require(AskAnswer.read(preference, pages: [:])?.remember.first)
        #expect(note.definition == nil && note.isAnchored(in: "Please use short replies"))
        #expect(!note.isAnchored(in: "Please use long replies"))
        #expect(note.text == "use short replies")
        let unsupported = #"{"answer":"OK","remember":[{"text":"sample definition","project":null,"definition":"other","quote":"sample definition"}]}"#
        #expect(AskAnswer.read(unsupported, pages: [:])?.memoryRejected == true)

        let chat = AskDialect.request(.chat, items: [["role": "user", "content": "Q"]], tools: AskTools.all, final: false)
        #expect(chat["messages"]?.items?.first?["role"] == "system")
        #expect(chat["messages"]?.items?.first?["content"]?.text?.contains("\"answer\" first") == true)
        #expect(chat["tools"]?.items?.first?["function"]?["parameters"]?["required"] == [])

        let direct = AskDialect.direct(.responses, responses, model: "gpt-x")
        #expect(direct["model"] == "gpt-x" && direct["store"] == false && direct["stream"] == true)
        #expect(AskDialect.direct(.messages, messages, model: "claude-x")["max_tokens"] == 16_000)
        // Sorted keys: the same conversation is the same bytes.
        #expect(responses.json == AskDialect.request(.responses, items: thread.items, tools: AskTools.all, final: false).json)
    }

    @Test(arguments: [AskAPI.responses, .messages, .chat])
    func photosSurviveHistoryAndProtocolChangesWithoutEnteringCheckpoints(_ api: AskAPI) async throws {
        let old = Data("previous photo".utf8)
        let new = Data(repeating: 0xFA, count: 192 * 1024)
        let turnId = UUID()
        let start = AskThread(api: .responses, model: "official", question: "Compare these", context: "{}",
                              history: [.init(question: "First", answer: "OK", turnId: turnId)],
                              tools: AskTools.all, locale: nil, timeZone: nil)
        var thread = try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode(start)).restarted(in: api)
        #expect(thread.history.first?.turnId == turnId)
        let reply: [AskEvent] = switch api {
        case .responses: Responses.answer(["Blue"])
        case .messages: Messages.answer("Blue")
        case .chat: [AskEvent(data: #"{"choices":[{"delta":{"content":"Blue"},"finish_reason":"stop"}]}"#), AskEvent(data: "[DONE]")]
        }
        let model = ScriptedModel([reply])
        let answer = try await engine(model).answer(&thread, photos: [0: [old], 1: Array(repeating: new, count: 9)]) { _ in }
        #expect(answer.answer == "Blue")
        let request = try #require(model.requests.first)
        let items = try #require(request[api == .responses ? "input" : "messages"]?.items).filter { $0["role"] == "user" }
        #expect(items.count == 2)
        #expect(items.last?["content"]?.items?.suffix(9).allSatisfy { $0["text"] == nil } == true)
        #expect(request.wireData.count < 4 * 1024 * 1024)
        for (item, jpeg) in zip(items, [old, new]) {
            let parts = try #require(item["content"]?.items)
            #expect(parts.first?["text"] != nil)
            let image = try #require(parts.last)
            let dataURL: JSONValue = .string("data:image/jpeg;base64," + jpeg.base64EncodedString())
            switch api {
            case .responses: #expect(image == ["type": "input_image", "image_url": dataURL])
            case .messages: #expect(image == ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(jpeg.base64EncodedString())]])
            case .chat: #expect(image == ["type": "image_url", "image_url": ["url": dataURL]])
            }
        }
        #expect(request["tool_choice"] != "none")
        #expect(thread.characters < AskEngine.finalCharacters)
        #expect(try JSONEncoder().encode(thread).count < 10_000)
    }

    /// Photos sent without words reach the model as something shown, now and in a later turn's history: never an
    /// empty message, nor a request to read them.
    @Test(arguments: [AskAPI.responses, .messages, .chat])
    func photosWithoutWordsAreShownNotAsked(_ api: AskAPI) {
        let thread = AskThread(api: api, model: "official", question: "", context: "{}",
                               history: [.init(question: "", answer: "好可爱", turnId: UUID(), photoCount: 1)],
                               tools: AskTools.all, locale: "zh-Hans", timeZone: nil)
        let asked = thread.items.filter { $0["role"] == "user" }.map { String(decoding: $0.wireData, as: UTF8.self) }
        #expect(asked.count == 2)
        #expect(asked.allSatisfy { $0.contains("(A photo, no words.)") })
    }

    // MARK: Follow-ups

    /// A follow-up's request begins with the previous question's first request, its photo included, so the provider
    /// reads all of it from its cache; what has not changed since is not said again.
    @Test(arguments: [AskAPI.responses, .messages, .chat])
    func followUpsGoOnFromThePreviousRequest(_ api: AskAPI) async throws {
        let photo = Data("cat".utf8)
        var turns: [AskHistoryTurn] = []
        var previous: AskThread?
        var sent: [[JSONValue]] = []
        for (index, question) in ["看看这只猫", "它叫团子", "新增怎么样"].enumerated() {
            // As the app finds it: from disk.
            let kept = try previous.map { try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode($0)) }
            var thread = AskThread(api: api, model: "official", question: question, context: Self.context(now: "10:0\(index)"), memory: "- 喜欢简短",
                                   history: turns, previous: kept, tools: AskTools.all, locale: "zh-Hans", timeZone: "Asia/Shanghai")
            let reply: [AskEvent] = switch api {
            case .responses: Responses.answer(["答\(index)"])
            case .messages: Messages.answer("答\(index)")
            case .chat: [AskEvent(data: #"{"choices":[{"delta":{"content":"答\#(index)"},"finish_reason":"stop"}]}"#), AskEvent(data: "[DONE]")]
            }
            let model = ScriptedModel([reply])
            // The photo stays with the first question, wherever it is in the conversation.
            _ = try await engine(model).answer(&thread, photos: [0: [photo]]) { _ in }
            let request = try #require(model.requests.first)
            sent.append(try #require(request[api == .responses ? "input" : "messages"]?.items).filter { $0["role"] != "system" })
            turns.append(AskHistoryTurn(question: question, answer: "答\(index)", turnId: UUID(), photoCount: index == 0 ? 1 : nil))
            previous = thread
        }
        #expect(sent.map(\.count) == [1, 3, 5])
        #expect(Array(sent[1].prefix(sent[0].count)) == sent[0])
        #expect(Array(sent[2].prefix(sent[1].count)) == sent[1])
        let followUp = Self.text(sent[2][4])
        #expect(followUp.contains(#"{"now":"2026-12-06T10:02:00Z","unchanged":true}"#))
        #expect(!followUp.contains("numbers") && !followUp.contains("<memory>") && !followUp.contains("Locale"))
        #expect(followUp.hasSuffix("新增怎么样"))
    }

    /// What changed since the previous question is said in full: new numbers, notes gone, another time zone.
    @Test func aFollowUpSaysWhatChanged() throws {
        let first = AskThread(api: .messages, model: "official", question: "Q1", context: Self.context(now: "10:00"), memory: "- 喜欢简短",
                              history: [], tools: AskTools.all, locale: "zh-Hans", timeZone: "Asia/Shanghai")
        let history = [AskHistoryTurn(question: "Q1", answer: "A1", turnId: UUID())]
        let changed = AskThread(api: .messages, model: "official", question: "Q2", context: Self.context(now: "10:05", users: 60), memory: nil,
                                history: history, previous: first, tools: AskTools.all, locale: "zh-Hans", timeZone: "Asia/Tokyo")
        #expect(changed.items.count == 3)
        let opening = Self.text(changed.items[2])
        #expect(opening.contains(#""numbers":[60]"#) && !opening.contains("unchanged"))
        #expect(!opening.contains("<memory>"))
        #expect(!changed.items.map(Self.text).joined().contains("喜欢简短"))
        #expect(opening.contains("Locale zh-Hans. Device time zone Asia/Tokyo."))
    }

    /// Past twelve earlier turns the older half goes at once, and the next question says everything again, since
    /// what it would point back to may have gone.
    @Test func longConversationsLoseTheirOlderHalfAtOnce() throws {
        var turns: [AskHistoryTurn] = []
        var threads: [AskThread] = []
        for index in 0...13 {
            let thread = AskThread(api: .responses, model: "official", question: "Q\(index)", context: Self.context(now: "10:\(10 + index)"),
                                   history: Array(turns.suffix(AskThread.maxHistory)), previous: threads.last, tools: AskTools.all, locale: "en", timeZone: "UTC")
            if let last = threads.last, thread.history.count == last.history.count + 1 {
                #expect(Array(thread.items.prefix(last.history.count * 2 + 1)) == Array(last.items.prefix(last.history.count * 2 + 1)))
            }
            threads.append(thread)
            turns.append(AskHistoryTurn(question: "Q\(index)", answer: "A\(index)", turnId: UUID()))
        }
        #expect(threads.map(\.history.count) == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 6])
        let cut = threads[13]
        #expect(cut.history.map(\.question) == ["Q7", "Q8", "Q9", "Q10", "Q11", "Q12"])
        #expect(cut.items[0] == threads[7].items[threads[7].history.count * 2], "the turns kept are as they were sent")
        #expect(Self.text(cut.items[12]).contains("numbers"))
        // Unchanged numbers just before the cut were not said again.
        #expect(Self.text(threads[12].items[24]).contains("unchanged"))
    }

    /// A conversation too long in characters keeps only its newest turns that fit in half of them.
    @Test func historyKeepsToItsCharacters() {
        let big = String(repeating: "x", count: 45_000)
        var turns: [AskHistoryTurn] = []
        var previous: AskThread?
        for index in 0...3 {
            let thread = AskThread(api: .messages, model: "official", question: "Q\(index)", context: "{}", attached: big,
                                   history: turns, previous: previous, tools: AskTools.all, locale: nil, timeZone: nil)
            turns.append(AskHistoryTurn(question: "Q\(index)", answer: "A\(index)", turnId: UUID()))
            previous = thread
        }
        #expect(previous?.history.map(\.question) == ["Q2"])
        #expect((previous?.characters ?? 0) < AskThread.historyCharacters + 50_000)
    }

    @Test func matchingAPIsCannotCarryOldPhotosOrEvidenceAcrossRecipients() throws {
        let first = Data([1]), second = Data([2])
        let old = AskHistoryTurn(question: "private-photo", answer: "old-answer", turnId: UUID(), photoCount: 1)
        for api in [AskAPI.messages, .responses, .chat] {
            var previous = AskThread(api: api, model: "same-name", question: old.question, context: "prior-input",
                                     history: [], tools: [], locale: "en", timeZone: nil, destination: first)
            previous.steps = [.init(callId: "private-read", name: "reviews", arguments: [:], output: "prior-output")]
            func follow(_ destination: Data?) -> AskThread {
                AskThread(api: api, model: "same-name", question: "new-question", context: "new-input",
                          history: [old], previous: previous, tools: [], locale: "en", timeZone: nil, destination: destination)
            }
            let retained = follow(first)
            #expect(retained.history.first?.photoCount == 1)
            #expect(retained.restarted(in: .responses).destination == first)
            let changed = follow(second)
            #expect(changed.history.isEmpty && changed.earlier == nil && changed.origins == nil)
            let body = AskDialect.request(api, items: changed.items, tools: [], final: false).json
            for old in ["private-photo", "old-answer", "prior-input", "prior-output"] {
                #expect(!body.contains(old))
            }
            #expect(body.contains("new-question"))
            let persisted = try JSONEncoder().encode(changed)
            #expect(try JSONDecoder().decode(AskThread.self, from: persisted).destination == second)
            previous.destination = nil
            #expect(follow(first).history.isEmpty)
        }
    }

    /// Without the previous question's conversation as it was (another API, a turn answered in between, a thread
    /// from before turns were named), the conversation begins afresh: plain earlier turns and everything said.
    @Test func aConversationThatDoesNotMatchBeginsAfresh() {
        func asked(_ question: String, history: [AskHistoryTurn], previous: AskThread? = nil, api: AskAPI = .responses) -> AskThread {
            AskThread(api: api, model: "official", question: question, context: Self.context(now: "10:00"),
                      history: history, previous: previous, tools: AskTools.all, locale: "en", timeZone: "UTC")
        }
        let (zero, one, two) = (AskHistoryTurn(question: "Q0", answer: "A0", turnId: UUID()), AskHistoryTurn(question: "Q1", answer: "A1", turnId: UUID()),
                                AskHistoryTurn(question: "Q2", answer: "A2", turnId: UUID()))
        // Q1 was still running when Q2 was asked.
        let cases = [
            (asked("Q1", history: [zero]), [zero, one], AskAPI.messages),
            (asked("Q2", history: [zero]), [zero, one, two], .responses),
            (asked("Q1", history: []), [AskHistoryTurn(question: "Q1", answer: "A1")], .responses)
        ]
        for (previous, history, api) in cases {
            let thread = asked("Q3", history: history, previous: previous, api: api)
            #expect(thread.items.count == history.count * 2 + 1)
            #expect(thread.items[0]["content"]?.text == history[0].question)
            #expect(Self.text(thread.items.last!).contains("numbers"))
        }
    }

    /// One question run to its answer after one read, as the app keeps it, and its turn.
    private func asked(
        _ question: String, api: AskAPI, after turns: [AskHistoryTurn] = [], previous: AskThread? = nil, model name: String = "official",
        tools: [ToolSpec] = AskTools.all, reads: Int = 1, answer: String, photo: (turn: UUID?, jpeg: Data)? = nil, attached: String? = nil,
        visual: AskVisual? = nil
    ) async throws -> (thread: AskThread, turn: AskHistoryTurn, requests: [JSONValue]) {
        let kept = try previous.map { try JSONDecoder().decode(AskThread.self, from: JSONEncoder().encode($0)) }
        var thread = AskThread(api: api, model: name, question: question, context: Self.context(now: "10:00"), attached: attached,
                               history: turns, previous: kept, tools: tools, locale: "zh-Hans", timeZone: "Asia/Shanghai")
        let id = "\(question)-\(thread.items.count)"
        let calls: [[AskEvent]] = (0..<reads).map { read in
            switch api {
            case .messages: Messages.toolUse(id: "\(id)-\(read)", name: "metric_window", json: [#"{"metric":"event","event":"\#(question)\#(read)"}"#])
            case .responses: Responses.toolCall(id: "\(id)-\(read)", name: "metric_window", arguments: #"{"metric":"event","event":"\#(question)\#(read)"}"#)
            case .chat: [AskEvent(data: #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"\#(id)-\#(read)","function":{"name":"metric_window","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#), AskEvent(data: "[DONE]")]
            }
        }
        let answered: [AskEvent] = switch api {
        case .messages: Messages.toolUse(id: "\(id)-answer", name: "answer", json: [answer])
        case .responses: Responses.answer([answer])
        case .chat: [AskEvent(data: (["choices": [["delta": ["content": .string(answer)], "finish_reason": "stop"]]] as JSONValue).json), AskEvent(data: "[DONE]")]
        }
        let model = ScriptedModel(calls + [answered])
        // As the app finds photos: by turn, this question's after the earlier ones.
        let index = photo.flatMap { photo in photo.turn.map { id in thread.history.firstIndex { $0.turnId == id } } ?? thread.history.count }
        _ = try await engine(model, visual: visual).answer(&thread, photos: index.map { [$0: [photo!.jpeg]] } ?? [:]) { _ in }
        let turn = AskHistoryTurn(question: question, answer: AskAnswer.read(answer, pages: [:])?.answer ?? answer, turnId: UUID(),
                                  photoCount: photo != nil && photo?.turn == nil ? 1 : nil)
        return (thread, turn, model.requests)
    }

    @Test(arguments: [AskAPI.messages, .responses])
    func aFollowUpCanCiteAnEarlierChartWithoutRereadingIt(_ api: AskAPI) async throws {
        let chart = AskVisual(kind: .trend, points: (1...7).map { .init(label: String($0), value: Double($0)) })
        let first = try await asked("Q1", api: api, answer: Self.said("A1"), visual: chart)
        let id = try #require(first.thread.steps.first?.callId)
        var history = [first.turn]
        var previous = first.thread
        for (index, marker) in ["r1", id, "r1"].enumerated() {
            let text = Self.said("Trend\\n[[\(marker)]]")
            let turn = try await asked("Next\(index)", api: api, after: history, previous: previous, reads: 0, answer: text)
            let answer = try #require(AskAnswer.read(text, pages: [:])).verified(in: turn.thread)
            #expect(turn.thread.steps.isEmpty && turn.thread.calls == 1)
            #expect(answer.charts == [id] && answer.answer == "Trend\n[[chart1]]")
            #expect(turn.thread.citedEarlier(by: answer)[id]?.turnId == first.turn.turnId)
            #expect(turn.thread.citedEarlier(by: AskAnswer(answer: "Plain")).isEmpty)
            var expired = turn.thread
            expired.earlier = nil
            #expect(expired.charts.isEmpty)
            #expect(expired.citedEarlier(by: answer).isEmpty)
            history.append(turn.turn)
            previous = turn.thread
        }
        #expect(previous.restarted(in: .chat).charts.isEmpty)
    }

    private static func said(_ text: String, citing callId: String? = nil) -> String {
        let cards = callId.map { #"[{"label":"新增","value":58,"format":"count","currency":null,"previous":94,"previousLabel":null,"note":null,"source":"posthog","callId":"\#($0)"}]"# } ?? "[]"
        return #"{"answer":"\#(text)","cards":\#(cards),"reviews":[],"followUps":[],"links":[],"mood":"neutral","remember":[],"forget":[]}"#
    }

    /// A follow-up goes on from the previous question's whole conversation, its reads and its answer included, so
    /// the model sees what was read and the provider reads all of it from its cache: the follow-up's first request
    /// begins with the previous question's last one and its reply. The answer may cite what was read before, and
    /// results go on being named where the earlier ones stopped.
    @Test(arguments: [AskAPI.messages, .responses])
    func aFollowUpKeepsWhatThePreviousQuestionRead(_ api: AskAPI) async throws {
        let first = try await asked("Q1", api: api, answer: Self.said("新增 58。"))
        let firstCall = try #require(first.thread.steps.first?.callId)
        let second = try await asked("Q2", api: api, after: [first.turn], previous: first.thread, answer: Self.said("还是 58。", citing: firstCall))
        let key = api == .responses ? "input" : "messages"
        let before = try #require(first.requests.last?[key]?.items) + first.thread.items.suffix(1)
        let sent = try #require(second.requests.first?[key]?.items)
        #expect(Array(sent.prefix(before.count)) == before)
        let opening = try #require(second.thread.openings?.last)
        #expect(second.thread.openings?.first == 0 && second.thread.items[opening]["role"] == "user")
        #expect(Self.text(second.thread.items[opening]).hasSuffix("Q2"))
        if api == .messages {
            // The answer tool's call is closed by the next message, as Anthropic requires, and the thinking stays.
            let parts = try #require(second.thread.items[opening]["content"]?.items)
            #expect(parts.first?["type"] == "tool_result" && parts.first?["content"] == "Shown.")
            #expect(parts.first?["tool_use_id"] == first.thread.items.last?["content"]?.items?.last?["id"])
            #expect(sent.contains { $0["content"]?.items?.contains { $0["type"] == "thinking" } == true })
        } else {
            #expect(sent.contains { $0["type"] == "reasoning" } && opening == before.count)
        }
        #expect(second.thread.earlier == first.thread.outputs)
        #expect(second.thread.origin(of: firstCall) == first.turn.turnId)
        #expect(second.thread.origins?[firstCall]?.source == .posthog)
        #expect(second.thread.steps.count == 1 && second.thread.resultName(0) == "r2")
        let answer = try #require(AskAnswer.read(Self.said("还是 58。", citing: firstCall), pages: [:]))
            .verified(in: second.thread)
        #expect(answer.cards.map(\.callId) == [firstCall])
        // A third question names after both.
        let third = try await asked("Q3", api: api, after: [first.turn, second.turn], previous: second.thread, answer: Self.said("好。"))
        #expect(third.thread.openings?.count == 3 && third.thread.resultName(0) == "r3")
        #expect(Set(third.thread.earlier?.keys ?? [:].keys) == Set(first.thread.outputs.keys).union(second.thread.outputs.keys))
    }

    /// What the model thought is bound to the conversation exactly as it was sent, instructions, tools, model and
    /// photos included: when any of them changes it all goes, and the rest stays as it was.
    @Test(arguments: [AskAPI.messages, .responses])
    func thinkingGoesWhenWhatItWasWrittenWithChanges(_ api: AskAPI) async throws {
        let photo = Data("cat".utf8)
        let first = try await asked("Q1", api: api, answer: Self.said("新增 58。"), photo: (turn: nil, jpeg: photo))
        func thinks(_ items: [JSONValue]) -> Bool {
            items.contains { $0["type"] == "reasoning" || $0["content"]?.items?.contains { $0["type"] == "thinking" } == true }
        }
        let key = api == .responses ? "input" : "messages"
        func sentBefore(_ run: (thread: AskThread, turn: AskHistoryTurn, requests: [JSONValue])) -> [JSONValue] {
            Array((run.requests.first?[key]?.items ?? []).prefix(run.thread.openings!.last!))
        }
        #expect(first.thread.bound != nil)
        let same = try await asked("Q2", api: api, after: [first.turn], previous: first.thread, answer: Self.said("好。"), photo: (turn: first.turn.turnId, jpeg: photo))
        #expect(thinks(sentBefore(same)))
        let changes: [(String, [ToolSpec], (turn: UUID?, jpeg: Data)?)] = [
            ("anthropic:other", AskTools.all, (turn: first.turn.turnId, jpeg: photo)),
            ("official", Array(AskTools.all.dropLast()), (turn: first.turn.turnId, jpeg: photo)),
            ("official", AskTools.all, nil)
        ]
        for (model, tools, shown) in changes {
            let changed = try await asked("Q2", api: api, after: [first.turn], previous: first.thread, model: model, tools: tools, answer: Self.said("好。"), photo: shown)
            let sent = sentBefore(changed)
            #expect(!sent.isEmpty && !thinks(sent))
            #expect(changed.thread.earlier == first.thread.outputs)
            for opening in changed.thread.openings ?? [] { #expect(changed.thread.items[opening]["role"] == "user") }
            #expect(Self.text(changed.thread.items[changed.thread.openings![0]]).hasSuffix("Q1"))
            #expect(Self.text(changed.thread.items[changed.thread.openings!.last!]).hasSuffix("Q2"))
        }
        // A service connected within the question: its earlier thinking was written with the tools before.
        var connected = first.thread
        connected.bound = nil
        let after = try await asked("Q2", api: api, after: [first.turn], previous: connected, answer: Self.said("好。"), photo: (turn: first.turn.turnId, jpeg: photo))
        #expect(!thinks(sentBefore(after)))
    }

    /// An OpenAI-compatible endpoint, and a question answered without a call (a brief written by rules), go on from
    /// the question with its answer as plain text.
    @Test func chatAndUnansweredThreadsKeepTheAnswerAsText() async throws {
        let chat = try await asked("Q1", api: .chat, answer: Self.said("新增 58。"))
        let next = AskThread(api: .chat, model: "official", question: "Q2", context: chat.thread.context, history: [chat.turn], previous: chat.thread,
                             tools: AskTools.all, locale: nil, timeZone: nil)
        #expect(next.items.count == 3 && next.items[1] == ["role": "assistant", "content": "新增 58。"] && next.openings == [0, 2])
        #expect(next.earlier == nil && next.resultName(0) == "r1")
        let brief = AskThread(api: .messages, model: "official", question: "Q1", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let turn = AskHistoryTurn(question: "Q1", answer: "Brief", turnId: UUID())
        let after = AskThread(api: .messages, model: "official", question: "Q2", context: "{}", history: [turn], previous: brief,
                              tools: AskTools.all, locale: nil, timeZone: nil)
        #expect(after.items.count == 3 && after.items[1] == ["role": "assistant", "content": "Brief"])
    }

    /// Photos are found by where their turn opens, however long the turns before it are; and after older turns go,
    /// the kept turns are as they were sent, the first without results for calls that went, and what they read is
    /// still citable while the reads are there.
    @Test func longConversationsKeepWholeTurnsAndTheirPhotos() async throws {
        let photo = Data("cat".utf8)
        let big = String(repeating: "x", count: 30_000)
        var turns: [AskHistoryTurn] = []
        var runs: [(thread: AskThread, turn: AskHistoryTurn, requests: [JSONValue])] = []
        for index in 0...5 {
            // Q1 has the photo, and later questions send it with Q1 while Q1 is kept.
            let shown = index == 1 ? (turn: nil, jpeg: photo) : index > 1 ? (turn: turns[1].turnId, jpeg: photo) : nil
            let run = try await asked("Q\(index)", api: .messages, after: turns, previous: runs.last?.thread, reads: index % 2 + 1,
                                      answer: Self.said("A\(index)"), photo: shown, attached: big)
            runs.append(run)
            turns.append(run.turn)
        }
        // Past the characters the conversation keeps half of them, so the next questions go on before another cut.
        #expect(runs.map(\.thread.history.count) == [0, 1, 2, 3, 1, 2])
        for run in runs {
            let thread = run.thread
            #expect(thread.openings?.count == thread.history.count + 1)
            for opening in thread.openings ?? [] { #expect(thread.items[opening]["role"] == "user") }
            #expect(thread.characters < AskThread.historyCharacters + 80_000)
            // The photo is on Q1's question in every request that holds it, and nowhere else.
            let withPhoto = (run.requests.first?["messages"]?.items ?? []).filter { $0["content"]?.items?.contains { $0["type"] == "image" } == true }
            #expect(withPhoto.map { Self.text($0).hasSuffix("Q1") } == (thread.history.contains { $0.question == "Q1" } || thread.question == "Q1" ? [true] : []))
        }
        let cut = runs[4].thread
        #expect(cut.history.map(\.question) == ["Q3"])
        #expect(cut.items[0]["content"]?.items?.contains { $0["type"] == "tool_result" } == false)
        #expect(Self.text(cut.items[0]).hasSuffix("Q3"))
        let kept = cut.items.prefix(cut.openings!.last!)
        #expect(!kept.contains { $0["content"]?.items?.contains { $0["type"] == "thinking" } == true })
        #expect(cut.earlier == runs[3].thread.outputs)
        #expect(Set(cut.origins?.keys ?? [:].keys) == Set(runs[3].thread.outputs.keys))
        #expect(cut.origin(of: runs[0].thread.steps[0].callId) == nil)
        // After the cut the conversation goes on as it was sent: Q5 begins with Q4's last request and its reply.
        let q4 = (runs[4].requests.last?["messages"]?.items ?? []) + runs[4].thread.items.suffix(1)
        let q5 = runs[5].requests.first?["messages"]?.items ?? []
        #expect(q4.count > 1 && Array(q5.prefix(q4.count)) == q4)
    }

    /// A last turn longer than the conversation may keep begins the next question afresh, its answer as text; a
    /// thread from before turns' openings were kept goes on as it did.
    @Test func aTurnTooLongAndAnOldThreadStillGoOn() async throws {
        let big = String(repeating: "x", count: AskThread.historyCharacters)
        let huge = try await asked("Q1", api: .messages, answer: Self.said("A1"), attached: big)
        let next = AskThread(api: .messages, model: "official", question: "Q2", context: huge.thread.context, history: [huge.turn], previous: huge.thread,
                             tools: AskTools.all, locale: nil, timeZone: nil)
        #expect(next.items.count == 3 && next.items[1] == ["role": "assistant", "content": "A1"] && next.earlier == nil)
        var old = try await asked("Q1", api: .responses, answer: Self.said("A1")).thread
        old.openings = nil
        old.items = Array(old.items.prefix(1))
        let after = AskThread(api: .responses, model: "official", question: "Q2", context: old.context,
                              history: [AskHistoryTurn(question: "Q1", answer: "A1", turnId: UUID())], previous: old,
                              tools: AskTools.all, locale: nil, timeZone: nil)
        #expect(after.items.count == 3 && after.items[0] == old.items[0] && after.openings == [0, 2])
    }

    private static func context(now time: String, users: Int = 58) -> String {
        #"{"now":"2026-12-06T\#(time):00Z","projects":[{"id":"a1b2c3d4","numbers":[\#(users)]}]}"#
    }

    /// A user message's words, whichever API it is in.
    private static func text(_ item: JSONValue) -> String {
        item["content"]?.text ?? item["content"]?.items?.compactMap { $0["text"]?.text }.joined(separator: "\n") ?? ""
    }

    // MARK: The loop

    @Test(arguments: [AskAPI.messages, .responses])
    func memoryExcerptsAreValidatedOnlyOnThePhoneAndNeverReplayed(_ api: AskAPI) async throws {
        let message = #"{"answer":"Saved.","remember":[{"text":"activation means board_open","project":null,"definition":"event","quote":"remember activation means board_open"}]}"#
        let model = ScriptedModel([api == .messages ? Messages.answerTool(id: "m", json: message) : Responses.answer([message])])
        let question = "Please remember activation means board_open"
        var thread = AskThread(api: api, model: "test", question: question, context: "{}", history: [], tools: [], locale: nil, timeZone: nil)
        let answer = try await engine(model).answer(&thread) { _ in }
        #expect(answer.remember.first?.isAnchored(in: question) == true)
        #expect(answer.remember.first?.definition == .event)
        #expect(thread.hasAnswer)
        let saved = try JSONEncoder().encode(thread)
        let reloaded = try JSONDecoder().decode(AskThread.self, from: saved)
        #expect(reloaded.hasAnswer)
        let last = try #require(reloaded.items.last)
        #expect(last.json.contains("Saved."))
        #expect(!last.json.contains("board_open") && !last.json.contains("quote"))
        #expect(!String(decoding: try JSONEncoder().encode(answer), as: UTF8.self).contains("quote"))
    }

    @Test func responsesCallsAToolThenAnswersWithCheckedCards() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "call_1", name: "metric_window", arguments: #"{"metric":"new_users","project":null,"window":"last_7_days"}"#),
            Responses.answer([#"{"answer":"新增 58[1]，"#, #"另 77[2]。","cards":["#, card(58, callId: "call_1") + "," + card(77, callId: "call_1"), #"],"followUps":[],"links":[]}"#])
        ])
        var thread = AskThread(api: .responses, model: "official", question: "新增怎么样", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var progress: [String] = []
        let answer = try await engine(model).answer(&thread) { event in
            switch event {
            case .calling: progress.append("call")
            case .figures(let figures): progress.append("figures:\(figures.count)")
            case .text(let text): progress.append("text:\(text)")
            case .tools(let calls): progress.append("tools:\(calls.map(\.name).joined())")
            case .result(let result): progress.append("result:\(result.callId)=\(result.name ?? "")")
            case .stepped: progress.append("stepped")
            }
        }
        #expect(answer.answer == "新增 58[1]，另 77。")
        #expect(answer.cards.map(\.value) == [58])
        #expect(progress == ["call", "tools:metric_window", "result:call_1=r1", "stepped", "call", "figures:0", "text:新增 58[1]，", "text:另 77[2]。"])
        #expect(thread.calls == 2)
        #expect(thread.steps.map(\.arguments) == [["metric": "new_users", "window": "last_7_days"]])
        #expect(thread.items.compactMap { $0["type"]?.text } == ["reasoning", "function_call", "function_call_output", "message"])
        let second = model.requests[1]
        #expect(second["input"]?.items?.contains { $0["type"] == "reasoning" && $0["encrypted_content"] == "enc" } == true)
        #expect(second["input"]?.items?.first { $0["type"] == "function_call_output" }?["output"] == .string(Self.output))
    }

    @Test func aResultTheAppCanDrawIsNamedAndTheAnswerPointsAtIt() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "call_1", name: "metric_daily", arguments: #"{"metric":"new_users"}"#),
            Responses.answer([#"{"answer":"在涨。","cards":[],"charts":["r1","r9","call_1"],"followUps":[],"links":[]}"#])
        ])
        let trend = AskVisual(kind: .trend, points: [.init(label: "2026-12-01", value: 3), .init(label: "2026-12-02", value: 5), .init(label: "2026-12-03", value: 8)])
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in AskToolResult(callId: call.id, output: Self.output, title: call.name, visual: trend) },
            search: { _ in [] }
        )
        var thread = AskThread(api: .responses, model: "official", question: "新增怎么样", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let answer = try await engine.answer(&thread) { _ in }
        #expect(answer.charts == ["call_1"], "r1 and its call id name the same result; r9 names none")
        let output = model.requests[1]["input"]?.items?.first { $0["type"] == "function_call_output" }?["output"]?.text
        #expect(output?.hasPrefix(#"{"chart":"r1","#) == true)
        #expect(thread.steps.first?.visual == trend)
    }

    @Test func aKeptChartReadsBackWithItsShape() throws {
        let cohorts = InsightResult.Retention(period: "Week", rows: [.init(date: InsightResult.day("2026-11-09"), size: 40, rates: [1, 0.3, nil])], mean: [1, 0.3, nil])
        let visual = try #require(AskVisual.retention(cohorts))
        #expect(try JSONDecoder().decode(AskVisual.self, from: JSONEncoder().encode(visual)) == visual)
        // A chart kept by a build before funnels and retention.
        let old = try JSONDecoder().decode(AskVisual.self, from: Data(#"{"kind":"bars","points":[{"label":"ios","value":3}],"money":false,"partialLast":false}"#.utf8))
        #expect(old.funnel == nil && old.retention == nil && old.ratings == nil && old.points.count == 1)
        #expect(AskVisual.funnel(["a", "b"], people: [0, 0]) == nil, "nobody started")
        let ratings = try #require(AskVisual.ratings([.init(platform: .googlePlay, shown: ShownRating(rating: 4.4, count: 900, stars: [1, 1, 2, 10, 30], country: "us"))]))
        #expect(try JSONDecoder().decode(AskVisual.self, from: JSONEncoder().encode(ratings)) == ratings)
        #expect(AskVisual.ratings([.init(platform: .appStore, shown: ShownRating())]) == nil, "no store has a rating")
    }

    @Test func reviewsAResultListsAreNamedAndTheAnswerShowsThem() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "call_1", name: "reviews", arguments: #"{"stars":[1]}"#),
            Responses.answer([#"{"answer":"都在说闪退。","cards":[],"charts":[],"reviews":[{"review":"r1.2","reply":"Sorry, 2.4.2 fixes it."},{"review":"call_1.1","reply":null},{"review":"r1.9","reply":null}],"followUps":[],"links":[]}"#])
        ])
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in AskToolResult(callId: call.id, output: Self.output, title: call.name, items: AskItems(.review, ids: ["app_store:7", "google_play:8"])) },
            search: { _ in [] }
        )
        var thread = AskThread(api: .responses, model: "official", question: "差评说什么", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let answer = try await engine.answer(&thread) { _ in }
        #expect(answer.reviews == [AskReviewPick(review: "google_play:8", reply: "Sorry, 2.4.2 fixes it."), AskReviewPick(review: "app_store:7")], "r1.9 names no review")
        let output = model.requests[1]["input"]?.items?.first { $0["type"] == "function_call_output" }?["output"]?.text
        #expect(output?.hasPrefix(#"{"ref":"r1","#) == true)
    }

    @Test func reviewsWithRatingsAreNamedForBoth() async throws {
        let ratings = AskVisual.ratings([.init(platform: .appStore, shown: ShownRating(rating: 4.6, count: 1369, stars: [38, 24, 58, 238, 1011]))])
        let model = ScriptedModel([
            Responses.toolCall(id: "call_1", name: "reviews", arguments: "{}"),
            Responses.answer([#"{"answer":"4.6 分。","cards":[],"charts":["r1"],"reviews":[{"review":"r1.1","reply":null}],"followUps":[],"links":[]}"#])
        ])
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in AskToolResult(callId: call.id, output: Self.output, title: call.name, visual: ratings, items: AskItems(.review, ids: ["app_store:7"])) },
            search: { _ in [] }
        )
        var thread = AskThread(api: .responses, model: "official", question: "评分怎么样", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let answer = try await engine.answer(&thread) { _ in }
        #expect(answer.charts == ["call_1"] && answer.reviews == [AskReviewPick(review: "app_store:7")])
        let output = model.requests[1]["input"]?.items?.first { $0["type"] == "function_call_output" }?["output"]?.text
        #expect(output?.hasPrefix(#"{"chart":"r1","ref":"r1","#) == true)
    }

    @Test func outputLimitIncludesAliasesAndCountsUTF16BeforeShowingItems() async throws {
        let ratings = AskVisual.ratings([.init(platform: .appStore, shown: ShownRating(rating: 4, count: 9))])
        let ids = AskItems(.review, ids: ["app_store:7"])
        let cap = AskToolResult.maxOutput
        let room = AskVisual.contentLimit(cap, visual: ratings, items: ids, name: "r1")
        let mask = #"{"body":""}"#
        for size in [room, room + 1, cap + 1] {
            let count = size - mask.utf16.count
            let value = String(repeating: "🐈", count: count / 2) + String(repeating: "x", count: count % 2)
            let output = #"{"body":"\#(value)"}"#
            let model = ScriptedModel([
                Responses.toolCall(id: "call", name: "reviews", arguments: "{}"),
                Responses.answer([#"{"answer":"Done","charts":["r1"],"reviews":[{"review":"r1.1","reply":null}]}"#])
            ])
            let engine = AskEngine(send: { _, request in model.send(request) }, run: { call in
                AskToolResult(callId: call.id, output: output, title: call.name, visual: ratings, items: ids)
            }, search: { _ in [] })
            var thread = AskThread(api: .responses, model: "official", question: "Reviews", context: "{}", history: [],
                                   tools: AskTools.all, locale: nil, timeZone: nil)
            var delivered: AskToolResult?
            let answer = try await engine.answer(&thread) { if case .result(let read) = $0 { delivered = read } }
            let sent = try #require(model.requests[1]["input"]?.items?.first { $0["type"] == "function_call_output" }?["output"]?.text)
            if size == room {
                #expect(sent.utf16.count == cap && delivered?.items == ids && answer.reviews.count == 1)
            } else {
                #expect(JSONValue.parse(sent)?["error"] == "too_large")
                #expect(delivered?.items == nil && delivered?.visual == nil)
                #expect(answer.reviews.isEmpty && answer.charts.isEmpty)
            }
        }
    }

    @Test func messagesKeepsThinkingAndSearchesTheWeb() async throws {
        let model = ScriptedModel([
            Messages.toolUse(id: "toolu_1", name: "web_search", json: [#"{"query": "app"#, #" benchmarks"}"#]),
            Messages.answer(#"{"answer":"Median 40%[1].","cards":[{"label":"Median","value":40,"format":"percent","source":"web"}],"followUps":[],"links":[{"title":"Bench","url":"https://example.com/a?id=1&utm_medium=x"},{"title":"Other","url":"https://other.com"}]}"#)
        ])
        let searched = SearchLog()
        var thread = AskThread(api: .messages, model: "official", question: "benchmarks?", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let answer = try await engine(model, search: { query in
            await searched.add(query)
            return [AskWebPage(title: "Bench", url: "https://example.com/a?utm_source=x&id=1", text: "Median retention 40%.")]
        }).answer(&thread) { _ in }
        #expect(await searched.queries == ["app benchmarks"])
        #expect(answer.links == [AskLink(title: "Bench", url: "https://example.com/a?id=1")])
        #expect(answer.cards.count == 1)
        let assistant = try #require(thread.items[1]["content"]?.items)
        #expect(assistant.map { $0["type"]?.text } == ["thinking", "tool_use"])
        #expect(assistant[0]["signature"] == "sig1sig2" && assistant[0]["thinking"] == "hmm")
        #expect(assistant[1]["input"] == ["query": "app benchmarks"])
        let result = try #require(thread.items[2]["content"]?.items?.first)
        #expect(result["type"] == "tool_result" && result["tool_use_id"] == "toolu_1")
        #expect(result["content"]?.text?.contains("Median retention 40%.") == true)
    }

    @Test func messagesAnswersThroughTheAnswerToolAsItIsWritten() async throws {
        let json = #"{"answer":"新增 58[1]。","cards":[\#(card(58, callId: "toolu_1"))],"reviews":[],"followUps":["Why?"],"links":[],"mood":"glad","remember":[],"forget":[]}"#
        let pieces = stride(from: 0, to: json.count, by: 7).map { start in
            String(json.dropFirst(start).prefix(7))
        }
        let model = ScriptedModel([
            Messages.toolUse(id: "toolu_1", name: "metric_window", json: ["{}"]),
            [Messages.event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
             Messages.event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Writing it up."]]),
             Messages.event(["type": "content_block_stop", "index": 0])]
                + [Messages.event(["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": "toolu_2", "name": "answer", "input": [:]]])]
                + pieces.map { Messages.event(["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": .string($0)]]) }
                + [Messages.event(["type": "content_block_stop", "index": 1]),
                   Messages.event(["type": "message_delta", "delta": ["stop_reason": "tool_use"]]),
                   Messages.event(["type": "message_stop"])]
        ])
        var thread = AskThread(api: .messages, model: "official", question: "new?", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var shown = ""
        var progress: [String] = []
        let answer = try await engine(model).answer(&thread) { event in
            switch event {
            case .calling: shown = ""; progress.append("calling")
            case .text(let text): shown += text; progress.append("text")
            case .tools(let calls): progress.append(calls.map(\.name).joined())
            default: break
            }
        }
        #expect(answer.answer == "新增 58[1]。" && answer.cards.map(\.value) == [58] && answer.mood == .glad)
        // The remark before it showed and went; the answer's text came piece by piece, and nothing ran for it.
        #expect(shown == "新增 58[1]。")
        #expect(progress.filter { $0 == "text" }.count > 2)
        #expect(!progress.contains("answer") && thread.steps.map(\.name) == ["metric_window"])
    }

    @Test func aDraftFromARetainedReviewIsPlainTextWithoutAPublishAction() async throws {
        let project = UUID()
        let turn = UUID()
        let raw = #"{"answer":"[[r1.1]]","reviews":[{"review":"r1.1","reply":"Please open the app to refresh the widget."}]}"#
        let model = ScriptedModel([Messages.answerTool(id: "answer", json: raw)])
        var thread = AskThread(api: .messages, model: "official", question: "Make it shorter.", context: "{}", history: [],
                               tools: AskTools.all, locale: nil, timeZone: nil)
        let code = String(project.uuidString.suffix(8)).lowercased()
        thread.history = [.init(question: "Find a review", answer: "Found", turnId: turn)]
        thread.earlier = ["old": #"{"ref":"r1","project":"\#(code)","reviews":[{"n":1,"store":"app_store"}]}"#]
        thread.origins = ["old": .init(turnId: turn, name: "reviews", ref: "r1", chart: false, source: .appStore, projectId: project)]
        let first = AskReviewPick(review: "r1.1", reply: "Thanks.")
        #expect(thread.draftFromHistory(first) == "Thanks.")
        #expect(thread.draftFromHistory(.init(review: "r1.2", reply: "Thanks.")) == nil)
        var invalid = thread
        invalid.origins?["old"]?.projectId = UUID()
        #expect(invalid.draftFromHistory(first) == nil)
        invalid = thread
        invalid.origins?["old"]?.source = .googlePlay
        #expect(invalid.draftFromHistory(first) == nil)
        invalid = thread
        invalid.history = []
        #expect(invalid.draftFromHistory(first) == nil)
        let result = try await engine(model).answer(&thread) { _ in }
        #expect(result.answer == "Please open the app to refresh the widget.")
        #expect(result.reviews.isEmpty && result.cards.isEmpty && result.forget.isEmpty && result.remember.isEmpty)
        #expect(thread.steps.isEmpty && thread.retold == nil && model.requests.count == 1)
    }

    @Test func anInvalidFigureDoesNotReturnABlankBubble() async throws {
        let reference = #"{"answer":"[[r1.1]]","reviews":[{"review":"r1.1","reply":"Unverified"}]}"#
        let model = ScriptedModel([Responses.answer([reference]), Responses.answer([#"{"answer":"Here is the draft."}"#])])
        var thread = AskThread(api: .responses, model: "official", question: "A draft", context: "{}", history: [],
                               tools: AskTools.all, locale: nil, timeZone: nil)
        let result = try await engine(model).answer(&thread) { _ in }
        #expect(result.answer == "Here is the draft." && result.reviews.isEmpty && thread.retold == true)
        let broken = ScriptedModel([Responses.answer([reference]), Responses.answer([reference])])
        var retry = AskThread(api: .responses, model: "official", question: "A draft", context: "{}", history: [],
                              tools: AskTools.all, locale: nil, timeZone: nil)
        await #expect(throws: AskModelError.self) {
            _ = try await engine(broken).answer(&retry) { _ in }
        }
        #expect(broken.requests.count == 2)
    }

    @Test func anAnswerThatShowsNothingIsAskedForOnceMore() async throws {
        let written = String(repeating: "下个迭代先做留存，再做付费墙。", count: 20)
        let model = ScriptedModel([
            Messages.toolUse(id: "toolu_1", name: "metric_window", json: ["{}"]),
            Messages.answerTool(id: "toolu_2", json: #"{"answer":"placeholder","cards":[],"followUps":[]}"#, aside: written, beside: "toolu_3"),
            Messages.answerTool(id: "toolu_4", json: #"{"answer":"先做留存。","cards":[],"followUps":[]}"#)
        ])
        var thread = AskThread(api: .messages, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var callings = 0
        let answer = try await engine(model).answer(&thread) { if case .calling = $0 { callings += 1 } }
        #expect(answer.answer == "先做留存。" && thread.calls == 3 && model.requests.count == 3 && thread.retold == true)
        #expect(callings >= 3, "what streamed of the placeholder goes")
        // The answer tool's result says why, the call beside it did not run, and the conversation before it is sent as it was.
        let results = try #require(thread.items[4]["content"]?.items)
        #expect(results.map { $0["tool_use_id"]?.text } == ["toolu_3", "toolu_2"])
        #expect(results[0]["content"] == "Not run." && results[1]["content"]?.text == AskEngine.retell)
        let sent = try #require(model.requests[2]["messages"]?.items)
        #expect(Array(sent.prefix(4)) == Array(thread.items.prefix(4)))
        #expect(AskDialect.answers(.messages, thread.items.last))
        #expect(thread.steps.map(\.name) == ["metric_window"])
    }

    @Test func anAnswerIsAskedForAgainAtMostOnce() async throws {
        let model = ScriptedModel([
            Responses.answer([#"{"answer":"","cards":[]}"#]),
            Responses.answer([#"{"answer":"placeholder","cards":[]}"#]),
            Responses.answer([#"{"answer":"third","cards":[]}"#])
        ])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        await #expect(throws: AskModelError.self) {
            _ = try await engine(model).answer(&thread) { _ in }
        }
        #expect(model.requests.count == 2)
        // Answered as text, it is asked for again in a message of its own.
        #expect(thread.items[thread.items.count - 2]["role"] == "user")
        #expect(Self.text(thread.items[thread.items.count - 2]) == AskEngine.retell)
    }

    @Test func aShortAnswerOrOneWithARemarkIsShown() async throws {
        let model = ScriptedModel([
            Messages.answerTool(id: "toolu_1", json: #"{"answer":"晚安，喵。","cards":[]}"#, aside: "Writing it up.")
        ])
        var thread = AskThread(api: .messages, model: "official", question: "晚安", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        let answer = try await engine(model).answer(&thread) { _ in }
        #expect(answer.answer == "晚安，喵。" && model.requests.count == 1 && thread.retold == nil)
    }

    @Test func whatShowsNothing() {
        let long = String(repeating: "整段回答写在了工具外面。", count: 20)
        #expect(AskEngine.unshown(nil, aside: ""))
        #expect(AskEngine.unshown(AskAnswer(answer: "Placeholder."), aside: ""))
        #expect(AskEngine.unshown(AskAnswer(answer: "见上"), aside: ""))
        #expect(AskEngine.unshown(AskAnswer(answer: "…"), aside: ""))
        #expect(AskEngine.unshown(AskAnswer(answer: "详见上面的分析。"), aside: long))
        #expect(!AskEngine.unshown(AskAnswer(answer: "不客气，喵。有新的数字想看，随时叫我。"), aside: ""))
        #expect(!AskEngine.unshown(AskAnswer(answer: "不客气，喵。"), aside: "Writing it up."))
        #expect(!AskEngine.unshown(AskAnswer(answer: String(repeating: "留存在降。", count: 20)), aside: long))
    }

    @Test func aSearchPastTheLimitTellsTheModel() async {
        let result = await AskEngine.searched(AskToolCall(id: "s", name: "web_search", arguments: ["query": "x benchmarks"]), search: { _ in
            throw AskSearchLimit("No more web searches for this question.")
        })
        #expect(result.output == #"{"error":"limit","detail":"No more web searches for this question."}"#)
        let short = await AskEngine.searched(AskToolCall(id: "s", name: "web_search", arguments: ["query": "x"]), search: { _ in [] })
        #expect(short.output.contains("invalid"))
    }

    @Test func chatAssemblesToolCallsAndKeepsReasoning() async throws {
        let model = ScriptedModel([
            [
                AskEvent(data: #"{"choices":[{"delta":{"reasoning_content":"think "}}]}"#),
                AskEvent(data: #"{"choices":[{"delta":{"reasoning_content":"more","tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"events","arguments":"{\"da"}}]}}]}"#),
                AskEvent(data: #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ys\":3}"}}]},"finish_reason":"tool_calls"}]}"#),
                AskEvent(data: "[DONE]")
            ],
            [
                AskEvent(data: #"{"choices":[{"delta":{"content":"Mostly "}}]}"#),
                AskEvent(data: #"{"choices":[{"delta":{"content":"signups."},"finish_reason":"stop"}]}"#),
                AskEvent(data: "[DONE]")
            ]
        ])
        var thread = AskThread(api: .chat, model: "deepseek:deepseek-chat", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var text = ""
        let answer = try await engine(model).answer(&thread) { if case .text(let piece) = $0 { text += piece } }
        #expect(answer.answer == "Mostly signups.")
        #expect(text == "Mostly signups.")
        let assistant = thread.items[1]
        #expect(assistant["reasoning_content"] == "think more")
        #expect(assistant["tool_calls"]?.items?.first?["function"]?["arguments"] == #"{"days":3}"#)
        #expect(thread.steps.first?.arguments == ["days": 3])
        #expect(thread.items[2] == ["role": "tool", "tool_call_id": "c1", "content": .string(Self.output)])
    }

    @Test func atMostTenToolsRunAtOnce() async throws {
        let calls = (1...11).map { Responses.call(id: "c\($0)", name: "events", arguments: #"{"days":\#($0)}"#) }
        let model = ScriptedModel([Responses.completed(calls), Responses.answer([#"{"answer":"ok","cards":[],"followUps":[],"links":[]}"#])])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        _ = try await engine(model).answer(&thread) { _ in }
        #expect(thread.steps.count == 11)
        #expect(thread.steps.prefix(10).allSatisfy { $0.output == Self.output })
        #expect(thread.steps[10].output.contains("At most 10"))
    }

    /// The app updates its UI from `progress`, so it must come on the caller's actor, tool results included.
    @MainActor @Test func progressComesOnTheCallersActor() async throws {
        let calls = (1...3).map { Responses.call(id: "c\($0)", name: $0 == 3 ? "web_search" : "events", arguments: $0 == 3 ? #"{"query":"bench"}"# : "{}") }
        let model = ScriptedModel([Responses.completed(calls), Responses.answer([#"{"answer":"ok","cards":[],"followUps":[],"links":[]}"#])])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var offMain: [String] = []
        _ = try await engine(model).answer(&thread) { event in
            if !Thread.isMainThread { offMain.append("\(event)") }
        }
        #expect(offMain.isEmpty)
    }

    @Test func malformedStreamedArgumentsCannotBecomeAnUnfilteredCall() throws {
        var reader = MessagesReader()
        let events = Messages.toolUse(id: "call", name: "reviews", json: [#"{"store":"#])
        #expect(throws: AskModelError.self) {
            for event in events { _ = try reader.read(event) }
        }
    }

    @Test func theLastCallMayNotCallTools() async throws {
        let model = ScriptedModel([Responses.toolCall(id: "c1", name: "events", arguments: "{}")])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        thread.calls = AskEngine.maxCalls - 1
        await #expect(throws: AskModelError.self) { try await engine(model).answer(&thread) { _ in } }
        #expect(model.requests.first?["tool_choice"] == "none")
    }

    @Test func aToolTheModelWasNotGivenDoesNotRun() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "c1", name: "events", arguments: "{}"),
            Responses.answer([#"{"answer":"ok","cards":[],"followUps":[],"links":[]}"#])
        ])
        let tools = AskTools.offered(for: [AskToolsTests.project(posthog: false, appStore: true)])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: tools, locale: nil, timeZone: nil)
        var shown: [String] = []
        _ = try await engine(model).answer(&thread) { event in
            if case .tools(let calls) = event { shown += calls.map(\.id) }
            if case .result(let result) = event { shown.append(result.callId) }
        }
        #expect(shown.isEmpty, "rejected calls stay out of user-facing progress")
        #expect(model.requests[0]["tools"]?.items?.compactMap { $0["name"]?.string } == tools.map(\.name))
        #expect(thread.steps[0].output == #"{"error":"invalid","detail":"Unknown tool \"events\". Tools: reviews, app_store_release, counting, web_search, benchmarks, think, task_create, task_list, task_update, task_delete, app_read, app_change, app_offer."}"#)

        // A thread kept before tools were chosen per question has every tool.
        var kept = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(thread)) as? [String: Any])
        kept["tools"] = nil
        let read = try JSONDecoder().decode(AskThread.self, from: JSONSerialization.data(withJSONObject: kept))
        #expect(read.offered.map(\.name) == AskTools.all.map(\.name))
        #expect(thread.restarted(in: .messages).tools == thread.tools)
    }

    @Test func aThoughtRunsNothingAndShowsNoStep() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "t1", name: "think", arguments: #"{"thought":"write answer"}"#),
            Responses.answer([#"{"answer":"ok","cards":[],"followUps":[],"links":[]}"#])
        ])
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var shown: [String] = []
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in Issue.record("ran \(call.name)"); return AskToolResult(callId: call.id, output: "{}", title: call.name) },
            search: { _ in [] }
        )
        let answer = try await engine.answer(&thread) { event in
            if case .tools(let calls) = event { shown += calls.map(\.name) }
            if case .result(let result) = event { shown.append(result.callId) }
        }
        #expect(answer.answer == "ok")
        #expect(shown.isEmpty)
        #expect(thread.steps.map(\.output) == ["{}"], "the model still gets its result")
    }

    @Test func aStreamThatEndsEarlyOrFailsIsAnError() async throws {
        for events in [
            [AskEvent(data: #"{"type":"response.output_text.delta","delta":"x"}"#)],
            [AskEvent(data: #"{"type":"response.failed","response":{"error":{"message":"boom"}}}"#)],
            [AskEvent(data: #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#)]
        ] {
            var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
            await #expect(throws: AskModelError.self) { try await engine(ScriptedModel([events])).answer(&thread) { _ in } }
            #expect(thread.calls == 0)
        }
        let messages = AskEvent(name: "message_delta", data: #"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#)
        var reader = MessagesReader()
        _ = try reader.read(messages)
        _ = try reader.read(AskEvent(data: #"{"type":"message_stop"}"#))
        #expect(throws: AskModelError("stopped: max_tokens")) { try reader.reply() }
    }

    @Test func aReadMadeAgainWithTheSameArgumentsIsNotRunAgain() async throws {
        let model = ScriptedModel([
            Responses.completed([
                Responses.call(id: "call_1", name: "metric_daily", arguments: #"{"metric":"new_users"}"#),
                Responses.call(id: "call_2", name: "metric_daily", arguments: #"{"metric":"new_users"}"#)
            ]),
            Responses.completed([
                Responses.call(id: "call_3", name: "metric_daily", arguments: #"{ "metric": "new_users" }"#),
                Responses.call(id: "call_4", name: "metric_daily", arguments: #"{"metric":"active_users"}"#)
            ]),
            Responses.answer([#"{"answer":"在涨。","cards":[],"charts":[],"followUps":[],"links":[]}"#])
        ])
        let runs = SearchLog()
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in
                await runs.add(call.id)
                return AskToolResult(callId: call.id, output: Self.output, title: call.name)
            },
            search: { _ in [] }
        )
        var thread = AskThread(api: .responses, model: "official", question: "新增怎么样", context: "{}", history: [], tools: AskTools.all, locale: nil, timeZone: nil)
        var shown: [String] = []
        _ = try await engine.answer(&thread) { progress in
            if case .tools(let calls) = progress { shown += calls.map(\.id) }
        }
        #expect(await runs.queries.sorted() == ["call_1", "call_4"])
        #expect(shown == ["call_1", "call_4"], "a repeat is no step the person sees")
        #expect(thread.steps.map(\.output) == [Self.output, AskEngine.repeated, AskEngine.repeated, Self.output])

        // A read that failed may be tried again; the phone's own tools are never held back.
        let failed = [AskThread.Step(callId: "c", name: "metric_daily", arguments: ["metric": "new_users"], output: #"{"error":"failed"}"#)]
        let again = [AskToolCall(id: "a", name: "metric_daily", arguments: ["metric": "new_users"])]
        #expect(AskEngine.repeats(again, after: failed, offered: AskTools.all).isEmpty)
        let note = AskToolCall(id: "m", name: "memory_save", arguments: ["text": "x"])
        #expect(AskEngine.repeats([note, note], after: [], offered: AskTools.all).isEmpty)

        // A change makes every read before it worth making again: the model checks what it changed.
        let read = AskThread.Step(callId: "r", name: "insight", arguments: ["chart": "7"], output: "{}")
        let change = AskThread.Step(callId: "w", name: "insight_save", arguments: ["chart": "7"], output: "{}")
        let reread = [AskToolCall(id: "b", name: "insight", arguments: ["chart": "7"])]
        #expect(AskEngine.repeats(reread, after: [read], offered: AskTools.all) == ["b"])
        #expect(AskEngine.repeats(reread, after: [read, change], offered: AskTools.all).isEmpty)
    }

    @Test func restartingInAnotherAPIKeepsTheCallsMade() {
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: AskTools.all, locale: "en", timeZone: nil)
        thread.calls = 2
        thread.steps = [.init(callId: "c", name: "events", arguments: [:], output: "{}")]
        let restarted = thread.restarted(in: .messages)
        #expect(restarted.api == .messages && restarted.calls == 2 && restarted.steps.isEmpty)
        #expect(restarted.items.first?["content"]?.items?.first?["type"] == "text")
    }

    // MARK: Helpers

    static let output = #"{"current":{"total":58},"previous":{"total":94}}"#

    @Test func aServiceConnectedWhileItWaitedBringsItsTools() async throws {
        let model = ScriptedModel([
            Responses.toolCall(id: "c1", name: "app_offer", arguments: #"{"do":"connect","service":"linear","why":"Issues"}"#),
            Responses.toolCall(id: "c2", name: "issues", arguments: "{}"),
            Responses.answer([#"{"answer":"ok","cards":[],"followUps":[],"links":[]}"#])
        ])
        let tools = AskTools.offered(for: [AskToolsTests.project(posthog: false, appStore: true)])
        #expect(!tools.contains { $0.name == "issues" })
        var thread = AskThread(api: .responses, model: "official", question: "Q", context: "{}", history: [], tools: tools, locale: nil, timeZone: nil)
        let engine = AskEngine(
            send: { _, request in model.send(request) },
            run: { call in
                call.name == AppTools.offer
                    ? AskToolResult(callId: call.id, output: #"{"done":true}"#, title: "", addsTools: ["changes", "issues"])
                    : AskToolResult(callId: call.id, output: Self.output, title: call.name)
            },
            search: { _ in [] }
        )
        _ = try await engine.answer(&thread) { _ in }
        #expect(model.requests[1]["tools"]?.items?.compactMap { $0["name"]?.string }.contains("issues") == true)
        #expect(thread.steps[1].output == Self.output, "the new tool runs")
        #expect(thread.tools?.contains("changes") == true, "and stays for a follow-up's restart")
        #expect(thread.bound == nil, "the thinking before it was written with the tools before")
    }

    private func engine(_ model: ScriptedModel, visual: AskVisual? = nil, search: @escaping AskEngine.Search = { _ in [] }) -> AskEngine {
        AskEngine(
            send: { _, request in model.send(request) },
            run: { call in AskToolResult(callId: call.id, output: Self.output, title: call.name, source: .posthog, visual: visual) },
            search: search
        )
    }

    private func card(_ value: Int, callId: String) -> String {
        #"{"label":"新增","value":\#(value),"format":"count","currency":null,"previous":null,"previousLabel":null,"note":null,"source":"posthog","callId":"\#(callId)"}"#
    }
}

/// Answers each model call with the next scripted stream and keeps the requests.
private final class ScriptedModel {
    private var scripts: [[AskEvent]]
    private(set) var requests: [JSONValue] = []

    init(_ scripts: [[AskEvent]]) { self.scripts = scripts }

    func send(_ request: JSONValue) -> AsyncThrowingStream<AskEvent, Error> {
        requests.append(request)
        let events = scripts.isEmpty ? [] : scripts.removeFirst()
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }
}

private actor SearchLog {
    var queries: [String] = []
    func add(_ query: String) { queries.append(query) }
}

private enum Responses {
    static func call(id: String, name: String, arguments: String) -> JSONValue {
        ["type": "function_call", "id": .string("fc_\(id)"), "call_id": .string(id), "name": .string(name), "arguments": .string(arguments), "status": "completed"]
    }

    static func completed(_ output: [JSONValue]) -> [AskEvent] {
        let reasoning: JSONValue = ["type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "enc"]
        let response: JSONValue = ["type": "response.completed", "response": ["status": "completed", "output": .array([reasoning] + output)]]
        return [AskEvent(name: "response.created", data: #"{"type":"response.created"}"#), AskEvent(name: "response.completed", data: response.json)]
    }

    static func toolCall(id: String, name: String, arguments: String) -> [AskEvent] {
        completed([call(id: id, name: name, arguments: arguments)])
    }

    static func answer(_ pieces: [String]) -> [AskEvent] {
        let deltas = pieces.map { piece in
            AskEvent(name: "response.output_text.delta", data: (["type": "response.output_text.delta", "delta": .string(piece)] as JSONValue).json)
        }
        let message: JSONValue = ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": .string(pieces.joined())]]]
        return deltas + [AskEvent(name: "response.completed", data: (["type": "response.completed", "response": ["output": [message]]] as JSONValue).json)]
    }
}

private enum Messages {
    static func event(_ data: JSONValue) -> AskEvent { AskEvent(name: data["type"]?.text, data: data.json) }

    static func toolUse(id: String, name: String, json: [String]) -> [AskEvent] {
        [
            event(["type": "message_start", "message": ["usage": ["input_tokens": 10]]]),
            event(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": "", "signature": ""]]),
            event(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "hmm"]]),
            event(["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig1"]]),
            event(["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig2"]]),
            event(["type": "content_block_stop", "index": 0]),
            event(["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": .string(id), "name": .string(name), "input": [:]]])
        ] + json.map { event(["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": .string($0)]]) } + [
            event(["type": "content_block_stop", "index": 1]),
            event(["type": "message_delta", "delta": ["stop_reason": "tool_use"]]),
            event(["type": "message_stop"])
        ]
    }

    /// The answer tool called with `json`, after `aside` written as text and beside a call `beside` would make.
    static func answerTool(id: String, json: String, aside: String? = nil, beside: String? = nil) -> [AskEvent] {
        var events: [AskEvent] = []
        if let aside {
            events += [
                event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
                event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": .string(aside)]]),
                event(["type": "content_block_stop", "index": 0])
            ]
        }
        if let beside {
            events += [
                event(["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": .string(beside), "name": "events", "input": [:]]]),
                event(["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{}"]]),
                event(["type": "content_block_stop", "index": 1])
            ]
        }
        return events + [
            event(["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": .string(id), "name": "answer", "input": [:]]]),
            event(["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": .string(json)]]),
            event(["type": "content_block_stop", "index": 2]),
            event(["type": "message_delta", "delta": ["stop_reason": "tool_use"]]),
            event(["type": "message_stop"])
        ]
    }

    static func answer(_ text: String) -> [AskEvent] {
        [
            event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
            event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": .string(text)]]),
            event(["type": "content_block_stop", "index": 0]),
            event(["type": "message_delta", "delta": ["stop_reason": "end_turn"]]),
            event(["type": "message_stop"])
        ]
    }
}
