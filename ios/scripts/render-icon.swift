// Run from the repository root: swift ios/scripts/render-icon.swift
// The store poster logo is the full-resolution, square master. Export every size directly
// from it so the gap between the paw and the chart point survives all appearances.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repo = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let master = repo.appendingPathComponent("marketing/app-store/logos/snuffle.png")
guard let source = CGImageSourceCreateWithURL(master as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      artwork.width == artwork.height, artwork.width >= 1024,
      [.none, .noneSkipFirst, .noneSkipLast].contains(artwork.alphaInfo) else {
    fatalError("Expected an opaque square PNG at least 1024 px wide at \(master.path)")
}

enum Appearance { case light, dark, tinted }

func export(_ path: String, size: Int, appearance: Appearance = .light) {
    let gray = appearance == .tinted
    let space = CGColorSpace(name: gray ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB)!
    let alpha: CGImageAlphaInfo = gray ? .none : .noneSkipLast
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: alpha.rawValue)!
    let bounds = CGRect(x: 0, y: 0, width: size, height: size)
    context.interpolationQuality = .high
    context.draw(artwork, in: bounds)
    if appearance == .dark {
        // Dim the large light fields for dark mode, retaining the warm yellow hue.
        context.setBlendMode(.multiply)
        context.setFillColor(CGColor(srgbRed: 0.76, green: 0.72, blue: 0.65, alpha: 1))
        context.fill(bounds)
    }

    let file = repo.appendingPathComponent(path)
    let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(output) else { fatalError("Could not write \(file.path)") }
    print("Exported \(size) px · \(path)")
}

let icons = "ios/Snuffle/Assets.xcassets/AppIcon.appiconset"
export("\(icons)/AppIcon.png", size: 1024)
export("\(icons)/AppIcon-Dark.png", size: 1024, appearance: .dark)
export("\(icons)/AppIcon-Tinted.png", size: 1024, appearance: .tinted)
export("ios/Snuffle/Assets.xcassets/Logos/logo-snuffle.imageset/snuffle.png", size: 192)
export("site/public/apple-touch-icon.png", size: 180)
export("site/public/icon-dark.png", size: 180, appearance: .dark)
export("site/public/favicon.png", size: 64)
export("server/stripe-app/icon.png", size: 300)
export("server/admin/public/icon.png", size: 128)
