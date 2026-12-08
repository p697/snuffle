import SnuffleKit
import SwiftUI

// 问问's conversation is built from a few surfaces: its words straight on the paper; a card for what it shows; the
// same card raised while it waits on the person; a strip for what is done or offered in passing; an inset inside a
// card. Buttons and tags are capsules. A number read from a source is condensed (`Typeface.number`) at 40, 30, 22 or
// 15; the accent marks only a cited number, a chart's focus and what waits on the person.

enum Corner {
    static let card: CGFloat = 22
    static let strip: CGFloat = 16
    static let inset: CGFloat = 14
    static let stripHeight: CGFloat = 52
}

extension View {
    /// A card: white, no border. `raised` lifts one off the paper while it waits on the person.
    func cardSurface(raised: Bool = false) -> some View {
        // The shadow on the shape alone: on the whole view it would fall under every button and number inside.
        background {
            RoundedRectangle(cornerRadius: Corner.card, style: .continuous)
                .fill(Palette.card)
                .shadow(color: Palette.shadow.opacity(raised ? 0.09 : 0), radius: 14, y: 10)
        }
    }

    /// A strip: one line of something done, or offered in passing.
    func stripSurface() -> some View {
        padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: Corner.stripHeight, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Corner.strip, style: .continuous))
    }

    /// An inset inside a card: a draft, a quote, numbers set side by side.
    func insetSurface() -> some View {
        background(Palette.pill, in: RoundedRectangle(cornerRadius: Corner.inset, style: .continuous))
    }
}

/// Where something 问问 did or asks for stands, the same shape wherever it shows: a dot while it waits on the person, a
/// spinner while it runs, an ink tick once done, a grey ring once taken back or turned down, and amber "!" when it
/// needs the person.
struct StateGlyph: View {
    enum Kind { case waiting, running, done, undone, declined, attention }
    var kind: Kind
    var size: CGFloat = 20
    @Environment(\.accent) private var accent

    var body: some View {
        ZStack {
            switch kind {
            case .waiting:
                Circle().fill(accent.opacity(0.4)).frame(width: size * 0.7, height: size * 0.7)
                Circle().fill(accent).frame(width: size * 0.42, height: size * 0.42)
            case .running:
                ProgressView().controlSize(.small)
            case .done:
                Circle().fill(Palette.ink)
                Image(systemName: "checkmark").font(.system(size: size * 0.48, weight: .heavy)).foregroundStyle(Palette.card)
            case .undone:
                Circle().strokeBorder(Palette.faint, lineWidth: 1.5)
                Image(systemName: "arrow.uturn.backward").font(.system(size: size * 0.44, weight: .bold)).foregroundStyle(Palette.mute)
            case .declined:
                Circle().strokeBorder(Palette.faint, lineWidth: 1.5)
                Capsule().fill(Palette.mute).frame(width: size * 0.4, height: 2)
            case .attention:
                Circle().fill(Palette.warnSoft)
                Text(verbatim: "!").font(.system(size: size * 0.6, weight: .black)).foregroundStyle(Palette.warn)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A card's choice: 48 tall and as wide as the one beside it. A card has at most one ink button; red goes ahead with a
/// delete.
struct WideButtonStyle: ButtonStyle {
    enum Role { case primary, secondary, destructive }
    var role: Role = .primary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(role == .secondary ? Palette.ink : Palette.paper)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .opacity(pressed ? 0.84 : enabled ? 1 : 0.4)
            .animation(pressed ? .easeOut(duration: 0.08) : .spring(response: 0.28, dampingFraction: 0.72), value: pressed)
    }

    private var fill: Color {
        switch role {
        case .primary: Palette.ink
        case .secondary: Palette.pill
        case .destructive: Palette.bad
        }
    }
}

/// A strip's own button: a 36 pt capsule, ink when it is the way forward.
struct SmallButtonStyle: ButtonStyle {
    var filled = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 14, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(filled ? Palette.paper : Palette.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(filled ? Palette.ink : Palette.pill, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.95 : 1)
            .opacity(pressed ? 0.84 : enabled ? 1 : 0.4)
            .animation(pressed ? .easeOut(duration: 0.08) : .spring(response: 0.28, dampingFraction: 0.72), value: pressed)
    }
}

/// 撤销 and its kind: a word in ink, with a thumb's room around it.
struct TextButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.45 : enabled ? 1 : 0.35)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// What a block is and where it comes from: a service's mark or a project's badge, then words.
/// Bold over a chart under an answer, plain for the kicker over a card's own title or an attached number.
struct SourceLine: View {
    var title: String
    var caption: String?
    var platform: ConnectorID?
    var project: Project?
    var bold = false

    var body: some View {
        HStack(spacing: bold ? 7 : 6) {
            if let platform {
                PlatformLogo(platform: platform, size: bold ? 18 : 16)
            } else if let project {
                ProjectBadge(project: project, size: bold ? 18 : 16)
            }
            if let caption {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: bold ? 7 : 6) {
                        heading
                        source("· " + caption)
                    }
                    .lineLimit(1)
                    .fixedSize()

                    VStack(alignment: .leading, spacing: 2) {
                        heading.lineLimit(bold ? nil : 2)
                        source(caption)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                heading
                    .lineLimit(bold ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var heading: some View {
        Text(verbatim: title)
            .font(.system(size: bold ? 13 : 12, weight: bold ? .bold : .semibold))
            .foregroundStyle(bold ? Palette.ink : Palette.ink2)
    }

    private func source(_ name: String) -> some View {
        Text(verbatim: name)
            .font(.system(size: bold ? 13 : 12, weight: bold ? .regular : .semibold))
            .foregroundStyle(Palette.ink2)
    }
}

/// The one card on the accent: what Pro gives, in a line, and the way there.
struct ProCard: View {
    var line: String
    var button: String
    var buttonId: String
    var go: () -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.fill").font(.system(size: 18, weight: .bold))
                Text(verbatim: "Snuffle Pro").font(.system(size: 19, weight: .heavy))
            }
            if !line.isEmpty {
                Text(verbatim: line).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Button(button, action: go)
                .buttonStyle(WideButtonStyle())
                // Ink on the accent in either mode.
                .environment(\.colorScheme, .light)
                .accessibilityIdentifier(buttonId)
        }
        .foregroundStyle(Palette.onAccent)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent, in: RoundedRectangle(cornerRadius: Corner.card, style: .continuous))
    }
}

/// Snuffle's cat as a mark: its head and ears in ink, its eyes in the accent. Where 问问 signs something it did.
struct CatMark: View {
    var size: CGFloat = 26
    @Environment(\.accent) private var accent

    var body: some View {
        ZStack {
            Head().fill(Palette.ink)
            HStack(spacing: size * 0.18) {
                Circle().fill(accent).frame(width: size * 0.13, height: size * 0.13)
                Circle().fill(accent).frame(width: size * 0.13, height: size * 0.13)
            }
            .offset(y: size * 0.1)
        }
        .frame(width: size, height: size * 22 / 26)
        .accessibilityHidden(true)
    }

    /// The head in a 26 × 22 box: two ears and a round chin.
    private nonisolated struct Head: Shape {
        func path(in rect: CGRect) -> Path {
            let x = rect.width / 26, y = rect.height / 22
            func p(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: rect.minX + px * x, y: rect.minY + py * y) }
            var path = Path()
            path.move(to: p(3, 2))
            path.addLine(to: p(9, 7))
            path.addQuadCurve(to: p(17, 7), control: p(13, 5.5))
            path.addLine(to: p(23, 2))
            path.addQuadCurve(to: p(24, 13), control: p(25, 9))
            path.addQuadCurve(to: p(13, 21), control: p(23, 21))
            path.addQuadCurve(to: p(2, 13), control: p(3, 21))
            path.addQuadCurve(to: p(3, 2), control: p(1, 9))
            path.closeSubpath()
            return path
        }
    }
}
