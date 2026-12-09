import SnuffleKit
import SwiftUI

/// How the cat's face looks at one moment. The app's cat (`CatHead`) works one out every frame it moves; the widgets
/// draw a few still ones.
nonisolated struct CatPose: Equatable {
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
    /// Thinking, this many seconds in: three dots rise over its right ear in turn.
    var thought: Double?
}

/// The colours a cat is drawn in: its base ink fur (classic black), left & right eyes, nose, pupils and accent.
nonisolated struct CatColors: Equatable {
    var cat: Color
    var leftEye: Color
    var rightEye: Color
    var nose: Color
    var pupil: Color
    var accent: Color

    init(cat: Color, eye: Color, pupil: Color) {
        self.cat = cat
        self.leftEye = eye
        self.rightEye = eye
        self.nose = eye
        self.pupil = pupil
        self.accent = eye
    }

    init(cat: Color, leftEye: Color, rightEye: Color, nose: Color, pupil: Color, accent: Color) {
        self.cat = cat
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.nose = nose
        self.pupil = pupil
        self.accent = accent
    }

    /// Resolves eye and nose colours from `look` and the app's `accent`.
    static func resolved(cat: Color, accent: AppSettings.Accent, accentColor: Color, pupil: Color, look: CatLook) -> CatColors {
        let eyes = look.resolvedEyes(accent: accent)
        let left = look.leftEye?.swatchColor ?? accentColor
        let right = look.rightEye?.swatchColor ?? accentColor
        let coatStyle = CatCoatStyle.style(for: look.coat, classicFur: cat)
        let nose: Color = switch look.nose {
        case .accent: accentColor
        case .pink: CatCoatStyle.rgb(0xF29EAD)
        case .breed: coatStyle.naturalNose ?? (eyes.left == eyes.right ? left : accentColor)
        }
        return CatColors(cat: cat, leftEye: left, rightEye: right, nose: nose, pupil: pupil, accent: accentColor)
    }
}

nonisolated extension CatEyeColor {
    var swatchColor: Color {
        switch self {
        case .lemon: CatCoatStyle.rgb(0xFFDD33)
        case .mint: CatCoatStyle.rgb(0x7CF0A8)
        case .peach: CatCoatStyle.rgb(0xFF9E7A)
        case .lilac: CatCoatStyle.rgb(0xB8A6FF)
        case .ice: CatCoatStyle.rgb(0x70D6FF)
        case .sakura: CatCoatStyle.rgb(0xFF9ECF)
        case .amber: CatCoatStyle.rgb(0xFFAF38)
        case .snow: CatCoatStyle.rgb(0xF4F4F1)
        }
    }
}

/// Visual tokens for each of the 20 breed/coat appearances, adaptive across light and dark appearances so both the app
/// and the widget extension render the exact same cat.
nonisolated struct CatCoatStyle {
    enum Pattern {
        case solid
        case whitePinkEar
        case bicolor(patch: Color)
        case bicolorTabby(patch: Color, stripe: Color)
        case tuxedo(patch: Color)
        case calico(orange: Color, black: Color)
        case tabby(stripe: Color, muzzle: Color)
        case shaded(shade: Color, stripe: Color)
        case ragdollBicolor(mask: Color)
        case point(mask: Color)
        case maineTabby(stripe: Color, muzzle: Color)
        case maineSmoke(ruff: Color)
    }

    var base: Color
    var leftEar: Color
    var rightEar: Color
    var earInner: Color?
    var earTuft: Color?
    var pattern: Pattern
    var hasInkOutline: Bool
    var eyeliner: Bool
    var naturalNose: Color?
    var leftPaw: Color
    var rightPaw: Color
    var swatchColors: [Color]

    static let ink = rgb(0x121210)
    static let paperLight = rgb(0xF4F4F1)

    static func rgb(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { @Sendable traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    static func style(for coat: CatCoat, classicFur: Color = adaptive(light: 0x121210, dark: 0x5A5A52)) -> CatCoatStyle {
        switch coat {
        case .classicBlack:
            return CatCoatStyle(
                base: classicFur, leftEar: classicFur, rightEar: classicFur, earInner: nil, earTuft: nil,
                pattern: .solid, hasInkOutline: false, eyeliner: false, naturalNose: nil,
                leftPaw: classicFur, rightPaw: classicFur,
                swatchColors: [rgb(0x121210), rgb(0x5A5A52)]
            )
        case .classicCalico:
            let base = adaptive(light: 0xFAF8F2, dark: 0xE6E3DA)
            let orange = adaptive(light: 0xEC8C37, dark: 0xD87B2B)
            let black = adaptive(light: 0x23221F, dark: 0x474640)
            return CatCoatStyle(
                base: base, leftEar: orange, rightEar: black, earInner: nil, earTuft: nil,
                pattern: .calico(orange: orange, black: black), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF1A2AE),
                leftPaw: orange, rightPaw: black,
                swatchColors: [rgb(0xEC8C37), rgb(0x23221F), rgb(0xFAF8F2)]
            )
        case .classicTuxedo:
            let base = adaptive(light: 0x181816, dark: 0x4E4E47)
            let patch = adaptive(light: 0xFAF9F5, dark: 0xE5E4DE)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .tuxedo(patch: patch), hasInkOutline: false, eyeliner: false, naturalNose: rgb(0xF1A6B3),
                leftPaw: patch, rightPaw: patch,
                swatchColors: [rgb(0x181816), rgb(0xFAF9F5)]
            )
        case .classicWhite:
            let base = adaptive(light: 0xFAF9F4, dark: 0xEAE7DE)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: rgb(0xF5C4CE), earTuft: nil,
                pattern: .whitePinkEar, hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF29EAD),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0xFAF9F4), rgb(0xF5C4CE)]
            )
        case .orangeTabby:
            let base = adaptive(light: 0xEC8C37, dark: 0xD87B2B)
            let muzzle = adaptive(light: 0xFCE8D0, dark: 0xEAD3B9)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .tabby(stripe: rgb(0xB35312), muzzle: muzzle), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF2969B),
                leftPaw: muzzle, rightPaw: muzzle,
                swatchColors: [rgb(0xEC8C37), rgb(0xB85A14)]
            )
        case .orangeWhite:
            let base = adaptive(light: 0xEC8C37, dark: 0xD87B2B)
            let patch = adaptive(light: 0xFAF8F2, dark: 0xE8E5DC)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .bicolorTabby(patch: patch, stripe: rgb(0xB35312)), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF49EA8),
                leftPaw: patch, rightPaw: patch,
                swatchColors: [rgb(0xEC8C37), rgb(0xFAF8F2)]
            )
        case .bshBlueWhite:
            let base = adaptive(light: 0x6D7988, dark: 0x7C8897)
            let patch = adaptive(light: 0xF7F6F2, dark: 0xE6E5DF)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .bicolor(patch: patch), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF0A6B4),
                leftPaw: patch, rightPaw: patch,
                swatchColors: [rgb(0x6D7988), rgb(0xF7F6F2)]
            )
        case .bshGolden:
            let base = adaptive(light: 0xF3D79B, dark: 0xDEC184)
            let shade = adaptive(light: 0xD99345, dark: 0xC47F34)
            let paw = adaptive(light: 0xF5DEB0, dark: 0xDEC184)
            return CatCoatStyle(
                base: base, leftEar: shade, rightEar: shade, earInner: nil, earTuft: nil,
                pattern: .shaded(shade: shade, stripe: rgb(0xA86220)), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xD97B6C),
                leftPaw: paw, rightPaw: paw,
                swatchColors: [rgb(0xF3D79B), rgb(0xD99345)]
            )
        case .bshBlue:
            let base = adaptive(light: 0x677382, dark: 0x778494)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: rgb(0x4F5A68), earTuft: nil,
                pattern: .solid, hasInkOutline: false, eyeliner: false, naturalNose: rgb(0x434C57),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0x677382), rgb(0x525D6B)]
            )
        case .bshSilver:
            let base = adaptive(light: 0xEFEFF2, dark: 0xDCDCE2)
            let shade = adaptive(light: 0x9FA6B2, dark: 0x8B929E)
            let paw = adaptive(light: 0xF4F4F6, dark: 0xDCDCE2)
            return CatCoatStyle(
                base: base, leftEar: shade, rightEar: shade, earInner: nil, earTuft: nil,
                pattern: .shaded(shade: shade, stripe: rgb(0x666D78)), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xE69AA8),
                leftPaw: paw, rightPaw: paw,
                swatchColors: [rgb(0xEFEFF2), rgb(0x959CA8)]
            )
        case .ragdollSeal:
            let base = adaptive(light: 0xF6F0E6, dark: 0xE5DDD0)
            let mask = adaptive(light: 0x6D5242, dark: 0x7C604F)
            return CatCoatStyle(
                base: base, leftEar: mask, rightEar: mask, earInner: nil, earTuft: rgb(0xFAF8F4),
                pattern: .ragdollBicolor(mask: mask), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF1A6B3),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0xF6F0E6), rgb(0x6D5242)]
            )
        case .ragdollBlue:
            let base = adaptive(light: 0xF4F6F9, dark: 0xE1E4EA)
            let mask = adaptive(light: 0x7D8A9C, dark: 0x8B98AA)
            return CatCoatStyle(
                base: base, leftEar: mask, rightEar: mask, earInner: nil, earTuft: rgb(0xFAF8F4),
                pattern: .ragdollBicolor(mask: mask), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF1A6B3),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0xF4F6F9), rgb(0x7D8A9C)]
            )
        case .ragdollPoint:
            let base = adaptive(light: 0xF3ECE0, dark: 0xE1D9CB)
            let mask = adaptive(light: 0x543D32, dark: 0x61483C)
            return CatCoatStyle(
                base: base, leftEar: mask, rightEar: mask, earInner: nil, earTuft: rgb(0xFAF8F4),
                pattern: .point(mask: mask), hasInkOutline: true, eyeliner: false, naturalNose: rgb(0x3B2921),
                leftPaw: mask, rightPaw: mask,
                swatchColors: [rgb(0xF3ECE0), rgb(0x543D32)]
            )
        case .maineSilver:
            let base = adaptive(light: 0x969DA8, dark: 0x89909C)
            let muzzle = adaptive(light: 0xE8EBF0, dark: 0xD5D9E0)
            let ear = rgb(0x555B66)
            return CatCoatStyle(
                base: base, leftEar: ear, rightEar: ear, earInner: nil, earTuft: muzzle,
                pattern: .maineTabby(stripe: rgb(0x383D46), muzzle: muzzle), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xC98A8A),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0x969DA8), rgb(0x3F444D)]
            )
        case .maineSmoke:
            let base = adaptive(light: 0x26282C, dark: 0x4D5159)
            let ruff = adaptive(light: 0x7B828E, dark: 0x9CA3AF)
            let tuft = adaptive(light: 0xA9B0BC, dark: 0xC0C6D0)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: tuft,
                pattern: .maineSmoke(ruff: ruff), hasInkOutline: false, eyeliner: false, naturalNose: rgb(0x5A5F6B),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0x26282C), rgb(0x8B929E)]
            )
        case .maineRed:
            let base = adaptive(light: 0xDC6D2B, dark: 0xC96022)
            let muzzle = adaptive(light: 0xF9E4CA, dark: 0xE5CFAF)
            let ear = rgb(0xC5591C)
            return CatCoatStyle(
                base: base, leftEar: ear, rightEar: ear, earInner: nil, earTuft: muzzle,
                pattern: .maineTabby(stripe: rgb(0x983C0E), muzzle: muzzle), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xE68A7E),
                leftPaw: muzzle, rightPaw: muzzle,
                swatchColors: [rgb(0xDC6D2B), rgb(0xF9E4CA)]
            )
        case .ashSilver:
            let base = adaptive(light: 0xC7CCD4, dark: 0xB2B8C2)
            let muzzle = adaptive(light: 0xF4F5F7, dark: 0xE1E3E8)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .tabby(stripe: rgb(0x26282C), muzzle: muzzle), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xD48A8A),
                leftPaw: base, rightPaw: base,
                swatchColors: [rgb(0xC7CCD4), rgb(0x26282C)]
            )
        case .ashCheese:
            let base = adaptive(light: 0xB6BCC6, dark: 0xA3AAB5)
            let patch = adaptive(light: 0xFAF9F6, dark: 0xE5E5E0)
            return CatCoatStyle(
                base: base, leftEar: base, rightEar: base, earInner: nil, earTuft: nil,
                pattern: .bicolorTabby(patch: patch, stripe: rgb(0x2D3036)), hasInkOutline: true, eyeliner: true, naturalNose: rgb(0xF1A6B3),
                leftPaw: patch, rightPaw: patch,
                swatchColors: [rgb(0xB6BCC6), rgb(0xFAF9F6)]
            )
        case .siameseSeal:
            let base = adaptive(light: 0xEDE0CB, dark: 0xD9CBB4)
            let mask = adaptive(light: 0x3E2D24, dark: 0x4B372D)
            return CatCoatStyle(
                base: base, leftEar: mask, rightEar: mask, earInner: nil, earTuft: nil,
                pattern: .point(mask: mask), hasInkOutline: true, eyeliner: false, naturalNose: rgb(0x291D17),
                leftPaw: mask, rightPaw: mask,
                swatchColors: [rgb(0xEDE0CB), rgb(0x3E2D24)]
            )
        case .siameseBlue:
            let base = adaptive(light: 0xEEF0F4, dark: 0xDBDDE4)
            let mask = adaptive(light: 0x5B6778, dark: 0x6A778A)
            return CatCoatStyle(
                base: base, leftEar: mask, rightEar: mask, earInner: nil, earTuft: nil,
                pattern: .point(mask: mask), hasInkOutline: true, eyeliner: false, naturalNose: rgb(0x434D5B),
                leftPaw: mask, rightPaw: mask,
                swatchColors: [rgb(0xEEF0F4), rgb(0x5B6778)]
            )
        }
    }

    /// Extra vertical headroom above classic ear tips so `PeekingCat` hides cleanly when ducking.
    static func duckRise(for look: CatLook, wear: CatWear) -> CGFloat {
        let headwearRise: CGFloat = switch look.effectiveHeadwear(seasonalHat: wear.hat) {
        case .party, .crown, .sprout: CatGeometry.hatRise
        case .beanie, .halo: 7
        case .none, .bow, .headphones: 0
        }
        let earRise: CGFloat = look.coat.silhouette == .maine ? CatGeometry.maineEarRise : 0
        return max(headwearRise, earRise)
    }
}

/// Snuffle's head in one pose (`CatGeometry`), `unit` points to a grid point. Its frame has room around the grid for
/// scent lines, turned ears, a jump's stretch, a hat, breed fluff and a yawn's lift: give it the grid's own frame
/// (`CatGeometry.size` × `unit`) and the rest spills over evenly. Between sniffs the clock advances but the drawing often
/// stays identical, so it is equatable and reused until the pose changes.
struct CatFace: View, nonisolated Equatable {
    let pose: CatPose
    let unit: CGFloat
    var bob: CGFloat = 0
    var squash: CGFloat = 0
    let colors: CatColors
    var wear = CatWear()
    var look = CatLook()

    private static let margin: CGFloat = 26

    // Pre-built SwiftUI paths reused across every 120 Hz draw call.
    private static let classicFacePath = Path(CatGeometry.face)
    private static let chubbyFacePath = Path(CatGeometry.chubbyFace)
    private static let fluffyFacePath = Path(CatGeometry.fluffyFace)
    private static let maineFacePath = Path(CatGeometry.maineFace)
    private static let sleekFacePath = Path(CatGeometry.sleekFace)

    private static let classicLeftEar = Path(CatGeometry.leftEar)
    private static let classicRightEar = Path(CatGeometry.rightEar)
    private static let chubbyLeftEar = Path(CatGeometry.chubbyLeftEar)
    private static let chubbyRightEar = Path(CatGeometry.chubbyRightEar)
    private static let maineLeftEar = Path(CatGeometry.maineLeftEar)
    private static let maineRightEar = Path(CatGeometry.maineRightEar)
    private static let sleekLeftEar = Path(CatGeometry.sleekLeftEar)
    private static let sleekRightEar = Path(CatGeometry.sleekRightEar)

    private static let classicLeftInner = Path(CatGeometry.classicLeftEarInner)
    private static let classicRightInner = Path(CatGeometry.classicRightEarInner)
    private static let chubbyLeftInner = Path(CatGeometry.chubbyLeftEarInner)
    private static let chubbyRightInner = Path(CatGeometry.chubbyRightEarInner)
    private static let leftEarTuft = Path(CatGeometry.leftEarTuft)
    private static let rightEarTuft = Path(CatGeometry.rightEarTuft)

    private static let bicolorBlazePath = Path(CatGeometry.bicolorBlaze)
    private static let tuxedoBlazePath = Path(CatGeometry.tuxedoBlaze)
    private static let calicoOrangePath = Path(CatGeometry.calicoOrange)
    private static let calicoBlackPath = Path(CatGeometry.calicoBlack)
    private static let tabbyStripesPath = Path(CatGeometry.tabbyStripes)
    private static let bicolorTabbyStripesPath = Path(CatGeometry.bicolorTabbyStripes)
    private static let shadedTicksPath = Path(CatGeometry.shadedTicks)
    private static let ragdollMaskPath = Path(CatGeometry.ragdollMask)
    private static let ragdollBlazePath = Path(CatGeometry.ragdollBlaze)
    private static let maineRuffPath = Path(CatGeometry.maineRuff)
    private static let maineSmokeRuffPath = Path(CatGeometry.maineSmokeRuff)
    private static let maineStripesPath = Path(CatGeometry.maineStripes)

    private static let nosePath = Path(CatGeometry.nose)
    private static let hatPath = Path(CatGeometry.hat)
    private static let hatStripesPath = Path(CatGeometry.hatStripes)
    private static let pompomPath = Path(ellipseIn: CGRect(x: CatGeometry.pompom.x - 4.5, y: CatGeometry.pompom.y - 4.5, width: 9, height: 9))
    private static let crownPath = Path(CatGeometry.crown)
    private static let crownTipPaths = CatGeometry.crownTips.map { tip in
        Path(ellipseIn: CGRect(x: tip.center.x - tip.radius, y: tip.center.y - tip.radius, width: 2 * tip.radius, height: 2 * tip.radius))
    }
    private static let sproutStemPath = Path(CatGeometry.sproutStem)
    private static let sproutLeavesPath = Path(CatGeometry.sproutLeaves)
    private static let bowLoopsPath = Path(CatGeometry.bowLoops)
    private static let bowKnotPath = Path(ellipseIn: CGRect(x: -4, y: -4, width: 8, height: 8))
    private static let beanieDomePath = Path(CatGeometry.beanieDome)
    private static let beanieCuffPath = Path(roundedRect: CatGeometry.beanieCuff, cornerRadius: 4.2)
    private static let beaniePompomPath = Path(ellipseIn: CatGeometry.beaniePompom)
    private static let beanieRibsPath = Path(CatGeometry.beanieRibs)
    private static let haloPath = Path(ellipseIn: CatGeometry.haloRect)

    private static let roundGlassesPath = Path(CatGeometry.roundGlasses)
    private static let monocleRingPath = Path(ellipseIn: CatGeometry.monocleRect)
    private static let monocleChainPath = Path(CatGeometry.monocleChain)
    private static let shadesLensesPath = Path(CatGeometry.shadesLenses)
    private static let shadesBridgePath = Path(CatGeometry.shadesBridge)
    private static let shadesGlintPath = Path(CatGeometry.shadesGlint)
    private static let blushPaths = CatGeometry.blushRects.map { Path(ellipseIn: $0) }
    private static let plasterBodyPath = Path(roundedRect: CGRect(x: -8.5, y: -4, width: 17, height: 8), cornerRadius: 3.5)
    private static let plasterLinesPath: Path = {
        var p = Path()
        p.move(to: CGPoint(x: -2.5, y: -3.5)); p.addLine(to: CGPoint(x: -2.5, y: 3.5))
        p.move(to: CGPoint(x: 2.5, y: -3.5)); p.addLine(to: CGPoint(x: 2.5, y: 3.5))
        return p
    }()

    private static let sleepPath = Path(CatGeometry.sleep)
    private static let happyEyePaths = CatGeometry.eyes.map { Path(CatGeometry.happyEye($0)) }
    private static let eyePillPaths = CatGeometry.eyes.map { center -> Path in
        let rect = CatGeometry.eyeRect(center)
        return Path(roundedRect: rect, cornerRadius: rect.width / 2)
    }
    private static let puffPath: Path = {
        let y: CGFloat = 58
        var puffs = Path()
        let lines: [(x: CGFloat, bow: CGFloat, reach: CGFloat)] = [(2, -4, 5), (-5, -6, 9), (118, 4, 5), (125, 6, 9)]
        for (x, bow, reach) in lines {
            puffs.move(to: CGPoint(x: x, y: y - reach))
            puffs.addQuadCurve(to: CGPoint(x: x, y: y + reach), control: CGPoint(x: x + bow, y: y))
        }
        return puffs
    }()

    private static let earStyle = StrokeStyle(lineWidth: CatGeometry.earStroke, lineJoin: .round)
    private static let earInkStyle = StrokeStyle(lineWidth: 3.4, lineJoin: .round)
    private static let faceStyle = StrokeStyle(lineWidth: CatGeometry.faceStroke, lineJoin: .round)
    private static let faceInkStyle = StrokeStyle(lineWidth: 3.2, lineJoin: .round)
    private static let hatOutlineStyle = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
    private static let happyEyeStyle = StrokeStyle(lineWidth: CatGeometry.happyEyeStroke, lineCap: .round)
    private static let happyEyeHaloStyle = StrokeStyle(lineWidth: 7.4, lineCap: .round)
    private static let eyelinerStyle = StrokeStyle(lineWidth: 2.2)
    private static let noseStyle = StrokeStyle(lineWidth: 1.6, lineJoin: .round)
    private static let sleepStyle = StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
    private static let puffStyle = StrokeStyle(lineWidth: 3, lineCap: .round)

    var body: some View {
        Canvas { canvas, _ in
            canvas.scaleBy(x: unit, y: unit)
            canvas.translateBy(x: Self.margin, y: Self.margin + bob - pose.lift)
            draw(&canvas)
        }
        .frame(width: (CatGeometry.size.width + 2 * Self.margin) * unit, height: (CatGeometry.size.height + 2 * Self.margin) * unit)
    }

    /// One of a thinking cat's dots, `t` seconds into its 1.8 s round: how far it has risen on the grid and how
    /// strongly it shows. It fades in rising, then fades out still rising.
    static func thought(_ t: Double) -> (rise: CGFloat, strength: Double) {
        guard t > 0 else { return (0, 0) }
        let p = t.truncatingRemainder(dividingBy: 1.8) / 1.8
        return (CGFloat(-5 + 14 * p), p < 0.35 ? p / 0.35 : 1 - (p - 0.35) / 0.65)
    }

    private func facePath(for silhouette: CatSilhouette) -> Path {
        switch silhouette {
        case .classic: Self.classicFacePath
        case .chubby: Self.chubbyFacePath
        case .fluffy: Self.fluffyFacePath
        case .maine: Self.maineFacePath
        case .sleek: Self.sleekFacePath
        }
    }

    private func earPaths(for silhouette: CatSilhouette) -> (left: Path, right: Path, leftInner: Path, rightInner: Path) {
        switch silhouette {
        case .classic, .fluffy: (Self.classicLeftEar, Self.classicRightEar, Self.classicLeftInner, Self.classicRightInner)
        case .chubby: (Self.chubbyLeftEar, Self.chubbyRightEar, Self.chubbyLeftInner, Self.chubbyRightInner)
        case .maine: (Self.maineLeftEar, Self.maineRightEar, Self.classicLeftInner, Self.classicRightInner)
        case .sleek: (Self.sleekLeftEar, Self.sleekRightEar, Self.classicLeftInner, Self.classicRightInner)
        }
    }

    private func headphoneBounds(for silhouette: CatSilhouette) -> (left: CGFloat, right: CGFloat) {
        switch silhouette {
        case .classic: (2, 106)
        case .chubby, .fluffy: (0, 108)
        case .maine: (-1, 109)
        case .sleek: (4, 104)
        }
    }

    private func draw(_ canvas: inout GraphicsContext) {
        let style = CatCoatStyle.style(for: look.coat, classicFur: colors.cat)
        let silhouette = look.coat.silhouette
        let face = facePath(for: silhouette)
        let ears = earPaths(for: silhouette)
        let headwear = look.effectiveHeadwear(seasonalHat: wear.hat)

        let inkShading = GraphicsContext.Shading.color(CatCoatStyle.ink)
        let outlineShading = style.hasInkOutline ? inkShading : GraphicsContext.Shading.color(style.base)
        let accentShading = GraphicsContext.Shading.color(colors.accent)
        let moodInk = GraphicsContext.Shading.color(colors.cat)

        canvas.translateBy(x: CatGeometry.chin.x, y: CatGeometry.chin.y)
        canvas.rotate(by: .degrees(pose.tilt))
        let squash = self.squash + pose.shiver
        canvas.scaleBy(x: 1 + 0.7 * squash, y: 1 - squash)
        canvas.translateBy(x: -CatGeometry.chin.x, y: -CatGeometry.chin.y)

        // Scent lines either side of the cheeks while sniffing.
        if pose.puff > 0 {
            canvas.stroke(Self.puffPath, with: .color(colors.cat.opacity(min(1, pose.puff))), style: Self.puffStyle)
        }

        // Headphones band sits behind the ears.
        if headwear == .headphones {
            let x = headphoneBounds(for: silhouette)
            let band = Path(CatGeometry.headphonesBand(leftX: x.left, rightX: x.right))
            canvas.stroke(band, with: inkShading, style: StrokeStyle(lineWidth: 9, lineCap: .round))
            canvas.stroke(band, with: accentShading, style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
        }

        // Ears turn about their bases: outward when positive. Value-copy context avoids offscreen drawLayer passes.
        let pivot = CatGeometry.earPivot
        let earSpecs: [(path: Path, inner: Path, tuft: Path, fill: Color, x: CGFloat, angle: Double)] = [
            (ears.left, ears.leftInner, Self.leftEarTuft, style.leftEar, pivot.x, -pose.leftEar),
            (ears.right, ears.rightInner, Self.rightEarTuft, style.rightEar, CatGeometry.size.width - pivot.x, pose.rightEar),
        ]
        for ear in earSpecs {
            var layer = canvas
            layer.translateBy(x: ear.x, y: pivot.y)
            layer.rotate(by: .degrees(ear.angle))
            layer.translateBy(x: -ear.x, y: -pivot.y)
            let earStroke = style.hasInkOutline ? inkShading : GraphicsContext.Shading.color(ear.fill)
            layer.fill(ear.path, with: .color(ear.fill))
            layer.stroke(ear.path, with: earStroke, style: style.hasInkOutline ? Self.earInkStyle : Self.earStyle)
            if let inner = style.earInner {
                layer.fill(ear.inner, with: .color(inner.opacity(0.72)))
            }
            if let tuft = style.earTuft {
                layer.stroke(ear.tuft, with: .color(tuft.opacity(0.9)), style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
            }
        }

        // Base face fill + clipped breed markings + crisp outline.
        canvas.fill(face, with: .color(style.base))
        drawMarkings(style.pattern, base: style.base, clippedTo: face, in: &canvas)
        canvas.stroke(face, with: outlineShading, style: style.hasInkOutline ? Self.faceInkStyle : Self.faceStyle)

        // Headwear on crown or ear.
        drawHeadwear(headwear, silhouette: silhouette, accent: accentShading, outline: style.hasInkOutline ? inkShading : GraphicsContext.Shading.color(colors.cat), in: &canvas)

        // Eyes (supports independent left & right colours + smart eyeliner on light coats).
        let eyeColors = [colors.leftEye, colors.rightEye]
        let pupilShading = GraphicsContext.Shading.color(colors.pupil)
        let lidShading = GraphicsContext.Shading.color(style.base)
        for index in CatGeometry.eyes.indices {
            let eyeColor = eyeColors[index]
            let eyeShading = GraphicsContext.Shading.color(eyeColor)
            if pose.happy {
                if style.eyeliner {
                    canvas.stroke(Self.happyEyePaths[index], with: inkShading, style: Self.happyEyeHaloStyle)
                }
                canvas.stroke(Self.happyEyePaths[index], with: eyeShading, style: Self.happyEyeStyle)
                continue
            }
            let center = CatGeometry.eyes[index]
            let rect = CatGeometry.eyeRect(center)
            canvas.fill(Self.eyePillPaths[index], with: eyeShading)
            if style.eyeliner {
                canvas.stroke(Self.eyePillPaths[index], with: inkShading, style: Self.eyelinerStyle)
            }
            canvas.fill(Path(ellipseIn: CatGeometry.pupilRect(center, look: pose.look)), with: pupilShading)
            if pose.lid > 0.01 {
                // Eyelid comes down from above, clipped inside the face; uses the fur colour behind the eye.
                var lidLayer = canvas
                lidLayer.clip(to: face)
                let lidHeight = (rect.height + 4) * min(1, pose.lid)
                let lidRect = CGRect(x: rect.minX - 3, y: rect.minY - 3, width: rect.width + 6, height: lidHeight)
                lidLayer.fill(Path(lidRect), with: lidFill(for: style, eyeIndex: index, fallback: lidShading))
                if pose.lid >= 0.95 {
                    var lash = Path()
                    lash.move(to: CGPoint(x: center.x - 6, y: center.y + 2))
                    lash.addQuadCurve(to: CGPoint(x: center.x + 6, y: center.y + 2), control: CGPoint(x: center.x, y: center.y + 7.5))
                    if style.eyeliner {
                        lidLayer.stroke(lash, with: inkShading, style: StrokeStyle(lineWidth: 5.2, lineCap: .round))
                    }
                    lidLayer.stroke(lash, with: eyeShading, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                }
            }
        }

        // Eyewear & cheek accessories (layered above eyes so odd-eyes remain visible).
        drawEyewear(look.eyewear, style: style, accent: accentShading, ink: inkShading, in: &canvas)

        // Headphones earcups sit over the cheeks.
        if headwear == .headphones {
            let x = headphoneBounds(for: silhouette)
            for cupX in [x.left, x.right] {
                let cup = Path(roundedRect: CGRect(x: cupX, y: 47, width: 12, height: 25), cornerRadius: 6)
                canvas.fill(cup, with: accentShading)
                canvas.stroke(cup, with: inkShading, style: StrokeStyle(lineWidth: 2.8))
            }
        }

        // Nose, scaled about its centre while sniffing. Value-copy context avoids an offscreen transparency layer.
        do {
            var layer = canvas
            let c = CatGeometry.noseCenter
            layer.translateBy(x: c.x, y: c.y)
            layer.scaleBy(x: pose.nose, y: pose.nose)
            layer.translateBy(x: -c.x, y: -c.y)
            let noseFill = GraphicsContext.Shading.color(colors.nose)
            layer.fill(Self.nosePath, with: noseFill)
            layer.stroke(Self.nosePath, with: style.eyeliner ? inkShading : noseFill, style: Self.noseStyle)
        }

        if let thought = pose.thought {
            for (index, dot) in CatGeometry.thoughts.enumerated() {
                let (rise, strength) = Self.thought(thought - 0.35 * Double(index))
                let r = dot.r
                canvas.fill(Path(ellipseIn: CGRect(x: dot.x - r, y: dot.y - r - rise, width: 2 * r, height: 2 * r)),
                            with: .color(colors.cat.opacity(strength)))
            }
        }

        if pose.asleep {
            canvas.stroke(Self.sleepPath, with: moodInk, style: Self.sleepStyle)
        }

        if pose.mouth > 0.02 {
            let mouth = CatGeometry.mouth(open: pose.mouth)
            let mouthPath = Path(roundedRect: mouth, cornerRadius: mouth.width / 2)
            canvas.fill(mouthPath, with: .color(colors.nose))
            if style.eyeliner {
                canvas.stroke(mouthPath, with: inkShading, style: StrokeStyle(lineWidth: 1.5))
            }
        }
    }

    /// Eyelid fill matches the fur patch directly behind each eye (e.g., Ragdoll mask or Siamese point).
    private func lidFill(for style: CatCoatStyle, eyeIndex: Int, fallback: GraphicsContext.Shading) -> GraphicsContext.Shading {
        switch style.pattern {
        case .ragdollBicolor(let mask), .point(let mask):
            return .color(mask)
        case .calico(let orange, let black):
            return .color(eyeIndex == 0 ? orange : black)
        default:
            return fallback
        }
    }

    private func drawMarkings(_ pattern: CatCoatStyle.Pattern, base: Color, clippedTo face: Path, in canvas: inout GraphicsContext) {
        switch pattern {
        case .solid, .whitePinkEar:
            return
        case .bicolor(let patch):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.bicolorBlazePath, with: .color(patch))
        case .bicolorTabby(let patch, let stripe):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.bicolorBlazePath, with: .color(patch))
            layer.stroke(Self.bicolorTabbyStripesPath, with: .color(stripe.opacity(0.84)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
        case .tuxedo(let patch):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.tuxedoBlazePath, with: .color(patch))
        case .calico(let orange, let black):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.calicoOrangePath, with: .color(orange))
            layer.fill(Self.calicoBlackPath, with: .color(black))
        case .tabby(let stripe, let muzzle):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Path(ellipseIn: CGRect(x: 35, y: 68, width: 50, height: 30)), with: .color(muzzle))
            layer.stroke(Self.tabbyStripesPath, with: .color(stripe.opacity(0.88)), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        case .shaded(let shade, let stripe):
            var layer = canvas
            layer.clip(to: face)
            let gradient = Gradient(stops: [
                .init(color: shade.opacity(0.92), location: 0),
                .init(color: shade.opacity(0.24), location: 0.52),
                .init(color: shade.opacity(0), location: 1),
            ])
            layer.fill(
                Path(CGRect(x: 0, y: 26, width: 120, height: 76)),
                with: .linearGradient(gradient, startPoint: CGPoint(x: 60, y: 26), endPoint: CGPoint(x: 60, y: 102))
            )
            layer.stroke(Self.shadedTicksPath, with: .color(stripe.opacity(0.58)), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        case .ragdollBicolor(let mask):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.ragdollMaskPath, with: .color(mask))
            layer.fill(Self.ragdollBlazePath, with: .color(base))
        case .point(let mask):
            var layer = canvas
            layer.clip(to: face)
            let gradient = Gradient(stops: [
                .init(color: mask, location: 0.52),
                .init(color: mask.opacity(0.75), location: 0.85),
                .init(color: mask.opacity(0), location: 1),
            ])
            layer.fill(
                Path(ellipseIn: CGRect(x: 16, y: 39, width: 88, height: 54)),
                with: .radialGradient(gradient, center: CGPoint(x: 60, y: 65), startRadius: 4, endRadius: 44)
            )
            layer.fill(Path(ellipseIn: CGRect(x: 26, y: 45, width: 68, height: 40)), with: .color(mask.opacity(0.92)))
        case .maineTabby(let stripe, let muzzle):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.maineRuffPath, with: .color(muzzle.opacity(0.55)))
            layer.fill(Path(ellipseIn: CGRect(x: 38, y: 67, width: 44, height: 30)), with: .color(muzzle))
            layer.stroke(Self.maineStripesPath, with: .color(stripe.opacity(0.88)), style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
        case .maineSmoke(let ruff):
            var layer = canvas
            layer.clip(to: face)
            layer.fill(Self.maineSmokeRuffPath, with: .color(ruff.opacity(0.48)))
            layer.fill(Path(ellipseIn: CGRect(x: 44, y: 80, width: 32, height: 14)), with: .color(ruff.opacity(0.32)))
        }
    }

    private func drawHeadwear(_ headwear: CatHeadwear, silhouette: CatSilhouette, accent: GraphicsContext.Shading, outline: GraphicsContext.Shading, in canvas: inout GraphicsContext) {
        switch headwear {
        case .none, .headphones:
            return
        case .party:
            canvas.fill(Self.hatPath, with: accent)
            canvas.stroke(Self.hatPath, with: outline, style: Self.hatOutlineStyle)
            canvas.stroke(Self.hatStripesPath, with: outline, style: Self.hatOutlineStyle)
            canvas.fill(Self.pompomPath, with: accent)
            canvas.stroke(Self.pompomPath, with: outline, style: Self.hatOutlineStyle)
        case .crown:
            canvas.fill(Self.crownPath, with: accent)
            canvas.stroke(Self.crownPath, with: outline, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            for tip in Self.crownTipPaths {
                canvas.fill(tip, with: accent)
                canvas.stroke(tip, with: outline, style: StrokeStyle(lineWidth: 1.8))
            }
        case .sprout:
            canvas.stroke(Self.sproutStemPath, with: outline, style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
            canvas.fill(Self.sproutLeavesPath, with: .color(CatCoatStyle.rgb(0x7CF0A8)))
            canvas.stroke(Self.sproutLeavesPath, with: outline, style: StrokeStyle(lineWidth: 2.4, lineJoin: .round))
        case .bow:
            var layer = canvas
            let x: CGFloat = silhouette == .sleek ? 28 : 31
            let y: CGFloat = silhouette == .chubby ? 24 : 21
            layer.translateBy(x: x, y: y)
            layer.rotate(by: .degrees(-24))
            layer.fill(Self.bowLoopsPath, with: accent)
            layer.stroke(Self.bowLoopsPath, with: outline, style: StrokeStyle(lineWidth: 2.4, lineJoin: .round))
            layer.fill(Self.bowKnotPath, with: accent)
            layer.stroke(Self.bowKnotPath, with: outline, style: StrokeStyle(lineWidth: 2.4))
        case .beanie:
            canvas.fill(Self.beaniePompomPath, with: accent)
            canvas.stroke(Self.beaniePompomPath, with: outline, style: Self.hatOutlineStyle)
            canvas.fill(Self.beanieDomePath, with: accent)
            canvas.stroke(Self.beanieDomePath, with: outline, style: StrokeStyle(lineWidth: 2.6, lineJoin: .round))
            canvas.fill(Self.beanieCuffPath, with: accent)
            canvas.stroke(Self.beanieCuffPath, with: outline, style: StrokeStyle(lineWidth: 2.6, lineJoin: .round))
            canvas.stroke(Self.beanieRibsPath, with: outline, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        case .halo:
            canvas.stroke(Self.haloPath, with: outline, style: StrokeStyle(lineWidth: 6.2))
            canvas.stroke(Self.haloPath, with: accent, style: StrokeStyle(lineWidth: 3.2))
        }
    }

    private func drawEyewear(_ eyewear: CatEyewear, style: CatCoatStyle, accent: GraphicsContext.Shading, ink: GraphicsContext.Shading, in canvas: inout GraphicsContext) {
        let frameColor: Color = style.eyeliner ? CatCoatStyle.ink : CatCoatStyle.paperLight
        let frameShading = GraphicsContext.Shading.color(frameColor)
        switch eyewear {
        case .none:
            return
        case .round:
            canvas.stroke(Self.roundGlassesPath, with: frameShading, style: StrokeStyle(lineWidth: 2.7, lineCap: .round))
        case .monocle:
            canvas.stroke(Self.monocleRingPath, with: ink, style: StrokeStyle(lineWidth: 4.4))
            canvas.stroke(Self.monocleRingPath, with: accent, style: StrokeStyle(lineWidth: 2.4))
            canvas.stroke(Self.monocleChainPath, with: accent, style: StrokeStyle(lineWidth: 2.1, lineCap: .round, dash: [3, 2.5]))
        case .shades:
            canvas.fill(Self.shadesLensesPath, with: .color(CatCoatStyle.ink.opacity(0.62)))
            canvas.stroke(Self.shadesLensesPath, with: frameShading, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            canvas.stroke(Self.shadesBridgePath, with: frameShading, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            canvas.stroke(Self.shadesGlintPath, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
        case .blush:
            let pink = GraphicsContext.Shading.color(CatCoatStyle.rgb(0xFF8FA3).opacity(0.72))
            for rect in Self.blushPaths {
                canvas.fill(rect, with: pink)
            }
        case .plaster:
            var layer = canvas
            layer.translateBy(x: 24, y: 72)
            layer.rotate(by: .degrees(-18))
            layer.fill(Self.plasterBodyPath, with: .color(CatCoatStyle.rgb(0xF6D7B0)))
            layer.stroke(Self.plasterBodyPath, with: ink, style: StrokeStyle(lineWidth: 1.8))
            layer.stroke(Self.plasterLinesPath, with: .color(CatCoatStyle.rgb(0xC9925D)), style: StrokeStyle(lineWidth: 1.4))
        }
    }
}
