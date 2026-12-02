import Foundation
import Testing
@testable import SnuffleKit

@Suite("Google Translate")
struct GoogleTranslateTests {
    @Test func readsTheSentencesAndTheLanguageFound() throws {
        let data = Data(#"[[["很棒的应用程序，但小部件停止刷新。","Great app but the widget stopped refreshing. ",null,null,3],["请修复！","Please fix!",null,null,3]],null,"en",null,null,null,1,[]]"#.utf8)
        let result = try GoogleTranslate.parse(data)
        #expect(result.text == "很棒的应用程序，但小部件停止刷新。请修复！")
        #expect(result.source?.languageCode == "en")
    }

    @Test func anEmptyAnswerIsAFailure() {
        #expect(throws: URLError.self) { try GoogleTranslate.parse(Data("[null]".utf8)) }
    }

    @Test func asksForTheTargetWithTheTextInTheQuery() throws {
        let request = GoogleTranslate.request("C++ & más", to: "zh-CN")
        let url = try #require(request.url)
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "tl" }?.value == "zh-CN")
        #expect(items.first { $0.name == "q" }?.value == "C++ & más")
        #expect(request.httpMethod == "GET")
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
