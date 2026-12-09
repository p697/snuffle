import XCTest
@testable import Snuffle

@MainActor
final class AppLanguageTests: XCTestCase {
    func testActiveCodeSkipsBaseAndFallsBackToEnglish() {
        XCTAssertEqual(AppLanguage.activeCode(from: ["zh-Hans", "en"]), "zh-Hans")
        XCTAssertEqual(AppLanguage.activeCode(from: ["Base", "ja"]), "ja")
        XCTAssertEqual(AppLanguage.activeCode(from: ["", "Base"]), "en")
        XCTAssertEqual(AppLanguage.activeCode(from: []), "en")
    }

    func testDisplayNameUsesCapitalizedNativeAutonym() {
        XCTAssertEqual(AppLanguage.displayName(for: "zh-Hans"), "简体中文")
        XCTAssertEqual(AppLanguage.displayName(for: "zh-Hant"), "繁體中文")
        XCTAssertEqual(AppLanguage.displayName(for: "en"), "English")
        XCTAssertEqual(AppLanguage.displayName(for: "ja"), "日本語")
        XCTAssertEqual(AppLanguage.displayName(for: "ko"), "한국어")
        XCTAssertEqual(AppLanguage.displayName(for: "de"), "Deutsch")
        XCTAssertEqual(AppLanguage.displayName(for: "es"), "Español")
        XCTAssertEqual(AppLanguage.displayName(for: "es-419"), "Español (Latinoamérica)")
        XCTAssertEqual(AppLanguage.displayName(for: "fr"), "Français")
        XCTAssertEqual(AppLanguage.displayName(for: "it"), "Italiano")
        XCTAssertEqual(AppLanguage.displayName(for: "pt-BR"), "Português (Brasil)")
        XCTAssertEqual(AppLanguage.displayName(for: "pt-PT"), "Português (Portugal)")
        XCTAssertEqual(AppLanguage.displayName(for: "ru"), "Русский")
        XCTAssertEqual(AppLanguage.displayName(for: "uk"), "Українська")
        XCTAssertEqual(AppLanguage.displayName(for: "tr"), "Türkçe")
        XCTAssertEqual(AppLanguage.displayName(for: "vi"), "Tiếng Việt")
        XCTAssertEqual(AppLanguage.displayName(for: "th"), "ไทย")
        XCTAssertEqual(AppLanguage.displayName(for: "hi"), "हिन्दी")
        XCTAssertEqual(AppLanguage.displayName(for: "ar"), "العربية")
    }

    func testSettingsURLAndPrefersShowingLanguageSettings() {
        XCTAssertNotNil(AppLanguage.settingsURL)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIPrefersShowingLanguageSettings") as? Bool, true)
    }
}
