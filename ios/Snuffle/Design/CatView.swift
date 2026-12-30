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
    /// Optional look override (used by the wardrobe preview and award certificate).
    var look: CatLook? = nil
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CatHead(state: state, ready: ready, width: width, hopLimit: hopLimit, motion: motion, touchable: touchable, look: look)
            .overlay(alignment: .topTrailing) {
                // Nothing new: after a look to the left, a bubble with nothing in it.
                if state.reaction == .look {
                    NothingBubble(width: width * 0.46)
                        .offset(x: width * 0.34, y: -width * 0.04)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.3, anchor: .bottomLeading).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : (state.reaction == .look ? .spring(response: 0.3, dampingFraction: 0.6).delay(0.4) : .easeIn(duration: 0.15)), value: state.reaction == .look)
            .offset(y: -width / CatGeometry.size.width * rimLine)
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.38, dampingFraction: state.ducking ? 1 : 0.62), value: state.out)
            .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.3, dampingFraction: 0.7), value: state.peeking)
            .animation(.easeOut(duration: 0.1), value: state.ducking)
            .frame(width: width, alignment: .top)
            .allowsHitTesting(touchable)
    }

    /// Where the edge crosses the head, on its grid.
    private var rimLine: CGFloat {
        // Tall headwear and Maine Coon lynx tips rise above classic ear tips: ducking takes them down cleanly.
        if state.ducking {
            let resolvedLook = look ?? model?.catLook ?? .standard
            let resolvedWear = model?.catWear ?? CatWear()
            return CatGeometry.Rim.ducked - CatCoatStyle.duckRise(for: resolvedLook, wear: resolvedWear)
        }
        if state.out { return CatGeometry.Rim.out }
        return state.peeking ? CatGeometry.Rim.peek : CatGeometry.Rim.rest
    }
}

extension View {
    /// Cuts a cat looking over an edge off `depth` below the edge's top, for an edge with nothing under it to hide the chin.
    func catEndsBelowEdge(_ depth: CGFloat) -> some View {
        mask(alignment: .top) {
            Rectangle().frame(height: 300).padding(.horizontal, -60).offset(y: depth - 300)
        }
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
    /// Distance each paw sits from the middle; nil follows the head's own `CatGeometry.pawSpread`.
    var spread: CGFloat? = nil
    /// Optional coat override (for wardrobe previews and share cards); nil follows the app's cat.
    var coat: CatCoat? = nil
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One paw's press, every `kneadStep` seconds the other one.
    static let kneadStep = 0.36

    var body: some View {
        let paw = width * 0.192
        let spread = self.spread ?? (CatGeometry.pawSpread * width / CatGeometry.size.width)
        let style = CatCoatStyle.style(for: coat ?? model?.catLook.coat ?? .classicBlack, classicFur: Palette.cat)
        let borderColor = style.hasInkOutline ? CatCoatStyle.ink : Palette.paper
        let toeColor = style.hasInkOutline ? CatCoatStyle.ink.opacity(0.45) : Palette.paper.opacity(0.5)
        TimelineView(.animation(paused: !kneading || reduceMotion)) { context in
            let press = kneading && !reduceMotion ? Self.press(at: context.date.timeIntervalSinceReferenceDate) : (left: 0, right: 0)
            HStack(spacing: max(0, 2 * spread - paw)) {
                Paw(size: paw, fill: style.leftPaw, border: borderColor, toe: toeColor).rotationEffect(.degrees(-14), anchor: .bottom)
                    .scaleEffect(x: 1, y: 1 - 0.14 * press.left, anchor: .bottom)
                    .offset(y: paw * 0.19 * press.left)
                Paw(size: paw, fill: style.rightPaw, border: borderColor, toe: toeColor).rotationEffect(.degrees(14), anchor: .bottom)
                    .scaleEffect(x: 1, y: 1 - 0.14 * press.right, anchor: .bottom)
                    .offset(y: paw * 0.19 * press.right)
            }
        }
        .scaleEffect(out ? 1 : (reduceMotion ? 1 : 0), anchor: .bottom)
        .opacity(out ? 1 : 0)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.25, dampingFraction: 0.55).delay(out ? 0.12 : 0), value: out)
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

    struct Paw: View {
        var size: CGFloat
        var fill: Color
        var border: Color
        var toe: Color

        var body: some View {
            let shape = UnevenRoundedRectangle(topLeadingRadius: size / 2, bottomLeadingRadius: size * 0.42, bottomTrailingRadius: size * 0.42, topTrailingRadius: size / 2)
            shape
                .fill(fill)
                .overlay(alignment: .top) {
                    // Two toe lines.
                    HStack(spacing: size * 0.24) {
                        Capsule().frame(width: 1.4, height: size * 0.28)
                        Capsule().frame(width: 1.4, height: size * 0.28)
                    }
                    .foregroundStyle(toe)
                    .padding(.top, 1)
                }
                .frame(width: size, height: size * 0.67)
                .background(shape.stroke(border, lineWidth: min(4, max(2, size * 0.35))))
        }
    }
}

/// A paper panel rising from the bottom of a poster, with the cat peeking over its top trailing corner: the welcome
/// screen and the paywall, which play their own cat while the one at home ducks (`CatDirector.panels`). The cat sits
/// behind the panel, so only what rises above its edge shows; leave it about 80 pt of headroom (or ~56 pt on short
/// displays such as iPhone Duo's outer screen).
private struct CatPanel: ViewModifier {
    var cat: CatState
    var compact: Bool = false
    /// When true, renders as a floating elevated card (used in iPhone Duo inner landscape split layout).
    var floatingCard: Bool = false

    private var width: CGFloat { compact ? 86 : 112 }

    func body(content: Content) -> some View {
        let headWidth = width
        content
            .background(alignment: .topTrailing) {
                ZStack(alignment: .topTrailing) {
                    PeekingCat(state: cat, width: headWidth, touchable: true)
                        .padding(.trailing, floatingCard ? 24 : 20)
                    if floatingCard {
                        RoundedRectangle(cornerRadius: 32, style: .continuous)
                            .fill(Palette.paper)
                            .shadow(color: Palette.shadow.opacity(0.18), radius: 24, y: 12)
                    } else {
                        UnevenRoundedRectangle(topLeadingRadius: 36, topTrailingRadius: 36, style: .continuous)
                            .fill(Palette.paper)
                            .ignoresSafeArea(edges: [.bottom, .horizontal])
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                CatPaws(out: cat.out, width: headWidth)
                    .offset(y: -headWidth * CatPaws.flatDrop)
                    .padding(.trailing, floatingCard ? 24 : 20)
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
    func catPanel(_ cat: CatState, compact: Bool = false, floatingCard: Bool = false) -> some View {
        modifier(CatPanel(cat: cat, compact: compact, floatingCard: floatingCard))
    }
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
    /// A coordinated move supplied by the clock driving the tools and paws.
    var performance: CatLife.Move?
    var ready = false
    var width: CGFloat
    var hopLimit: CGFloat = 9
    var motion = CatMotion()
    /// A tap pokes it, a hold makes it purr.
    var touchable = false
    /// Optional look override (for live previews in the wardrobe or award certificate).
    var look: CatLook? = nil
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(CatDirector.self) private var director: CatDirector?
    @Environment(AppModel.self) private var model: AppModel?
    @State private var sniffStart = Date()
    @State private var reactionStart = Date()
    @State private var thinkStart = Date()
    @State private var rummageStart = Date()
    /// What it is doing of its own (`CatLife`), while it lasts.
    @State private var act: Played?

    struct Played: Equatable {
        var act: CatLife.Act
        var start = Date.now
    }

    var body: some View {
        let unit = width / CatGeometry.size.width
        let dozing = dozes
        // The clock runs only while something moves: a cat at rest draws nothing per frame.
        let moving = state.sniffing || state.thinking || state.rummaging > 0 || state.reaction == .look || state.reading || state.watching || state.petted || act != nil
        let resolvedLook = look ?? model?.catLook ?? .standard
        let resolvedAccent = model?.settings.accent ?? .lemon
        let resolvedColors = CatColors.resolved(cat: Palette.cat, accent: resolvedAccent, accentColor: accent, pupil: Palette.onAccent, look: resolvedLook)
        TimelineView(.animation(paused: !moving || reduceMotion)) { context in
            let sniff = sniffPhase(at: context.date)
            let pose = pose(at: context.date, sniff: sniff, dozing: dozing)
            CatFace(pose: pose, unit: unit, bob: sniff.bob, squash: motion.squash, colors: resolvedColors, wear: wear, look: resolvedLook)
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
            if [.calm, .concerned, .puzzled, .flat, .meet, .yawn, .stare].contains(state.reaction) { play(.react) }
            // An answer worth cheering (the director's, not a refresh's) gets a light tap with its hops.
            if state.reaction == .cheer, director?.reaction == .cheer { model?.feedback.cheer() }
        }
        .onChange(of: state.nudge) { play(.perk) }
        .onChange(of: state.notice) { play(.notice) }
        .onChange(of: state.found) { old, new in
            guard new > old else { return }
            play(.nod)
            model?.feedback.found()
        }
        .onChange(of: state.failed) { old, new in
            guard new > old else { return }
            play(.flinch)
        }
        .onChange(of: state.thinking) { _, thinking in if thinking { thinkStart = .now } }
        .onChange(of: state.rummaging) { old, new in if old == 0, new > 0 { rummageStart = .now } }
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
            idle: state.reaction == nil && !state.sniffing && !state.thinking && state.rummaging == 0 && !state.reading && !state.listening && state.gaze == nil && !state.petted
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
            let duration = played.act == .react ? CatLife.reactionDuration(state.reaction) : played.act.duration
            try? await Task.sleep(for: .seconds(duration))
        }
        if !Task.isCancelled, act == played { act = nil }
    }

    /// What it wears today (`CatWear`): a hat on a day worth one.
    private var wear: CatWear { model?.catWear ?? CatWear() }

    /// Nothing touched for a while, nothing to watch: it dozes where it sits (`CatDirector.dozing`).
    private var dozes: Bool {
        director?.dozing == true && state.reaction == nil && !state.sniffing && !state.thinking && state.rummaging == 0 && !state.reading && !state.listening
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
        guard !reduceMotion else { return -1 }
        return (state.reaction == .glee || state.reaction == .cheer) ? state.reactionToken : -1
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

    private func pose(at date: Date, sniff: Sniff, dozing: Bool) -> CatPose {
        var pose = CatPose(nose: sniff.nose, puff: sniff.puff)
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
        case .flat, .look, .meet, .yawn, .calm, .concerned, .puzzled, .stare, nil: break
        }
        if state.sleepy, state.sniffing || state.gaze != nil { pose.lid = CatLife.sleepyLid }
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
        if let performance { moves.append(performance) }
        if state.thinking {
            let t = reduceMotion ? 10 : date.timeIntervalSince(thinkStart)
            moves.append(CatLife.thinking(t))
            if !reduceMotion { pose.thought = t }
        }
        if state.rummaging > 0 {
            if reduceMotion {
                moves.append(CatLife.Move(look: CGPoint(x: 0, y: 0.45), leftEar: -5, rightEar: -5))
            } else {
                moves.append(CatLife.rummaging(at: date.timeIntervalSince(rummageStart), dual: state.rummaging > 1, searching: state.listening))
            }
        }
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

/// A tap on the head pokes the cat, a hold makes it purr.
private struct CatTouch: ViewModifier {
    var enabled: Bool
    var poke: () -> Void
    var purr: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .overlay {
                    Color.clear
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: poke)
                        .onLongPressGesture(minimumDuration: 0.35, perform: purr)
                }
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
