import AppIntents

/// 问问 from outside the app: Siri, Spotlight, the Shortcuts app or the Action button. Asks the question the shortcut
/// carries about every project, or opens 问问 ready to type.
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "问问"
    static let description = IntentDescription("问一个关于你的产品的问题，或者打开问问直接输入。")
    /// Before iOS 26; `supportedModes` says the same from there.
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "问题")
    var question: String?

    @Dependency var ask: AskStore

    static var parameterSummary: some ParameterSummary {
        Summary("问问 \(\.$question)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        ask.ask(fromShortcut: question)
        return .result()
    }
}

/// The shortcuts the system offers without setting anything up. Phrases are in `AppShortcuts.xcstrings`; a shipped
/// phrase is what people say to Siri, so add new ones rather than rewording these.
struct SnuffleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskIntent(),
            phrases: ["问问 \(.applicationName)", "在 \(.applicationName) 里问一下"],
            shortTitle: "问问",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
    }
}
