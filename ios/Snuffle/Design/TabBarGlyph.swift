import SwiftUI

/// Centered paths in points on a 24 pt grid, optically sized for the 20 pt medium symbols beside them in the tab bar.
/// Drawn smaller, as a row's icon, they keep their proportions and line weight.
struct TabBarGlyph {
    private let outline: Path
    private let detail: Path
    private static let stroke = StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round)

    func image(selected: Bool, size side: CGFloat = 24) -> some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: side / 24, y: side / 24)
            if selected { context.fill(outline, with: .foreground) }
            context.stroke(outline, with: .foreground, style: Self.stroke)
            // Cut the mark out of the filled silhouette so the capsule shows through in either appearance.
            if selected { context.blendMode = .destinationOut }
            context.stroke(detail, with: .foreground, style: Self.stroke)
        }
        .frame(width: side, height: side)
    }

    static let coin = TabBarGlyph(
        outline: Path(ellipseIn: CGRect(x: -9.8, y: -9.8, width: 19.6, height: 19.6)),
        detail: Path { path in
            path.move(to: CGPoint(x: 0, y: -6))
            path.addLine(to: CGPoint(x: 0, y: -4.35))
            path.move(to: CGPoint(x: 0, y: 4.7))
            path.addLine(to: CGPoint(x: 0, y: 6.25))

            path.move(to: CGPoint(x: 3.1, y: -3.1))
            path.addCurve(to: CGPoint(x: -3.15, y: -2.5), control1: CGPoint(x: 2, y: -4.8), control2: CGPoint(x: -2.9, y: -5))
            path.addCurve(to: CGPoint(x: 3.25, y: 2.4), control1: CGPoint(x: -3.45, y: 0.5), control2: CGPoint(x: 2.9, y: -0.4))
            path.addCurve(to: CGPoint(x: -3.4, y: 3.5), control1: CGPoint(x: 3.55, y: 5.1), control2: CGPoint(x: -1.6, y: 5.5))
        }
    )

    static let trendBubble = TabBarGlyph(
        outline: Path { path in
            path.move(to: CGPoint(x: -5.7, y: -9))
            path.addLine(to: CGPoint(x: 5.7, y: -9))
            path.addQuadCurve(to: CGPoint(x: 10.7, y: -4), control: CGPoint(x: 10.7, y: -9))
            path.addLine(to: CGPoint(x: 10.7, y: 2.6))
            path.addQuadCurve(to: CGPoint(x: 6, y: 7.1), control: CGPoint(x: 10.7, y: 7.1))
            path.addLine(to: CGPoint(x: -2.6, y: 7.1))
            path.addLine(to: CGPoint(x: -8.1, y: 10))
            path.addLine(to: CGPoint(x: -7.4, y: 6.7))
            path.addQuadCurve(to: CGPoint(x: -10.7, y: 2.3), control: CGPoint(x: -10.7, y: 5.7))
            path.addLine(to: CGPoint(x: -10.7, y: -4))
            path.addQuadCurve(to: CGPoint(x: -5.7, y: -9), control: CGPoint(x: -10.7, y: -9))
            path.closeSubpath()
        },
        detail: Path { path in
            path.move(to: CGPoint(x: -5.2, y: 2))
            path.addLine(to: CGPoint(x: -1.9, y: -1.6))
            path.addLine(to: CGPoint(x: 1.1, y: 0.6))
            path.addLine(to: CGPoint(x: 5, y: -3.4))
        }
    )
}
