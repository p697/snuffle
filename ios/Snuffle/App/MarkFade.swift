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
final class MarkFade {
    /// Per-spot observable cell so fading one card or review never invalidates sibling views during scrolling.
    @MainActor
    @Observable
    fileprivate final class Cell {
        var faded = false
    }

    private let glance: Duration
    private let stay: Duration
    private var cells: [MarkSpot: Cell] = [:]
    /// How many views of each spot are on screen.
    private var onScreen: [MarkSpot: Int] = [:]
    /// Spots seen for `glance`: their fade no longer waits for them to stay on screen.
    private var seen: Set<MarkSpot> = []
    /// Each spot's wait: the glance, then the stay.
    private var waits: [MarkSpot: Task<Void, Never>] = [:]
    /// Off from a refresh's start until its cards have all landed.
    private var running = false
    /// Bumped on every reset so a fade task whose sleep resolved just before `reset()` cannot fade the next refresh.
    private var generation: UInt64 = 0

    init(glance: Duration = .seconds(1), stay: Duration) {
        self.glance = glance
        self.stay = stay
    }

    func isFaded(_ spot: MarkSpot) -> Bool {
        cell(for: spot).faded
    }

    private func cell(for spot: MarkSpot) -> Cell {
        if let existing = cells[spot] { return existing }
        let created = Cell()
        cells[spot] = created
        return created
    }

    /// A view of a spot with marks came on screen, or left it (`marksSeen`).
    func spot(_ spot: MarkSpot, onScreen shown: Bool) {
        let views = max(0, onScreen[spot, default: 0] + (shown ? 1 : -1))
        onScreen[spot] = views == 0 ? nil : views
        if views > 0 { watch(spot) } else { unwatch(spot) }
    }

    /// A refresh started: its marks replace the last ones, and wait for `run`.
    func reset() {
        generation &+= 1
        waits.values.forEach { $0.cancel() }
        waits = [:]
        seen = []
        for cell in cells.values where cell.faded { cell.faded = false }
        // Drop cells no longer on screen so historical review/order spots do not accumulate across refreshes.
        cells = cells.filter { onScreen[$0.key] != nil }
        running = false
    }

    /// The refresh's cards have all landed: the spots on screen start their glance.
    func run() {
        running = true
        onScreen.keys.forEach(watch)
    }

    private func watch(_ spot: MarkSpot) {
        guard running, waits[spot] == nil, cells[spot]?.faded != true else { return }
        let (glance, stay, generation) = (self.glance, self.stay, self.generation)
        waits[spot] = Task { [weak self] in
            guard (try? await Task.sleep(for: glance)) != nil else { return }
            guard let self, !Task.isCancelled, self.generation == generation, self.running else { return }
            self.seen.insert(spot)
            guard (try? await Task.sleep(for: stay)) != nil else { return }
            guard !Task.isCancelled, self.generation == generation, self.running else { return }
            self.fade(spot, generation: generation)
        }
    }

    /// Off screen before its glance was up: it waits to be seen again, from the start.
    private func unwatch(_ spot: MarkSpot) {
        guard !seen.contains(spot), let wait = waits.removeValue(forKey: spot) else { return }
        wait.cancel()
    }

    private func fade(_ spot: MarkSpot, generation: UInt64) {
        guard self.generation == generation, running else { return }
        waits[spot] = nil
        let target = cell(for: spot)
        guard !target.faded else { return }
        withAnimation(.easeIn(duration: 0.4)) { target.faded = true }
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
    /// Kept outside SwiftUI state tracking so scrolling never invalidates `MarksSeen.body`.
    @State private var tracker = Tracker()

    private struct RegistrationKey: Equatable {
        let clockId: ObjectIdentifier
        let spot: MarkSpot
        let marked: Bool
        let pageShown: Bool
        let active: Bool
    }

    @MainActor
    private final class Tracker {
        var inView = false
        var appeared = false
        var registered: (clock: MarkFade, spot: MarkSpot)?

        func sync(clock: MarkFade, spot: MarkSpot, marked: Bool, pageShown: Bool, active: Bool) {
            let shown = marked && inView && appeared && pageShown && active
            let next: (clock: MarkFade, spot: MarkSpot)? = shown ? (clock, spot) : nil
            if let current = registered, let target = next, current.clock === target.clock, current.spot == target.spot {
                return
            }
            registered?.clock.spot(registered!.spot, onScreen: false)
            registered = next
            next?.clock.spot(next!.spot, onScreen: true)
        }
    }

    func body(content: Content) -> some View {
        let activeClock = clock ?? model.markFade
        let active = scenePhase == .active
        let key = RegistrationKey(clockId: ObjectIdentifier(activeClock), spot: spot, marked: marked, pageShown: pageShown, active: active)
        content
            .onScrollVisibilityChange(threshold: 0.5) { visible in
                tracker.inView = visible
                tracker.sync(clock: activeClock, spot: spot, marked: marked, pageShown: pageShown, active: active)
            }
            .onAppear {
                tracker.appeared = true
                tracker.sync(clock: activeClock, spot: spot, marked: marked, pageShown: pageShown, active: active)
            }
            .onDisappear {
                tracker.appeared = false
                tracker.sync(clock: activeClock, spot: spot, marked: false, pageShown: false, active: false)
            }
            .onChange(of: key, initial: true) {
                tracker.sync(clock: activeClock, spot: spot, marked: marked, pageShown: pageShown, active: active)
            }
    }
}
