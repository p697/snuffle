import CoreGraphics
import Foundation

/// Choreography on a 196 × 136 stage. All performers sample one clock, including the moment a paw meets a tile.
/// A turn's random UUID keeps its choice stable across redraws and lets us replay the same choreography in tests.
nonisolated enum AskCatAct: CaseIterable {
    case juggle, fish, balance, mix

    static let intermission = 7.2
    static let rest = intermission + 3.6

    static func pick(seed: UInt8, count: Int, elapsed: Double) -> Self {
        let opening: Self = switch seed {
        case 0..<150: count == 1 ? .fish : .juggle
        case 150..<200: .balance
        case 200..<230: count == 1 ? .juggle : .fish
        default: .mix
        }
        if elapsed < intermission { return opening }
        let encore: Self = seed.isMultiple(of: 2) ? .mix : .balance
        return opening == encore ? (count == 1 ? .fish : .juggle) : encore
    }

    struct Prop {
        var center: CGPoint
        var angle: Double
        var size: CGFloat

        init(_ x: CGFloat, _ y: CGFloat, _ angle: Double = 0, size: CGFloat = 30) {
            center = CGPoint(x: x, y: y)
            self.angle = angle
            self.size = size
        }
    }

    struct Frame {
        var head: CGPoint
        var face: CatLife.Move
        var paws: [Prop]
        var tiles: [Prop]
        var rodTip: CGPoint?
        var catchIndex = 0
        var splash = 0.0
        var sparkle = 0.0
    }

    func frame(at time: Double, count: Int) -> Frame {
        let t = max(0, time)
        switch self {
        case .juggle: return juggle(at: t, count: count)
        case .fish: return fish(at: t, count: count)
        case .balance: return balance(at: t, count: count)
        case .mix: return mix(at: t, count: count)
        }
    }

    private func arc(_ fraction: Double) -> Double { 4 * fraction * (1 - fraction) }

    private func pulse(_ t: Double, _ peak: Double, _ width: Double) -> Double {
        CatLife.pulse(t - peak + width, rise: width, fall: width)
    }

    /// One tile bounces off the forehead on every other pass. Two run a fountain, then swap over and under.
    /// Three use a cascade, launching closer to the face than they land so consecutive throws clear one another.
    func toss(_ index: Int, at t: Double, count: Int) -> Prop {
        if count == 2 {
            let lap = t.truncatingRemainder(dividingBy: 3.6)
            let side = (index == 0 ? -1.0 : 1.0) * (Int(t / 3.6).isMultiple(of: 2) ? 1 : -1)
            if lap >= 2.4 {
                let p = min(1, (lap - 2.4) / 0.99)
                return Prop(98 + side * (49 - 98 * p), 91 - (index == 0 ? 72 : 39) * arc(p),
                            -side * 2 * p * arc(p), size: 28)
            }
            let delayed = index == 1 && !(0.6..<1.8).contains(lap)
            let p = delayed ? 0 : min(1, (lap + Double(index) * 0.6).truncatingRemainder(dividingBy: 1.2) / 0.99)
            let swing = sin(2 * .pi * p)
            return Prop(98 + side * (49 - 31 * arc(p) + 8 * swing), 91 - 70 * arc(p), side * 0.72 * swing)
        }
        let cycle = (t + Double(index) * 0.8).truncatingRemainder(dividingBy: 2.4)
        let side = cycle < 1.2 ? 1.0 : -1.0
        let beat = cycle.truncatingRemainder(dividingBy: 1.2)
        let p = min(1, beat)
        if count == 1 {
            let bounce = 1 - abs(2 * p - 1)
            let rise = cycle < 1.2 ? 68 * arc(p) : 44 * arc(bounce) + 31 * bounce
            return Prop(98 + side * (98 * p - 49), 90 - rise, side * (p - 0.5) * 1.42, size: 32)
        }
        let scoop = CatLife.ease((beat - 1) / 0.2)
        return Prop(98 + side * (-35 + 108 * p - 38 * scoop), 88 - 66 * arc(p) + 4 * sin(.pi * scoop),
                    side * (p - 0.5) * 1.1, size: 24)
    }

    private func juggle(at t: Double, count: Int) -> Frame {
        let tiles = (0..<count).map { toss($0, at: t, count: count) }
        let paws = [-1.0, 1.0].map { side -> Prop in
            let hand = 98 + 34 * side
            let target = tiles.filter { ($0.center.x - 98) * side > 0 }.max { $0.center.y < $1.center.y }
            guard let target else { return Prop(hand, 92, side * 0.5) }
            let reach = CatLife.ease((target.center.y - 54) / 31)
            return Prop(hand + reach * (target.center.x - hand), 92 + reach * (target.center.y + target.size / 2 - 91),
                        side * (0.5 - reach * 0.7))
        }
        let beat = count == 3 ? 0.4 : 1.2
        let sway = sin((t - 0.17) * .pi / beat)
        let hit = count == 1 ? pulse(t.truncatingRemainder(dividingBy: 2.4), 1.7, 0.12) : 0
        let focus = tiles.min { $0.center.y < $1.center.y }!
        let look = CGPoint(x: count == 3 ? sway : max(-1, min(1, (focus.center.x - 98) / 33)),
                           y: -CatLife.ease((90 - focus.center.y) / 44))
        let pose = CatLife.Move(lid: hit, look: look, leftEar: 10 * hit, rightEar: 10 * hit, tilt: 6 * sway, shiver: 0.12 * hit)
        return Frame(head: CGPoint(x: 98 + 3 * sway, y: 92 + 2 * cos(2 * t * .pi / beat) + 3 * hit),
                     face: pose, paws: paws, tiles: tiles, sparkle: hit)
    }

    private func fish(at t: Double, count: Int) -> Frame {
        let r = t.truncatingRemainder(dividingBy: 2.4)
        let bite = pulse(r, 0.36, 0.11) + pulse(r, 0.59, 0.11)
        let pull = CatLife.ease((r - 0.75) / 0.43) - CatLife.ease((r - 1.73) / 0.53)
        let jerk = pulse(r, 1.16, 0.21)
        let tug = pulse(r, 0.79, 0.22)
        let x = 54 + 6 * tug - 7 * pull - 3 * jerk
        let y = 83 + 5 * tug - 6 * jerk + sin(2 * .pi * r / 2.4)
        let tip = CGPoint(x: 148 + 4 * tug - 30 * pull - 5 * jerk, y: 56 + 12 * tug + 3 * bite - 36 * pull - 5 * jerk)
        let hook = Int(t / 2.4) % count
        let dip = 18 * (1 - CatLife.ease(r / 0.23) + CatLife.ease((r - 2.2) / 0.2))
        let tiles = (0..<count).map { i -> Prop in
            if i == hook {
                let bob = 2 * sin(2 * .pi * r / 0.8) + 5 * bite + 5 * tug
                return Prop(tip.x + 5 * sin(2 * .pi * r / 2.4) + 23 * pull + 7 * jerk,
                            111 + bob - 60 * pull - 11 * jerk + dip, 0.42 * jerk - 0.23 * pull, size: 33)
            }
            return Prop((i + count - hook) % count == 1 ? 114 : 181, 109 + 3 * sin(4 * r) + dip, size: 23)
        }
        let face = CatLife.Move(lid: jerk, look: CGPoint(x: 0.98, y: 0.66 - 1.35 * pull),
                                leftEar: -14 * bite, rightEar: 17 * bite, tilt: 7 + 8 * tug - 15 * pull,
                                happy: pull > 0.9 && r > 1.35)
        return Frame(head: CGPoint(x: x, y: y), face: face,
                     paws: [Prop(x - 18, 104, -0.18), Prop(x + 31, y + 12 - 7 * pull, 0.4 - 0.52 * pull)],
                     tiles: tiles, rodTip: tip, catchIndex: hook, splash: min(1, max(0, (r - 0.95) / 0.61)), sparkle: pull)
    }

    private func balance(at t: Double, count: Int) -> Frame {
        let r = t.truncatingRemainder(dividingBy: 3.6)
        let sniff = pulse(r, 1.59, 0.14) + pulse(r, 1.89, 0.14)
        let inhale = pulse(r, 2.19, 0.24)
        let sneeze = pulse(r, 2.45, 0.14)
        let jump = arc(min(1, max(0, (r - 2.38) / 0.81)))
        let catchUp = pulse(r, 3.2, 0.11)
        let sway = 0.17 * sin(2 * .pi * r / 1.8) + 0.16 * sin(2 * .pi * r / 3.6) + 0.14 * sniff - 0.22 * inhale
        let x = 98 + 8 * sin(2 * .pi * r / 3.6) + 6 * sneeze
        let y = 93 + Double(count - 1) * 5 - 3 * sniff - 4 * inhale + 9 * sneeze + 5 * catchUp
        let size = count == 1 ? 35.0 : (count == 2 ? 26.0 : 21.0)
        let tiles = (0..<count).map { i -> Prop in
            let level = Double(i)
            let height = 16 + (level + 0.5) * size
            let angle = sway * (0.75 + level * 0.14)
            let spread = count == 1 ? 31 : 96 * level / Double(count - 1) - 48
            let rise = count == 1 ? 30 : 20 - 6 * level
            return Prop(x + height * sin(angle) + jump * spread, y - height * cos(angle) - jump * rise,
                        angle + (i == 0 ? -1 : 1) * jump * (0.44 + 0.2 * level), size: size)
        }
        let face = CatLife.Move(lid: sneeze + catchUp, look: CGPoint(x: -sway * 2, y: -1),
                                leftEar: 16 * sneeze, rightEar: 16 * sneeze, tilt: sway * 40,
                                happy: r > 3.32 && r < 3.55, shiver: 0.13 * sneeze - 0.08 * inhale, mouth: inhale * 0.5)
        let paws = [-1.0, 1.0].map { side in
            Prop(x + side * (26 + jump * 14), 114 - jump * (side > 0 ? 30 : 16) - 5 * sin(sway * 4) * side, side * (0.3 - jump))
        }
        return Frame(head: CGPoint(x: x, y: y), face: face, paws: paws, tiles: tiles, sparkle: jump)
    }

    private func mix(at t: Double, count: Int) -> Frame {
        let phase = t * .pi / 0.45
        let bob = pow((1 + cos(2 * phase)) / 2, 2)
        let scratch = pulse(t.truncatingRemainder(dividingBy: 3.6), 1.33, 0.44) * sin(phase * 4)
        let side = sin(phase)
        let width = count == 1 ? 0.0 : 29.0
        let tiles = (0..<count).map { i -> Prop in
            if i == 2 { return Prop(98, 101, size: 17) }
            let deck = i == 0 ? -1.0 : 1.0
            return Prop(98 + deck * width, 98, phase * 0.5 + deck * scratch * 0.86, size: 24)
        }
        let paws = [-1.0, 1.0].map { s -> Prop in
            let press = (1 + side * s) / 2
            let x = 98 + s * (count == 1 ? 14 : 36) + scratch * 6
            return Prop(x, 78 + 12 * press + 2 * cos(phase * 2), s * (0.35 - 0.65 * press))
        }
        let face = CatLife.Move(look: CGPoint(x: side, y: 0.8), tilt: 7 * side + 6 * cos(2 * phase), happy: sin(phase / 2) > 0.78)
        return Frame(head: CGPoint(x: 98 + 5 * side, y: 59 + 5 * bob), face: face, paws: paws, tiles: tiles)
    }
}
