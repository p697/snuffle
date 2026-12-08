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

/// The colours a cat is drawn in: its fur, its eyes and nose (the accent), and its pupils.
nonisolated struct CatColors: Equatable {
    var cat: Color
    var eye: Color
    var pupil: Color
}

/// Snuffle's head in one pose (`CatGeometry`), `unit` points to a grid point. Its frame has room around the grid for
/// scent lines, turned ears, a jump's stretch, a hat and a yawn's lift: give it the grid's own frame
/// (`CatGeometry.size` × `unit`) and the rest spills over evenly. Between sniffs the clock advances but the drawing often
/// stays identical, so it is equatable and reused until the pose changes.
struct CatFace: View, nonisolated Equatable {
    let pose: CatPose
    let unit: CGFloat
    var bob: CGFloat = 0
    var squash: CGFloat = 0
    let colors: CatColors
    var wear = CatWear()

    private static let margin: CGFloat = 26
    // Pre-built SwiftUI paths reused across every 120 Hz draw call.
    private static let facePath = Path(CatGeometry.face)
    private static let leftEarPath = Path(CatGeometry.leftEar)
    private static let rightEarPath = Path(CatGeometry.rightEar)
    private static let nosePath = Path(CatGeometry.nose)
    private static let hatPath = Path(CatGeometry.hat)
    private static let hatStripesPath = Path(CatGeometry.hatStripes)
    private static let pompomPath = Path(ellipseIn: CGRect(x: CatGeometry.pompom.x - 4.5, y: CatGeometry.pompom.y - 4.5, width: 9, height: 9))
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
    private static let faceStyle = StrokeStyle(lineWidth: CatGeometry.faceStroke, lineJoin: .round)
    private static let hatOutlineStyle = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
    private static let happyEyeStyle = StrokeStyle(lineWidth: CatGeometry.happyEyeStroke, lineCap: .round)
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

    private func draw(_ canvas: inout GraphicsContext) {
        let cat = GraphicsContext.Shading.color(colors.cat)
        let eye = GraphicsContext.Shading.color(colors.eye)
        canvas.translateBy(x: CatGeometry.chin.x, y: CatGeometry.chin.y)
        canvas.rotate(by: .degrees(pose.tilt))
        let squash = self.squash + pose.shiver
        canvas.scaleBy(x: 1 + 0.7 * squash, y: 1 - squash)
        canvas.translateBy(x: -CatGeometry.chin.x, y: -CatGeometry.chin.y)

        // Scent lines either side of the cheeks while sniffing.
        if pose.puff > 0 {
            canvas.stroke(Self.puffPath, with: .color(colors.cat.opacity(min(1, pose.puff))), style: Self.puffStyle)
        }

        // Ears turn about their bases: outward when positive. Value-copy context avoids offscreen drawLayer passes.
        let pivot = CatGeometry.earPivot
        for (ear, x, angle) in [(Self.leftEarPath, pivot.x, -pose.leftEar), (Self.rightEarPath, CatGeometry.size.width - pivot.x, pose.rightEar)] {
            var layer = canvas
            layer.translateBy(x: x, y: pivot.y)
            layer.rotate(by: .degrees(angle))
            layer.translateBy(x: -x, y: -pivot.y)
            layer.fill(ear, with: cat)
            layer.stroke(ear, with: cat, style: Self.earStyle)
        }

        canvas.fill(Self.facePath, with: cat)
        canvas.stroke(Self.facePath, with: cat, style: Self.faceStyle)

        // What it wears sits on its crown, outlined in its own colour so it reads on paper too.
        if wear.hat {
            canvas.fill(Self.hatPath, with: eye)
            canvas.stroke(Self.hatPath, with: cat, style: Self.hatOutlineStyle)
            canvas.stroke(Self.hatStripesPath, with: cat, style: Self.hatOutlineStyle)
            canvas.fill(Self.pompomPath, with: eye)
            canvas.stroke(Self.pompomPath, with: cat, style: Self.hatOutlineStyle)
        }

        let pupilShading = GraphicsContext.Shading.color(colors.pupil)
        for index in CatGeometry.eyes.indices {
            if pose.happy {
                canvas.stroke(Self.happyEyePaths[index], with: eye, style: Self.happyEyeStyle)
                continue
            }
            let center = CatGeometry.eyes[index]
            let rect = CatGeometry.eyeRect(center)
            canvas.fill(Self.eyePillPaths[index], with: eye)
            canvas.fill(Path(ellipseIn: CatGeometry.pupilRect(center, look: pose.look)), with: pupilShading)
            if pose.lid > 0.01 {
                // The lid comes down from above in the cat's own colour.
                let height = (rect.height + 3) * min(1, pose.lid)
                canvas.fill(Path(CGRect(x: rect.minX - 2, y: rect.minY - 2, width: rect.width + 4, height: height)), with: cat)
            }
        }

        // Nose, scaled about its centre while sniffing. Value-copy context avoids an offscreen transparency layer.
        do {
            var layer = canvas
            let c = CatGeometry.noseCenter
            layer.translateBy(x: c.x, y: c.y)
            layer.scaleBy(x: pose.nose, y: pose.nose)
            layer.translateBy(x: -c.x, y: -c.y)
            layer.fill(Self.nosePath, with: eye)
            layer.stroke(Self.nosePath, with: eye, style: Self.noseStyle)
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
            canvas.stroke(Self.sleepPath, with: cat, style: Self.sleepStyle)
        }

        if pose.mouth > 0.02 {
            let mouth = CatGeometry.mouth(open: pose.mouth)
            canvas.fill(Path(roundedRect: mouth, cornerRadius: mouth.width / 2), with: eye)
        }
    }
}
