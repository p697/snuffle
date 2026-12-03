import SnuffleKit
import SwiftUI

@main
struct SnuffleApp: App {
    @State private var model: AppModel
    @State private var ask: AskStore
    @State private var translator = ReviewTranslator()

    init() {
        Analytics.start()
        let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String
        let group = prefix.map { $0 + SharedContainer.keychainGroupSuffix }
        let model = AppModel(
            credentials: KeychainCredentialStore(accessGroup: group),
            pro: ProStore()
        )
        _model = State(initialValue: model)
        _ask = State(initialValue: AskStore(model: model))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(ask)
                .environment(translator)
                .environment(\.accent, model.settings.accent.color)
                .preferredColorScheme(model.settings.theme.colorScheme)
                .tint(Palette.ink)
        }
    }
}

extension AppSettings.Theme {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
