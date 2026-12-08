import Foundation

// JSON as a model provider sends and takes it: literals for building request bodies, and text in and out. Keys are
// written sorted, so the same conversation is the same bytes on every call (the providers' prompt caches key on
// them).

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }

    /// The JSON in `text`, or nil when it is not JSON.
    public static func parse(_ text: String) -> JSONValue? {
        parse(Data(text.utf8))
    }

    public static func parse(_ data: Data) -> JSONValue? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        return JSONValue.fromJSONObject(object)
    }

    /// Compact JSON with sorted keys.
    public var json: String {
        String(data: wireData, encoding: .utf8) ?? "null"
    }

    public var wireData: Data {
        (try? Self.encoder.encode(self)) ?? Data("null".utf8)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// The text of a string value, empty included (`string` treats empty as missing).
    public var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var items: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var fields: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// Sets `key` on an object (nil removes it); anything else is left alone.
    public mutating func set(_ key: String, _ value: JSONValue?) {
        guard case .object(var object) = self else { return }
        object[key] = value
        self = .object(object)
    }
}
