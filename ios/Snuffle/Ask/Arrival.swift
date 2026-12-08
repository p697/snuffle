import SwiftUI

/// Comes into place a moment after what came before it, fading in as it rises the last few points, so what lands
/// together reads in order rather than popping in at once. Only fades with Reduce Motion; gone at once as it leaves.
struct Arrival: ViewModifier {
    /// Its place in the order things come in.
    var index: Int
    /// In place; until then it waits, faded out and a little low.
    var settled: Bool
    /// How long the first waits.
    var lead = 0.12
    /// How far under its place it waits.
    var rise: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .opacity(settled ? 1 : 0)
            .offset(y: settled || still ? 0 : rise)
            .animation(settled ? .easeOut(duration: 0.28).delay(lead + 0.06 * Double(index)) : nil, value: settled)
    }
}

extension View {
    /// Comes in (`Arrival`) as it appears, while the person watches it land; there from the start when it came
    /// before they looked, as in a page opened afterwards.
    func arrives(_ index: Int, live: Bool, rise: CGFloat = 10) -> some View {
        modifier(Arriving(index: index, live: live, rise: rise))
    }
}

private struct Arriving: ViewModifier {
    var index: Int
    var live: Bool
    var rise: CGFloat
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .modifier(Arrival(index: index, settled: settled || !live, lead: 0, rise: rise))
            .onAppear { settled = true }
    }
}
