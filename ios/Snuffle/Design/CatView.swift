import SnuffleKit
import SwiftUI

/// The cat peeking over an edge: the frame's top is the edge, the head sits behind whatever draws over it there.
/// At rest only its ear tips clear the edge; `out` brings its head up to rest its chin on it.
struct PeekingCat: View {
    var state: CatState
    /// Set ten minutes after the last refresh: the right ear flicks now and then.
    var ready = false
    /// The head's width.
    var width: CGFloat
    var hopLimit: CGFloat = 9
    /// A landing's catch (`CatCatch`).
    var motion = CatMotion()
    /// A tap pokes it, a hold makes it purr; otherwise touches go through to what is behind.
    var touchable = false
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        CatHead(state: state, ready: ready, width: width, hopLimit: hopLimit, motion: motion, touchable: touchable)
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
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: state.peeking)
            .animation(.easeOut(duration: 0.1), value: state.ducking)
            .frame(width: width, alignment: .top)
            .allowsHitTesting(touchable)
    }

    /// Where the edge crosses the head, on its grid.
    private var rimLine: CGFloat {
        // A hat rises above its ears: ducking takes it down with them.
        if state.ducking { return CatGeometry.Rim.ducked - (model?.catWear.hat == true ? CatGeometry.hatRise : 0) }
        if state.out { return CatGeometry.Rim.out }
        return state.peeking ? CatGeometry.Rim.peek : CatGeometry.Rim.rest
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
    /// Petted: the paws press the edge in turn, a cat kneading.
    var kneading = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One paw's press, every `kneadStep` seconds the other one.
    static let kneadStep = 0.36

    var body: some View {
        let paw = width * 0.192
        let spread = CatGeometry.pawSpread * width / CatGeometry.size.width
        TimelineView(.animation(paused: !kneading || reduceMotion)) { context in
            let press = kneading && !reduceMotion ? Self.press(at: context.date.timeIntervalSinceReferenceDate) : (left: 0, right: 0)
            HStack(spacing: 2 * spread - paw) {
                Paw(size: paw).rotationEffect(.degrees(-14), anchor: .bottom)
                    .scaleEffect(x: 1, y: 1 - 0.14 * press.left, anchor: .bottom)
                    .offset(y: paw * 0.19 * press.left)
                Paw(size: paw).rotationEffect(.degrees(14), anchor: .bottom)
                    .scaleEffect(x: 1, y: 1 - 0.14 * press.right, anchor: .bottom)
                    .offset(y: paw * 0.19 * press.right)
            }
        }
        .scaleEffect(out ? 1 : 0, anchor: .bottom)
        .animation(.spring(response: 0.25, dampingFraction: 0.55).delay(out ? 0.12 : 0), value: out)
        .frame(width: width, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// How far down each paw is pressed, 0…1, `t` seconds on the clock.
    nonisolated static func press(at t: Double) -> (left: CGFloat, right: CGFloat) {
        let phase = t / kneadStep
        let down = CGFloat(sin(.pi * phase.truncatingRemainder(dividingBy: 1)))
        return Int(phase) % 2 == 0 ? (down, 0) : (0, down)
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
                    PeekingCat(state: cat, width: Self.width, touchable: true)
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
    var hopLimit: CGFloat = 9
    var motion = CatMotion()
    /// A tap pokes it, a hold makes it purr.
    var touchable = false
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(CatDirector.self) private var director: CatDirector?
    @Environment(AppModel.self) private var model: AppModel?
    @State private var sniffStart = Date()
    @State private var reactionStart = Date()
    /// What it is doing of its own (`CatLife`), while it lasts.
    @State private var act: Played?

    struct Played: Equatable {
        var act: CatLife.Act
        var start = Date.now
    }

    /// The chin in the head's frame.
    static let chinAnchor = UnitPoint(x: CatGeometry.chin.x / CatGeometry.size.width, y: CatGeometry.chin.y / CatGeometry.size.height)

    var body: some View {
        let unit = width / CatGeometry.size.width
        let dozing = dozes
        // The clock runs only while something moves: a cat at rest draws nothing per frame.
        let moving = state.sniffing || state.reaction == .look || state.reading || state.watching || state.petted || act != nil
        TimelineView(.animation(paused: !moving || reduceMotion)) { context in
            let sniff = sniffPhase(at: context.date)
            let pose = pose(at: context.date, sniff: sniff, dozing: dozing)
            CatFace(pose: pose, unit: unit, bob: sniff.bob, squash: motion.squash, accent: accent, wear: wear)
                .equatable()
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
        .onChange(of: Cue(reaction: state.reaction, token: state.reactionToken)) {
            reactionStart = .now
            // A reaction that plays out over time (`CatLife.reaction`): the clock runs meanwhile.
            if [.calm, .concerned, .puzzled, .flat, .meet, .yawn].contains(state.reaction) { play(.react) }
            // An answer worth cheering (the director's, not a refresh's) gets a light tap with its hops.
            if state.reaction == .cheer, director?.reaction == .cheer { model?.feedback.cheer() }
        }
        .onChange(of: state.nudge) { play(.perk) }
        .onChange(of: state.notice) { play(.notice) }
        .onChange(of: dozing) { _, dozing in play(dozing ? .doze : .wake) }
        .task(id: act) { await playOut() }
        .task(id: life) { await live(life) }
        .modifier(CatTouch(enabled: touchable, poke: poke, purr: purr))
        .modifier(CatProbe())
    }

    private struct Cue: Equatable {
        var reaction: CatState.Reaction?
        var token: Int
    }

    // MARK: Its own life

    /// When it lives on its own: in front and not ducking.
    private struct Life: Equatable {
        var on: Bool
        /// Down behind the button, only its ears showing: one flicks now and then.
        var down: Bool
        /// Ten minutes after the last refresh (`ready`): the right ear flicks every 3.2 s, worth another sniff.
        var restless: Bool
        /// Free to look about now and then.
        var idle: Bool
    }

    private var life: Life {
        Life(
            on: scenePhase == .active && !reduceMotion && !state.ducking,
            down: !state.out,
            restless: ready,
            idle: state.reaction == nil && !state.sniffing && !state.reading && !state.listening && state.gaze == nil && !state.petted
        )
    }

    private func live(_ life: Life) async {
        guard life.on else { return }
        if life.down {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(life.restless ? 3.2 : .random(in: CatLife.idleGap)))
                guard !Task.isCancelled, act == nil, !dozes else { continue }
                play(.flick(life.restless || Bool.random() ? 1 : -1))
            }
            return
        }
        var idleAt = Date.now.addingTimeInterval(.random(in: CatLife.idleGap))
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(.random(in: CatLife.blinkGap)))
            guard !Task.isCancelled, act == nil, !dozes else { continue }
            if life.idle, Date.now >= idleAt {
                play(.idle(.random(in: 0..<1)))
                idleAt = Date.now.addingTimeInterval(.random(in: CatLife.idleGap))
            } else {
                play(Double.random(in: 0..<1) < CatLife.doubleBlinks ? .doubleBlink : .blink)
            }
        }
    }

    private func play(_ next: CatLife.Act) {
        guard !reduceMotion else { return }
        act = Played(act: next)
    }

    /// Ends the act once it has played; a purr beats softly all along.
    private func playOut() async {
        guard let played = act else { return }
        if played.act == .purr {
            let beats = Int(played.act.duration / 0.11)
            for _ in 0..<beats {
                model?.feedback.purr()
                try? await Task.sleep(for: .milliseconds(110))
                if Task.isCancelled { return }
            }
        } else {
            try? await Task.sleep(for: .seconds(played.act.duration))
        }
        if !Task.isCancelled, act == played { act = nil }
    }

    /// What it wears today (`CatWear`): a bow with Pro, a hat on a day worth one.
    private var wear: CatWear { model?.catWear ?? CatWear() }

    /// Nothing touched for a while, nothing to watch: it dozes where it sits (`CatDirector.dozing`).
    private var dozes: Bool {
        director?.dozing == true && state.reaction == nil && !state.sniffing && !state.reading && !state.listening
            && state.gaze == nil && !state.petted && !state.peeking && act?.act != .purr
    }

    private func poke() {
        director?.touched()
        model?.feedback.poke()
        play(.poke)
    }

    private func purr() {
        director?.touched()
        play(.purr)
    }

    // MARK: Moves

    /// Where the eyes are during `look`, from -1 (left) to 1 (right): left, hold, right, hold, back, over 1.4 s.
    private func lookSide(at date: Date) -> Double {
        guard state.reaction == .look, !reduceMotion else { return 0 }
        let t = date.timeIntervalSince(reactionStart)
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

    /// Smaller heads take shorter hops, up to the perch's limit.
    private var hopHeight: CGFloat { min(hopLimit, max(3, width * 0.125)) }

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

    /// How the face looks this frame.
    nonisolated struct Pose: Equatable {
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
        /// Squash about the chin on top of a jump's: a purr's shiver, a yawn's stretch.
        var shiver: CGFloat = 0
        /// A yawn's mouth, 0 shut to 1 wide.
        var mouth: CGFloat = 0
        /// How far the head rises above where it rests, on its grid.
        var lift: CGFloat = 0
        /// Fast asleep: two z's float over its right ear, above any edge it sleeps behind.
        var asleep = false
    }

    private func pose(at date: Date, sniff: Sniff, dozing: Bool) -> Pose {
        var pose = Pose(nose: sniff.nose, puff: sniff.puff)
        if state.sniffing { pose.look.y = -0.85 }
        let side = lookSide(at: date)
        pose.look.x = side
        pose.tilt = 5 * side
        switch state.reaction {
        case .glee: pose.happy = true
        case .cheer:
            pose.happy = true
            pose.leftEar = -7
            pose.rightEar = -7
        case .blink: pose.lid = 0.9
        case .flat, .look, .meet, .yawn, .calm, .concerned, .puzzled, nil: break
        }
        if state.sleepy, state.sniffing { pose.lid = CatLife.sleepyLid }
        if state.listening {
            pose.leftEar -= 8
            pose.rightEar -= 8
            if let level = state.voiceLevel {
                let lift = reduceMotion ? 0 : level
                pose.tilt = -4 - 5 * lift
                pose.leftEar += 12 + 8 * lift
                pose.rightEar -= 5 + 10 * lift
            }
        }
        if let gaze = state.gaze { pose.look = gaze }
        if state.petted {
            pose.happy = true
            pose.leftEar += 6
            pose.rightEar += 6
            // The purr's shiver, a little softer than a held purr's.
            if !reduceMotion { pose.shiver += 0.014 * CGFloat(sin(2 * .pi * 26 * date.timeIntervalSinceReferenceDate)) }
        }
        if !reduceMotion {
            if state.reading { pose.look = CatLife.reading(at: date.timeIntervalSinceReferenceDate) }
            if state.watching, let glance = CatLife.watching(at: date.timeIntervalSince(sniffStart)) { pose.look = glance }
        }

        var moves: [CatLife.Move] = []
        // Dozing, once its eyes have shut; they shut and open again as acts.
        if dozing, act?.act != .doze {
            moves.append(CatLife.dozing)
            // Ducked out of sight, its z's go with it.
            pose.asleep = !state.ducking
        }
        if let reaction = CatLife.reaction(state.reaction, at: reduceMotion ? 10 : date.timeIntervalSince(reactionStart)) {
            moves.append(reaction)
        }
        if let act { moves.append(CatLife.move(act.act, at: date.timeIntervalSince(act.start))) }
        for move in moves {
            pose.lid = max(pose.lid, move.lid)
            if let look = move.look { pose.look = look }
            pose.leftEar += move.leftEar
            pose.rightEar += move.rightEar
            pose.tilt += move.tilt
            pose.happy = pose.happy || move.happy
            pose.shiver += move.shiver
            pose.mouth = max(pose.mouth, move.mouth)
            pose.lift += move.lift
        }

        pose.leftEar += motion.ears
        pose.rightEar += motion.ears
        pose.tilt += motion.tilt
        if let look = motion.look { pose.look = look }
        return pose
    }
}

/// Between sniffs the clock advances but the drawing often stays identical. Reuse it until the pose changes.
private struct CatFace: View, nonisolated Equatable {
    let pose: CatHead.Pose
    let unit: CGFloat
    let bob: CGFloat
    let squash: CGFloat
    let accent: Color
    let wear: CatWear

    /// Room around the grid for scent lines, turned ears, a jump's stretch, a hat and a yawn's lift.
    private static let margin: CGFloat = 26

    var body: some View {
        Canvas { canvas, _ in
            canvas.scaleBy(x: unit, y: unit)
            canvas.translateBy(x: Self.margin, y: Self.margin + bob - pose.lift)
            draw(&canvas)
        }
        .frame(width: (CatGeometry.size.width + 2 * Self.margin) * unit, height: (CatGeometry.size.height + 2 * Self.margin) * unit)
    }

    private func draw(_ canvas: inout GraphicsContext) {
        let cat = GraphicsContext.Shading.color(Palette.cat)
        let eye = GraphicsContext.Shading.color(accent)
        canvas.translateBy(x: CatGeometry.chin.x, y: CatGeometry.chin.y)
        canvas.rotate(by: .degrees(pose.tilt))
        let squash = self.squash + pose.shiver
        canvas.scaleBy(x: 1 + 0.7 * squash, y: 1 - squash)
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

        // What it wears sits on its crown, outlined in its own colour so it reads on paper too.
        let outline = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        if wear.hat {
            let hat = Path(CatGeometry.hat)
            canvas.fill(hat, with: eye)
            canvas.stroke(hat, with: cat, style: outline)
            canvas.stroke(Path(CatGeometry.hatStripes), with: cat, style: outline)
            let pompom = Path(ellipseIn: CGRect(x: CatGeometry.pompom.x - 4.5, y: CatGeometry.pompom.y - 4.5, width: 9, height: 9))
            canvas.fill(pompom, with: eye)
            canvas.stroke(pompom, with: cat, style: outline)
        }
        if wear.bow {
            // On the left ear, so it turns with it.
            canvas.drawLayer { layer in
                layer.translateBy(x: pivot.x, y: pivot.y)
                layer.rotate(by: .degrees(-pose.leftEar))
                layer.translateBy(x: -pivot.x, y: -pivot.y)
                let thin = StrokeStyle(lineWidth: CatGeometry.bowStroke, lineJoin: .round)
                let bow = Path(CatGeometry.bow)
                layer.fill(bow, with: eye)
                layer.stroke(bow, with: cat, style: thin)
                let knot = CatGeometry.bowKnot, size = CatGeometry.bowKnotSize
                let knotPath = Path(ellipseIn: CGRect(x: knot.x - size.width / 2, y: knot.y - size.height / 2, width: size.width, height: size.height))
                layer.fill(knotPath, with: eye)
                layer.stroke(knotPath, with: cat, style: thin)
            }
        }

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

        if pose.asleep {
            canvas.stroke(Path(CatGeometry.sleep), with: cat, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        }

        if pose.mouth > 0.02 {
            let mouth = CatGeometry.mouth(open: pose.mouth)
            canvas.fill(Path(roundedRect: mouth, cornerRadius: mouth.width / 2), with: eye)
        }
    }
}

/// A tap on the head pokes the cat, a hold makes it purr.
private struct CatTouch: ViewModifier {
    var enabled: Bool
    var poke: () -> Void
    var purr: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: poke)
                .onLongPressGesture(minimumDuration: 0.35, perform: purr)
        } else {
            content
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
