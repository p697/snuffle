// Draws the icon: Snuffle peeking over a lemon moon (the refresh button, grown past the edges, its arrow arcing across
// it), sunk to just under its eyes so the moon hides its nose and chin, paws on the rim in front of its face. The light icon shows the whole cat; dark and tinted lose it in the night, leaving only its
// eyes, nose and paws. The head is the app's own, from Snuffle/Design/CatGeometry.swift.
// Usage, from ios/:
//   swiftc -parse-as-library scripts/render-icon.swift Snuffle/Design/CatGeometry.swift -o "$TMPDIR/render-icon" && "$TMPDIR/render-icon"
// It rewrites the app icons, the site's icons and the store screenshots' logo. The site's social cards show the icon
// too: re-render them with the card step of site/scripts/media.sh.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Style {
    /// nil leaves the background transparent (tinted).
    var background: CGColor?
    /// nil hides the head, so only the eyes, nose and paws show.
    var head: CGColor?
    var paws: CGColor
    var moon: CGColor
    var eye: CGColor
    var pupil: CGColor
    var arrow: CGColor
}

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

// Geometry on a 1024 grid, y down. The head is drawn on its own 120-wide grid, larger than on the button so the eyes
// carry at home-screen size; the rim crosses it just under the eyes.
let moonCenter = CGPoint(x: 512, y: 940)
let moonRadius: CGFloat = 470
let headScale: CGFloat = 5.3
let rim: CGFloat = 74
let headOrigin = CGPoint(x: 512 - CatGeometry.size.width / 2 * headScale, y: moonCenter.y - moonRadius - rim * headScale)
/// Inside the cheeks, so the paws rest in front of the face.
let pawSpread: CGFloat = 31
// The refresh arrow: an arc symmetric about the middle, travelling clockwise into an open head.
let arrowCenter = CGPoint(x: 512, y: 900.3)
let arrowRadius: CGFloat = 188
let arrowSweep: CGFloat = 160 * .pi / 180
let arrowWidth: CGFloat = 37

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

/// A paw on the head grid, centred on the rim: three round toes hang over the edge.
func pawPath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: pt(-12, -5))
    p.addLine(to: pt(-12, 5.5))
    p.addCurve(to: pt(-4, 8.4), control1: pt(-12, 10.6), control2: pt(-5.2, 11.8))
    p.addCurve(to: pt(4, 8.4), control1: pt(-2.8, 12), control2: pt(2.8, 12))
    p.addCurve(to: pt(12, 5.5), control1: pt(5.2, 11.8), control2: pt(12, 10.6))
    p.addLine(to: pt(12, -5))
    p.closeSubpath()
    return p
}

func arrowPath() -> CGPath {
    let start = -CGFloat.pi / 2 - arrowSweep / 2
    let end = -CGFloat.pi / 2 + arrowSweep / 2
    let p = CGMutablePath()
    p.addArc(center: arrowCenter, radius: arrowRadius, startAngle: start, endAngle: end, clockwise: false)
    // The head's arms open 40° either side of the way the line travels at the tip, turned a little toward the
    // inside of the curve so the head follows the bend instead of only its last point.
    let tip = CGPoint(x: arrowCenter.x + arrowRadius * cos(end), y: arrowCenter.y + arrowRadius * sin(end))
    let arm = arrowWidth * 1.85
    let heading = end - 0.35 * arm / (2 * arrowRadius)
    let back = atan2(-cos(heading), sin(heading))
    let spread: CGFloat = 40 * .pi / 180
    p.move(to: CGPoint(x: tip.x + arm * cos(back - spread), y: tip.y + arm * sin(back - spread)))
    p.addLine(to: tip)
    p.addLine(to: CGPoint(x: tip.x + arm * cos(back + spread), y: tip.y + arm * sin(back + spread)))
    return p
}

func render(_ style: Style, size: Int) -> CGImage {
    let alpha = style.background == nil ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    if let background = style.background {
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    }

    // Head, eyes and nose, behind the moon.
    context.saveGState()
    context.translateBy(x: headOrigin.x, y: headOrigin.y)
    context.scaleBy(x: headScale, y: headScale)
    if let head = style.head {
        context.setFillColor(head)
        context.setStrokeColor(head)
        context.setLineJoin(.round)
        for ear in [CatGeometry.leftEar, CatGeometry.rightEar] {
            context.addPath(ear)
            context.setLineWidth(CatGeometry.earStroke)
            context.drawPath(using: .fillStroke)
        }
        context.addPath(CatGeometry.face)
        context.setLineWidth(CatGeometry.faceStroke)
        context.drawPath(using: .fillStroke)
    }
    for center in CatGeometry.eyes {
        let radius = CatGeometry.eye.width / 2
        context.setFillColor(style.eye)
        context.addPath(CGPath(roundedRect: CatGeometry.eyeRect(center), cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        context.setFillColor(style.pupil)
        context.fillEllipse(in: CatGeometry.pupilRect(center, look: .zero))
    }
    context.setFillColor(style.eye)
    context.setStrokeColor(style.eye)
    context.setLineWidth(1.6)
    context.addPath(CatGeometry.nose)
    context.drawPath(using: .fillStroke)
    context.restoreGState()

    let moon = CGRect(x: moonCenter.x - moonRadius, y: moonCenter.y - moonRadius, width: moonRadius * 2, height: moonRadius * 2)
    context.setFillColor(style.moon)
    context.fillEllipse(in: moon)

    // Paws sit on the rim, tilted a little toward its slope. Clipped just past the rim, so nothing shows above it
    // where the head is hidden, while they still cover the rim's antialiased edge.
    context.saveGState()
    context.addEllipse(in: moon.insetBy(dx: -4, dy: -4))
    context.clip()
    context.setFillColor(style.paws)
    for side in [-1.0, 1.0] {
        let dx = side * pawSpread * headScale
        let y = moonCenter.y - (moonRadius * moonRadius - dx * dx).squareRoot()
        context.saveGState()
        context.translateBy(x: moonCenter.x + dx, y: y)
        context.rotate(by: atan2(dx, moonCenter.y - y) * 0.6)
        context.scaleBy(x: headScale, y: headScale)
        context.addPath(pawPath())
        context.fillPath()
        context.restoreGState()
    }
    context.restoreGState()

    context.setStrokeColor(style.arrow)
    context.setLineWidth(arrowWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addPath(arrowPath())
    context.strokePath()
    return context.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(url.path)") }
    print("wrote \(url.path)")
}

@main
enum RenderIcon {
    static func main() {
        let ink = rgb(0x121210)
        let lemon = rgb(0xFFDD33)
        let black = rgb(0x000000)
        let white = rgb(0xFFFFFF)
        let light = Style(background: rgb(0xF4F4F1), head: ink, paws: ink, moon: lemon, eye: lemon, pupil: ink, arrow: ink)
        let dark = Style(background: ink, head: nil, paws: ink, moon: lemon, eye: lemon, pupil: ink, arrow: ink)
        // Tinted icons are read as luminance on a dark backdrop: bright parts take the tint.
        let tinted = Style(background: nil, head: nil, paws: black, moon: white, eye: white, pupil: black, arrow: black)

        let repo = URL(fileURLWithPath: #filePath).standardizedFileURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let appIcon = repo.appending(path: "ios/Snuffle/Assets.xcassets/AppIcon.appiconset")
        write(render(light, size: 1024), to: appIcon.appending(path: "AppIcon.png"))
        write(render(dark, size: 1024), to: appIcon.appending(path: "AppIcon-Dark.png"))
        write(render(tinted, size: 1024), to: appIcon.appending(path: "AppIcon-Tinted.png"))
        write(render(light, size: 1024), to: repo.appending(path: "marketing/app-store/logos/snuffle.png"))
        write(render(light, size: 180), to: repo.appending(path: "site/public/apple-touch-icon.png"))
        write(render(dark, size: 180), to: repo.appending(path: "site/public/icon-dark.png"))
        write(render(light, size: 64), to: repo.appending(path: "site/public/favicon.png"))
    }
}
