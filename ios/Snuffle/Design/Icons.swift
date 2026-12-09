import SwiftUI

// The app's icon voice comes from the tab bar: SF Symbols at medium weight, outlined, filled only while a state is
// on (a selected tab, a running task). Three sizes, plus two for controls with a shape of their own (a glyph on an
// ink disc, a selection circle); an icon inside a text label takes the label's font instead. Where a row leads to a
// tab, it uses that tab's glyph (`RowIcon(glyph:)`).
// Buttons stand on one of three bases: glass (header buttons, as the navigation bar's own), ink (a screen's one
// primary action) or nothing (secondary actions inside a card).

extension Font {
    /// Header buttons, the composer and the tab bar, in a 44 pt hit area.
    static let navIcon = Font.system(size: 20, weight: .medium)
    /// A row's, a menu's or a panel tile's leading icon (`RowIcon`).
    static let rowIcon = Font.system(size: 17, weight: .medium)
    /// Trailing chevrons and arrows, small badges and clear buttons.
    static let metaIcon = Font.system(size: 13, weight: .semibold)
    /// A glyph on a 36 pt ink disc (send, the empty composer's microphone): a step heavier, so it holds against the fill.
    static let primaryIcon = Font.system(size: 18, weight: .semibold)
    /// Selection circles and the add and remove circles of an editable list, at the system's own size.
    static let controlIcon = Font.system(size: 22)
}

extension View {
    /// Liquid Glass where the system has it, as the navigation bar's own buttons; before iOS 26 a white disc with a
    /// hairline, the closest look on paper.
    @ViewBuilder
    func glassBackground<S: InsettableShape>(in shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(Palette.card, in: shape)
                .overlay(shape.strokeBorder(Palette.line))
        }
    }
}

/// A row's leading icon on a 32 pt rounded tile: a symbol, or one of the tab bar's drawn glyphs where a row leads to
/// that tab (问问's bubble).
struct RowIcon: View {
    private var symbol: String?
    private var glyph: TabBarGlyph?
    private var tint: Color
    private var fill: Color

    init(symbol: String, tint: Color = Palette.ink, fill: Color = Palette.pill) {
        self.symbol = symbol
        self.tint = tint
        self.fill = fill
    }

    init(glyph: TabBarGlyph, tint: Color = Palette.ink, fill: Color = Palette.pill) {
        self.glyph = glyph
        self.tint = tint
        self.fill = fill
    }

    var body: some View {
        Group {
            if let glyph {
                glyph.image(selected: false, size: 20)
            } else if let symbol {
                Image(systemName: symbol).font(.rowIcon)
            }
        }
        .foregroundStyle(tint)
        .frame(width: 32, height: 32)
        .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// 问问's allowance mark: a lightning bolt drawn as an outline whose corners the round line join softens, where
/// `bolt.fill` is a solid of sharp points. Stroke it at the width of the icons beside it.
nonisolated struct RoundBolt: Shape {
    func path(in rect: CGRect) -> Path {
        // On a 24 pt grid, like the symbols.
        let points: [CGPoint] = [
            CGPoint(x: 13.6, y: 2.6), CGPoint(x: 5.2, y: 13.8), CGPoint(x: 11.4, y: 13.8),
            CGPoint(x: 10.4, y: 21.4), CGPoint(x: 18.8, y: 10.2), CGPoint(x: 12.6, y: 10.2)
        ]
        let scale = min(rect.width, rect.height) / 24
        let origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
        var path = Path()
        path.addLines(points.map { CGPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) })
        path.closeSubpath()
        return path
    }
}
