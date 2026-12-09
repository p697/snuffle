@testable import Snuffle
import SnuffleKit
import SwiftUI
import Testing

@MainActor
struct CatLookStyleTests {
    @Test func everyCoatBuildsStyleAndSwatches() {
        for coat in CatCoat.allCases {
            let style = CatCoatStyle.style(for: coat)
            #expect(!style.swatchColors.isEmpty)
        }
        let calico = CatCoatStyle.style(for: .classicCalico)
        #expect(calico.eyeliner)
        #expect(calico.hasInkOutline)
        let black = CatCoatStyle.style(for: .classicBlack)
        #expect(!black.eyeliner)
        #expect(!black.hasInkOutline)
    }

    @Test func oddEyesResolveIndependentlyFromThemeAccent() {
        let look = CatLook(coat: .bshBlueWhite, leftEye: .lemon, rightEye: .lilac, nose: .breed)
        let colors = CatColors.resolved(
            cat: Palette.cat,
            accent: .mint,
            accentColor: AppSettings.Accent.mint.color,
            pupil: Palette.onAccent,
            look: look
        )
        #expect(colors.leftEye == CatEyeColor.lemon.swatchColor)
        #expect(colors.rightEye == CatEyeColor.lilac.swatchColor)
        #expect(colors.accent == AppSettings.Accent.mint.color)
        #expect(colors.leftEye != colors.rightEye)
    }

    @Test func duckRiseCoversMaineCoonEarsAndHeadwear() {
        #expect(CatCoatStyle.duckRise(for: .standard, wear: CatWear()) == 0)
        #expect(CatCoatStyle.duckRise(for: .standard, wear: CatWear(hat: true)) == CatGeometry.hatRise)
        #expect(CatCoatStyle.duckRise(for: CatLook(coat: .maineSilver), wear: CatWear()) == CatGeometry.maineEarRise)
        #expect(CatCoatStyle.duckRise(for: CatLook(headwear: .crown), wear: CatWear()) == CatGeometry.hatRise)
    }

    @Test func keepsakeAppliesAndDetectsWornState() {
        var look = CatLook()
        guard let keepsake = Award.Kind.firstRevenue(12).keepsake else {
            Issue.record("Expected crown keepsake for first revenue")
            return
        }
        #expect(!keepsake.isWorn(in: look))
        keepsake.apply(to: &look)
        #expect(keepsake.isWorn(in: look))
        #expect(look.headwear == .crown)
    }
}
