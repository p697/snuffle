import Foundation

/// A tool's output for the model: compact JSON whose keys stay in the order they were written, so the same answer is
/// always the same text and reads top-down (what was counted, then the numbers). Numbers carry their own rounding.
indirect enum AskJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    /// Rounded to `digits` decimals when written; whole numbers are written without a fraction.
    case number(Double, digits: Int)
    case string(String)
    case array([AskJSON])
    case object([Field])

    struct Field: Equatable, Sendable {
        var key: String
        var value: AskJSON
    }

    /// An object from its fields in order; nil values are left out.
    static func obj(_ fields: KeyValuePairs<String, AskJSON?>) -> AskJSON {
        .object(fields.compactMap { key, value in value.map { Field(key: key, value: $0) } })
    }

    static func int(_ value: Int) -> AskJSON { .number(Double(value), digits: 0) }
    /// Money and other amounts: cents.
    static func amount(_ value: Double) -> AskJSON { .number(value, digits: 2) }
    /// A share as a percentage with one decimal: 0.3825 → 38.3.
    static func percent(_ fraction: Double) -> AskJSON { .number(fraction * 100, digits: 1) }

    /// The change from `previous` to `current` as a percentage, nil when there is nothing to compare with.
    static func change(_ current: Double, from previous: Double) -> AskJSON? {
        previous > 0 ? .percent(current / previous - 1) : nil
    }

    subscript(key: String) -> AskJSON? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.key == key }?.value
    }

    /// The text written out.
    var text: String {
        var out = ""
        write(to: &out)
        return out
    }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let value, let digits): out += Self.number(value, digits: digits)
        case .string(let value): Self.quote(value, to: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(to: &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (index, field) in fields.enumerated() {
                if index > 0 { out += "," }
                Self.quote(field.key, to: &out)
                out += ":"
                field.value.write(to: &out)
            }
            out += "}"
        }
    }

    static func number(_ value: Double, digits: Int) -> String {
        guard value.isFinite else { return "null" }
        let scale = pow(10, Double(max(0, digits)))
        let rounded = (value * scale).rounded() / scale
        if rounded == rounded.rounded(), abs(rounded) < 1e15 { return String(Int(rounded)) }
        var text = String(format: "%.\(digits)f", rounded)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func quote(_ text: String, to out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }

    /// The text at most `limit` UTF-16 units long (what the server counts): the longest list in the top-level object
    /// keeps as many of its first items as fit, and the object says `"truncated": true`.
    func fitted(to limit: Int = AskToolResult.maxOutput, onTrim: (String, Int) -> Void = { _, _ in }) -> String {
        let whole = text
        guard whole.utf16.count > limit else { return whole }
        guard case .object(var fields) = self,
              let index = fields.indices.max(by: { Self.count(fields[$0].value) < Self.count(fields[$1].value) }),
              case .array(let items) = fields[index].value, !items.isEmpty else {
            return Self.tooLarge
        }
        fields.append(Field(key: "truncated", value: .bool(true)))
        func render(_ count: Int) -> String {
            var copy = fields
            copy[index].value = .array(Array(items.prefix(count)))
            // A sum over a ranked table must not survive a second cut to that table in transit.
            if fields[index].key == "rows" { copy.removeAll { $0.key == "groupCheck" } }
            // Counts cover the entire filtered set. Only shown follows the wire cut.
            if fields[index].key == "reviews", let held = copy.firstIndex(where: { $0.key == "held" }),
               case .object(var counts) = copy[held].value, let shown = counts.firstIndex(where: { $0.key == "shown" }) {
                counts[shown].value = .int(count)
                copy[held].value = .object(counts)
            }
            copy.append(Field(key: "trimmedList", value: .obj(["field": .string(fields[index].key),
                                                             "shown": .int(count), "beforeTrimming": .int(items.count)])))
            return AskJSON.object(copy).text
        }
        // The most items that fit, found by halving.
        var low = 0, high = items.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if render(middle).utf16.count <= limit { low = middle } else { high = middle - 1 }
        }
        let fitted = render(low)
        guard fitted.utf16.count <= limit else { return Self.tooLarge }
        onTrim(fields[index].key, low)
        return fitted
    }

    private static func count(_ value: AskJSON) -> Int {
        if case .array(let items) = value { return items.count }
        return -1
    }

    static let tooLarge = AskJSON.obj(["error": .string("failed"), "detail": .string("The result was too large to return.")]).text
}

extension AskJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: AskJSON...) { self = .array(elements) }
}
