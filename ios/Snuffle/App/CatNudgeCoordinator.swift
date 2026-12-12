import SnuffleKit
import SwiftUI

/// Decides when the cat peeks up behind the refresh button with a proactive contextual question, enforcing strict
/// anti-interruption rules across launches:
/// - Global cooldown between any two bubbles: 6h normally, backing off to 12h / 24h / 48h after consecutive dismissals
///   or ignores (resetting back to 6h when the person taps a bubble).
/// - Rolling 24-hour daily cap: at most 2 bubbles in `.natural`, 1 in `.importantOnly`.
/// - Per-topic cooldown: 48h for anomalies/reviews/ToDos, 7 days for late-night check-ins.
/// - Immediate recording on presentation so closing the app or switching tabs never re-triggers the same bubble.
@MainActor
@Observable
final class CatNudgeCoordinator {
    /// Currently presented bubble above the refresh button; nil when quiet.
    private(set) var current: CatNudge?
    /// Whether a proactive nudge has already appeared during this cold launch.
    private(set) var shownThisLaunch = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey: String
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    @ObservationIgnored private var retireTask: Task<Void, Never>?

    static let defaultStorageKey = "snuffle.catNudge.pacing"
    static let legacyStorageKey = "snuffle.catNudge.cooldowns"

    static let topicCooldown: TimeInterval = 48 * 3600
    /// Organic 3–5 day cooldown window for after-midnight care so it feels warm and occasional rather than clockwork.
    static let lateNightMinCooldown: TimeInterval = 72 * 3600
    static let lateNightMaxCooldown: TimeInterval = 120 * 3600
    static let dayWindow: TimeInterval = 24 * 3600
    static let defaultDelay: Duration = .milliseconds(2200)
    static let autoRetireDelay: Duration = .seconds(12)

    /// Global minimum gap between any two proactive bubbles, backing off when ignored or dismissed.
    static func globalCooldown(for ignoredStreak: Int) -> TimeInterval {
        switch ignoredStreak {
        case ...0: 6 * 3600
        case 1: 12 * 3600
        case 2: 24 * 3600
        default: 48 * 3600
        }
    }

    static func dailyCap(for frequency: AppSettings.CatNudgeFrequency) -> Int {
        switch frequency {
        case .natural: 2
        case .importantOnly: 1
        case .off: 0
        }
    }

    static func topicCooldown(for kind: CatNudge.Kind, at date: Date = Date(), cursor: Int = 0) -> TimeInterval {
        switch kind {
        case .lateNight:
            // Irregular 3–5 day spread (in whole hours) so late-night check-ins never feel fixed to a schedule.
            let spanHours = Int((lateNightMaxCooldown - lateNightMinCooldown) / 3600) + 1
            let daySeed = Int(date.timeIntervalSince1970 / 86_400)
            let mixed = abs((daySeed &* 37) &+ (cursor &* 13) &+ 7)
            return lateNightMinCooldown + TimeInterval((mixed % spanHours) * 3600)
        default:
            return topicCooldown
        }
    }

    /// Debug launch flag `-catNudgeNow` forces immediate, cooldown-free evaluation for UI tests.
    static var forceNowForTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-catNudgeNow")
        #else
        false
        #endif
    }

    struct PacingState: Codable, Equatable {
        var lastShownAt: TimeInterval?
        var recentShows: [TimeInterval] = []
        var topicCooldownUntil: [String: TimeInterval] = [:]
        var ignoredStreak: Int = 0
        var lateNightCursor: Int = 0

        init(
            lastShownAt: TimeInterval? = nil,
            recentShows: [TimeInterval] = [],
            topicCooldownUntil: [String: TimeInterval] = [:],
            ignoredStreak: Int = 0,
            lateNightCursor: Int = 0
        ) {
            self.lastShownAt = lastShownAt
            self.recentShows = recentShows
            self.topicCooldownUntil = topicCooldownUntil
            self.ignoredStreak = ignoredStreak
            self.lateNightCursor = lateNightCursor
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lastShownAt = try c.decodeIfPresent(TimeInterval.self, forKey: .lastShownAt)
            recentShows = try c.decodeIfPresent([TimeInterval].self, forKey: .recentShows) ?? []
            topicCooldownUntil = try c.decodeIfPresent([String: TimeInterval].self, forKey: .topicCooldownUntil) ?? [:]
            ignoredStreak = try c.decodeIfPresent(Int.self, forKey: .ignoredStreak) ?? 0
            lateNightCursor = try c.decodeIfPresent(Int.self, forKey: .lateNightCursor) ?? 0
        }
    }

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = CatNudgeCoordinator.defaultStorageKey,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.now = now
    }

    /// Re-evaluates whether to show, keep or hide the proactive bubble for the current screen state.
    func evaluate(
        context: CatNudgeEngine.Context,
        blocked: Bool,
        metricTitle: @escaping (Metric, Project) -> String = { metric, _ in metric.title },
        delay: Duration = CatNudgeCoordinator.defaultDelay
    ) {
        if blocked || context.frequency == .off {
            suppress()
            return
        }

        // Keep an already-visible bubble until the user acts, dismisses, or it gently retires.
        if current != nil { return }

        let testing = Self.forceNowForTests
        if !testing {
            if shownThisLaunch { return }
            guard canShow(at: context.now, frequency: context.frequency) else {
                pendingTask?.cancel()
                pendingTask = nil
                return
            }
        }

        let state = loadState(prunedAt: context.now)
        var resolvedContext = context
        resolvedContext.lateNightIndex = state.lateNightCursor
        let cooldowns = testing ? Set<String>() : Set(state.topicCooldownUntil.keys)
        guard let candidate = CatNudgeEngine.best(for: resolvedContext, cooldownKeys: cooldowns, metricTitle: metricTitle) else {
            pendingTask?.cancel()
            pendingTask = nil
            return
        }

        pendingTask?.cancel()
        if testing || delay == .zero {
            present(candidate, at: context.now, testing: testing)
            return
        }

        let scheduledAt = context.now
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.current == nil else { return }
            let presentAt = max(scheduledAt, self.now())
            guard self.canShow(at: presentAt, frequency: context.frequency) else { return }
            self.present(candidate, at: presentAt, testing: false)
        }
    }

    /// The person tapped the bubble to act on it: resets backoff streak so normal pacing resumes.
    @discardableResult
    func tap() -> CatNudge? {
        guard let nudge = current else { return nil }
        clearTimers()
        current = nil
        let date = now()
        updateState(at: date) { state in
            state.ignoredStreak = 0
            if state.topicCooldownUntil[nudge.dedupeKey] == nil {
                state.topicCooldownUntil[nudge.dedupeKey] = date.timeIntervalSince1970 + Self.topicCooldown(for: nudge.kind, at: date, cursor: state.lateNightCursor)
            }
        }
        Analytics.catNudge(.tapped, kind: nudge.kind)
        return nudge
    }

    /// The person explicitly dismissed the bubble (× or swipe down): lengthens the next global cooldown.
    func dismiss() {
        guard let nudge = current else { return }
        clearTimers()
        current = nil
        let date = now()
        updateState(at: date) { state in
            state.ignoredStreak = min(state.ignoredStreak + 1, 4)
            if state.topicCooldownUntil[nudge.dedupeKey] == nil {
                state.topicCooldownUntil[nudge.dedupeKey] = date.timeIntervalSince1970 + Self.topicCooldown(for: nudge.kind, at: date, cursor: state.lateNightCursor)
            }
        }
        Analytics.catNudge(.dismissed, kind: nudge.kind)
    }

    /// Hides any active or pending bubble without incrementing the ignore streak (e.g. sheet opened or refresh began).
    func suppress() {
        clearTimers()
        if current != nil {
            current = nil
        }
    }

    /// Resets in-memory launch state (used when switching between live and demo workspaces).
    func resetForModeChange() {
        clearTimers()
        current = nil
        shownThisLaunch = false
    }

    /// Whether global cooldown and daily cap allow presenting another proactive bubble at `date`.
    func canShow(at date: Date, frequency: AppSettings.CatNudgeFrequency) -> Bool {
        let cap = Self.dailyCap(for: frequency)
        guard cap > 0 else { return false }
        let state = loadState(prunedAt: date)
        if state.recentShows.count >= cap { return false }
        if let lastShown = state.lastShownAt {
            let minGap = Self.globalCooldown(for: state.ignoredStreak)
            if date.timeIntervalSince1970 - lastShown < minGap { return false }
        }
        return true
    }

    func activeCooldownKeys(at date: Date) -> Set<String> {
        let state = loadState(prunedAt: date)
        return Set(state.topicCooldownUntil.keys)
    }

    private func present(_ nudge: CatNudge, at date: Date, testing: Bool) {
        pendingTask = nil
        shownThisLaunch = true
        current = nudge
        Analytics.catNudge(.shown, kind: nudge.kind)

        guard !testing else { return }
        // Record global cooldown, daily count and topic cooldown immediately upon presentation so switching tabs or
        // killing the app right away never causes back-to-back bubbles on the next open.
        updateState(at: date) { state in
            let ts = date.timeIntervalSince1970
            let cursor = state.lateNightCursor
            state.lastShownAt = ts
            state.recentShows.append(ts)
            state.topicCooldownUntil[nudge.dedupeKey] = ts + Self.topicCooldown(for: nudge.kind, at: date, cursor: cursor)
            if nudge.kind == .lateNight {
                state.lateNightCursor = (cursor + 1) % CatNudgeEngine.lateNightVariantCount
            }
        }

        retireTask?.cancel()
        retireTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autoRetireDelay)
            guard !Task.isCancelled, let self, self.current?.dedupeKey == nudge.dedupeKey else { return }
            self.updateState(at: self.now()) { state in
                state.ignoredStreak = min(state.ignoredStreak + 1, 4)
            }
            self.current = nil
        }
    }

    private func clearTimers() {
        pendingTask?.cancel()
        pendingTask = nil
        retireTask?.cancel()
        retireTask = nil
    }

    private func loadState(prunedAt date: Date) -> PacingState {
        let ts = date.timeIntervalSince1970
        var state: PacingState
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(PacingState.self, from: data) {
            state = decoded
        } else {
            state = PacingState()
        }
        state.recentShows = state.recentShows.filter { ts - $0 < Self.dayWindow && $0 <= ts + 60 }
        state.topicCooldownUntil = state.topicCooldownUntil.filter { $0.value > ts }
        return state
    }

    private func updateState(at date: Date, _ mutate: (inout PacingState) -> Void) {
        var state = loadState(prunedAt: date)
        mutate(&state)
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

/// Speech bubble anchored above the centered peeking cat behind the refresh button.
struct CatNudgeBubble: View {
    var nudge: CatNudge
    var act: () -> Void
    var dismiss: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.adaptive) private var adaptive
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: act) {
                    HStack(alignment: .center, spacing: 10) {
                        Text(nudge.message)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                        Text(nudge.cta)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Palette.onAccent)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(accent, in: Capsule())
                            .fixedSize()
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catNudgeAction")

                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.mute)
                        .frame(width: 24, height: 24)
                        .background(Palette.pill, in: Circle())
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.9))
                .accessibilityLabel(Text("收起猫猫提醒"))
                .accessibilityIdentifier("catNudgeDismiss")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 8)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.line))
            .shadow(color: Palette.shadow.opacity(0.14), radius: 14, y: 6)

            // Centered tail pointing straight down to the cat behind the bottom-center refresh button.
            // Hidden when the refresh button lives in a side rail so the pointer never aims at empty space.
            if !adaptive.usesSideRail {
                BubbleTail()
                    .fill(Palette.card)
                    .overlay {
                        BubbleTailStroke()
                            .stroke(Palette.line, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    }
                    .frame(width: 16, height: 8)
                    .offset(y: -1)
            }
        }
        .offset(y: max(0, dragOffset))
        .opacity(max(0.25, 1 - Double(max(0, dragOffset)) / 90))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    if value.translation.height > 0 { dragOffset = value.translation.height }
                }
                .onEnded { value in
                    if value.translation.height > 32 || value.predictedEndTranslation.height > 80 {
                        dismiss()
                    } else {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.78)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catNudgeBubble")
    }
}

private nonisolated struct BubbleTail: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

private nonisolated struct BubbleTailStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return p
    }
}

/// Reading the page takes precedence over a tip. Programmatic scrolling and tapping the bubble
/// are unaffected, and this never counts as dismissing the cat's advice.
struct YieldNudgeOnScroll: ViewModifier {
    @Environment(CatNudgeCoordinator.self) private var nudges: CatNudgeCoordinator?

    func body(content: Content) -> some View {
        content.onScrollPhaseChange { _, phase in
            if phase == .interacting { nudges?.suppress() }
        }
    }
}
