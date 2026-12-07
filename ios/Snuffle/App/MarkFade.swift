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

/// When a refresh's marks fade: a spot counts as seen once it has stayed on screen for `glance`, and fades `stay` after
/// that, wherever the person scrolls meanwhile. A card further down keeps its marks until it is scrolled to, a tab until
/// it is opened, and one flicked past does not count. Nothing counts while the refresh is still revealing its cards.
/// Marks never seen stay until the next refresh.
@MainActor
@Observable
final class MarkFade {
    /// Spots whose marks are fading or gone.
    private(set) var faded: Set<MarkSpot> = []

    @ObservationIgnored private let glance: Duration
    @ObservationIgnored private let stay: Duration
    /// How many views of each spot are on screen.
    @ObservationIgnored private var onScreen: [MarkSpot: Int] = [:]
    /// Spots seen for `glance`: their fade no longer waits for them to stay on screen.
    @ObservationIgnored private var seen: Set<MarkSpot> = []
    /// Each spot's wait: the glance, then the stay.
    @ObservationIgnored private var waits: [MarkSpot: Task<Void, Never>] = [:]
    /// Off from a refresh's start until its cards have all landed.
    @ObservationIgnored private var running = false

    init(glance: Duration = .seconds(1), stay: Duration) {
        self.glance = glance
        self.stay = stay
    }

    func isFaded(_ spot: MarkSpot) -> Bool { faded.contains(spot) }

    /// A view of a spot with marks came on screen, or left it (`marksSeen`).
    func spot(_ spot: MarkSpot, onScreen shown: Bool) {
        let views = max(0, onScreen[spot, default: 0] + (shown ? 1 : -1))
        onScreen[spot] = views == 0 ? nil : views
        if views > 0 { watch(spot) } else { unwatch(spot) }
    }

    /// A refresh started: its marks replace the last ones, and wait for `run`.
    func reset() {
        waits.values.forEach { $0.cancel() }
        waits = [:]
        seen = []
        faded = []
        running = false
    }

    /// The refresh's cards have all landed: the spots on screen start their glance.
    func run() {
        running = true
        onScreen.keys.forEach(watch)
    }

    private func watch(_ spot: MarkSpot) {
        guard running, waits[spot] == nil, !faded.contains(spot) else { return }
        let (glance, stay) = (self.glance, self.stay)
        waits[spot] = Task { [weak self] in
            guard (try? await Task.sleep(for: glance)) != nil else { return }
            self?.seen.insert(spot)
            guard (try? await Task.sleep(for: stay)) != nil else { return }
            self?.fade(spot)
        }
    }

    /// Off screen before its glance was up: it waits to be seen again, from the start.
    private func unwatch(_ spot: MarkSpot) {
        guard !seen.contains(spot), let wait = waits.removeValue(forKey: spot) else { return }
        wait.cancel()
    }

    private func fade(_ spot: MarkSpot) {
        waits[spot] = nil
        withAnimation(.easeIn(duration: 0.4)) { _ = faded.insert(spot) }
    }
}

extension View {
    /// Tells `MarkFade` while this spot's marks are on screen: at least half of it in its scroll view, on the tab in
    /// front, with the app in front.
    func marksSeen(_ spot: MarkSpot, marked: Bool, clock: MarkFade? = nil) -> some View {
        modifier(MarksSeen(spot: spot, marked: marked, clock: clock))
    }
}

private struct MarksSeen: ViewModifier {
    var spot: MarkSpot
    var marked: Bool
    var clock: MarkFade?
    @Environment(AppModel.self) private var model
    @Environment(\.pageShown) private var pageShown
    @Environment(\.scenePhase) private var scenePhase
    @State private var inView = false
    @State private var appeared = false
    /// What was last told, so each view counts once.
    @State private var registered: MarkFade?

    func body(content: Content) -> some View {
        let activeClock = clock ?? model.markFade
        let shown = marked && inView && appeared && pageShown && scenePhase == .active
        content
            .onScrollVisibilityChange(threshold: 0.5) { inView = $0 }
            .onAppear { appeared = true }
            .onDisappear {
                appeared = false
                register(nil)
            }
            .onChange(of: shown ? ObjectIdentifier(activeClock) : nil, initial: true) { _, next in
                register(next == nil ? nil : activeClock)
            }
    }

    private func register(_ next: MarkFade?) {
        guard next !== registered else { return }
        registered?.spot(spot, onScreen: false)
        registered = next
        next?.spot(spot, onScreen: true)
    }
}
