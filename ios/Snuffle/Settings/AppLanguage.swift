import Foundation
import UIKit

/// Resolves the app's active localization name for the language row in 设置 and builds the deep link to iOS Settings.
enum AppLanguage {
    /// The app's active bundle localization code (e.g. `"zh-Hans"`, `"en"`, `"es-419"`), reflecting any iOS per-app
    /// language override.
    static var currentCode: String {
        activeCode(from: Bundle.main.preferredLocalizations)
    }

    /// The active language's name in its own script (e.g. `"简体中文"`, `"English"`, `"Español (Latinoamérica)"`).
    static var currentDisplayName: String {
        displayName(for: currentCode)
    }

    /// Snuffle's page in the system Settings app, where iOS manages per-app language selection.
    static var settingsURL: URL? {
        URL(string: UIApplication.openSettingsURLString)
    }

    static func activeCode(from preferredLocalizations: [String]) -> String {
        preferredLocalizations.first { !$0.isEmpty && $0 != "Base" } ?? "en"
    }

    /// The language's autonym with its leading character capitalized for standalone UI labels.
    static func displayName(for identifier: String) -> String {
        let locale = Locale(identifier: identifier)
        let raw = locale.localizedString(forIdentifier: identifier) ?? identifier
        guard let first = raw.first else { return raw }
        return String(first).uppercased(with: locale) + raw.dropFirst()
    }
}
