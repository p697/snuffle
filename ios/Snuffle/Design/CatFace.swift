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

    var body: some View {
        Canvas { canvas, _ in
            canvas.scaleBy(x: unit, y: unit)
            canvas.translateBy(x: Self.margin, y: Self.margin + bob - pose.lift)
            draw(&canvas)
        }
        .frame(width: (CatGeometry.size.width + 2 * Self.margin) * unit, height: (CatGeometry.size.height + 2 * Self.margin) * unit)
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
            let y: CGFloat = 58
            var puffs = Path()
            let lines: [(x: CGFloat, bow: CGFloat, reach: CGFloat)] = [(2, -4, 5), (-5, -6, 9), (118, 4, 5), (125, 6, 9)]
            for (x, bow, reach) in lines {
                puffs.move(to: CGPoint(x: x, y: y - reach))
                puffs.addQuadCurve(to: CGPoint(x: x, y: y + reach), control: CGPoint(x: x + bow, y: y))
            }
            canvas.stroke(puffs, with: .color(colors.cat.opacity(min(1, pose.puff))), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }

        // Ears turn about their bases: outward when positive.
        let pivot = CatGeometry.earPivot
        for (ear, x, angle) in [(CatGeometry.leftEar, pivot.x, -pose.leftEar), (CatGeometry.rightEar, CatGeometry.size.width - pivot.x, pose.rightEar)] {
            canvas.drawLayer { layer in
                layer.translateBy(x: x, y: pivot.y)
                layer.rotate(by: .degrees(angle))
                layer.translateBy(x: -x, y: -pivot.y)
                let path = Path(ear)
                layer.fill(path, with: cat)
                layer.stroke(path, with: cat, style: StrokeStyle(lineWidth: CatGeometry.earStroke, lineJoin: .round))
            }
        }

        let face = Path(CatGeometry.face)
        canvas.fill(face, with: cat)
        canvas.stroke(face, with: cat, style: StrokeStyle(lineWidth: CatGeometry.faceStroke, lineJoin: .round))

        // What it wears sits on its crown, outlined in its own colour so it reads on paper too.
        let outline = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        if wear.hat {
            let hat = Path(CatGeometry.hat)
            canvas.fill(hat, with: eye)
            canvas.stroke(hat, with: cat, style: outline)
            canvas.stroke(Path(CatGeometry.hatStripes), with: cat, style: outline)
            let pompom = Path(ellipseIn: CGRect(x: CatGeometry.pompom.x - 4.5, y: CatGeometry.pompom.y - 4.5, width: 9, height: 9))
            canvas.fill(pompom, with: eye)
            canvas.stroke(pompom, with: cat, style: outline)
        }
        if wear.bow {
            // On the left ear, so it turns with it.
            canvas.drawLayer { layer in
                layer.translateBy(x: pivot.x, y: pivot.y)
                layer.rotate(by: .degrees(-pose.leftEar))
                layer.translateBy(x: -pivot.x, y: -pivot.y)
                let thin = StrokeStyle(lineWidth: CatGeometry.bowStroke, lineJoin: .round)
                let bow = Path(CatGeometry.bow)
                layer.fill(bow, with: eye)
                layer.stroke(bow, with: cat, style: thin)
                let knot = CatGeometry.bowKnot, size = CatGeometry.bowKnotSize
                let knotPath = Path(ellipseIn: CGRect(x: knot.x - size.width / 2, y: knot.y - size.height / 2, width: size.width, height: size.height))
                layer.fill(knotPath, with: eye)
                layer.stroke(knotPath, with: cat, style: thin)
            }
        }

        for center in CatGeometry.eyes {
            if pose.happy {
                canvas.stroke(Path(CatGeometry.happyEye(center)), with: eye, style: StrokeStyle(lineWidth: CatGeometry.happyEyeStroke, lineCap: .round))
                continue
            }
            let rect = CatGeometry.eyeRect(center)
            canvas.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: eye)
            canvas.fill(Path(ellipseIn: CatGeometry.pupilRect(center, look: pose.look)), with: .color(colors.pupil))
            if pose.lid > 0.01 {
                // The lid comes down from above in the cat's own colour.
                let height = (rect.height + 3) * min(1, pose.lid)
                canvas.fill(Path(CGRect(x: rect.minX - 2, y: rect.minY - 2, width: rect.width + 4, height: height)), with: cat)
            }
        }

        // Nose, scaled about its centre while sniffing.
        canvas.drawLayer { layer in
            let c = CatGeometry.noseCenter
            layer.translateBy(x: c.x, y: c.y)
            layer.scaleBy(x: pose.nose, y: pose.nose)
            layer.translateBy(x: -c.x, y: -c.y)
            let nose = Path(CatGeometry.nose)
            layer.fill(nose, with: eye)
            layer.stroke(nose, with: eye, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }

        if pose.asleep {
            canvas.stroke(Path(CatGeometry.sleep), with: cat, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        }

        if pose.mouth > 0.02 {
            let mouth = CatGeometry.mouth(open: pose.mouth)
            canvas.fill(Path(roundedRect: mouth, cornerRadius: mouth.width / 2), with: eye)
        }
    }
}
