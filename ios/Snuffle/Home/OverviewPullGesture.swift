import SwiftUI

/// The system refresh control can keep the overview pinned below its resting position on Duo
/// even after the action returns. Observe the scroll view's own drag without changing its insets.
struct OverviewPullGesture: ViewModifier {
    let refresh: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.pageShown) private var shown
    @Environment(\.scenePhase) private var scene
    @State private var pull = OverviewPull()

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: OverviewPull.Sample.self) { geometry in
                OverviewPull.Sample(geometry)
            } action: { _, sample in
                pull.move(to: sample)
            }
            .onScrollPhaseChange { _, phase, context in
                guard shown, scene == .active else { return }
                if pull.transition(to: phase, at: .init(context.geometry)) { refresh() }
            }
            .onChange(of: scene) { pull = OverviewPull() }
            .onChange(of: shown) { pull = OverviewPull() }
            .onDisappear { pull = OverviewPull() }
            .overlay(alignment: .top) {
                if pull.hint != .hidden {
                    let armed = pull.hint == .armed
                    Image(systemName: armed ? "arrow.up" : "arrow.down")
                        .font(.body.bold())
                        .foregroundStyle(armed ? Palette.onAccent : Palette.ink2)
                        .frame(width: 32, height: 32)
                        .background(armed ? accent : Palette.track, in: Circle())
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct OverviewPull {
    enum Hint { case hidden, pulling, armed }

    /// Keep per-frame work independent of the number of cards. Only publish threshold or layout changes.
    struct Sample: Equatable {
        let size: CGSize
        let top: CGFloat
        let hint: Hint

        init(_ geometry: ScrollGeometry) {
            size = geometry.containerSize
            top = geometry.contentInsets.top
            let distance = -geometry.contentOffset.y - top
            hint = distance >= 68 ? .armed : distance >= 44 ? .pulling : .hidden
        }

        func sameViewport(as other: Sample) -> Bool {
            size == other.size && top == other.top
        }
    }

    private var start: Sample?
    private(set) var hint = Hint.hidden

    mutating func move(to sample: Sample) {
        guard let start else { return }
        guard sample.sameViewport(as: start) else { self = OverviewPull(); return }
        hint = sample.hint
    }

    mutating func transition(to phase: ScrollPhase, at sample: Sample) -> Bool {
        if phase == .interacting {
            start = sample
            hint = sample.hint
            return false
        }
        defer { self = OverviewPull() }
        guard let start, phase == .decelerating || phase == .idle else { return false }
        // Use the actual release position, even if the last geometry notification was coalesced.
        return sample.sameViewport(as: start) && sample.hint == .armed
    }
}
