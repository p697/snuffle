import Foundation

/// Google Translate's free web endpoints (`translate_a/single`, `client=gtx`, falling back to `clients5.google.com`
/// `translate_a/t` when the primary endpoint rejects or rate-limits a request): no key and nearly every language,
/// but unofficial, so it can turn requests away or change, and it is out of reach where Google is blocked. One GET
/// per text (it does not take POST); a long text goes in pieces that keep each URL short.
public struct GoogleTranslate: Sendable {
    public struct Result: Equatable, Sendable {
        public var text: String
        /// The language Google says the text was in.
        public var source: Locale.Language?
    }

    static let endpoint = URL(string: "https://translate.googleapis.com/translate_a/single")!
    static let fallbackEndpoint = URL(string: "https://clients5.google.com/translate_a/t")!
    /// Percent-encoded characters of text per request: a URL much longer is turned away.
    static let pieceLength = 6000
    static let requestTimeout: TimeInterval = 15

    private static let uncachedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    public var session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.uncachedSession
    }

    public func translate(_ text: String, to target: Locale.Language) async throws -> Result {
        let targetCode = Self.code(target)
        var parts: [String] = []
        var source: Locale.Language?
        for piece in Self.pieces(text) {
            let result = try await translatePiece(piece, to: targetCode)
            parts.append(result.text)
            source = source ?? result.source
        }
        return Result(text: parts.joined(separator: "\n"), source: source)
    }

    private func translatePiece(_ piece: String, to target: String) async throws -> Result {
        let (data, response) = try await session.data(for: Self.request(piece, to: target))
        if (response as? HTTPURLResponse)?.statusCode == 200, let result = try? Self.parse(data) {
            return result
        }
        // Only fall back when Google actually answered (e.g. HTTP 429 rate-limit or HTML block page).
        // Transport errors (offline, DNS, timeout) already threw above so unreachable networks fail fast.
        let (fallbackData, fallbackResponse) = try await session.data(for: Self.fallbackRequest(piece, to: target))
        guard (fallbackResponse as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try Self.parseFallback(fallbackData)
    }

    static func request(_ text: String, to target: String) -> URLRequest {
        buildRequest(endpoint, queryItems: [
            .init(name: "client", value: "gtx"), .init(name: "sl", value: "auto"), .init(name: "tl", value: target),
            .init(name: "dt", value: "t"), .init(name: "q", value: text)
        ])
    }

    static func fallbackRequest(_ text: String, to target: String) -> URLRequest {
        buildRequest(fallbackEndpoint, queryItems: [
            .init(name: "client", value: "dict-chrome-ex"), .init(name: "sl", value: "auto"), .init(name: "tl", value: target),
            .init(name: "q", value: text)
        ])
    }

    private static func buildRequest(_ url: URL, queryItems: [URLQueryItem]) -> URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = queryItems
        // A literal "+" would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!, timeoutInterval: requestTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// `[[["译文", "原文", …], …], null, "en", …]`: the translated sentences, then the language it found.
    static func parse(_ data: Data) throws -> Result {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else { throw URLError(.cannotParseResponse) }
        let text = sentences.compactMap { ($0 as? [Any])?.first as? String }.joined()
        guard !text.isEmpty else { throw URLError(.cannotParseResponse) }
        let source = root.count > 2 ? (root[2] as? String).map { Locale.Language(identifier: $0) } : nil
        return Result(text: text, source: source)
    }

    /// `[["译文", "en"]]` (when `sl=auto`) or `["译文"]`: the translated text and optional detected language.
    static func parseFallback(_ data: Data) throws -> Result {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw URLError(.cannotParseResponse)
        }
        if let pair = root.first as? [Any], let text = pair.first as? String, !text.isEmpty {
            let source = pair.count > 1 ? (pair[1] as? String).map { Locale.Language(identifier: $0) } : nil
            return Result(text: text, source: source)
        }
        if let text = root.first as? String, !text.isEmpty {
            return Result(text: text, source: nil)
        }
        throw URLError(.cannotParseResponse)
    }

    /// The text cut at line breaks into pieces short enough for one URL; an overlong line is cut anywhere.
    static func pieces(_ text: String) -> [String] {
        func cost(_ text: some StringProtocol) -> Int {
            text.addingPercentEncoding(withAllowedCharacters: .alphanumerics)?.count ?? text.utf8.count * 3
        }
        var pieces: [String] = []
        var current = ""
        var size = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineCost = cost(line) + (current.isEmpty ? 0 : 3)
            if size + lineCost <= pieceLength {
                current += (current.isEmpty ? "" : "\n") + line
                size += lineCost
                continue
            }
            if !current.isEmpty { pieces.append(current) }
            current = ""
            size = 0
            for character in line {
                let characterCost = cost(String(character))
                if size + characterCost > pieceLength {
                    pieces.append(current)
                    current = ""
                    size = 0
                }
                current.append(character)
                size += characterCost
            }
        }
        if !current.isEmpty || pieces.isEmpty { pieces.append(current) }
        return pieces
    }

    /// Google's name for a language: Chinese by script, Portuguese of Portugal apart, otherwise the bare language.
    public static func code(_ language: Locale.Language) -> String {
        let code = language.languageCode?.identifier ?? "en"
        switch code {
        case "zh":
            return Locale.Language(identifier: language.maximalIdentifier).script?.identifier == "Hant" ? "zh-TW" : "zh-CN"
        case "pt":
            return language.region?.identifier == "PT" ? "pt-PT" : "pt"
        default:
            return code
        }
    }
}
