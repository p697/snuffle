import CoreFoundation
import Foundation

/// Why a source could not be read, worded for the person looking at the card.
public enum SourceError: Error, Equatable, Sendable, LocalizedError {
    case missingCredential(ConnectorID)
    case unauthorized(ConnectorID)
    case forbidden(ConnectorID, String)
    case rateLimited(ConnectorID)
    case http(ConnectorID, Int, String)
    case network(ConnectorID, String)
    case invalidResponse(ConnectorID, String)
    case invalidKey(String)

    public var connector: ConnectorID? {
        switch self {
        case .missingCredential(let p), .unauthorized(let p), .forbidden(let p, _), .rateLimited(let p),
             .http(let p, _, _), .network(let p, _), .invalidResponse(let p, _):
            p
        case .invalidKey:
            nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingCredential(let p): String(localized: "\(p.displayName) 还没有登录", bundle: .module)
        case .unauthorized(let p): String(localized: "\(p.displayName) 的登录已失效，请重新连接", bundle: .module)
        case .forbidden(let p, let detail): String(localized: "\(p.displayName) 拒绝了请求：\(detail)", bundle: .module)
        case .rateLimited(let p): String(localized: "\(p.displayName) 请求太频繁，稍后再试", bundle: .module)
        case .http(let p, let code, let detail): String(localized: "\(p.displayName) 返回 \(String(code))：\(detail)", bundle: .module)
        case .network(let p, let detail): String(localized: "连不上 \(p.displayName)：\(detail)", bundle: .module)
        case .invalidResponse(let p, let detail): String(localized: "\(p.displayName) 返回了看不懂的数据：\(detail)", bundle: .module)
        case .invalidKey(let detail): detail
        }
    }
}

/// What kind of failure an error is, for analytics. Never the message, which can quote server text.
public enum FailureKind: String, Codable, Sendable {
    case missingCredential = "missing_credential"
    case unauthorized
    case forbidden
    case rateLimited = "rate_limited"
    case clientError = "client_error"
    case serverError = "server_error"
    case network
    case invalidResponse = "invalid_response"
    case invalidKey = "invalid_key"
    case other

    /// The source stays broken until the person signs in again or gives back the access it lost: trying again later
    /// will not help.
    public var needsSignIn: Bool {
        switch self {
        case .missingCredential, .unauthorized, .forbidden, .invalidKey: true
        case .rateLimited, .clientError, .serverError, .network, .invalidResponse, .other: false
        }
    }

    public init(_ error: Error) {
        guard let error = error as? SourceError else {
            self = .other
            return
        }
        switch error {
        case .missingCredential: self = .missingCredential
        case .unauthorized: self = .unauthorized
        case .forbidden: self = .forbidden
        case .rateLimited: self = .rateLimited
        case .http(_, let code, _): self = code >= 500 ? .serverError : .clientError
        case .network: self = .network
        case .invalidResponse: self = .invalidResponse
        case .invalidKey: self = .invalidKey
        }
    }
}

/// A small JSON transport shared by every platform client.
public struct HTTPClient: Sendable {
    public var session: URLSession

    public init(session: URLSession = HTTPClient.uncached) {
        self.session = session
    }

    /// Every read is a refresh, so nothing is answered from a cache: GitHub, for one, says its answers keep for 60
    /// seconds, and a list read again right after a change on the site came back as it was. Nothing read from a
    /// platform is written to the disk cache either.
    public static let uncached: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    public func send(_ request: URLRequest, connector: ConnectorID) async throws -> Data {
        if let network = RefreshNetwork.current {
            return try await network.read(request, connector: connector) {
                try await perform(request, connector: connector)
            }
        }
        return try await perform(request, connector: connector)
    }

    private func perform(_ request: URLRequest, connector: ConnectorID) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SourceError.network(connector, error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.invalidResponse(connector, "no HTTP response")
        }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw SourceError.unauthorized(connector)
        case 403:
            if connector == .posthog, PostHogOAuth.authenticationFailed(data) {
                throw SourceError.unauthorized(connector)
            }
            let detail = connector == .stripe ? HTTPURLResponse.localizedString(forStatusCode: 403) : Self.detail(from: data)
            if connector == .github, http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                || http.value(forHTTPHeaderField: "Retry-After") != nil || detail.localizedCaseInsensitiveContains("rate limit") {
                throw SourceError.rateLimited(connector)
            }
            throw SourceError.forbidden(connector, detail)
        case 400 where connector == .posthog && request.url?.lastPathComponent == "token"
                && JSONValue.parse(data)?["error"]?.string == "invalid_grant":
            throw SourceError.unauthorized(connector)
        case 429:
            throw SourceError.rateLimited(connector)
        default:
            throw SourceError.http(connector, http.statusCode, connector == .stripe ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : Self.detail(from: data))
        }
    }

    public func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest, connector: ConnectorID) async throws -> T {
        let data = try await send(request, connector: connector)
        if T.self == JSONValue.self, let parsed = JSONValue.parse(data) as? T {
            return parsed
        }
        do {
            return try JSONDecoder.snuffle.decode(T.self, from: data)
        } catch {
            throw SourceError.invalidResponse(connector, String(describing: error).prefix(160).description)
        }
    }

    /// Pulls a short human message out of an error body, whatever shape the platform uses.
    static func detail(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["detail", "message", "error_description", "error"] {
                if let text = object[key] as? String, !text.isEmpty { return String(text.prefix(160)) }
                if let nested = object[key] as? [String: Any], let text = nested["message"] as? String { return String(text.prefix(160)) }
            }
            if let errors = object["errors"] as? [[String: Any]], let first = errors.first {
                let text = (first["detail"] as? String) ?? (first["title"] as? String) ?? ""
                if !text.isEmpty { return String(text.prefix(160)) }
            }
        }
        let text = String(decoding: data.prefix(160), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? String(localized: "没有说明", bundle: .module) : text
    }
}

extension JSONDecoder {
    static let snuffle: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = ISO8601.parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unrecognised date \(text)")
        }
        return decoder
    }()
}

/// ISO 8601 parsing that accepts the variants the four platforms send (with or without fractions, "Z" or an offset).
public enum ISO8601 {
    private static let standard = Date.ISO8601FormatStyle()
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public static func parse(_ text: String) -> Date? {
        let bytes = text.utf8
        let hasSpace = bytes.contains(0x20)
        let hasDot = bytes.contains(0x2E)
        if !hasSpace {
            if hasDot {
                if let date = try? fractional.parse(text) { return date }
                if let date = try? standard.parse(text) { return date }
            } else {
                if let date = try? standard.parse(text) { return date }
                if let date = try? fractional.parse(text) { return date }
            }
            // Bare ISO timestamp without timezone: treat as UTC.
            let utc = text + "Z"
            if hasDot, let date = try? fractional.parse(utc) { return date }
            if let date = try? standard.parse(utc) { return date }
            return nil
        }
        // PostHog sometimes returns "2026-11-20 09:30:00.123456" without a zone; it is UTC.
        let normalized = text.replacingOccurrences(of: " ", with: "T")
        let hasZone = normalized.hasSuffix("Z") || normalized.hasSuffix("z")
            || (normalized.count > 19 && (normalized.dropFirst(19).contains("+") || normalized.dropFirst(19).contains("-")))
        let candidate = hasZone ? normalized : normalized + "Z"
        if hasDot {
            if let date = try? fractional.parse(candidate) { return date }
            return try? standard.parse(candidate)
        }
        if let date = try? standard.parse(candidate) { return date }
        return try? fractional.parse(candidate)
    }
}

/// A decoded JSON value, for query results whose columns vary.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    static func fromJSONObject(_ object: Any) -> JSONValue {
        if object is NSNull { return .null }
        if let string = object as? String { return .string(string) }
        if let number = object as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            return .number(number.doubleValue)
        }
        if let array = object as? [Any] {
            return .array(array.map(fromJSONObject))
        }
        if let dict = object as? [String: Any] {
            return .object(dict.mapValues(fromJSONObject))
        }
        return .null
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var double: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value)
        case .bool(let value): value ? 1 : 0
        default: nil
        }
    }

    /// Nil for a number no `Int` holds.
    public var int: Int? { double.flatMap { Int(exactly: $0.rounded()) } }

    public var string: String? {
        switch self {
        case .string(let value): value.isEmpty ? nil : value
        // Whole numbers without ".0"; one no `Int` holds (an id past 2^63) as the double writes it.
        case .number(let value): Int(exactly: value).map(String.init) ?? String(value)
        default: nil
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }
}

extension URL {
    func appendingQuery(_ items: [URLQueryItem]) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + items
        return components.url!
    }
}
