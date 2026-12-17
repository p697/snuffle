import CoreGraphics
import Foundation

/// 问问 turned the lights off or on: a lamp drops in over the answer's cat, it reaches up and pulls the cord, and the
/// app's colours change on the click (`ThemeReveal`), the light pulling back into the bulb or spreading from it.
/// The change itself is made and told to the model at once; only what the screen shows waits for the click
/// (`AppModel.themeHeld`).
nonisolated struct AskLampCue: Equatable {
    var id = UUID()
    var turnId: UUID
    /// Lights off: the app goes dark.
    var off: Bool
    var started: Date

    static let click = 1.25
    static let end = 2.9
}

/// The lamp scene on the answer's 196 × 136 stage, `t` seconds from the cue. The lamp hangs from far above the stage;
/// its numbers are in the stage's units, y growing down from the stage's top.
nonisolated struct AskLampScene {
    struct Frame {
        var cat: AskCatAct.Frame
        /// The bulb's centre.
        var bulb: CGPoint
        /// Where the cord's pull ends: the bead the paw takes.
        var bead: CGPoint
        /// Degrees the lamp swings on its cord.
        var swing: Double
        var lit: Bool
        /// The glow around the bulb, 0 to 1.
        var glow: Double
        /// The spark on the bead at the click, as a star's radius.
        var spark: Double
    }

    static let x: CGFloat = 124
    /// The bulb at rest, above the stage.
    static let rest: CGFloat = -52
    /// The bead hangs this far under the bulb.
    static let chain: CGFloat = 80

    static func frame(at t: Double, off: Bool) -> Frame {
        func ease(_ x: Double) -> Double { CatLife.ease(x) }
        func easeIn(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * x }
        func back(_ x: Double) -> Double {
            let x = min(1, max(0, x)), c = 1.6
            return 1 + (c + 1) * pow(x - 1, 3) + c * pow(x - 1, 2)
        }
        let drop = min(1, max(0, (t - 0.1) / 0.6))
        let lift = easeIn((t - 1.75) / 0.5)
        let fall = -200 * (1 - back(drop)) - 280 * lift
        let swing = t > 0.1 ? 4 * sin(2 * .pi * (t - 0.1) / 1.1) * exp(-(t - 0.1) * 2.4) : 0
        let reach = ease((t - 0.6) / 0.35) * (1 - ease((t - 1.35) / 0.3))
        let pull = ease((t - 0.95) / 0.3) * (1 - ease((t - 1.3) / 0.12))
        let release = t > 1.3 ? sin((t - 1.3) * 18) * exp(-(t - 1.3) * 6) : 0
        let notice = ease(t / 0.15) * (1 - ease((t - 2.2) / 0.3))
        let clicked = t >= AskLampCue.click
        let bulb = CGPoint(x: x + 260 * sin(swing * .pi / 180), y: rest + fall + 4 * pull)
        let bead = CGPoint(x: bulb.x - 14, y: bulb.y + chain + 18 * pull + 8 * release)

        let head = CGPoint(x: 60 + 12 * reach, y: 92 - 16 * reach + 5 * pull)
        let home = AskCatAct.Prop(head.x + 26, 106, 0.4)
        let paw = AskCatAct.Prop(home.center.x + (bead.x - home.center.x) * reach,
                                 home.center.y + (bead.y + 6 - home.center.y) * reach, 0.4 - 1.1 * reach)
        let look = reach > 0.05 ? CGPoint(x: 0.7, y: -1) : (notice > 0 ? CGPoint(x: 0.5, y: -1) : CGPoint(x: 0.2, y: 0.4))
        let squint = !off && t > 1.33 && t < 1.8 ? 0.6 : 0
        let face = CatLife.Move(lid: squint, look: look, leftEar: -10 * notice, rightEar: -10 * notice,
                                tilt: 14 * reach - 4 * notice * (1 - reach), happy: t > 2.15)
        let cat = AskCatAct.Frame(head: head, face: face, paws: [AskCatAct.Prop(head.x - 20, 106, -0.2), paw], tiles: [])

        // Off: lit until the light has drawn back into it. On: dark until the click, then lit.
        let lit = off ? t < AskLampCue.click + 0.4 : clicked
        let shown = fall > -150 ? 1.0 : 0
        let glow = lit ? shown * (off && clicked ? max(0, 1 - (t - AskLampCue.click) / 0.4) : 1) : 0
        let spark = clicked && t < AskLampCue.click + 0.25 ? 9 * sin(.pi * (t - AskLampCue.click) / 0.25) : 0
        return Frame(cat: cat, bulb: bulb, bead: bead, swing: swing, lit: lit, glow: glow, spark: spark)
    }
}
