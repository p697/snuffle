import SwiftUI

extension View {
    /// Pull to refresh without the system refresh control. `UIRefreshControl` can stay pinned with a frozen spinner when
    /// the app leaves the front, or the Duo changes posture, while its action is still running, and only a scroll
    /// clears it. This reads the scroll view's natural overscroll on release and starts `action` without holding the
    /// list down; the page or the refresh button shows the progress.
    func pullToRefresh(_ action: @escaping () -> Void) -> some View {
        modifier(PullToRefresh(action: action))
    }
}

private struct PullToRefresh: ViewModifier {
    let action: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.pageShown) private var shown
    @Environment(\.scenePhase) private var scene
    @State private var pull = ScrollPull()

    func body(content: Content) -> some View {
        content
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollGeometryChange(for: ScrollPull.Sample.self) { geometry in
                ScrollPull.Sample(geometry)
            } action: { _, sample in
                pull.move(to: sample)
            }
            .onScrollPhaseChange { _, phase, context in
                guard shown, scene == .active else { return }
                if pull.transition(to: phase, at: .init(context.geometry)) { action() }
            }
            .onChange(of: scene) { pull = ScrollPull() }
            .onChange(of: shown) { pull = ScrollPull() }
            .onDisappear { pull = ScrollPull() }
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

struct ScrollPull {
    enum Hint { case hidden, pulling, armed }

    /// Keep per-frame work independent of the page's content. Only publish threshold or layout changes.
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
        guard sample.sameViewport(as: start) else { self = ScrollPull(); return }
        hint = sample.hint
    }

    mutating func transition(to phase: ScrollPhase, at sample: Sample) -> Bool {
        if phase == .interacting {
            start = sample
            hint = sample.hint
            return false
        }
        defer { self = ScrollPull() }
        guard let start, phase == .decelerating || phase == .idle else { return false }
        // Use the actual release position, even if the last geometry notification was coalesced.
        return sample.sameViewport(as: start) && sample.hint == .armed
    }
}
