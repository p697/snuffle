import SnuffleKit
import SwiftUI

/// Decides when the cat peeks up behind the refresh button with a proactive contextual question, enforcing strict
/// anti-interruption rules: at most once per cold launch, 24-hour per-topic cooldown, automatic retraction when ignored,
/// and instant suppression whenever the person is refreshing, typing, playing with the cat, or viewing a sheet.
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

    static let cooldownDuration: TimeInterval = 24 * 3600
    static let defaultDelay: Duration = .milliseconds(1300)
    static let autoRetireDelay: Duration = .seconds(12)

    /// Debug launch flag `-catNudgeNow` forces immediate, cooldown-free evaluation for UI tests.
    static var forceNowForTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-catNudgeNow")
        #else
        false
        #endif
    }

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "snuffle.catNudge.cooldowns",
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
        if shownThisLaunch, !testing { return }

        let cooldowns = testing ? Set<String>() : activeCooldownKeys(at: context.now)
        guard let candidate = CatNudgeEngine.best(for: context, cooldownKeys: cooldowns, metricTitle: metricTitle) else {
            pendingTask?.cancel()
            pendingTask = nil
            return
        }

        pendingTask?.cancel()
        if testing || delay == .zero {
            present(candidate, testing: testing)
            return
        }

        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.current == nil else { return }
            self.present(candidate, testing: false)
        }
    }

    /// The person tapped the bubble to act on it. Returns the nudge so the host can ask or refresh.
    @discardableResult
    func tap() -> CatNudge? {
        guard let nudge = current else { return nil }
        clearTimers()
        current = nil
        recordCooldown(nudge.dedupeKey, at: now())
        Analytics.catNudge(.tapped, kind: nudge.kind)
        return nudge
    }

    /// The person explicitly dismissed the bubble (× or swipe down).
    func dismiss() {
        guard let nudge = current else { return }
        clearTimers()
        current = nil
        recordCooldown(nudge.dedupeKey, at: now())
        Analytics.catNudge(.dismissed, kind: nudge.kind)
    }

    /// Hides any active or pending bubble without counting as a manual dismissal (e.g. sheet opened or refresh began).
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

    func activeCooldownKeys(at date: Date) -> Set<String> {
        let cutoff = date.timeIntervalSince1970 - Self.cooldownDuration
        let stored = loadCooldowns()
        return Set(stored.compactMap { $0.value > cutoff ? $0.key : nil })
    }

    private func present(_ nudge: CatNudge, testing: Bool) {
        pendingTask = nil
        shownThisLaunch = true
        current = nudge
        Analytics.catNudge(.shown, kind: nudge.kind)

        guard !testing else { return }
        retireTask?.cancel()
        retireTask = Task { [weak self] in
            try? await Task.sleep(for: Self.autoRetireDelay)
            guard !Task.isCancelled, let self, self.current?.dedupeKey == nudge.dedupeKey else { return }
            self.recordCooldown(nudge.dedupeKey, at: self.now())
            self.current = nil
        }
    }

    private func clearTimers() {
        pendingTask?.cancel()
        pendingTask = nil
        retireTask?.cancel()
        retireTask = nil
    }

    private func recordCooldown(_ key: String, at date: Date) {
        let cutoff = date.timeIntervalSince1970 - Self.cooldownDuration
        var map = loadCooldowns().filter { $0.value > cutoff }
        map[key] = date.timeIntervalSince1970
        defaults.set(map, forKey: storageKey)
    }

    private func loadCooldowns() -> [String: TimeInterval] {
        defaults.dictionary(forKey: storageKey) as? [String: TimeInterval] ?? [:]
    }
}

/// Speech bubble anchored above the centered peeking cat behind the refresh button.
struct CatNudgeBubble: View {
    var nudge: CatNudge
    var act: () -> Void
    var dismiss: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

            // Centered tail pointing straight down to the cat behind the refresh button.
            BubbleTail()
                .fill(Palette.card)
                .overlay {
                    BubbleTailStroke()
                        .stroke(Palette.line, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 16, height: 8)
                .offset(y: -1)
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
