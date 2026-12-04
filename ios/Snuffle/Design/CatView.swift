import SwiftUI

/// The cat peeking over an edge: the frame's top is the edge, the head sits behind whatever draws over it there.
/// At rest only its ear tips clear the edge; `out` brings its head up to rest its chin on it.
struct PeekingCat: View {
    var state: CatState
    /// Set ten minutes after the last refresh: the right ear flicks now and then.
    var ready = false
    /// The head's width.
    var width: CGFloat
    /// A landing's catch (`CatCatch`).
    var motion = CatMotion()

    var body: some View {
        CatHead(state: state, ready: ready, width: width, motion: motion)
            .overlay(alignment: .topTrailing) {
                // Nothing new: after a look to the left, a bubble with nothing in it.
                if state.reaction == .look {
                    NothingBubble(width: width * 0.46)
                        .offset(x: width * 0.34, y: -width * 0.04)
                        .transition(.scale(scale: 0.3, anchor: .bottomLeading).combined(with: .opacity))
                }
            }
            .animation(state.reaction == .look ? .spring(response: 0.3, dampingFraction: 0.6).delay(0.4) : .easeIn(duration: 0.15), value: state.reaction == .look)
            .offset(y: -width / CatGeometry.size.width * rimLine)
            .animation(.spring(response: 0.38, dampingFraction: state.ducking ? 1 : 0.62), value: state.out)
            .animation(.easeOut(duration: 0.1), value: state.ducking)
            .frame(width: width, alignment: .top)
            .allowsHitTesting(false)
    }

    /// Where the edge crosses the head, on its grid.
    private var rimLine: CGFloat {
        if state.ducking { return CatGeometry.Rim.ducked }
        return state.out ? CatGeometry.Rim.out : CatGeometry.Rim.rest
    }
}

/// "…" in a speech bubble: the cat found nothing to report.
private struct NothingBubble: View {
    var width: CGFloat

    var body: some View {
        HStack(spacing: width * 0.1) {
            ForEach(0..<3, id: \.self) { _ in
                Circle().frame(width: width * 0.13, height: width * 0.13)
            }
        }
        .foregroundStyle(Palette.paper)
        .frame(width: width, height: width * 0.62)
        .background(Palette.ink, in: Capsule())
        .background(alignment: .bottomLeading) {
            Circle().fill(Palette.ink).frame(width: width * 0.2, height: width * 0.2).offset(x: -width * 0.04, y: width * 0.08)
        }
    }
}

/// The paws of a head this wide, either side of its chin, over the edge it peeks over while it is out. The frame's
/// top is the paws' top.
struct CatPaws: View {
    var out: Bool
    /// The head's width.
    var width: CGFloat

    var body: some View {
        let paw = width * 0.192
        let spread = CatGeometry.pawSpread * width / CatGeometry.size.width
        HStack(spacing: 2 * spread - paw) {
            Paw(size: paw).rotationEffect(.degrees(-14), anchor: .bottom)
            Paw(size: paw).rotationEffect(.degrees(14), anchor: .bottom)
        }
        .scaleEffect(out ? 1 : 0, anchor: .bottom)
        .animation(.spring(response: 0.25, dampingFraction: 0.55).delay(out ? 0.12 : 0), value: out)
        .frame(width: width, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Paw: View {
        var size: CGFloat

        var body: some View {
            UnevenRoundedRectangle(topLeadingRadius: size / 2, bottomLeadingRadius: size * 0.42, bottomTrailingRadius: size * 0.42, topTrailingRadius: size / 2)
                .fill(Palette.cat)
                .overlay(alignment: .top) {
                    // Two toe lines.
                    HStack(spacing: size * 0.24) {
                        Capsule().frame(width: 1.4, height: size * 0.28)
                        Capsule().frame(width: 1.4, height: size * 0.28)
                    }
                    .foregroundStyle(Palette.paper.opacity(0.5))
                    .padding(.top, 1)
                }
                .frame(width: size, height: size * 0.67)
                .background(UnevenRoundedRectangle(topLeadingRadius: size / 2, bottomLeadingRadius: size * 0.42, bottomTrailingRadius: size * 0.42, topTrailingRadius: size / 2).stroke(Palette.paper, lineWidth: 4))
        }
    }
}

/// A paper panel rising from the bottom of a poster, with the cat peeking over its top trailing corner: the welcome
/// screen and the paywall, which play their own cat while the one at home ducks (`CatDirector.panels`). The cat sits
/// behind the panel, so only what rises above its edge shows; leave it about 80 pt of headroom.
private struct CatPanel: ViewModifier {
    var cat: CatState
    /// A face about 94 pt wide, 70 pt above the edge.
    private static let width: CGFloat = 112

    func body(content: Content) -> some View {
        content
            .background(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    PeekingCat(state: cat, width: Self.width)
                        .padding(.trailing, 20)
                    UnevenRoundedRectangle(topLeadingRadius: 36, topTrailingRadius: 36, style: .continuous)
                        .fill(Palette.paper)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .overlay(alignment: .topTrailing) {
                CatPaws(out: cat.out, width: Self.width)
                    .offset(y: -Self.width * CatPaws.flatDrop)
                    .padding(.trailing, 20)
            }
    }
}

extension CatPaws {
    /// How far above a straight edge the paws start, for a head 1 pt wide: they hang over it.
    static let flatDrop: CGFloat = 0.06
    /// How far below a round button's top they start: down its curve, where they sit either side of the chin.
    static let roundDrop: CGFloat = 0.05
}

extension View {
    func catPanel(_ cat: CatState) -> some View { modifier(CatPanel(cat: cat)) }
}

/// How a jump moves the head, on top of its state's own pose.
nonisolated struct CatMotion: Equatable {
    /// Positive squashes, negative stretches, about the chin.
    var squash: CGFloat = 0
    /// Degrees it leans about its chin.
    var tilt: Double = 0
    /// Degrees both ears turn outward: back while it jumps, flung up as it lands.
    var ears: Double = 0
    /// Where the eyes look instead of the state's: ahead while it jumps.
    var look: CGPoint?
}

struct CatHead: View {
    var state: CatState
    var ready = false
    var width: CGFloat
    var motion = CatMotion()
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sniffStart = Date()
    @State private var lookStart = Date()

    /// Room around the grid for scent lines, turned ears and a jump's stretch.
    private static let margin: CGFloat = 14
    /// The chin in the head's frame.
    static let chinAnchor = UnitPoint(x: CatGeometry.chin.x / CatGeometry.size.width, y: CatGeometry.chin.y / CatGeometry.size.height)

    var body: some View {
        let unit = width / CatGeometry.size.width
        TimelineView(.animation(paused: !(state.sniffing || ready || state.reaction == .look) || reduceMotion)) { context in
            let sniff = sniffPhase(at: context.date)
            let pose = pose(sniff: sniff, twitch: twitchAngle(at: context.date), look: lookSide(at: context.date))
            Canvas { canvas, _ in
                canvas.scaleBy(x: unit, y: unit)
                canvas.translateBy(x: Self.margin, y: Self.margin + sniff.bob)
                draw(&canvas, pose: pose)
            }
            .frame(width: (CatGeometry.size.width + 2 * Self.margin) * unit, height: (CatGeometry.size.height + 2 * Self.margin) * unit)
        }
        .frame(width: width, height: CatGeometry.size.height * unit)
        .keyframeAnimator(initialValue: 0.0, trigger: hopTrigger) { content, lift in
            content.offset(y: lift)
        } keyframes: { _ in
            // A sale gets a second hop; otherwise the second hop has zero height.
            KeyframeTrack {
                CubicKeyframe(-hopHeight, duration: 0.2)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
                CubicKeyframe(state.reaction == .cheer ? -hopHeight : 0, duration: 0.2)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
            }
        }
        .onChange(of: state.sniffing) { _, sniffing in if sniffing { sniffStart = .now } }
        .onChange(of: state.reactionToken) { if state.reaction == .look { lookStart = .now } }
        .modifier(CatProbe())
    }

    /// Where the eyes are during `look`, from -1 (left) to 1 (right): left, hold, right, hold, back, over 1.4 s.
    private func lookSide(at date: Date) -> Double {
        guard state.reaction == .look, !reduceMotion else { return 0 }
        let t = date.timeIntervalSince(lookStart)
        func ease(_ from: Double, _ to: Double, _ start: Double, _ length: Double) -> Double {
            let x = min(1, max(0, (t - start) / length))
            return from + (to - from) * x * x * (3 - 2 * x)
        }
        switch t {
        case ..<0.55: return ease(0, -1, 0, 0.2)
        case ..<1.15: return ease(-1, 1, 0.55, 0.25)
        default: return ease(1, 0, 1.15, 0.25)
        }
    }

    private var hopHeight: CGFloat { 9 }

    /// Hops on glee and cheer; the token makes repeated reactions hop again.
    private var hopTrigger: Int {
        (state.reaction == .glee || state.reaction == .cheer) ? state.reactionToken : -1
    }

    struct Sniff {
        var bob: CGFloat = 0
        var nose: CGFloat = 1
        var puff: Double = 0
    }

    /// Two quick sniffs every 1.2 s, as in the prototype's keyframes (8% and 24% peaks).
    private func sniffPhase(at date: Date) -> Sniff {
        guard state.sniffing, !reduceMotion else { return Sniff() }
        let t = date.timeIntervalSince(sniffStart).truncatingRemainder(dividingBy: 1.2) / 1.2
        func pulse(_ center: Double) -> Double { max(0, 1 - abs(t - center) / 0.08) }
        let p = max(pulse(0.08), pulse(0.24))
        return Sniff(bob: -3 * p, nose: 1 + 0.45 * p, puff: max(pulse(0.09), pulse(0.25)) * 1.2)
    }

    /// The right ear flicks twice at the start of every 3.2 s while `ready`.
    private func twitchAngle(at date: Date) -> Double {
        guard ready, !state.out, !reduceMotion else { return 0 }
        let t = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 3.2) / 3.2
        switch t {
        case 0..<0.02: return 16 * t / 0.02
        case 0.02..<0.04: return 16 * (1 - (t - 0.02) / 0.02)
        case 0.04..<0.055: return 10 * (t - 0.04) / 0.015
        case 0.055..<0.07: return 10 * (1 - (t - 0.055) / 0.015)
        default: return 0
        }
    }

    /// How the face looks this frame.
    struct Pose {
        /// Pupils: x sideways, y down, each -1…1.
        var look = CGPoint.zero
        /// Eyelids, 0 open to 1 shut.
        var lid: CGFloat = 0
        var happy = false
        /// Degrees each ear turns outward (negative: perked in).
        var leftEar: Double = 0
        var rightEar: Double = 0
        /// Degrees the head tips about its chin.
        var tilt: Double = 0
        var nose: CGFloat = 1
        var puff: Double = 0
    }

    private func pose(sniff: Sniff, twitch: Double, look: Double) -> Pose {
        var pose = Pose(nose: sniff.nose, puff: sniff.puff)
        if state.sniffing { pose.look.y = -0.85 }
        pose.look.x = look
        pose.tilt = 5 * look
        pose.rightEar = twitch
        switch state.reaction {
        case .glee: pose.happy = true
        case .cheer:
            pose.happy = true
            pose.leftEar = -7
            pose.rightEar = -7
        case .blink: pose.lid = 0.9
        case .flat:
            // Ears flattened, eyes down.
            pose.leftEar = 40
            pose.rightEar = 40
            pose.look.y = 0.35
        case .look, nil: break
        }
        pose.leftEar += motion.ears
        pose.rightEar += motion.ears
        pose.tilt += motion.tilt
        if let look = motion.look { pose.look = look }
        return pose
    }

    private func draw(_ canvas: inout GraphicsContext, pose: Pose) {
        let cat = GraphicsContext.Shading.color(Palette.cat)
        let eye = GraphicsContext.Shading.color(accent)
        canvas.translateBy(x: CatGeometry.chin.x, y: CatGeometry.chin.y)
        canvas.rotate(by: .degrees(pose.tilt))
        canvas.scaleBy(x: 1 + 0.7 * motion.squash, y: 1 - motion.squash)
        canvas.translateBy(x: -CatGeometry.chin.x, y: -CatGeometry.chin.y)

        // Scent lines either side of the cheeks while sniffing.
        if pose.puff > 0 {
            let y: CGFloat = 58
            var puffs = Path()
            let lines: [(x: CGFloat, bow: CGFloat, reach: CGFloat)] = [(2, -4, 5), (-5, -6, 9), (118, 4, 5), (125, 6, 9)]
            for (x, bow, reach) in lines {
                puffs.move(to: CGPoint(x: x, y: y - reach))
                puffs.addQuadCurve(to: CGPoint(x: x, y: y + reach), control: CGPoint(x: x + bow, y: y))
            }
            canvas.stroke(puffs, with: .color(Palette.cat.opacity(min(1, pose.puff))), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }

        // Ears turn about their bases: outward when positive.
        let pivot = CatGeometry.earPivot
        for (ear, x, angle) in [(CatGeometry.leftEar, pivot.x, -pose.leftEar), (CatGeometry.rightEar, CatGeometry.size.width - pivot.x, pose.rightEar)] {
            canvas.drawLayer { layer in
                layer.translateBy(x: x, y: pivot.y)
                layer.rotate(by: .degrees(angle))
                layer.translateBy(x: -x, y: -pivot.y)
                let path = Path(ear)
                layer.fill(path, with: cat)
                layer.stroke(path, with: cat, style: StrokeStyle(lineWidth: CatGeometry.earStroke, lineJoin: .round))
            }
        }

        let face = Path(CatGeometry.face)
        canvas.fill(face, with: cat)
        canvas.stroke(face, with: cat, style: StrokeStyle(lineWidth: CatGeometry.faceStroke, lineJoin: .round))

        for center in CatGeometry.eyes {
            if pose.happy {
                canvas.stroke(Path(CatGeometry.happyEye(center)), with: eye, style: StrokeStyle(lineWidth: CatGeometry.happyEyeStroke, lineCap: .round))
                continue
            }
            let rect = CatGeometry.eyeRect(center)
            canvas.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: eye)
            canvas.fill(Path(ellipseIn: CatGeometry.pupilRect(center, look: pose.look)), with: .color(Palette.onAccent))
            if pose.lid > 0.01 {
                // The lid comes down from above in the cat's own colour.
                let height = (rect.height + 3) * min(1, pose.lid)
                canvas.fill(Path(CGRect(x: rect.minX - 2, y: rect.minY - 2, width: rect.width + 4, height: height)), with: cat)
            }
        }

        // Nose, scaled about its centre while sniffing.
        canvas.drawLayer { layer in
            let c = CatGeometry.noseCenter
            layer.translateBy(x: c.x, y: c.y)
            layer.scaleBy(x: pose.nose, y: pose.nose)
            layer.translateBy(x: -c.x, y: -c.y)
            let nose = Path(CatGeometry.nose)
            layer.fill(nose, with: eye)
            layer.stroke(nose, with: eye, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
    }
}

/// Out of VoiceOver's way; UI tests launched with `-catProbe` find every cat drawn as "snuffle", to check there is
/// only ever one.
private struct CatProbe: ViewModifier {
    func body(content: Content) -> some View {
        if CatDirector.probe {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "Snuffle"))
                .accessibilityIdentifier("snuffle")
        } else {
            content.accessibilityHidden(true)
        }
    }
}
