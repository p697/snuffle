import Foundation
import Testing
@testable import SnuffleKit

@Suite("Review language")
struct ReviewLanguageTests {
    private func review(title: String? = nil, _ body: String, language: String? = nil) -> Review {
        Review(storeId: "1", platform: language == nil ? .appStore : .googlePlay, projectId: UUID(), rating: 4, title: title, body: body,
               language: language, createdAt: .now)
    }

    @Test func recognizesTheWordsOfAReview() {
        #expect(ReviewLanguage.of(review(title: "良い", "シンプルで使いやすいです。ウィジェットがもっと大きいと嬉しいです。"))?.languageCode == "ja") // l10n-ignore
        #expect(ReviewLanguage.of(review("Bra app, men synkningen är långsam på iPad."))?.languageCode == "sv")
    }

    @Test func theWordsWinOverTheLanguageGooglePlayGives() {
        // A Spanish phone, an English review.
        let written = review("The app closes when I attach a large PDF. Otherwise I really like it.", language: "es_ES")
        #expect(ReviewLanguage.of(written)?.languageCode == "en")
    }

    @Test func tooFewWordsFallBackToGooglePlayOrNothing() {
        #expect(ReviewLanguage.of(review("Super!", language: "de_DE"))?.languageCode == "de")
        #expect(ReviewLanguage.of(review("ok")) == nil)
    }

    @Test func variantsReadAsTheSameLanguage() {
        let simplified = Locale.Language(identifier: "zh-Hans")
        #expect(ReviewLanguage.reads(Locale.Language(identifier: "zh-Hant"), as: simplified))
        #expect(ReviewLanguage.reads(Locale.Language(identifier: "pt-PT"), as: Locale.Language(identifier: "pt-BR")))
        #expect(!ReviewLanguage.reads(Locale.Language(identifier: "ja"), as: simplified))
        #expect(!ReviewLanguage.reads(Locale.Language(identifier: "en"), as: simplified))
    }
}
