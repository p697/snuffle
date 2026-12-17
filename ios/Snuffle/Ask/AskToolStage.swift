import SnuffleKit
import SwiftUI

/// The only cat on the running answer, from its first lookup until the words start: one act all through
/// (`AskCatShow`), so what the agent does becomes beats instead of the cat changing what it does. The seat and the
/// line's height stay put as tools arrive and leave. A lamp cue (`AskLampCue`) takes the stage for its scene.
struct AskToolStage: View {
    let turn: UUID
    let show: AskCatShow
    /// Each tile the turn looked up, by id.
    let marks: [String: AskStepMark]
    /// What the still cat peeks over, with Reduce Motion or off screen.
    let peek: [AskStampPlan.Tile]
    var searching = false
    var lamp: AskLampCue?
    let paused: Bool
    @Environment(CatDirector.self) private var director
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(\.adaptive) private var adaptive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

    private struct Placed: Identifiable {
        let id: String
        let prop: AskCatAct.Prop
    }

    /// How far above the stage the lamp's cord is drawn, in the stage's units.
    private static let above: CGFloat = 900
    /// How far past the stage's sides the lamp's glow is drawn.
    private static let side: CGFloat = 220

    var body: some View {
        let seat = CatSeat.answer(turn)
        let compact = adaptive.isShortHeight || adaptive.contentWidth < 370
        let scale = compact ? 0.62 : 0.72
        let hidden = paused || scene != .active || !director.sitting(at: seat) || director.faded
        let still = hidden || reduceMotion
        let look = model.catLook
        Group {
            if still {
                AskPeekBox(turn: turn, tiles: peek, paused: hidden)
                    .padding(.top, 36)
            } else {
                CatCatch(token: director.landingToken(at: seat), direction: director.lastDirection) { motion in
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        if let lamp {
                            let t = max(0, context.date.timeIntervalSince(lamp.started))
                            lampScene(AskLampScene.frame(at: t, off: lamp.off), scale: scale, motion: motion, look: look)
                        } else {
                            let t = show.time(context.date)
                            performance(show.scene(at: t), time: t, scale: scale, motion: motion, look: look)
                        }
                    }
                }
                .background {
                    // The stage must not invalidate jump geometry on every beat.
                    Color.clear.frame(width: 64 * scale, height: 53 * scale)
                        .catSpot(seat, .free, active: director.expected(at: seat))
                }
            }
        }
        .frame(width: 196 * scale, height: 136 * scale)
        .environment(\.layoutDirection, .leftToRight)
        // Where the bulb is on screen, for the light to leave or arrive there.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            guard lamp != nil else { return }
            ask.lampBulb = CGPoint(x: frame.minX + AskLampScene.x * scale, y: frame.minY + (AskLampScene.rest + 4) * scale)
        }
    }

    private func cat(_ frame: AskCatAct.Frame, costume: CatLook, scale: CGFloat, motion: CatMotion) -> some View {
        let seat = CatSeat.answer(turn)
        let state = CatState(out: true, listening: searching, gaze: frame.face.look)
        return CatHead(state: director.face(state, at: seat), performance: frame.face, width: 64 * scale,
                       motion: motion, touchable: true, look: costume)
            .position(x: frame.head.x * scale, y: (frame.head.y - 6) * scale)
    }

    private func paws(_ frame: AskCatAct.Frame, look: CatLook, scale: CGFloat) -> some View {
        let coat = CatCoatStyle.style(for: look.coat, classicFur: Palette.cat)
        return ForEach(frame.paws.indices, id: \.self) { i in
            let paw = frame.paws[i]
            CatPaws.Paw(size: 14 * scale, fill: i == 0 ? coat.leftPaw : coat.rightPaw,
                        border: coat.hasInkOutline ? CatCoatStyle.ink : Palette.paper,
                        toe: coat.hasInkOutline ? CatCoatStyle.ink.opacity(0.45) : Palette.paper.opacity(0.5))
                .rotationEffect(.radians(paw.angle))
                .position(x: paw.center.x * scale, y: paw.center.y * scale)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func performance(_ scene: AskCatShow.Scene, time: Double, scale: CGFloat, motion: CatMotion, look: CatLook) -> some View {
        let act = scene.act
        let frame = act == .fish
            ? AskCatAct.fishing(reel: scene.reel, idle: time, hooked: scene.hooked, swimming: scene.props.count - scene.hooked)
            : act.frame(at: scene.clock, count: max(1, scene.props.count))
        let tiles = zip(scene.props, frame.tiles).map { Placed(id: $0, prop: $1) }
        var costume = look
        if act == .mix, look.effectiveHeadwear(seasonalHat: model.catWear.hat) == .none {
            costume.headwear = .headphones
        }
        return ZStack {
            AskCatProps(act: act, frame: frame, time: act == .fish ? time : scene.clock, thinking: scene.thinking,
                        hooked: scene.hooked, scale: scale)
            cat(frame, costume: costume, scale: scale, motion: motion)
            ZStack {
                ForEach(tiles) { tile in
                    AskMarkTile(mark: marks[tile.id] ?? .fallback, size: tile.prop.size * scale)
                        .rotationEffect(.radians(tile.prop.angle))
                        .position(x: tile.prop.center.x * scale, y: tile.prop.center.y * scale)
                }
            }
            .mask(alignment: .top) {
                Rectangle().frame(height: (act == .fish ? 113 : 136) * scale)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            paws(frame, look: look, scale: scale)
        }
        .frame(width: 196 * scale, height: 136 * scale)
        .clipped()
        .transaction { $0.animation = nil }
    }

    /// The cat reaching for the cord on the stage; the lamp hangs from above it, outside the stage's clip.
    private func lampScene(_ frame: AskLampScene.Frame, scale: CGFloat, motion: CatMotion, look: CatLook) -> some View {
        ZStack {
            cat(frame.cat, costume: look, scale: scale, motion: motion)
            paws(frame.cat, look: look, scale: scale)
        }
        .frame(width: 196 * scale, height: 136 * scale)
        .clipped()
        // Behind the cat, its glow spreading past the stage on either side.
        .background(alignment: .bottom) {
            AskLampDrawing(frame: frame, scale: scale, above: Self.above, side: Self.side)
                .frame(width: (196 + 2 * Self.side) * scale, height: (136 + Self.above) * scale)
        }
        .transaction { $0.animation = nil }
    }
}

/// The lamp, its cord running up out of sight, drawn in the stage's units from `above` over the stage's top.
private struct AskLampDrawing: View {
    let frame: AskLampScene.Frame
    let scale: CGFloat
    let above: CGFloat
    let side: CGFloat
    @Environment(\.accent) private var accent

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: side, y: above)
            let bulb = frame.bulb
            func stroke(_ path: Path, _ color: Color, _ width: CGFloat, dash: [CGFloat] = []) {
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
            }
            if frame.glow > 0 {
                let radius: CGFloat = 200
                context.fill(Path(ellipseIn: CGRect(x: bulb.x - radius, y: bulb.y - radius, width: 2 * radius, height: 2 * radius)),
                             with: .radialGradient(Gradient(colors: [Color(hex: 0xFFDD33).opacity(0.55 * frame.glow), .clear]),
                                                   center: bulb, startRadius: 0, endRadius: radius))
            }
            let rim = bulb.y - 4
            var cord = Path()
            cord.move(to: CGPoint(x: bulb.x, y: rim - 30))
            cord.addLine(to: CGPoint(x: AskLampScene.x, y: -above))
            stroke(cord, Palette.ink2, 2)
            var chain = Path()
            chain.move(to: CGPoint(x: bulb.x - 14, y: rim))
            chain.addLine(to: frame.bead)
            stroke(chain, Palette.ink2, 1.6, dash: [2.2, 2.2])
            let bead = CGRect(x: frame.bead.x - 4.6, y: frame.bead.y - 4.6, width: 9.2, height: 9.2)
            context.fill(Path(ellipseIn: bead), with: .color(Color(hex: 0xFFDD33)))
            context.stroke(Path(ellipseIn: bead), with: .color(Palette.onAccent), lineWidth: 1.6)
            let glass = CGRect(x: bulb.x - 9, y: bulb.y - 9 + 4, width: 18, height: 18)
            context.fill(Path(ellipseIn: glass), with: .color(frame.lit ? Color(hex: 0xFFE58A) : Palette.mute))
            context.stroke(Path(ellipseIn: glass), with: .color(Palette.onAccent), lineWidth: 1.4)
            var shade = Path()
            shade.move(to: CGPoint(x: bulb.x - 32, y: rim))
            shade.addCurve(to: CGPoint(x: bulb.x + 32, y: rim), control1: CGPoint(x: bulb.x - 32, y: rim - 38),
                           control2: CGPoint(x: bulb.x + 32, y: rim - 38))
            shade.closeSubpath()
            context.fill(shade, with: .color(Palette.ink))
            var edge = Path()
            edge.move(to: CGPoint(x: bulb.x - 32, y: rim))
            edge.addLine(to: CGPoint(x: bulb.x + 32, y: rim))
            stroke(edge, accent, 3)
            if frame.spark > 0.5 {
                let r = frame.spark, c = frame.bead
                var star = Path()
                star.move(to: CGPoint(x: c.x, y: c.y - r))
                for (dx, dy) in [(0.8, 0.0), (0, 1), (-0.8, 0), (0, -1)] {
                    star.addQuadCurve(to: CGPoint(x: c.x + dx * r, y: c.y + dy * r), control: c)
                }
                context.fill(star, with: .color(Color(hex: 0xFFDD33)))
                context.stroke(star, with: .color(Palette.onAccent), lineWidth: 1.2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One vector layer behind the real tool marks, wardrobe-aware face and paws.
private struct AskCatProps: View {
    let act: AskCatAct
    let frame: AskCatAct.Frame
    let time: Double
    var thinking = false
    var hooked = 1
    let scale: CGFloat
    @Environment(\.accent) private var accent

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            let drawing = Drawing(context: context, accent: accent, hooked: hooked)
            drawing.render(act, frame, time)
            if thinking { drawing.thoughts(over: frame.head, left: act == .fish, time) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Drawing {
        var context: GraphicsContext
        let accent: Color
        var hooked = 1

        func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ color: Color) {
            let rect = CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)
            context.fill(Path(ellipseIn: rect), with: .color(color))
        }

        func stroke(_ path: Path, _ color: Color, _ width: Double) {
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        func star(_ x: Double, _ y: Double, _ radius: Double) {
            guard radius > 0.5 else { return }
            var path = Path()
            path.move(to: CGPoint(x: x, y: y - radius))
            for (dx, dy) in [(0.8, 0.0), (0, 1), (-0.8, 0), (0, -1)] {
                path.addQuadCurve(to: CGPoint(x: x + dx * radius, y: y + dy * radius), control: CGPoint(x: x, y: y))
            }
            context.fill(path, with: .color(accent))
        }

        func render(_ act: AskCatAct, _ frame: AskCatAct.Frame, _ t: Double) {
            oval(frame.head.x, act == .fish ? 108 : 118, 34, 3, Palette.ink.opacity(0.08))
            switch act {
            case .juggle:
                for i in frame.tiles.indices {
                    let tile = frame.tiles[i]
                    let previous = act.toss(i, at: max(0, t - 0.16), count: frame.tiles.count)
                    var trail = Path()
                    trail.move(to: previous.center)
                    trail.addQuadCurve(to: tile.center, control: act.toss(i, at: max(0, t - 0.08), count: frame.tiles.count).center)
                    stroke(trail, accent.opacity(0.78), 2)
                    star(tile.center.x + (tile.center.x < 98 ? -22 : 22), tile.center.y, 6 * CatLife.ease((38 - tile.center.y) / 17))
                }
                star(64, 55, frame.sparkle * 7)
            case .fish:
                fishing(frame, t)
            case .balance:
                star(31, 64, 8 * frame.sparkle)
                star(163, 37, 7 * frame.sparkle)
                for side in [-1.0, 1.0] {
                    let x = frame.head.x + side * 30
                    var arc = Path()
                    arc.move(to: CGPoint(x: x, y: frame.head.y - 52))
                    arc.addQuadCurve(to: CGPoint(x: x, y: frame.head.y - 38),
                                    control: CGPoint(x: x + side * 6, y: frame.head.y - 45))
                    stroke(arc, Palette.ink.opacity(abs(frame.face.tilt / 16) * (1 - frame.sparkle)), 2)
                }
            case .mix:
                decks(frame, t)
            }
        }

        /// Thoughts rising over its head while it keeps its act going: three dots, one after another.
        func thoughts(over head: CGPoint, left: Bool, _ time: Double) {
            let phase = time.truncatingRemainder(dividingBy: 1.8) / 1.8
            for i in 0..<3 where phase > Double(i) * 0.22 {
                let x = head.x + (left ? -1 : 1) * (24 + 9 * Double(i))
                let y = max(30, head.y - 44) - 10 * Double(i)
                oval(x, y, 2.6 + 0.9 * Double(i), 2.6 + 0.9 * Double(i), Palette.ink2.opacity(0.6))
            }
        }

        func fishing(_ frame: AskCatAct.Frame, _ time: Double) {
            guard let tip = frame.rodTip, let fish = frame.hook else { return }
            let water = ProjectTint.ocean.color
            let hand = frame.paws[1].center
            let float = CGPoint(x: fish.x, y: min(111, fish.y - 16))
            oval(139, 112, 49, 6, water.opacity(0.15))
            let ripple = time.truncatingRemainder(dividingBy: 0.8) / 0.8
            let rect = CGRect(x: 135 - 21 * ripple, y: 110 - 3 * ripple, width: 18 + 42 * ripple, height: 4 + 6 * ripple)
            stroke(Path(ellipseIn: rect), water.opacity(1 - ripple), 1.6)
            var rod = Path()
            rod.move(to: hand)
            rod.addQuadCurve(to: tip, control: CGPoint(x: tip.x - 21, y: tip.y - 36))
            stroke(rod, Palette.ink, 3.5)
            var line = Path()
            line.move(to: tip)
            line.addQuadCurve(to: float, control: CGPoint(x: tip.x, y: float.y - 4))
            stroke(line, Palette.ink, 1.4)
            oval(tip.x, tip.y, 3, 3, accent)
            oval(float.x, float.y - 2, 3, 5, ProjectTint.coral.color)
            let p = frame.splash
            for i in 0..<6 {
                let fly = (i.isMultiple(of: 2) ? -p : p) * (17 + Double(i) * 5)
                oval(145 + fly, 110 - 4 * p * (1 - p) * (20 + Double(i) * 4), 2, 3, water.opacity(sin(.pi * p)))
            }
            if hooked > 0 { star(fish.x + 25, fish.y - 12, 7 * frame.sparkle) }
        }

        func decks(_ frame: AskCatAct.Frame, _ time: Double) {
            let phase = time * .pi / 0.45
            let console = CGRect(x: 40, y: 83, width: 116, height: 36)
            context.fill(Path(roundedRect: console, cornerRadius: 9), with: .color(Palette.ink2))
            for tile in frame.tiles.prefix(2) {
                let x = tile.center.x
                oval(x, 98, 21, 21, Palette.onAccent)
                for radius in [15.0, 18.0] {
                    let rect = CGRect(x: x - radius, y: 98 - radius, width: radius * 2, height: radius * 2)
                    stroke(Path(ellipseIn: rect), Color.white.opacity(0.27), 1)
                }
                oval(x + 17 * cos(tile.angle), 98 + 17 * sin(tile.angle), 2, 2, .white)
            }
            for side in [-1.0, 1.0] {
                let p = (time / 1.8 + (side > 0 ? 0.5 : 0)).truncatingRemainder(dividingBy: 1)
                var note = context
                note.opacity = sin(.pi * p)
                let point = CGPoint(x: 98 + side * (48 + 26 * p), y: 48 - 34 * p)
                var symbol = note.resolve(Image(systemName: "music.note"))
                symbol.shading = .color(side > 0 ? accent : Palette.ink)
                note.draw(symbol, in: CGRect(x: point.x - 6, y: point.y - 9, width: 12, height: 18))
                for i in 0..<5 {
                    let level = 3 + Int(2.5 * sin(2 * phase + side * Double(i)))
                    for j in 0..<level {
                        let x = 98 + side * (50 + 6 * Double(i))
                        let rect = CGRect(x: x, y: 74 - 6 * Double(j), width: 3.5, height: 4)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(j > 2 ? accent : Palette.mute))
                    }
                }
            }
        }
    }
}
