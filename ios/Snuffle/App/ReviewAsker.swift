import SnuffleKit
import StoreKit
import SwiftUI
import UIKit

/// Asks iOS for the App Store rating dialog at a good moment. `ReviewPrompt` decides when the person qualifies and how
/// often; this waits for the screen to settle (no sheet, no keys, no refresh running), then for it to stay still, and
/// gives up after `settleWindow`. A success moment is dropped by any touch while it stays still; the refresh streak
/// asks sooner, and only another tab or leaving the app drops it. Once a session (30 minutes away starts a new
/// one), never after a setback in it, never in demo mode. Nothing custom is shown, and nothing is read back: iOS
/// says neither whether the dialog appeared nor what was given.
@MainActor
final class ReviewAsker {
    /// Set by `AppModel`.
    var demoMode: () -> Bool = { false }
    var refreshing: () -> Bool = { false }
    /// The streak's three paws beside the refresh button, just before it asks (`StreakPaws`).
    var stampStreak: () -> Void = {}

    static let settleWindow: Duration = .seconds(15)
    static let sessionGap: TimeInterval = 30 * 60

    private let store = SharedContainer.reviewPrompt
    private lazy var prompt = store.load() ?? ReviewPrompt()
    private var enabled: Bool
    private var task: Task<Void, Never>?
    private var touches = 0
    private var keyboard = false
    private var tried = false
    private var hadSetback = false
    private var backgroundAt: Date?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        // Unit tests host the app and UI tests pass -noAnalytics: no dialog in either, unless a test asks for the streak.
        enabled = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil && !arguments.contains("-noAnalytics")
        #if DEBUG
        // `-reviewStreak`: two days of refreshes already behind, so today's first smooth refresh asks.
        if arguments.contains("-reviewStreak") {
            enabled = true
            var streak = ReviewPrompt()
            for days in [2.0, 1.0] { streak.refreshed(at: Date(timeIntervalSinceNow: -days * 86_400)) }
            prompt = streak
        }
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = true }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = false }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Moments

    /// A refresh of the person's own numbers ran to the end and the cat is back in. A failed source is a setback; an
    /// award brought asks when its certificate closes instead.
    func refreshed(failed: Bool, awarded: Bool) {
        prompt.refreshed(at: .now)
        save()
        if failed { return setback() }
        if !awarded, prompt.streakReached { ask(.refresh) }
    }

    /// An award closed, a card shared, 👍 on an answer, a reply sent.
    func moment(_ source: Analytics.ReviewSource) {
        if prompt.momentsOpen { ask(source) }
    }

    /// Something went wrong for the person: nothing more this session.
    func setback() {
        hadSetback = true
        cancel()
    }

    /// 给 Snuffle 评分 in 设置 opened the App Store.
    func ratedByHand() {
        tried = true
        cancel()
        prompt.ratedByHand(at: .now)
        save()
    }

    // MARK: Interruptions

    func sceneActive(_ active: Bool) {
        if !active {
            backgroundAt = backgroundAt ?? .now
            cancel()
        } else if let away = backgroundAt {
            if Date.now.timeIntervalSince(away) >= Self.sessionGap {
                tried = false
                hadSetback = false
            }
            backgroundAt = nil
        }
    }

    func touched() { touches += 1 }

    /// Another tab: whatever was waiting is dropped.
    func cancel() {
        task?.cancel()
        task = nil
    }

    // MARK: Asking

    private var allowed: Bool {
        enabled && !tried && !hadSetback && !demoMode() && prompt.allows(at: .now, version: Self.version)
    }

    private func ask(_ source: Analytics.ReviewSource) {
        guard allowed, task == nil else { return }
        task = Task { [weak self] in
            await self?.run(source)
            if !Task.isCancelled { self?.task = nil }
        }
    }

    private func run(_ source: Analytics.ReviewSource) async {
        let deadline = ContinuousClock.now + Self.settleWindow
        while !settled {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let touchesBefore = touches
        let streak = source == .refresh
        // The streak asks half a second after its third paw lands.
        if streak { stampStreak() }
        try? await Task.sleep(for: streak ? StreakPaws.length + .milliseconds(500) : .milliseconds(1500))
        guard !Task.isCancelled, settled, allowed, streak || touches == touchesBefore, let scene = Self.scene else { return }
        tried = true
        prompt.asked(at: .now, version: Self.version)
        save()
        AppStore.requestReview(in: scene)
        Analytics.reviewRequested(source)
    }

    /// In front, nothing presented over the app, no keys up and no refresh running.
    private var settled: Bool {
        guard let scene = Self.scene, let root = scene.keyWindow?.rootViewController else { return false }
        return root.presentedViewController == nil && !keyboard && !refreshing()
    }

    private func save() { store.save(prompt) }

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// The App Store's page for writing a review, for 设置.
    static let writeReview = URL(string: "https://apps.apple.com/app/id6837571701?action=write-review")!
}
