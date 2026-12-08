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

    /// 问问's speech bubble with three dots waving inside while it answers out of sight; still with Reduce Motion.
    static func thinkingBubble(size side: CGFloat = 24) -> some View {
        ThinkingBubbleView(outline: trendBubble.outline, stroke: stroke, side: side)
    }

    nonisolated struct ThinkingDot: Equatable {
        var offsetY: Double
        var scale: Double
        var opacity: Double
    }

    /// Wave motion for one of the three dots inside `thinkingBubble` on the 24 pt grid.
    nonisolated static func thinkingDot(at t: TimeInterval, index: Int, reduceMotion: Bool) -> ThinkingDot {
        if reduceMotion {
            return ThinkingDot(offsetY: 0, scale: 0.95, opacity: 0.55 + Double(index) * 0.225)
        }
        let period = 1.15
        let stagger = 0.16 / period
        let raw = (t / period - Double(index) * stagger).truncatingRemainder(dividingBy: 1)
        let phase = raw < 0 ? raw + 1 : raw

        if phase < 0.25 {
            let u = smoothstep(phase / 0.25)
            return ThinkingDot(
                offsetY: -1.7 * u,
                scale: 0.78 + 0.36 * u,
                opacity: 0.34 + 0.66 * u
            )
        } else if phase < 0.45 {
            let u = smoothstep((phase - 0.25) / 0.20)
            return ThinkingDot(
                offsetY: -1.7 + 1.9 * u,
                scale: 1.14 - 0.22 * u,
                opacity: 1.0 - 0.40 * u
            )
        } else if phase < 0.60 {
            let u = smoothstep((phase - 0.45) / 0.15)
            return ThinkingDot(
                offsetY: 0.2 * (1 - u),
                scale: 0.92 - 0.14 * u,
                opacity: 0.60 - 0.26 * u
            )
        } else {
            return ThinkingDot(offsetY: 0, scale: 0.78, opacity: 0.34)
        }
    }

    private nonisolated static func smoothstep(_ u: Double) -> Double {
        u * u * (3 - 2 * u)
    }
}

private struct ThinkingBubbleView: View {
    let outline: Path
    let stroke: StrokeStyle
    let side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion || scenePhase != .active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                canvas.translateBy(x: size.width / 2, y: size.height / 2)
                canvas.scaleBy(x: side / 24, y: side / 24)

                var outlineContext = canvas
                outlineContext.opacity = 0.88
                outlineContext.stroke(outline, with: .foreground, style: stroke)

                for index in 0..<3 {
                    let dot = TabBarGlyph.thinkingDot(at: t, index: index, reduceMotion: reduceMotion)
                    let radius = 1.45 * dot.scale
                    let cx = Double(index - 1) * 4.3
                    let cy = -0.95 + dot.offsetY
                    var dotContext = canvas
                    dotContext.opacity = dot.opacity
                    let rect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
                    dotContext.fill(Path(ellipseIn: rect), with: .foreground)
                }
            }
            .frame(width: side, height: side)
        }
    }
}
