import SwiftUI

/// What the cat does on its own where it sits, and how each little act moves its face over time. Pure timing in
/// seconds; `CatHead` plays it, only while an act runs, so a cat at rest draws nothing per frame.
nonisolated enum CatLife {
    /// Between blinks; some come two in a row.
    static let blinkGap = 2.6...5.6
    static let doubleBlinks = 0.22
    /// Between looks about while nothing else goes on.
    static let idleGap = 9.0...14.0
    /// Untouched this long, it dozes off (`CatDirector.dozing`).
    static let doze: Double = 40

    enum Act: Equatable {
        case blink, doubleBlink
        /// One ear flicks: the left one when negative.
        case flick(Double)
        /// It looks that way, -1 (left) to 1, and back.
        case glance(Double)
        /// Its head tips, curious.
        case tilt
        /// Both ears twitch up: a key typed.
        case perk
        /// It glances at what changed beside it, flicking an ear: a new step.
        case notice
        /// A quick dip of the head: something it went to look at came back.
        case nod
        /// Ears flatten briefly with a sideways glance: a tool it looked into failed.
        case flinch
        /// Poked: a blink, ears back.
        case poke
        /// Held: happy eyes and a purr's shiver.
        case purr
        /// Its eyes shutting as it dozes off, or opening as it wakes with its ears up.
        case doze, wake
        /// Nothing of its own: keeps the clock running while a reaction (`reaction(_:at:)`) plays.
        case react

        var duration: Double {
            switch self {
            case .blink: 0.2
            case .doubleBlink: 0.44
            case .flick: 0.22
            case .glance, .notice: 0.95
            case .nod: 0.5
            case .flinch: 0.85
            case .tilt: 1.2
            case .perk: 0.3
            case .poke: 0.5
            case .purr: 2.2
            case .doze: 0.6
            case .wake: 0.25
            case .react: 1.8
            }
        }

        /// A look about while nothing else goes on.
        static func idle(_ roll: Double) -> Act {
            switch roll {
            case ..<0.3: .glance(-1)
            case ..<0.6: .glance(1)
            case ..<0.8: .flick(roll < 0.7 ? -1 : 1)
            default: .tilt
            }
        }
    }

    /// How an act moves the face, on top of its pose: nil where it leaves a part alone.
    struct Move {
        var lid: CGFloat = 0
        var look: CGPoint?
        var leftEar: Double = 0
        var rightEar: Double = 0
        var tilt: Double = 0
        var happy = false
        /// Squash, quickly back and forth; negative stretches.
        var shiver: CGFloat = 0
        /// A yawn's mouth, 0 shut to 1 wide.
        var mouth: CGFloat = 0
        /// How far the head rises above where it rests, on its grid: up far enough to show a yawn over the edge.
        var lift: CGFloat = 0
    }

    static func move(_ act: Act, at t: Double) -> Move {
        var move = Move()
        switch act {
        case .blink:
            move.lid = blink(t)
        case .doubleBlink:
            move.lid = max(blink(t), blink(t - 0.24))
        case .flick(let side):
            if side < 0 { move.leftEar = flick(t) } else { move.rightEar = flick(t) }
        case .glance(let side):
            let k = hold(t, rise: 0.18, stay: 0.52, fall: 0.25)
            move.look = CGPoint(x: side * k, y: 0)
            move.tilt = 4 * side * k
        case .tilt:
            let k = hold(t, rise: 0.25, stay: 0.6, fall: 0.35)
            move.tilt = 9 * k
            move.leftEar = 6 * k
        case .perk:
            move.leftEar = -9 * pulse(t, rise: 0.06, fall: 0.24)
            move.rightEar = move.leftEar
        case .notice:
            let k = hold(t, rise: 0.18, stay: 0.52, fall: 0.25)
            move.look = CGPoint(x: k, y: 0.2 * k)
            move.rightEar = flick(t)
        case .nod:
            let k = pulse(t, rise: 0.1, fall: 0.38)
            move.lift = -7 * k
            move.tilt = 3 * k
            move.leftEar = 5 * k
            move.rightEar = 5 * k
        case .flinch:
            let k = hold(t, rise: 0.12, stay: 0.38, fall: 0.32)
            move.look = CGPoint(x: 0.75 * k, y: 0.1 * k)
            move.tilt = -6 * k
            move.leftEar = 34 * k
            move.rightEar = 34 * k
        case .poke:
            move.lid = blink(t)
            move.leftEar = 14 * pulse(t, rise: 0.06, fall: 0.4)
            move.rightEar = move.leftEar
        case .purr:
            let envelope = hold(t, rise: 0.15, stay: 1.75, fall: 0.3)
            move.happy = envelope > 0.2
            move.leftEar = 6 * envelope
            move.rightEar = move.leftEar
            move.shiver = 0.018 * envelope * CGFloat(sin(2 * .pi * 26 * t))
        case .doze:
            move.lid = ease(t / 0.6)
        case .wake:
            move.lid = 1 - ease(t / 0.22)
            move.leftEar = -9 * pulse(t, rise: 0.06, fall: 0.19)
            move.rightEar = move.leftEar
        case .react:
            break
        }
        return move
    }

    /// A reaction that plays out over time, `t` seconds in: `calm` blinks slowly, `meet` looks up and blinks slowly,
    /// `yawn` stretches up and yawns, the others ease into their pose.
    static func reaction(_ reaction: CatState.Reaction?, at t: Double) -> Move? {
        switch reaction {
        case .calm:
            return Move(lid: slowBlink(t))
        case .meet:
            // Up at the card it just read, head tipped, then the slow blink a cat gives someone it trusts.
            let k = ease(t / 0.35)
            return Move(lid: slowBlink(t - 0.45), look: CGPoint(x: 0.2 * k, y: -0.6 * k), leftEar: -5 * k, rightEar: -5 * k, tilt: 7 * k)
        case .yawn:
            return yawn(t)
        case .flat:
            // Ears back, it looks up at the card that failed, to point it out.
            let k = ease(t / 0.3)
            return Move(look: CGPoint(x: 0.25 * k, y: -0.55 * k), leftEar: 40 * k, rightEar: 40 * k, tilt: 6 * k)
        case .concerned:
            let k = ease(t / 0.3)
            return Move(lid: 0.4 * k, look: CGPoint(x: 0, y: 0.55 * k), leftEar: 16 * k, rightEar: 16 * k)
        case .puzzled:
            let k = ease(t / 0.3)
            return Move(look: CGPoint(x: -0.35 * k, y: -0.45 * k), leftEar: 24 * k, rightEar: -4 * k, tilt: 11 * k)
        case .stare:
            // Ears straight up, eyes wide on the cards, rising a little: something big just happened.
            let k = ease(t / 0.18)
            return Move(look: CGPoint(x: 0.3 * k, y: -1 * k), leftEar: -12 * k, rightEar: -12 * k, lift: 3 * k)
        default:
            return nil
        }
    }

    /// How long a timed reaction actually moves before settling into its resting pose.
    static func reactionDuration(_ reaction: CatState.Reaction?) -> Double {
        switch reaction {
        case .stare: 0.24
        case .flat, .concerned, .puzzled: 0.36
        case .calm: 1.15
        case .yawn: yawnLength + 0.05
        case .meet: 1.65
        default: Act.react.duration
        }
    }

    /// Dozing: eyes shut, ears slack.
    static let dozing = Move(lid: 1, look: CGPoint(x: 0, y: 0.3), leftEar: 8, rightEar: 8)

    /// How long a yawn takes, stretch and all.
    static let yawnLength = 1.4

    /// A stretch and a yawn, `t` seconds in: the head rises and stretches up, eyes squeeze shut, ears go back, the mouth
    /// opens wide and closes, and it settles again.
    static func yawn(_ t: Double) -> Move {
        let up = hold(t, rise: 0.35, stay: 0.7, fall: 0.35)
        let open = hold(t - 0.2, rise: 0.3, stay: 0.45, fall: 0.25)
        return Move(
            lid: 0.95 * up, leftEar: 18 * up, rightEar: 18 * up, tilt: -3 * open,
            shiver: -0.06 * up, mouth: open, lift: 13 * up
        )
    }

    /// A cat's slow blink, `t` seconds in: shut over a third of a second, held, opened again.
    static func slowBlink(_ t: Double) -> CGFloat { hold(t, rise: 0.35, stay: 0.3, fall: 0.45) }

    /// Late at night its eyelids hang this far while it sniffs.
    static let sleepyLid: CGFloat = 0.45

    /// Reading words written below it, `t` seconds in: along a line, then back to the start of the next.
    static func reading(at t: Double) -> CGPoint {
        let phase = t.truncatingRemainder(dividingBy: 1.6) / 1.6
        let x = phase < 0.85 ? -0.7 + 1.5 * ease(phase / 0.85) : 0.8 - 1.5 * ease((phase - 0.85) / 0.15)
        return CGPoint(x: x, y: 0.55)
    }

    /// Thinking's pose, `t` seconds in, eased in: head tipped, eyes up and aside.
    static func thinking(_ t: Double) -> Move {
        let k = ease(t / 0.3)
        return Move(look: CGPoint(x: 0.5 * k, y: -0.8 * k), leftEar: -3 * k, tilt: -7 * k)
    }

    /// Peeking over one active tool box (scanning and dipping down to dig now and then) or two side-by-side boxes
    /// (glancing back and forth between them), `t` seconds in.
    static func rummaging(at t: Double, dual: Bool, searching: Bool = false) -> Move {
        let t = max(0, t)
        if dual {
            let snap = tanh(sin(t * 2.8) * 2.2)
            return Move(
                look: CGPoint(x: snap, y: 0.5),
                leftEar: snap < 0 ? -9 : 2,
                rightEar: snap > 0 ? -9 : 2,
                tilt: 8.5 * snap
            )
        }
        let speed = searching ? 4.4 : 3.2
        let scan = sin(t * speed)
        let earWiggle = sin(t * 6.5) * 4.5
        // Every 2.8 s (after the first 1.2 s), dip down behind the rim for 0.65 s as if digging deeper into the box.
        let cycle = t >= 1.2 ? (t - 1.2).truncatingRemainder(dividingBy: 2.8) : -1
        let dive: CGFloat = (cycle >= 0 && cycle < 0.65) ? -24 * CGFloat(sin(.pi * cycle / 0.65)) : 0
        return Move(
            look: CGPoint(x: scan, y: 0.45),
            leftEar: -5 + earWiggle,
            rightEar: -5 - earWiggle,
            tilt: 5.5 * scan,
            lift: dive
        )
    }

    /// Watching, `t` seconds on the clock: every 3.2 s a glance right and down, toward 问问 from the button or at the
    /// question from 「回答好了」.
    static func watching(at t: Double) -> CGPoint? {
        let k = hold(t.truncatingRemainder(dividingBy: 3.2) - 1.4, rise: 0.18, stay: 0.5, fall: 0.22)
        return k > 0 ? CGPoint(x: k, y: 0.25 * k) : nil
    }

    @MainActor
    private static let caretFont = UIFont.systemFont(ofSize: 16)

    /// Where the cat on 问问's input looks while the person types: down at the caret, followed along the line from the
    /// field's start toward the cat near its trailing end. The line wraps about every `line` points.
    @MainActor
    static func caret(after text: String, line: CGFloat = 290) -> CGPoint {
        let last = text.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let width = (last as NSString).size(withAttributes: [.font: Self.caretFont]).width
        let caret = width.truncatingRemainder(dividingBy: line)
        // The cat's middle is about `line - 10` along from where the text starts.
        return CGPoint(x: min(1, max(-1, (caret - line + 10) / 140)), y: 0.75)
    }

    // MARK: Curves

    /// Shut in 0.07 s, open again in 0.11.
    static func blink(_ t: Double) -> CGFloat {
        switch t {
        case ..<0: 0
        case ..<0.07: t / 0.07
        case ..<0.18: 1 - (t - 0.07) / 0.11
        default: 0
        }
    }

    /// An ear's flick, in degrees outward: a quick one and a smaller one.
    static func flick(_ t: Double) -> Double {
        switch t {
        case ..<0: 0
        case ..<0.05: 16 * t / 0.05
        case ..<0.1: 16 * (1 - (t - 0.05) / 0.05)
        case ..<0.15: 10 * (t - 0.1) / 0.05
        case ..<0.2: 10 * (1 - (t - 0.15) / 0.05)
        default: 0
        }
    }

    /// 0 to 1 eased over `rise`, held for `stay`, back to 0 over `fall`.
    static func hold(_ t: Double, rise: Double, stay: Double, fall: Double) -> Double {
        if t <= 0 { return 0 }
        if t < rise { return ease(t / rise) }
        if t < rise + stay { return 1 }
        return 1 - ease((t - rise - stay) / fall)
    }

    static func pulse(_ t: Double, rise: Double, fall: Double) -> Double { hold(t, rise: rise, stay: 0, fall: fall) }

    static func ease(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        return x * x * (3 - 2 * x)
    }
}
