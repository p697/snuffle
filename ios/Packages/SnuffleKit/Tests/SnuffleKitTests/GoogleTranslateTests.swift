import Foundation
import Synchronization
import Testing
@testable import SnuffleKit

private final class MockTranslateProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    static let handler = Mutex<Handler?>(nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Google Translate", .serialized)
struct GoogleTranslateTests {
    private func mockSession(_ handler: @escaping MockTranslateProtocol.Handler) -> URLSession {
        MockTranslateProtocol.handler.withLock { $0 = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTranslateProtocol.self]
        return URLSession(configuration: config)
    }

    @Test func readsTheSentencesAndTheLanguageFound() throws {
        let data = Data(#"[[["很棒的应用程序，但小部件停止刷新。","Great app but the widget stopped refreshing. ",null,null,3],["请修复！","Please fix!",null,null,3]],null,"en",null,null,null,1,[]]"#.utf8)
        let result = try GoogleTranslate.parse(data)
        #expect(result.text == "很棒的应用程序，但小部件停止刷新。请修复！")
        #expect(result.source?.languageCode == "en")
    }

    @Test func anEmptyAnswerIsAFailure() {
        #expect(throws: URLError.self) { try GoogleTranslate.parse(Data("[null]".utf8)) }
    }

    @Test func parsesFallbackAnswerWithAndWithoutLanguage() throws {
        let detected = try GoogleTranslate.parseFallback(Data(#"[["你好世界","en"]]"#.utf8))
        #expect(detected.text == "你好世界")
        #expect(detected.source?.languageCode == "en")

        let plain = try GoogleTranslate.parseFallback(Data(#"["你好世界"]"#.utf8))
        #expect(plain.text == "你好世界")
        #expect(plain.source == nil)

        #expect(throws: URLError.self) { try GoogleTranslate.parseFallback(Data(#"[[""]]"#.utf8)) }
    }

    @Test func asksForTheTargetWithTheTextInTheQuery() throws {
        let request = GoogleTranslate.request("C++ & más", to: "zh-CN")
        let url = try #require(request.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "tl" }?.value == "zh-CN")
        #expect(items.first { $0.name == "q" }?.value == "C++ & más")
        #expect(request.httpMethod == "GET")
    }

    @Test func fallbackRequestEncodesPlusAndUsesDictClient() throws {
        let request = GoogleTranslate.fallbackRequest("C++ & más", to: "zh-CN")
        let url = try #require(request.url)
        #expect(url.host == "clients5.google.com")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "client" }?.value == "dict-chrome-ex")
        #expect(items.first { $0.name == "tl" }?.value == "zh-CN")
        #expect(items.first { $0.name == "q" }?.value == "C++ & más")
    }

    @Test func fallsBackToSecondaryEndpointWhenPrimaryRateLimits() async throws {
        let hosts = Mutex<[String]>([])
        let session = mockSession { request in
            let url = request.url!
            let host = url.host ?? ""
            hosts.withLock { $0.append(host) }
            if host == "translate.googleapis.com" {
                let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil)!
                return (response, Data("Too Many Requests".utf8))
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"[["很棒的应用","en"]]"#.utf8))
        }
        defer { MockTranslateProtocol.handler.withLock { $0 = nil } }

        let result = try await GoogleTranslate(session: session).translate("Great app", to: Locale.Language(identifier: "zh-Hans"))
        #expect(result.text == "很棒的应用")
        #expect(result.source?.languageCode == "en")
        #expect(hosts.withLock { $0 } == ["translate.googleapis.com", "clients5.google.com"])
    }

    @Test func doesNotFallBackWhenNetworkIsUnreachable() async {
        let hosts = Mutex<[String]>([])
        let session = mockSession { request in
            hosts.withLock { $0.append(request.url?.host ?? "") }
            throw URLError(.notConnectedToInternet)
        }
        defer { MockTranslateProtocol.handler.withLock { $0 = nil } }

        await #expect(throws: URLError.self) {
            _ = try await GoogleTranslate(session: session).translate("Great app", to: Locale.Language(identifier: "zh-Hans"))
        }
        #expect(hosts.withLock { $0 } == ["translate.googleapis.com"])
    }

    @Test func longTextGoesInShortPiecesThatJoinBack() {
        let line = String(repeating: "シンプルで使いやすいです。", count: 60)
        let text = [line, "short", line].joined(separator: "\n")
        let pieces = GoogleTranslate.pieces(text)
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)?.count ?? 0) <= GoogleTranslate.pieceLength })
        #expect(pieces.joined().replacingOccurrences(of: "\n", with: "") == text.replacingOccurrences(of: "\n", with: ""))
        #expect(GoogleTranslate.pieces("Hello\nWorld") == ["Hello\nWorld"])
    }

    @Test func namesLanguagesTheWayGoogleDoes() {
        #expect(GoogleTranslate.code(Locale.Language(identifier: "zh-Hans")) == "zh-CN")
        #expect(GoogleTranslate.code(Locale.Language(identifier: "zh-Hant")) == "zh-TW")
        #expect(GoogleTranslate.code(Locale.Language(identifier: "pt-BR")) == "pt")
        #expect(GoogleTranslate.code(Locale.Language(identifier: "pt-PT")) == "pt-PT")
        #expect(GoogleTranslate.code(Locale.Language(identifier: "es-419")) == "es")
        #expect(GoogleTranslate.code(Locale.Language(identifier: "ja")) == "ja")
    }
}
