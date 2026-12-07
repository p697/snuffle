import CoreGraphics

/// Snuffle's head on a 120-wide grid, y down: a round bun of a face with a soft, round chin, ears splayed out, accent
/// eyes with slit pupils and a small nose. The app's cat and the widgets' (`CatFace`) and the icon
/// (`scripts/render-icon.swift`) all draw from here, so they stay one cat. The paths are built once and never changed,
/// so the widgets, which run off the main actor, read them too.
nonisolated enum CatGeometry {
    /// The grid: ear tips near y 8, the chin at 97, the outline's stroke below it.
    static let size = CGSize(width: 120, height: 99)
    /// The bottom of the chin; the head tilts about it.
    static let chin = CGPoint(x: 60, y: 97)
    static let faceStroke: CGFloat = 4
    static let earStroke: CGFloat = 5
    /// The left ear turns about this point, the right one about its mirror.
    static let earPivot = CGPoint(x: 34, y: 44)
    static let eyes = [CGPoint(x: 40, y: 61), CGPoint(x: 80, y: 61)]
    static let eye = CGSize(width: 15, height: 21)
    static let pupil = CGSize(width: 5, height: 13.2)
    /// How far the pupils move for a look of 1 sideways or down.
    static let pupilTravel = CGSize(width: 3.3, height: 3)
    static let noseCenter = CGPoint(x: 60, y: 77)
    /// Paws sit this far either side of the middle.
    static let pawSpread: CGFloat = 40

    /// Where the refresh button's rim crosses the head.
    enum Rim {
        /// Ducked out of sight.
        static let ducked: CGFloat = 3
        /// Only the ear tips show.
        static let rest: CGFloat = 13
        /// Up to its eyes.
        static let peek: CGFloat = 68
        /// Up to the nose, the chin on the rim.
        static let out: CGFloat = 82
    }

    /// A flat crown and wide cheeks (quarter ellipses joined by short straights), then one full curve under the face
    /// from cheek to cheek, a little squarer than an ellipse, so the chin is round and soft.
    nonisolated(unsafe) static let face: CGPath = {
        let k: CGFloat = 0.5523
        let full: CGFloat = 0.66
        let under = chin.y - 64, half = chin.x - 10
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 50, y: 30))
        p.addLine(to: CGPoint(x: 70, y: 30))
        p.addCurve(to: CGPoint(x: 110, y: 58), control1: CGPoint(x: 70 + k * 40, y: 30), control2: CGPoint(x: 110, y: 58 - k * 28))
        p.addLine(to: CGPoint(x: 110, y: 64))
        p.addCurve(to: chin, control1: CGPoint(x: 110, y: 64 + full * under), control2: CGPoint(x: chin.x + full * half, y: chin.y))
        p.addCurve(to: CGPoint(x: 10, y: 64), control1: CGPoint(x: chin.x - full * half, y: chin.y), control2: CGPoint(x: 10, y: 64 + full * under))
        p.addLine(to: CGPoint(x: 10, y: 58))
        p.addCurve(to: CGPoint(x: 50, y: 30), control1: CGPoint(x: 10, y: 58 - k * 28), control2: CGPoint(x: 50 - k * 40, y: 30))
        p.closeSubpath()
        return p
    }()

    /// A soft, round-tipped ear leaning out; its base hides inside the face.
    nonisolated(unsafe) static let leftEar: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 17, y: 54))
        p.addCurve(to: CGPoint(x: 22, y: 15), control1: CGPoint(x: 15.5, y: 40), control2: CGPoint(x: 17.5, y: 25))
        p.addCurve(to: CGPoint(x: 32.6, y: 12.4), control1: CGPoint(x: 24.2, y: 10), control2: CGPoint(x: 29.2, y: 9.2))
        p.addCurve(to: CGPoint(x: 54, y: 35), control1: CGPoint(x: 40.5, y: 19.8), control2: CGPoint(x: 48, y: 27.5))
        p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let rightEar: CGPath = {
        var mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
        return leftEar.copy(using: &mirror)!
    }()

    nonisolated(unsafe) static let nose: CGPath = {
        let c = noseCenter
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x - 4.5, y: c.y - 2))
        p.addLine(to: CGPoint(x: c.x + 4.5, y: c.y - 2))
        p.addLine(to: CGPoint(x: c.x, y: c.y + 3.5))
        p.closeSubpath()
        return p
    }()

    /// The eye's pill.
    static func eyeRect(_ center: CGPoint) -> CGRect {
        CGRect(x: center.x - eye.width / 2, y: center.y - eye.height / 2, width: eye.width, height: eye.height)
    }

    /// The pupil, moved by `look`: x sideways, y down, each -1…1.
    static func pupilRect(_ center: CGPoint, look: CGPoint) -> CGRect {
        let x = center.x + look.x * pupilTravel.width, y = center.y + look.y * pupilTravel.height
        return CGRect(x: x - pupil.width / 2, y: y - pupil.height / 2, width: pupil.width, height: pupil.height)
    }

    /// A yawn's open mouth under the nose, `open` 0…1. The head lifts as it yawns (`CatLife`), so the mouth clears
    /// whatever edge the chin rests on.
    static func mouth(open: CGFloat) -> CGRect {
        let width = 9 * (0.6 + 0.4 * open), height = 11 * open
        return CGRect(x: 60 - width / 2, y: 81, width: width, height: height)
    }

    /// Pro's bow, tied on the left ear and turning with it (`earPivot`): two puffed wings and a knot, wide enough to
    /// read at the button's size whenever the cat is out.
    static let bowKnot = CGPoint(x: 30, y: 29)
    static let bowKnotSize = CGSize(width: 8, height: 10)
    /// Thin, so the outline that keeps it clear of the paper leaves the wings their shape on the ear.
    static let bowStroke: CGFloat = 1.6
    nonisolated(unsafe) static let bow: CGPath = {
        let p = CGMutablePath()
        for side: CGFloat in [-1, 1] {
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: 15 * side, y: -9.5))
            p.addQuadCurve(to: CGPoint(x: 15 * side, y: 9.5), control: CGPoint(x: 19.5 * side, y: 0))
            p.closeSubpath()
        }
        var place = CGAffineTransform(translationX: bowKnot.x, y: bowKnot.y).rotated(by: -24 * .pi / 180)
        return p.copy(using: &place)!
    }()

    /// A party hat between the ears, for the few days worth one (`CatWear`): a cone, two stripes and a pompom.
    nonisolated(unsafe) static let hat: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 47, y: 33))
        p.addLine(to: CGPoint(x: 60, y: -1))
        p.addLine(to: CGPoint(x: 73, y: 33))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let hatStripes: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 51.5, y: 21))
        p.addLine(to: CGPoint(x: 67.5, y: 27))
        p.move(to: CGPoint(x: 55, y: 11.5))
        p.addLine(to: CGPoint(x: 64.5, y: 15))
        return p
    }()
    static let pompom = CGPoint(x: 60, y: -2)
    /// How far the hat's pompom rises above the ear tips.
    static let hatRise: CGFloat = 11

    /// Two z's over the right ear, the second smaller and higher: asleep.
    nonisolated(unsafe) static let sleep: CGPath = {
        let p = CGMutablePath()
        for (x, y, size) in [(CGFloat(103), CGFloat(-2), CGFloat(10)), (117, -15, 7)] {
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x + size, y: y))
            p.addLine(to: CGPoint(x: x, y: y + size))
            p.addLine(to: CGPoint(x: x + size, y: y + size))
        }
        return p
    }()

    /// A happy eye: an arch, stroked.
    static func happyEye(_ center: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: center.x - 6.5, y: center.y + 3))
        p.addQuadCurve(to: CGPoint(x: center.x + 6.5, y: center.y + 3), control: CGPoint(x: center.x, y: center.y - 8))
        return p
    }
    static let happyEyeStroke: CGFloat = 4.5
}
