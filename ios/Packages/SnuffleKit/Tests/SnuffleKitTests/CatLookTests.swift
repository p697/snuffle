import Foundation
@testable import SnuffleKit
import Testing

struct CatLookTests {
    @Test func breedsCoverAllTwentyCoats() {
        #expect(CatCoat.allCases.count == 20)
        #expect(CatBreed.allCases.count == 7)
        let grouped = CatBreed.allCases.flatMap(\.coats)
        #expect(Set(grouped) == Set(CatCoat.allCases))
        #expect(grouped.count == CatCoat.allCases.count)
    }

    @Test func flagshipCoatsAndThemeOddEyesAreFree() {
        let freeCoats: [CatCoat] = [.classicBlack, .orangeTabby, .bshBlueWhite, .ragdollSeal, .maineSilver, .classicCalico, .classicTuxedo]
        for coat in freeCoats {
            #expect(coat.access == .free)
            #expect(coat.access.isUnlocked(isPro: false, awards: nil, memory: CatMemory()))
        }
        #expect(CatCoat.bshGolden.isPro)
        #expect(!CatCoat.bshGolden.access.isUnlocked(isPro: false, awards: nil, memory: CatMemory()))
        #expect(CatCoat.bshGolden.access.isUnlocked(isPro: true, awards: nil, memory: CatMemory()))

        let oddLook = CatLook(coat: .bshBlueWhite, leftEye: .lemon, rightEye: .lilac)
        #expect(oddLook.isOddEyes(accent: .lemon))
        #expect(oddLook.resolvedEyes(accent: .mint) == (.lemon, .lilac))
        #expect(CatEyeColor.lemon.access == .free)
        #expect(CatEyeColor.lilac.access == .free)
        #expect(CatEyeColor.ice.isPro)
    }

    @Test func milestonesUnlockKeepsakes() {
        let project = Project(name: "Lumen", tint: .ink, links: [])
        var book = AwardBook()
        let empty = CatMemory()
        #expect(!CatHeadwear.crown.access.isUnlocked(isPro: true, awards: book, memory: empty))
        #expect(!CatHeadwear.halo.access.isUnlocked(isPro: true, awards: book, memory: empty))
        #expect(!CatHeadwear.sprout.access.isUnlocked(isPro: true, awards: book, memory: empty))
        #expect(!CatEyewear.shades.access.isUnlocked(isPro: true, awards: book, memory: empty))

        book.reach(.firstRevenue(9.99), for: project, refresh: 5)
        book.reach(.firstFiveStar, for: project, refresh: 8)
        book.reach(.bestDay(120, since: .now), for: project, refresh: 20)
        #expect(CatHeadwear.crown.access.isUnlocked(isPro: false, awards: book, memory: empty))
        #expect(CatHeadwear.halo.access.isUnlocked(isPro: false, awards: book, memory: empty))
        #expect(CatHeadwear.sprout.access.isUnlocked(isPro: false, awards: book, memory: empty))
        #expect(Award.Kind.firstRevenue(nil).keepsake == .headwear(.crown))
        #expect(Award.Kind.firstFiveStar.keepsake == .headwear(.halo))
        #expect(Award.Kind.bestDay(10, since: .now).keepsake == .headwear(.sprout))

        let fifty = CatMemory(metOn: .now, refreshes: 50)
        #expect(CatEyewear.shades.access.isUnlocked(isPro: false, awards: nil, memory: fifty))
    }

    @Test func anniversaryUnlocksPartyHatPermanently() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let met = calendar.date(from: DateComponents(year: 2025, month: 6, day: 1))!
        let before = calendar.date(from: DateComponents(year: 2026, month: 5, day: 31))!
        let after = calendar.date(from: DateComponents(year: 2026, month: 7, day: 15))!
        let memory = CatMemory(metOn: met, refreshes: 10)
        #expect(!CatHeadwear.party.access.isUnlocked(isPro: true, awards: nil, memory: memory, now: before, calendar: calendar))
        #expect(CatHeadwear.party.access.isUnlocked(isPro: false, awards: nil, memory: memory, now: after, calendar: calendar))
    }

    @Test func seasonalHatRespectsChosenHeadwear() {
        #expect(CatLook().effectiveHeadwear(seasonalHat: true) == .party)
        #expect(CatLook().effectiveHeadwear(seasonalHat: false) == .none)
        #expect(CatLook(headwear: .crown).effectiveHeadwear(seasonalHat: true) == .crown)
    }

    @Test func appSettingsDecodesLegacyJsonWithoutCatLook() throws {
        let legacy = Data(#"{"demoMode":false,"theme":"dark","accent":"lilac","haptics":true,"sound":false}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacy)
        #expect(decoded.accent == .lilac)
        #expect(decoded.catLook == .standard)
    }

    @Test func catLookSanitizesLockedItems() {
        let locked = CatLook(coat: .bshGolden, leftEye: .ice, rightEye: .lilac, nose: .pink, headwear: .crown, eyewear: .monocle)
        let clean = locked.sanitized(isPro: false, awards: nil, memory: CatMemory())
        #expect(clean.coat == .classicBlack)
        #expect(clean.leftEye == nil)
        #expect(clean.rightEye == .lilac)
        #expect(clean.nose == .pink)
        #expect(clean.headwear == .none)
        #expect(clean.eyewear == .none)
    }
}
