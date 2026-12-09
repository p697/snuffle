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

    static func mirrored(_ path: CGPath) -> CGPath {
        var mirror = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
        return path.copy(using: &mirror)!
    }

    // MARK: - Classic silhouette (original Snuffle)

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

    nonisolated(unsafe) static let rightEar: CGPath = mirrored(leftEar)

    nonisolated(unsafe) static let classicLeftEarInner: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 23, y: 45))
        p.addCurve(to: CGPoint(x: 26.5, y: 19.5), control1: CGPoint(x: 22, y: 36), control2: CGPoint(x: 23.5, y: 26))
        p.addCurve(to: CGPoint(x: 33, y: 18.2), control1: CGPoint(x: 28, y: 16.5), control2: CGPoint(x: 30.8, y: 16.2))
        p.addCurve(to: CGPoint(x: 47, y: 34), control1: CGPoint(x: 38.5, y: 23), control2: CGPoint(x: 43, y: 28.5))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let classicRightEarInner: CGPath = mirrored(classicLeftEarInner)

    // MARK: - Breed silhouettes (chubby, fluffy, maine, sleek)

    /// British Shorthair & plump Orange Tabby: fuller round cheeks and slightly shorter rounded ears.
    nonisolated(unsafe) static let chubbyFace: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 50, y: 31))
        p.addLine(to: CGPoint(x: 70, y: 31))
        p.addCurve(to: CGPoint(x: 114, y: 59), control1: CGPoint(x: 94, y: 31), control2: CGPoint(x: 113, y: 43))
        p.addLine(to: CGPoint(x: 114, y: 66))
        p.addCurve(to: CGPoint(x: 60, y: 98), control1: CGPoint(x: 114, y: 88), control2: CGPoint(x: 95, y: 98))
        p.addCurve(to: CGPoint(x: 6, y: 66), control1: CGPoint(x: 25, y: 98), control2: CGPoint(x: 6, y: 88))
        p.addLine(to: CGPoint(x: 6, y: 59))
        p.addCurve(to: CGPoint(x: 50, y: 31), control1: CGPoint(x: 7, y: 43), control2: CGPoint(x: 26, y: 31))
        p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let chubbyLeftEar: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 17, y: 52))
        p.addCurve(to: CGPoint(x: 23, y: 19), control1: CGPoint(x: 16, y: 40), control2: CGPoint(x: 18, y: 28))
        p.addCurve(to: CGPoint(x: 36, y: 17), control1: CGPoint(x: 26, y: 14.5), control2: CGPoint(x: 32, y: 14))
        p.addCurve(to: CGPoint(x: 54, y: 35), control1: CGPoint(x: 43, y: 22.5), control2: CGPoint(x: 49, y: 28.5))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let chubbyRightEar: CGPath = mirrored(chubbyLeftEar)

    nonisolated(unsafe) static let chubbyLeftEarInner: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 23, y: 44))
        p.addCurve(to: CGPoint(x: 27, y: 22), control1: CGPoint(x: 22.5, y: 36), control2: CGPoint(x: 24, y: 27))
        p.addCurve(to: CGPoint(x: 34.5, y: 21.5), control1: CGPoint(x: 29, y: 19.5), control2: CGPoint(x: 32, y: 19.5))
        p.addCurve(to: CGPoint(x: 46, y: 35), control1: CGPoint(x: 39, y: 25), control2: CGPoint(x: 43, y: 30))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let chubbyRightEarInner: CGPath = mirrored(chubbyLeftEarInner)

    /// Ragdoll: plush face with two soft cheek fluff scallops on each side.
    nonisolated(unsafe) static let fluffyFace: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 50, y: 30))
        p.addLine(to: CGPoint(x: 70, y: 30))
        p.addCurve(to: CGPoint(x: 110, y: 56), control1: CGPoint(x: 92, y: 30), control2: CGPoint(x: 109, y: 42))
        p.addCurve(to: CGPoint(x: 111, y: 69), control1: CGPoint(x: 115, y: 61), control2: CGPoint(x: 116, y: 66))
        p.addCurve(to: CGPoint(x: 106, y: 82), control1: CGPoint(x: 115, y: 74), control2: CGPoint(x: 113, y: 80))
        p.addCurve(to: chin, control1: CGPoint(x: 97, y: 93), control2: CGPoint(x: 81, y: 97))
        p.addCurve(to: CGPoint(x: 14, y: 82), control1: CGPoint(x: 39, y: 97), control2: CGPoint(x: 23, y: 93))
        p.addCurve(to: CGPoint(x: 9, y: 69), control1: CGPoint(x: 7, y: 80), control2: CGPoint(x: 5, y: 74))
        p.addCurve(to: CGPoint(x: 10, y: 56), control1: CGPoint(x: 4, y: 66), control2: CGPoint(x: 5, y: 61))
        p.addCurve(to: CGPoint(x: 50, y: 30), control1: CGPoint(x: 11, y: 42), control2: CGPoint(x: 28, y: 30))
        p.closeSubpath()
        return p
    }()

    /// Maine Coon: flared lion-like cheek ruff and tall lynx-tipped ears.
    nonisolated(unsafe) static let maineFace: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 50, y: 30))
        p.addLine(to: CGPoint(x: 70, y: 30))
        p.addCurve(to: CGPoint(x: 109, y: 55), control1: CGPoint(x: 92, y: 30), control2: CGPoint(x: 108, y: 42))
        p.addLine(to: CGPoint(x: 117, y: 62))
        p.addLine(to: CGPoint(x: 111, y: 69))
        p.addLine(to: CGPoint(x: 116, y: 78))
        p.addLine(to: CGPoint(x: 106, y: 83))
        p.addCurve(to: chin, control1: CGPoint(x: 96, y: 93), control2: CGPoint(x: 81, y: 97))
        p.addCurve(to: CGPoint(x: 14, y: 83), control1: CGPoint(x: 39, y: 97), control2: CGPoint(x: 24, y: 93))
        p.addLine(to: CGPoint(x: 4, y: 78))
        p.addLine(to: CGPoint(x: 9, y: 69))
        p.addLine(to: CGPoint(x: 3, y: 62))
        p.addLine(to: CGPoint(x: 11, y: 55))
        p.addCurve(to: CGPoint(x: 50, y: 30), control1: CGPoint(x: 12, y: 42), control2: CGPoint(x: 28, y: 30))
        p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let maineLeftEar: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 17, y: 53))
        p.addCurve(to: CGPoint(x: 20, y: 8), control1: CGPoint(x: 15, y: 38), control2: CGPoint(x: 16, y: 21))
        p.addLine(to: CGPoint(x: 22.5, y: -1))
        p.addLine(to: CGPoint(x: 27.5, y: 9))
        p.addCurve(to: CGPoint(x: 41, y: 20), control1: CGPoint(x: 32, y: 10.5), control2: CGPoint(x: 36, y: 14))
        p.addCurve(to: CGPoint(x: 54, y: 35), control1: CGPoint(x: 46, y: 25.5), control2: CGPoint(x: 50, y: 30))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let maineRightEar: CGPath = mirrored(maineLeftEar)

    /// Siamese: refined tapered cheeks and taller sleek ears.
    nonisolated(unsafe) static let sleekFace: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 51, y: 31))
        p.addLine(to: CGPoint(x: 69, y: 31))
        p.addCurve(to: CGPoint(x: 107, y: 58), control1: CGPoint(x: 90, y: 31), control2: CGPoint(x: 107, y: 43))
        p.addLine(to: CGPoint(x: 106, y: 65))
        p.addCurve(to: chin, control1: CGPoint(x: 104, y: 84), control2: CGPoint(x: 87, y: 97))
        p.addCurve(to: CGPoint(x: 14, y: 65), control1: CGPoint(x: 33, y: 97), control2: CGPoint(x: 16, y: 84))
        p.addLine(to: CGPoint(x: 13, y: 58))
        p.addCurve(to: CGPoint(x: 51, y: 31), control1: CGPoint(x: 13, y: 43), control2: CGPoint(x: 30, y: 31))
        p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let sleekLeftEar: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 16, y: 54))
        p.addCurve(to: CGPoint(x: 15.5, y: 10), control1: CGPoint(x: 12, y: 37), control2: CGPoint(x: 11.5, y: 21))
        p.addCurve(to: CGPoint(x: 29, y: 9.5), control1: CGPoint(x: 18.2, y: 5.2), control2: CGPoint(x: 24, y: 5))
        p.addCurve(to: CGPoint(x: 53, y: 35), control1: CGPoint(x: 38, y: 18), control2: CGPoint(x: 46, y: 26.5))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let sleekRightEar: CGPath = mirrored(sleekLeftEar)

    /// Inner ear fluff tufts (Ragdoll & Maine Coon).
    nonisolated(unsafe) static let leftEarTuft: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 27, y: 36))
        p.addQuadCurve(to: CGPoint(x: 39, y: 36), control: CGPoint(x: 34, y: 31))
        p.move(to: CGPoint(x: 30, y: 30))
        p.addQuadCurve(to: CGPoint(x: 42, y: 32), control: CGPoint(x: 37, y: 26))
        return p
    }()
    nonisolated(unsafe) static let rightEarTuft: CGPath = mirrored(leftEarTuft)

    // MARK: - Coat markings (clipped to face)

    /// Classic inverted-V white blaze (英短蓝白, 橘白胖橘, 美短加白起司).
    nonisolated(unsafe) static let bicolorBlaze: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 60, y: 44))
        p.addCurve(to: CGPoint(x: 2, y: 72), control1: CGPoint(x: 52, y: 54), control2: CGPoint(x: 34, y: 65))
        p.addLine(to: CGPoint(x: 2, y: 102))
        p.addLine(to: CGPoint(x: 118, y: 102))
        p.addLine(to: CGPoint(x: 118, y: 72))
        p.addCurve(to: CGPoint(x: 60, y: 44), control1: CGPoint(x: 86, y: 65), control2: CGPoint(x: 68, y: 54))
        p.closeSubpath()
        return p
    }()

    /// Tuxedo white lower face & nose bridge stripe (奶牛猫).
    nonisolated(unsafe) static let tuxedoBlaze: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 60, y: 55))
        p.addCurve(to: CGPoint(x: 6, y: 76), control1: CGPoint(x: 47, y: 64), control2: CGPoint(x: 28, y: 70))
        p.addLine(to: CGPoint(x: 6, y: 102))
        p.addLine(to: CGPoint(x: 114, y: 102))
        p.addLine(to: CGPoint(x: 114, y: 76))
        p.addCurve(to: CGPoint(x: 60, y: 55), control1: CGPoint(x: 92, y: 70), control2: CGPoint(x: 73, y: 64))
        p.closeSubpath()
        p.move(to: CGPoint(x: 57, y: 36))
        p.addLine(to: CGPoint(x: 63, y: 36))
        p.addLine(to: CGPoint(x: 61.5, y: 60))
        p.addLine(to: CGPoint(x: 58.5, y: 60))
        p.closeSubpath()
        return p
    }()

    /// Calico asymmetrical ginger & ink patches (招财三花).
    nonisolated(unsafe) static let calicoOrange: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 24))
        p.addLine(to: CGPoint(x: 58, y: 24))
        p.addCurve(to: CGPoint(x: 34, y: 60), control1: CGPoint(x: 56, y: 42), control2: CGPoint(x: 46, y: 54))
        p.addCurve(to: CGPoint(x: 0, y: 64), control1: CGPoint(x: 20, y: 66), control2: CGPoint(x: 10, y: 66))
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: 11, y: 77, width: 22, height: 14))
        return p
    }()

    nonisolated(unsafe) static let calicoBlack: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 68, y: 24))
        p.addLine(to: CGPoint(x: 120, y: 24))
        p.addLine(to: CGPoint(x: 120, y: 74))
        p.addCurve(to: CGPoint(x: 86, y: 58), control1: CGPoint(x: 106, y: 72), control2: CGPoint(x: 95, y: 66))
        p.addCurve(to: CGPoint(x: 68, y: 24), control1: CGPoint(x: 76, y: 48), control2: CGPoint(x: 70, y: 36))
        p.closeSubpath()
        return p
    }()

    /// Tabby forehead M & cheek stripes (大橘, 美短银虎斑).
    nonisolated(unsafe) static let tabbyStripes: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 49, y: 30)); p.addLine(to: CGPoint(x: 52, y: 43))
        p.move(to: CGPoint(x: 60, y: 29)); p.addLine(to: CGPoint(x: 60, y: 44))
        p.move(to: CGPoint(x: 71, y: 30)); p.addLine(to: CGPoint(x: 68, y: 43))
        p.move(to: CGPoint(x: 42, y: 33)); p.addQuadCurve(to: CGPoint(x: 50, y: 43), control: CGPoint(x: 46, y: 39))
        p.move(to: CGPoint(x: 78, y: 33)); p.addQuadCurve(to: CGPoint(x: 70, y: 43), control: CGPoint(x: 74, y: 39))
        p.move(to: CGPoint(x: 8, y: 64)); p.addLine(to: CGPoint(x: 22, y: 66))
        p.move(to: CGPoint(x: 9, y: 73)); p.addLine(to: CGPoint(x: 23, y: 73))
        p.move(to: CGPoint(x: 112, y: 64)); p.addLine(to: CGPoint(x: 98, y: 66))
        p.move(to: CGPoint(x: 111, y: 73)); p.addLine(to: CGPoint(x: 97, y: 73))
        return p
    }()

    nonisolated(unsafe) static let bicolorTabbyStripes: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 52, y: 30)); p.addLine(to: CGPoint(x: 54, y: 41))
        p.move(to: CGPoint(x: 60, y: 29)); p.addLine(to: CGPoint(x: 60, y: 42))
        p.move(to: CGPoint(x: 68, y: 30)); p.addLine(to: CGPoint(x: 66, y: 41))
        p.move(to: CGPoint(x: 31, y: 36)); p.addLine(to: CGPoint(x: 38, y: 43))
        p.move(to: CGPoint(x: 89, y: 36)); p.addLine(to: CGPoint(x: 82, y: 43))
        return p
    }()

    nonisolated(unsafe) static let shadedTicks: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 53, y: 31)); p.addLine(to: CGPoint(x: 54.5, y: 39))
        p.move(to: CGPoint(x: 60, y: 30)); p.addLine(to: CGPoint(x: 60, y: 40))
        p.move(to: CGPoint(x: 67, y: 31)); p.addLine(to: CGPoint(x: 65.5, y: 39))
        return p
    }()

    /// Ragdoll butterfly eye mask & inverted-V cream blaze.
    nonisolated(unsafe) static let ragdollMask: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 26))
        p.addLine(to: CGPoint(x: 60, y: 26))
        p.addLine(to: CGPoint(x: 60, y: 45))
        p.addCurve(to: CGPoint(x: 42, y: 74), control1: CGPoint(x: 54, y: 53), control2: CGPoint(x: 48, y: 64))
        p.addCurve(to: CGPoint(x: 0, y: 62), control1: CGPoint(x: 30, y: 76), control2: CGPoint(x: 16, y: 72))
        p.closeSubpath()
        p.move(to: CGPoint(x: 120, y: 26))
        p.addLine(to: CGPoint(x: 60, y: 26))
        p.addLine(to: CGPoint(x: 60, y: 45))
        p.addCurve(to: CGPoint(x: 78, y: 74), control1: CGPoint(x: 66, y: 53), control2: CGPoint(x: 72, y: 64))
        p.addCurve(to: CGPoint(x: 120, y: 62), control1: CGPoint(x: 90, y: 76), control2: CGPoint(x: 104, y: 72))
        p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let ragdollBlaze: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 60, y: 39))
        p.addLine(to: CGPoint(x: 47, y: 68))
        p.addCurve(to: CGPoint(x: 14, y: 86), control1: CGPoint(x: 43, y: 75), control2: CGPoint(x: 30, y: 82))
        p.addLine(to: CGPoint(x: 14, y: 102))
        p.addLine(to: CGPoint(x: 106, y: 102))
        p.addLine(to: CGPoint(x: 106, y: 86))
        p.addCurve(to: CGPoint(x: 73, y: 68), control1: CGPoint(x: 90, y: 82), control2: CGPoint(x: 77, y: 75))
        p.closeSubpath()
        return p
    }()

    /// Maine Coon cheek ruff highlights & bold tabby stripes.
    nonisolated(unsafe) static let maineRuff: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 4, y: 62)); p.addLine(to: CGPoint(x: 24, y: 68)); p.addLine(to: CGPoint(x: 28, y: 96)); p.addLine(to: CGPoint(x: 0, y: 96)); p.closeSubpath()
        p.move(to: CGPoint(x: 116, y: 62)); p.addLine(to: CGPoint(x: 96, y: 68)); p.addLine(to: CGPoint(x: 92, y: 96)); p.addLine(to: CGPoint(x: 120, y: 96)); p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let maineSmokeRuff: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 3, y: 62)); p.addLine(to: CGPoint(x: 18, y: 67)); p.addLine(to: CGPoint(x: 14, y: 82)); p.addLine(to: CGPoint(x: 4, y: 78)); p.closeSubpath()
        p.move(to: CGPoint(x: 117, y: 62)); p.addLine(to: CGPoint(x: 102, y: 67)); p.addLine(to: CGPoint(x: 106, y: 82)); p.addLine(to: CGPoint(x: 116, y: 78)); p.closeSubpath()
        return p
    }()

    nonisolated(unsafe) static let maineStripes: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 48, y: 30)); p.addLine(to: CGPoint(x: 51, y: 44))
        p.move(to: CGPoint(x: 60, y: 29)); p.addLine(to: CGPoint(x: 60, y: 46))
        p.move(to: CGPoint(x: 72, y: 30)); p.addLine(to: CGPoint(x: 69, y: 44))
        p.move(to: CGPoint(x: 40, y: 34)); p.addQuadCurve(to: CGPoint(x: 50, y: 44), control: CGPoint(x: 45, y: 40))
        p.move(to: CGPoint(x: 80, y: 34)); p.addQuadCurve(to: CGPoint(x: 70, y: 44), control: CGPoint(x: 75, y: 40))
        p.move(to: CGPoint(x: 10, y: 62)); p.addLine(to: CGPoint(x: 24, y: 65))
        p.move(to: CGPoint(x: 8, y: 73)); p.addLine(to: CGPoint(x: 23, y: 73))
        p.move(to: CGPoint(x: 110, y: 62)); p.addLine(to: CGPoint(x: 96, y: 65))
        p.move(to: CGPoint(x: 112, y: 73)); p.addLine(to: CGPoint(x: 97, y: 73))
        return p
    }()

    // MARK: - Eyes, nose, mouth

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

    // MARK: - Headwear

    /// A party hat between the ears, for the few days worth one (`CatWear`) or once unlocked: a cone, two stripes and a pompom.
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
    /// How far Maine Coon lynx tips rise above classic ear tips.
    static let maineEarRise: CGFloat = 10

    /// Little crown earned on first revenue.
    nonisolated(unsafe) static let crown: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 43, y: 32))
        p.addLine(to: CGPoint(x: 40, y: 12))
        p.addLine(to: CGPoint(x: 52, y: 21))
        p.addLine(to: CGPoint(x: 60, y: 8))
        p.addLine(to: CGPoint(x: 68, y: 21))
        p.addLine(to: CGPoint(x: 80, y: 12))
        p.addLine(to: CGPoint(x: 77, y: 32))
        p.closeSubpath()
        return p
    }()
    static let crownTips: [(center: CGPoint, radius: CGFloat)] = [
        (CGPoint(x: 40, y: 11), 2.3),
        (CGPoint(x: 60, y: 7), 2.6),
        (CGPoint(x: 80, y: 11), 2.3),
    ]

    /// Little sprout earned on best day.
    nonisolated(unsafe) static let sproutStem: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 60, y: 31))
        p.addQuadCurve(to: CGPoint(x: 60, y: 14), control: CGPoint(x: 60, y: 19))
        return p
    }()
    nonisolated(unsafe) static let sproutLeaves: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 60, y: 18))
        p.addCurve(to: CGPoint(x: 44, y: 6), control1: CGPoint(x: 52, y: 18), control2: CGPoint(x: 43, y: 13))
        p.addCurve(to: CGPoint(x: 60, y: 18), control1: CGPoint(x: 52, y: 5), control2: CGPoint(x: 59, y: 10))
        p.closeSubpath()
        p.move(to: CGPoint(x: 60, y: 16))
        p.addCurve(to: CGPoint(x: 75, y: 3), control1: CGPoint(x: 68, y: 16), control2: CGPoint(x: 77, y: 10))
        p.addCurve(to: CGPoint(x: 60, y: 16), control1: CGPoint(x: 67, y: 2), control2: CGPoint(x: 61, y: 8))
        p.closeSubpath()
        return p
    }()

    /// Ear bow, centred at origin so `CatFace` positions and tilts it onto the left ear.
    nonisolated(unsafe) static let bowLoops: CGPath = {
        let p = CGMutablePath()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: -13, y: -8))
        p.addCurve(to: CGPoint(x: -13, y: 8), control1: CGPoint(x: -16, y: -3), control2: CGPoint(x: -16, y: 3))
        p.closeSubpath()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: 13, y: -8))
        p.addCurve(to: CGPoint(x: 13, y: 8), control1: CGPoint(x: 16, y: -3), control2: CGPoint(x: 16, y: 3))
        p.closeSubpath()
        return p
    }()

    /// Cozy beanie between the ears.
    nonisolated(unsafe) static let beanieDome: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 38, y: 33))
        p.addCurve(to: CGPoint(x: 60, y: 11), control1: CGPoint(x: 39, y: 16), control2: CGPoint(x: 48, y: 11))
        p.addCurve(to: CGPoint(x: 82, y: 33), control1: CGPoint(x: 72, y: 11), control2: CGPoint(x: 81, y: 16))
        p.closeSubpath()
        return p
    }()
    static let beanieCuff = CGRect(x: 36, y: 27, width: 48, height: 8.5)
    static let beaniePompom = CGRect(x: 55, y: 2, width: 10, height: 10)
    nonisolated(unsafe) static let beanieRibs: CGPath = {
        let p = CGMutablePath()
        for x in [CGFloat(48), 60, 72] {
            p.move(to: CGPoint(x: x, y: 28))
            p.addLine(to: CGPoint(x: x, y: 35))
        }
        return p
    }()

    /// Floating halo earned on first five-star rating.
    static let haloRect = CGRect(x: 38, y: 4.8, width: 44, height: 12.4)

    /// Headphones arch for the given left/right earcup outer X coordinates.
    static func headphonesBand(leftX: CGFloat, rightX: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: leftX + 8, y: 56))
        p.addCurve(to: CGPoint(x: rightX + 4, y: 56), control1: CGPoint(x: leftX + 8, y: 13), control2: CGPoint(x: rightX + 4, y: 13))
        return p
    }

    // MARK: - Eyewear & face accessories

    nonisolated(unsafe) static let roundGlasses: CGPath = {
        let p = CGMutablePath()
        p.addEllipse(in: CGRect(x: 25.5, y: 46.5, width: 29, height: 29))
        p.addEllipse(in: CGRect(x: 65.5, y: 46.5, width: 29, height: 29))
        p.move(to: CGPoint(x: 54.5, y: 60))
        p.addQuadCurve(to: CGPoint(x: 65.5, y: 60), control: CGPoint(x: 60, y: 57))
        p.move(to: CGPoint(x: 12, y: 58)); p.addLine(to: CGPoint(x: 25.5, y: 59))
        p.move(to: CGPoint(x: 94.5, y: 59)); p.addLine(to: CGPoint(x: 108, y: 58))
        return p
    }()

    static let monocleRect = CGRect(x: 65, y: 46, width: 30, height: 30)
    nonisolated(unsafe) static let monocleChain: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 94.5, y: 64))
        p.addQuadCurve(to: CGPoint(x: 99, y: 88), control: CGPoint(x: 104, y: 74))
        return p
    }()

    nonisolated(unsafe) static let shadesLenses: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 21, y: 52)); p.addLine(to: CGPoint(x: 56, y: 52)); p.addLine(to: CGPoint(x: 54, y: 67))
        p.addCurve(to: CGPoint(x: 40, y: 75), control1: CGPoint(x: 53, y: 72), control2: CGPoint(x: 47, y: 75))
        p.addCurve(to: CGPoint(x: 23, y: 65), control1: CGPoint(x: 31, y: 75), control2: CGPoint(x: 24, y: 71))
        p.closeSubpath()
        p.move(to: CGPoint(x: 64, y: 52)); p.addLine(to: CGPoint(x: 99, y: 52)); p.addLine(to: CGPoint(x: 97, y: 65))
        p.addCurve(to: CGPoint(x: 80, y: 75), control1: CGPoint(x: 96, y: 71), control2: CGPoint(x: 89, y: 75))
        p.addCurve(to: CGPoint(x: 66, y: 67), control1: CGPoint(x: 73, y: 75), control2: CGPoint(x: 67, y: 72))
        p.closeSubpath()
        return p
    }()
    nonisolated(unsafe) static let shadesBridge: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 56, y: 54)); p.addLine(to: CGPoint(x: 64, y: 54))
        p.move(to: CGPoint(x: 11, y: 54)); p.addLine(to: CGPoint(x: 21, y: 54))
        p.move(to: CGPoint(x: 99, y: 54)); p.addLine(to: CGPoint(x: 109, y: 54))
        return p
    }()
    nonisolated(unsafe) static let shadesGlint: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 28, y: 68)); p.addLine(to: CGPoint(x: 36, y: 56))
        p.move(to: CGPoint(x: 71, y: 68)); p.addLine(to: CGPoint(x: 79, y: 56))
        return p
    }()

    static let blushRects = [
        CGRect(x: 17.5, y: 69.4, width: 13, height: 7.2),
        CGRect(x: 89.5, y: 69.4, width: 13, height: 7.2),
    ]

    // MARK: - Sleep, thought, happy eyes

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

    /// Where a thinking cat's three dots rest over its right ear, smallest first (`CatFace.thought`).
    static let thoughts: [(x: CGFloat, y: CGFloat, r: CGFloat)] = [(105, 18, 3.4), (114, 7, 4.4), (124, -5, 5.4)]

    /// A happy eye: an arch, stroked.
    static func happyEye(_ center: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: center.x - 6.5, y: center.y + 3))
        p.addQuadCurve(to: CGPoint(x: center.x + 6.5, y: center.y + 3), control: CGPoint(x: center.x, y: center.y - 8))
        return p
    }
    static let happyEyeStroke: CGFloat = 4.5
}
