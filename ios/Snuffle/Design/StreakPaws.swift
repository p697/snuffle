import SwiftUI

/// Three days in a row of refreshing: a paw for each, walking toward the refresh button, the third pressed down like a
/// stamp. Shown only just before Snuffle asks for a rating (`ReviewAsker`); it says nothing and asks nothing itself.
struct StreakPaws: View {
    var reduceMotion: Bool
    /// The third paw lands.
    var stamp: () -> Void

    /// From the first paw to the third one landing.
    static let length: Duration = .milliseconds(600)
    private static let beats: [Duration] = [.milliseconds(120), .milliseconds(150), .milliseconds(330)]

    @State private var shown = 0

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Image(systemName: "pawprint.fill")
                    .font(.system(size: index == 2 ? 16 : 13, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    // Left, right, left: a cat's steps.
                    .rotationEffect(.degrees(index == 1 ? 12 : -12))
                    .offset(y: index == 1 ? -7 : 0)
                    .scaleEffect(index < shown || reduceMotion ? 1 : index == 2 ? 1.9 : 0.5)
                    .opacity(index < shown ? (index == 2 ? 1 : 0.55) : 0)
            }
        }
        .accessibilityHidden(true)
        .task {
            for (index, beat) in Self.beats.enumerated() {
                try? await Task.sleep(for: beat)
                guard !Task.isCancelled else { return }
                let landing = index == 2
                withAnimation(landing && !reduceMotion ? .spring(response: 0.26, dampingFraction: 0.48) : .easeOut(duration: 0.16)) { shown = index + 1 }
                if landing { stamp() }
            }
        }
    }
}
