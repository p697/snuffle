import SnuffleKit
import SwiftUI

/// A place where a refresh's marks show (the highlighter, "+N", a new review or order). Each fades on its own.
enum MarkSpot: Hashable {
    /// A project's numbers: its 总览 card and its page, which the card opens.
    case project(UUID)
    /// The money on 收入 of one project, or with nil of every project.
    case money(UUID?)
    case order(String)
    case rating(UUID, ConnectorID)
    case review(String)
}

/// When a refresh's marks fade: each spot once it has been on screen for `stay` in all, so a card further down keeps
/// its marks until it is scrolled to, and a tab until it is opened. Time off screen does not count, and nothing counts
/// while the refresh is still revealing its cards. Marks never seen stay until the next refresh.
@MainActor
@Observable
final class MarkFade {
    /// Spots whose marks are fading or gone.
    private(set) var faded: Set<MarkSpot> = []

    @ObservationIgnored private let stay: Duration
    /// How many views of each spot are on screen.
    @ObservationIgnored private var onScreen: [MarkSpot: Int] = [:]
    /// Time each spot was on screen before it last went off.
    @ObservationIgnored private var seen: [MarkSpot: Duration] = [:]
    /// Spots counting down now: since when, and the wait that fades them.
    @ObservationIgnored private var counting: [MarkSpot: (since: ContinuousClock.Instant, wait: Task<Void, Never>)] = [:]
    /// Off from a refresh's start until its cards have all landed.
    @ObservationIgnored private var running = false

    init(stay: Duration) {
        self.stay = stay
    }

    func isFaded(_ spot: MarkSpot) -> Bool { faded.contains(spot) }

    /// A view of a spot with marks came on screen, or left it (`marksSeen`).
    func spot(_ spot: MarkSpot, onScreen shown: Bool) {
        let views = max(0, onScreen[spot, default: 0] + (shown ? 1 : -1))
        onScreen[spot] = views == 0 ? nil : views
        if views > 0 { count(spot) } else { pause(spot) }
    }

    /// A refresh started: its marks replace the last ones, and wait for `run`.
    func reset() {
        counting.values.forEach { $0.wait.cancel() }
        counting = [:]
        seen = [:]
        faded = []
        running = false
    }

    /// The refresh's cards have all landed: the spots on screen start counting.
    func run() {
        running = true
        onScreen.keys.forEach(count)
    }

    private func count(_ spot: MarkSpot) {
        guard running, counting[spot] == nil, !faded.contains(spot) else { return }
        let left = stay - seen[spot, default: .zero]
        let wait = Task { [weak self] in
            guard (try? await Task.sleep(for: left)) != nil else { return }
            self?.fade(spot)
        }
        counting[spot] = (.now, wait)
    }

    private func pause(_ spot: MarkSpot) {
        guard let current = counting.removeValue(forKey: spot) else { return }
        current.wait.cancel()
        seen[spot, default: .zero] += .now - current.since
    }

    private func fade(_ spot: MarkSpot) {
        counting[spot] = nil
        withAnimation(.easeIn(duration: 0.4)) { _ = faded.insert(spot) }
    }
}

extension View {
    /// Tells `MarkFade` while this spot's marks are on screen: at least 60% of it in its scroll view, on the tab in
    /// front, with the app in front.
    func marksSeen(_ spot: MarkSpot, marked: Bool) -> some View {
        modifier(MarksSeen(spot: spot, marked: marked))
    }
}

private struct MarksSeen: ViewModifier {
    var spot: MarkSpot
    var marked: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.pageShown) private var pageShown
    @Environment(\.scenePhase) private var scenePhase
    @State private var inView = false
    @State private var appeared = false
    /// What was last told, so each view counts once.
    @State private var told = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.6) { inView = $0 }
            .onAppear { appeared = true }
            .onDisappear {
                appeared = false
                tell(false)
            }
            .onChange(of: marked && inView && appeared && pageShown && scenePhase == .active, initial: true) { _, shown in
                tell(shown)
            }
    }

    private func tell(_ shown: Bool) {
        guard shown != told else { return }
        told = shown
        model.markFade.spot(spot, onScreen: shown)
    }
}
