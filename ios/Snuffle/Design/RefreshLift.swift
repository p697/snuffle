import SwiftUI

extension View {
    /// A project's place on screen while a refresh reveals it: on its turn (`CardStage.loading`) it lifts, with a
    /// stroke running round its outline. Every page that shows projects uses it, so the reveal reads the same wherever
    /// the refresh is watched. `bleed` lets a row inside a card group lift as a card of its own without moving.
    func refreshLift(_ stage: CardStage, cornerRadius: CGFloat, bleed: CGFloat = 0) -> some View {
        modifier(RefreshLift(lifted: stage == .loading, cornerRadius: cornerRadius, bleed: bleed))
    }
}

private struct RefreshLift: ViewModifier {
    var lifted: Bool
    var cornerRadius: CGFloat
    var bleed: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, bleed)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if lifted { OutlineTrace(cornerRadius: cornerRadius) }
            }
            .shadow(color: Palette.shadow.opacity(lifted ? (colorScheme == .dark ? 0.6 : 0.16) : 0), radius: 17, y: 14)
            .scaleEffect(lifted ? 1.02 : 1)
            .padding(.horizontal, -bleed)
            .zIndex(lifted ? 1 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: lifted)
    }
}

/// A short ink stroke running round a card's outline while its numbers are read. It follows the card's own rounded
/// shape, so it turns with the corners instead of running past them. With Reduce Motion the whole outline is drawn, still.
private struct OutlineTrace: View {
    var cornerRadius: CGFloat
    @State private var phase: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TraceSegment(phase: phase, length: reduceMotion ? 1 : 0.16, cornerRadius: cornerRadius, inset: 1.25)
            .stroke(Palette.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The part of a rounded rectangle's outline from `phase` to `phase + length`, wrapping past the start.
nonisolated private struct TraceSegment: Shape {
    var phase: Double
    var length: Double
    var cornerRadius: CGFloat
    /// Half the stroke width, so the stroke stays inside the card.
    var inset: CGFloat

    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let outline = RoundedRectangle(cornerRadius: cornerRadius - inset, style: .continuous)
            .path(in: rect.insetBy(dx: inset, dy: inset))
        guard length < 1 else { return outline }
        let start = phase - phase.rounded(.down)
        let end = start + length
        var path = outline.trimmedPath(from: start, to: min(end, 1))
        if end > 1 { path.addPath(outline.trimmedPath(from: 0, to: end - 1)) }
        return path
    }
}
