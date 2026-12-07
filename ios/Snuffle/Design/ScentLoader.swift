import SwiftUI

/// The cat's sniff in time: two quick sniffs every 1.2 s, peaking at 8% and 24% of the beat. The cat (`CatHead`) and
/// every scent line waiting elsewhere (`ScentLoader`, `sniffing(_:)`) keep the same beat, counted from when the cat
/// last started sniffing.
@MainActor
enum SniffClock {
    nonisolated static let period = 1.2
    /// When the cat last started sniffing.
    static var origin = Date(timeIntervalSinceReferenceDate: 0)

    /// How strong the sniff is `t` seconds into sniffing, 0…1: the nose's swell and the head's bob.
    nonisolated static func sniff(_ t: Double) -> Double {
        let phase = t.truncatingRemainder(dividingBy: period) / period
        return max(pulse(phase, at: 0.08), pulse(phase, at: 0.24))
    }

    /// The scent lines' flash, a beat behind the nose's swell.
    nonisolated static func puff(_ t: Double) -> Double {
        let phase = t.truncatingRemainder(dividingBy: period) / period
        return max(pulse(phase, at: 0.09), pulse(phase, at: 0.25))
    }

    /// On the cat's beat at `date`.
    static func beat(at date: Date) -> (sniff: Double, puff: Double) {
        let t = max(0, date.timeIntervalSince(origin))
        return (sniff(t), puff(t))
    }

    nonisolated private static func pulse(_ phase: Double, at center: Double) -> Double {
        max(0, 1 - abs(phase - center) / 0.08)
    }
}

/// Something being waited for, in the cat's own sign instead of a spinner: its nose between two pairs of scent lines,
/// sniffing on the cat's beat. There is only ever one cat; where it is not, its scent says it is looking.
/// Sized by `controlSize`; the lines take the foreground style, the nose the accent. With Reduce Motion the lines hold
/// at half strength.
struct ScentLoader: View {
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let height = Self.height(controlSize)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let beat = reduceMotion ? nil : SniffClock.beat(at: context.date)
            Canvas { canvas, size in
                let unit = size.height / 20
                canvas.scaleBy(x: unit, y: unit)
                ScentLines.draw(in: &canvas, width: size.width / unit, gap: 13, strength: beat.map { 0.3 + 0.7 * $0.puff })
                // The nose, swelling as it sniffs.
                let swell = 1 + 0.45 * (beat?.sniff ?? 0)
                canvas.translateBy(x: size.width / unit / 2, y: 10)
                canvas.scaleBy(x: swell, y: swell)
                var nose = Path()
                nose.move(to: CGPoint(x: -4.5, y: -2.2))
                nose.addLine(to: CGPoint(x: 4.5, y: -2.2))
                nose.addLine(to: CGPoint(x: 0, y: 3.3))
                nose.closeSubpath()
                canvas.fill(nose, with: .color(accent))
                canvas.stroke(nose, with: .color(accent), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
            }
        }
        .frame(width: height * (13 + 2 * ScentLines.reach) / 20, height: height)
        .accessibilityElement()
        .accessibilityLabel(Text("正在加载"))
        .accessibilityAddTraits(.updatesFrequently)
    }

    static func height(_ size: ControlSize) -> CGFloat {
        switch size {
        case .mini: 12
        case .small: 16
        case .large, .extraLarge: 30
        default: 22
        }
    }
}

extension View {
    /// While `active`, two pairs of scent lines bracket this view, sniffing on the cat's beat: a button's label stays
    /// in place, bracketed, while what it started is under way. They hang outside the view and take no room.
    func sniffing(_ active: Bool) -> some View { modifier(Sniffing(active: active)) }
}

private struct Sniffing: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    GeometryReader { proxy in
                        // As tall as the view and a little more, up to 24 pt: they reach 15 pt out at most, so a
                        // number at a card's padded edge keeps them on the card.
                        let height = min(proxy.size.height + 6, 24)
                        let unit = height / 20
                        let gap = proxy.size.width + 6
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                            let beat = reduceMotion ? nil : SniffClock.beat(at: context.date)
                            Canvas { canvas, size in
                                canvas.scaleBy(x: unit, y: unit)
                                ScentLines.draw(in: &canvas, width: size.width / unit, gap: gap / unit, strength: beat.map { 0.3 + 0.7 * $0.puff })
                            }
                        }
                        .frame(width: gap + 2 * ScentLines.reach * unit, height: height)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    }
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.2), value: active)
            .accessibilityValue(active ? Text("正在加载") : Text(verbatim: ""))
    }
}

/// The scent lines either side of the cat's cheeks, on a grid 20 high: either side of a gap `gap` wide in the middle
/// of `width`, a long arc close in and a short one further out, both bowing away from the middle, as `(( ))`.
enum ScentLines {
    /// How far the lines reach out from the gap, stroke included.
    static let reach: CGFloat = 10

    static func draw(in canvas: inout GraphicsContext, width: CGFloat, gap: CGFloat, strength: Double?) {
        let middle = width / 2
        var lines = Path()
        for side: CGFloat in [-1, 1] {
            let edge = middle + side * gap / 2
            lines.move(to: CGPoint(x: edge, y: 2))
            lines.addQuadCurve(to: CGPoint(x: edge, y: 18), control: CGPoint(x: edge + side * 7, y: 10))
            let outer = edge + side * 5.5
            lines.move(to: CGPoint(x: outer, y: 5.5))
            lines.addQuadCurve(to: CGPoint(x: outer, y: 14.5), control: CGPoint(x: outer + side * 4.4, y: 10))
        }
        canvas.drawLayer { layer in
            layer.opacity = strength ?? 0.5
            layer.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}
