import Foundation

/// A server-sent event as the model providers and snuffle.ai's relay send them.
public struct AskEvent: Equatable, Sendable {
    /// The `event:` field; nil when the provider sends data only (Chat Completions).
    public var name: String?
    public var data: String

    public init(name: String? = nil, data: String) {
        self.name = name
        self.data = data
    }
}

/// Reads `text/event-stream` bytes into events: fields up to a blank line, `\r\n` or `\n`, comments (`: keepalive`)
/// skipped, several `data:` lines joined with newlines.
public struct AskEventParser: Sendable {
    private var line: [UInt8] = []
    private var name: String?
    private var data: [String] = []

    public init() {
        line.reserveCapacity(256)
    }

    /// Feeds one byte; returns the event it completes.
    public mutating func push(_ byte: UInt8) -> AskEvent? {
        guard byte == 0x0A else {
            line.append(byte)
            return nil
        }
        if line.last == 0x0D { line.removeLast() }
        defer { line.removeAll(keepingCapacity: true) }
        guard !line.isEmpty else { return dispatch() }
        // Comment lines (`: keepalive`) are skipped without UTF-8 decoding.
        guard line[0] != 0x3A else { return nil }
        let text = String(decoding: line, as: UTF8.self)
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        switch field {
        case "event": name = String(value)
        case "data": data.append(String(value))
        default: break
        }
        return nil
    }

    /// The event still open when the stream ended without a blank line after it.
    public mutating func finish() -> AskEvent? {
        if !line.isEmpty { _ = push(0x0A) }
        return dispatch()
    }

    private mutating func dispatch() -> AskEvent? {
        defer { name = nil; data = [] }
        guard !data.isEmpty else { return nil }
        return AskEvent(name: name, data: data.joined(separator: "\n"))
    }

    /// Every event in `bytes`, for tests and whole bodies.
    public static func events(in bytes: some Sequence<UInt8>) -> [AskEvent] {
        var parser = AskEventParser()
        var events = bytes.compactMap { parser.push($0) }
        if let last = parser.finish() { events.append(last) }
        return events
    }
}

/// The `answer` field of the final JSON as the model writes it, so the answer shows while it streams. Its schema
/// puts it right after how the charts show, so the message opens with `{"aboutCharts":[…],"answer":"`; the string is decoded piece by piece, holding
/// back an escape or half a surrogate pair until it is whole. A message that opens with neither `{` nor a code fence
/// is plain text (a Chat Completions model that ignored the shape) and streams as it is, up to a `{`. Anything
/// unexpected stops the deltas; the whole answer is still read at the end. An end that may be an empty code block
/// (`AskText.emptyFence`) is held back until more text shows it is not, and dropped when the answer ends with it.
/// An `answer` call written out as text shows only the answer inside it (`WrittenCall`).
public struct AskAnswerText: Sendable {
    private enum Phase { case opening, string, plain, closed }
    private var phase = Phase.opening
    private var head = ""
    private var tail = ""
    private var held = ""
    private var highSurrogate: UInt16?
    private var call = WrittenCall()
    /// How the model wants a chart shown (`AskAnswer.chartsField`), known before the answer's first word.
    private(set) var plans: [JSONValue] = []

    public init() {}

    /// Feeds the next piece of the message; returns the answer text it completes (often empty).
    public mutating func push(_ chunk: String) -> String {
        let piece = call.filter(next(chunk))
        let text = held.isEmpty ? piece : held + piece
        held = ""
        if text.contains("```"), let marker = text.firstMatch(of: AskText.metadataFence) {
            phase = .closed
            return String(text[..<marker.range.lowerBound]).replacing(/\s+$/, with: "")
        }
        guard phase != .closed else { return AskText.droppingEmptyFences(text) }
        // `emptyFenceStart` always starts with `\n`, so skip regex matching on chunks without a newline.
        guard text.utf8.contains(0x0A), let start = text.firstMatch(of: AskText.emptyFenceStart)?.range.lowerBound else { return text }
        held = String(text[start...])
        return String(text[..<start])
    }

    private mutating func next(_ chunk: String) -> String {
        switch phase {
        case .closed: return ""
        case .plain:
            // The answer object such a model may write after its text repeats it: the deltas stop there.
            guard let brace = chunk.firstIndex(of: "{") else { return chunk }
            phase = .closed
            return String(chunk[..<brace])
        case .string: return decode(tail + chunk)
        case .opening:
            head += chunk
            let trimmed = head.drop { $0.isWhitespace }
            guard let first = trimmed.first else { return "" }
            if first != "{" && first != "`" {
                phase = .plain
                head = ""
                return next(String(trimmed))
            }
            guard let match = head.firstMatch(of: Self.opening) else {
                if head.count > (head.contains(Self.charts) ? 6_000 : 200) { phase = .closed }
                return ""
            }
            plans = AskProjection.plans(match.output.1.flatMap { JSONValue.parse(String($0)) })
            let rest = String(head[match.range.upperBound...])
            head = ""
            phase = .string
            return decode(rest)
        }
    }

    /// `"answer":"` cannot occur inside the charts' own strings, where quotes are escaped.
    private static var opening: Regex<(Substring, Substring?)> {
        /^\s*(?:```(?:json)?\s*)?\{\s*(?:"aboutCharts"\s*:\s*(\[(?s:.*?)\])\s*,\s*)?"answer"\s*:\s*"/
    }

    private static let charts = "\"\(AskAnswer.chartsField)\""

    /// Claude now and then writes its `answer` call out as text (`AskAnswer.called`), as the message or inside the
    /// answer: text that may open one is held until it shows the answer's start, and then only the answer passes.
    private struct WrittenCall: Sendable {
        private enum Phase { case deciding, inside, done, passing }
        private var phase = Phase.deciding
        private var buffer = ""

        mutating func filter(_ text: String) -> String {
            switch phase {
            case .passing: return text
            case .done: return ""
            case .deciding:
                buffer += text
                if let marker = buffer.firstMatch(of: /<parameter name="answer">|<answer>/) {
                    let rest = String(buffer[marker.range.upperBound...])
                    buffer = ""
                    phase = .inside
                    return filter(rest)
                }
                if Self.mayOpen(buffer.drop { $0.isWhitespace }) && buffer.count < 400 { return "" }
                phase = .passing
                defer { buffer = "" }
                return buffer
            case .inside:
                let text = buffer + text
                buffer = ""
                if let end = text.range(of: "</") {
                    phase = .done
                    return String(text[..<end.lowerBound])
                }
                // Perhaps the start of the closing tag.
                if text.hasSuffix("<") {
                    buffer = "<"
                    return String(text.dropLast())
                }
                return text
            }
        }

        /// How the written calls begin: `<answer>`, `<invoke`, or the tool's name and then a tag.
        private static func mayOpen(_ text: Substring) -> Bool {
            ["<answer>", "<invoke"].contains { $0.hasPrefix(text) || text.hasPrefix($0) } || "answer".hasPrefix(text)
                || text.hasPrefix("answer") && text.dropFirst(6).first.map { $0.isWhitespace || $0 == "<" } != false
        }
    }

    private mutating func decode(_ input: String) -> String {
        tail = ""
        // Fast path: plain text with no closing quote or escape character (most streaming deltas).
        if !input.utf8.contains(0x22) && !input.utf8.contains(0x5C) { return input }
        var out = String.UnicodeScalarView()
        let scalars = Array(input.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"" {
                phase = .closed
                break
            }
            guard scalar == "\\" else {
                out.append(scalar)
                index += 1
                continue
            }
            guard index + 1 < scalars.count else {
                tail = String(String.UnicodeScalarView(scalars[index...]))
                break
            }
            let kind = scalars[index + 1]
            guard kind == "u" else {
                switch kind {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "r": out.append("\r")
                case "b": out.append("\u{08}")
                case "f": out.append("\u{0C}")
                default: out.append(kind)
                }
                index += 2
                continue
            }
            guard index + 6 <= scalars.count else {
                tail = String(String.UnicodeScalarView(scalars[index...]))
                break
            }
            let hex = String(String.UnicodeScalarView(scalars[(index + 2)..<(index + 6)]))
            guard let unit = UInt16(hex, radix: 16) else {
                phase = .closed
                break
            }
            index += 6
            if (0xD800...0xDBFF).contains(unit) {
                highSurrogate = unit
            } else if (0xDC00...0xDFFF).contains(unit), let high = highSurrogate {
                highSurrogate = nil
                let value = 0x10000 + ((UInt32(high) - 0xD800) << 10) + (UInt32(unit) - 0xDC00)
                if let combined = Unicode.Scalar(value) { out.append(combined) }
            } else if let plain = Unicode.Scalar(unit) {
                highSurrogate = nil
                out.append(plain)
            }
        }
        return String(out)
    }
}
