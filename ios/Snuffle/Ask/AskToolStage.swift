import SnuffleKit
import SwiftUI

/// The only cat on the running answer. Keep the seat and line height fixed as tools arrive and leave.
/// The clock sees at most three active tiles, never the transcript or the full step history.
struct AskToolStage: View {
    let turn: UUID
    let tiles: [AskStampPlan.Tile]
    let paused: Bool
    @Environment(CatDirector.self) private var director
    @Environment(AppModel.self) private var model
    @Environment(\.adaptive) private var adaptive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var start = Date.now
    @State private var resting = false
    @State private var openingCount: Int?

    var body: some View {
        let seat = CatSeat.answer(turn)
        let compact = adaptive.isShortHeight || adaptive.contentWidth < 370
        let scale = compact ? 0.62 : 0.72
        let hidden = paused || scene != .active || !director.sitting(at: seat) || director.faded
        let still = hidden || reduceMotion
        let look = model.catLook
        Group {
            if still || resting {
                AskPeekBox(turn: turn, tiles: tiles, paused: hidden)
                    .padding(.top, 36)
            } else {
                CatCatch(token: director.landingToken(at: seat), direction: director.lastDirection) { motion in
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        let elapsed = max(0, context.date.timeIntervalSince(start))
                        let act = AskCatAct.pick(seed: turn.uuid.0, count: openingCount ?? tiles.count, elapsed: elapsed)
                        let t = elapsed < AskCatAct.intermission ? elapsed : elapsed - AskCatAct.intermission
                        performance(act, at: t, scale: scale, motion: motion, look: look)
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
        .task {
            // Keep the act when another tool joins or finishes mid-throw.
            openingCount = tiles.count
            do { try await Task.sleep(for: .seconds(AskCatAct.rest)) } catch { return }
            resting = true
        }
    }

    private func performance(_ act: AskCatAct, at t: Double, scale: CGFloat, motion: CatMotion, look: CatLook) -> some View {
        let frame = act.frame(at: t, count: tiles.count)
        let seat = CatSeat.answer(turn)
        let cat = CatState(out: true, listening: tiles.contains(where: \.searching), gaze: frame.face.look)
        var costume = look
        if act == .mix, look.effectiveHeadwear(seasonalHat: model.catWear.hat) == .none {
            costume.headwear = .headphones
        }
        let coat = CatCoatStyle.style(for: look.coat, classicFur: Palette.cat)
        return ZStack {
            AskCatProps(act: act, frame: frame, time: t, scale: scale)
            CatHead(state: director.face(cat, at: seat), performance: frame.face, width: 64 * scale,
                    motion: motion, touchable: true, look: costume)
                .position(x: frame.head.x * scale, y: (frame.head.y - 6) * scale)
            ZStack {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { i, tile in
                    let prop = frame.tiles[i]
                    AskMarkTile(mark: tile.mark, size: prop.size * scale)
                        .rotationEffect(.radians(prop.angle))
                        .position(x: prop.center.x * scale, y: prop.center.y * scale)
                }
            }
            .mask(alignment: .top) {
                Rectangle().frame(height: (act == .fish ? 113 : 136) * scale)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(frame.paws.indices, id: \.self) { i in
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
        .frame(width: 196 * scale, height: 136 * scale)
        .clipped()
        .transaction { $0.animation = nil }
    }
}

/// One vector layer behind the real tool marks, wardrobe-aware face and paws.
private struct AskCatProps: View {
    let act: AskCatAct
    let frame: AskCatAct.Frame
    let time: Double
    let scale: CGFloat
    @Environment(\.accent) private var accent

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: scale, y: scale)
            let drawing = Drawing(context: context, accent: accent)
            drawing.render(act, frame, time)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Drawing {
        var context: GraphicsContext
        let accent: Color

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

        func fishing(_ frame: AskCatAct.Frame, _ time: Double) {
            guard let tip = frame.rodTip else { return }
            let water = ProjectTint.ocean.color
            let hand = frame.paws[1].center
            let fish = frame.tiles[frame.catchIndex].center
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
            star(fish.x + 25, fish.y - 12, 7 * frame.sparkle)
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
