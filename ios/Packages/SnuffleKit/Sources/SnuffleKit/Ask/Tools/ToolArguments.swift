import Foundation

/// Arguments that are not what a tool allows: the model is told `detail` and calls again.
public struct ToolInvalid: Error, Equatable {
    public var detail: String

    public init(detail: String) {
        self.detail = detail
    }
}

/// A call's arguments as a tool reads them: leniently where the meaning is plain (a number sent as text, a single
/// star for a list) and strictly where a guess could count the wrong thing (an unknown metric or a malformed day).
/// Optional arguments a provider sends as null count as absent.
struct ToolArguments {
    var values: [String: JSONValue]

    init(_ json: JSONValue) {
        if case .object(let object) = json { values = object } else { values = [:] }
    }

    func has(_ key: String) -> Bool {
        guard let value = values[key] else { return false }
        return value != .null
    }

    func text(_ key: String) throws(ToolInvalid) -> String? {
        guard let value = values[key], value != .null else { return nil }
        guard let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw ToolInvalid(detail: "\"\(key)\" must be a non-empty string.")
        }
        guard text.count <= 200 else { throw ToolInvalid(detail: "\"\(key)\" is too long.") }
        return text
    }

    func texts(_ key: String) throws(ToolInvalid) -> [String] {
        guard let value = values[key], value != .null else { return [] }
        let items: [JSONValue]
        switch value {
        case .array(let list): items = list
        // A model that writes the list as one comma-separated string means the same list.
        case .string(let text): items = text.split(whereSeparator: { $0 == "," || $0 == "，" }).map { .string(String($0)) }
        default: throw ToolInvalid(detail: "\"\(key)\" must be a list of strings.")
        }
        return try items.map { item throws(ToolInvalid) in
            guard let text = item.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 200 else {
                throw ToolInvalid(detail: "\"\(key)\" must be a list of non-empty strings.")
            }
            return text
        }
    }

    /// A whole number, clamped into `range`.
    func int(_ key: String, in range: ClosedRange<Int>, default fallback: Int) throws(ToolInvalid) -> Int {
        guard let value = values[key], value != .null else { return fallback }
        guard let number = value.double, number.isFinite else { throw ToolInvalid(detail: "\"\(key)\" must be a number from \(range.lowerBound) to \(range.upperBound).") }
        guard let whole = Int(exactly: number.rounded()) else {
            return number < 0 ? range.lowerBound : range.upperBound
        }
        return min(max(whole, range.lowerBound), range.upperBound)
    }

    func ints(_ key: String) throws(ToolInvalid) -> [Int] {
        guard let value = values[key], value != .null else { return [] }
        let items: [JSONValue] = if case .array(let list) = value { list } else { [value] }
        return try items.map { item throws(ToolInvalid) in
            guard let number = item.int else { throw ToolInvalid(detail: "\"\(key)\" must be a list of whole numbers.") }
            return number
        }
    }

    func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type, default fallback: T?) throws(ToolInvalid) -> T where T.RawValue == String {
        let allowed = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        guard let value = values[key], value != .null else {
            if let fallback { return fallback }
            throw ToolInvalid(detail: "\"\(key)\" is required: one of \(allowed).")
        }
        guard let text = value.string, let found = T(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw ToolInvalid(detail: "\"\(key)\" must be one of \(allowed).")
        }
        return found
    }

    func day(_ key: String) throws(ToolInvalid) -> AskDay? {
        guard let text = try self.text(key) else { return nil }
        guard let day = AskDay(text) else { throw ToolInvalid(detail: "\"\(key)\" must be a day as YYYY-MM-DD.") }
        return day
    }

    func range() throws(ToolInvalid) -> AskRange {
        let range = AskRange(from: try day("from"), to: try day("to"))
        if let from = range.from, let to = range.to, from > to { throw ToolInvalid(detail: "\"from\" is after \"to\".") }
        return range
    }
}
