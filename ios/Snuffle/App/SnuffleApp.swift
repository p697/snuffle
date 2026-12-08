import AppIntents
import SnuffleKit
import SwiftUI
import UserNotifications

@main
struct SnuffleApp: App {
    @State private var model: AppModel
    @State private var ask: AskStore
    @State private var translator = ReviewTranslator()
    @State private var tasks: TaskStore
    @State private var notifications: TaskNotificationDelegate

    init() {
        let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String
        let group = prefix.map { $0 + SharedContainer.keychainGroupSuffix }
        let model = AppModel(
            credentials: KeychainCredentialStore(accessGroup: group),
            pro: ProStore()
        )
        _model = State(initialValue: model)
        let ask = AskStore(model: model)
        let tasks = TaskStore(model: model, ask: ask)
        ask.tasks = tasks
        _ask = State(initialValue: ask)
        // `AskIntent` hands its question to the same store.
        AppDependencyManager.shared.add(dependency: ask)
        _tasks = State(initialValue: tasks)
        let notifications = TaskNotificationDelegate()
        notifications.tasks = tasks
        UNUserNotificationCenter.current().delegate = notifications
        _notifications = State(initialValue: notifications)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(ask)
                .environment(tasks)
                .environment(translator)
                .environment(\.accent, model.settings.accent.color)
                .preferredColorScheme(model.settings.theme.colorScheme)
                .tint(Palette.ink)
                .task {
                    // Defer PostHog SDK setup past the first frame so cold launch stays fast.
                    Analytics.start()
                    Analytics.setWorkspace(demoMode: model.settings.demoMode, projectCount: model.workspace.projects.count)
                    Analytics.setPro(model.pro.isPro)
                }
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
