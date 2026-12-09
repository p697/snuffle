import Foundation

/// Breed families shown in 「猫猫的样子」.
public enum CatBreed: String, Codable, CaseIterable, Hashable, Sendable {
    case bsh
    case orange
    case ragdoll
    case maine
    case classic
    case ash
    case siamese

    /// Coats belonging to this breed family, in display order.
    public var coats: [CatCoat] {
        CatCoat.allCases.filter { $0.breed == self }
    }
}

/// The five head & ear geometry profiles shared by all coats on the 120×99 grid.
public enum CatSilhouette: String, Codable, CaseIterable, Hashable, Sendable {
    /// Original Snuffle cat: round bun face, classic ears.
    case classic
    /// British Shorthair & plump orange tabby: fuller jowls, slightly shorter rounded ears.
    case chubby
    /// Ragdoll: soft scalloped cheek fluff and inner ear tufts.
    case fluffy
    /// Maine Coon: tall lynx-tipped ears and flared lion-like cheek ruff.
    case maine
    /// Siamese: taller sleeker ears and a refined tapered chin.
    case sleek
}

/// The 20 breed & coat appearances across 7 families.
public enum CatCoat: String, Codable, CaseIterable, Hashable, Sendable {
    // Classic / Domestic
    case classicBlack = "classic_black"
    case classicCalico = "classic_calico"
    case classicTuxedo = "classic_tuxedo"
    case classicWhite = "classic_white"
    // Orange Tabby
    case orangeTabby = "orange_tabby"
    case orangeWhite = "orange_white"
    // British Shorthair
    case bshBlueWhite = "bsh_blue_white"
    case bshGolden = "bsh_golden"
    case bshBlue = "bsh_blue"
    case bshSilver = "bsh_silver"
    // Ragdoll
    case ragdollSeal = "ragdoll_seal"
    case ragdollBlue = "ragdoll_blue"
    case ragdollPoint = "ragdoll_point"
    // Maine Coon
    case maineSilver = "maine_silver"
    case maineSmoke = "maine_smoke"
    case maineRed = "maine_red"
    // American Shorthair
    case ashSilver = "ash_silver"
    case ashCheese = "ash_cheese"
    // Siamese
    case siameseSeal = "siamese_seal"
    case siameseBlue = "siamese_blue"

    public var breed: CatBreed {
        switch self {
        case .classicBlack, .classicCalico, .classicTuxedo, .classicWhite: .classic
        case .orangeTabby, .orangeWhite: .orange
        case .bshBlueWhite, .bshGolden, .bshBlue, .bshSilver: .bsh
        case .ragdollSeal, .ragdollBlue, .ragdollPoint: .ragdoll
        case .maineSilver, .maineSmoke, .maineRed: .maine
        case .ashSilver, .ashCheese: .ash
        case .siameseSeal, .siameseBlue: .siamese
        }
    }

    public var silhouette: CatSilhouette {
        switch self {
        case .classicBlack, .classicCalico, .classicTuxedo, .classicWhite, .ashSilver, .ashCheese: .classic
        case .orangeTabby, .orangeWhite, .bshBlueWhite, .bshGolden, .bshBlue, .bshSilver: .chubby
        case .ragdollSeal, .ragdollBlue, .ragdollPoint: .fluffy
        case .maineSilver, .maineSmoke, .maineRed: .maine
        case .siameseSeal, .siameseBlue: .sleek
        }
    }

    /// Flagship coats are free; specialty coat variants unlock with Snuffle Pro.
    public var access: CatAccess {
        switch self {
        case .classicBlack, .orangeTabby, .bshBlueWhite, .ragdollSeal, .maineSilver, .classicCalico, .classicTuxedo:
            .free
        default:
            .pro
        }
    }

    public var isPro: Bool { access == .pro }

    /// Suggested natural eyes for previews (actual rendering uses the person's eye choice or app accent).
    public var naturalEyes: (left: CatEyeColor, right: CatEyeColor) {
        switch self {
        case .classicBlack: (.lemon, .lemon)
        case .classicCalico: (.lemon, .mint)
        case .classicTuxedo: (.mint, .mint)
        case .classicWhite: (.ice, .lemon)
        case .orangeTabby: (.lemon, .lemon)
        case .orangeWhite: (.amber, .amber)
        case .bshBlueWhite, .bshBlue: (.amber, .amber)
        case .bshGolden, .bshSilver: (.mint, .mint)
        case .ragdollSeal, .ragdollBlue, .ragdollPoint: (.ice, .ice)
        case .maineSilver: (.lemon, .lemon)
        case .maineSmoke: (.lemon, .lilac)
        case .maineRed: (.amber, .amber)
        case .ashSilver: (.mint, .mint)
        case .ashCheese: (.lemon, .lemon)
        case .siameseSeal, .siameseBlue: (.ice, .ice)
        }
    }
}

/// Eye colour choices: the 4 theme accents are free for single or odd-eyes; 4 extra gem tones unlock with Pro.
public enum CatEyeColor: String, Codable, CaseIterable, Hashable, Sendable {
    case lemon, mint, peach, lilac
    case ice, sakura, amber, snow

    public init(accent: AppSettings.Accent) {
        switch accent {
        case .lemon: self = .lemon
        case .mint: self = .mint
        case .peach: self = .peach
        case .lilac: self = .lilac
        }
    }

    public var access: CatAccess {
        switch self {
        case .lemon, .mint, .peach, .lilac: .free
        case .ice, .sakura, .amber, .snow: .pro
        }
    }

    public var isPro: Bool { access == .pro }
}

/// How the nose is coloured when customising breeds or odd-eyes.
public enum CatNoseRule: String, Codable, CaseIterable, Hashable, Sendable {
    /// Classic black keeps the app's accent nose; other breeds use their natural nose tone.
    case breed
    /// Always matches the app's highlight colour.
    case accent
    /// Soft pink nose on any coat.
    case pink
}

/// Head & ear accessories on the 120×99 grid.
public enum CatHeadwear: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case crown
    case party
    case sprout
    case bow
    case beanie
    case headphones
    case halo

    public var access: CatAccess {
        switch self {
        case .none, .beanie: .free
        case .crown: .milestone(.firstRevenue)
        case .halo: .milestone(.firstFiveStar)
        case .sprout: .milestone(.bestDay)
        case .party: .milestone(.anniversary)
        case .bow, .headphones: .pro
        }
    }
}

/// Eyewear and cheek accessories designed to preserve odd-eye visibility.
public enum CatEyewear: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case round
    case monocle
    case shades
    case blush
    case plaster

    public var access: CatAccess {
        switch self {
        case .none, .round, .blush: .free
        case .shades: .milestone(.refreshes(50))
        case .monocle, .plaster: .pro
        }
    }
}

/// Milestone requirements that unlock keepsake accessories.
public enum CatMilestone: Hashable, Sendable {
    case firstRevenue
    case firstFiveStar
    case bestDay
    case refreshes(Int)
    case anniversary
}

/// How a coat, eye colour or accessory is unlocked.
public enum CatAccess: Equatable, Hashable, Sendable {
    case free
    case pro
    case milestone(CatMilestone)

    public func isUnlocked(isPro: Bool, awards: AwardBook?, memory: CatMemory, now: Date = .now, calendar: Calendar = .current) -> Bool {
        switch self {
        case .free:
            return true
        case .pro:
            return isPro
        case .milestone(let milestone):
            switch milestone {
            case .firstRevenue:
                return awards?.awards.contains { if case .firstRevenue = $0.kind { true } else { false } } == true
            case .firstFiveStar:
                return awards?.awards.contains { if case .firstFiveStar = $0.kind { true } else { false } } == true
            case .bestDay:
                return awards?.awards.contains { if case .bestDay = $0.kind { true } else { false } } == true
            case .refreshes(let target):
                return memory.refreshes >= target
            case .anniversary:
                return memory.hasReachedAnniversary(now: now, calendar: calendar)
            }
        }
    }
}

/// An accessory the cat brings along with a milestone award certificate.
public enum CatKeepsake: Equatable, Hashable, Sendable {
    case headwear(CatHeadwear)
    case eyewear(CatEyewear)
}

public extension Award.Kind {
    /// The keepsake accessory unlocked when this milestone is earned, if any.
    var keepsake: CatKeepsake? {
        switch self {
        case .firstRevenue: .headwear(.crown)
        case .firstFiveStar: .headwear(.halo)
        case .bestDay: .headwear(.sprout)
        default: nil
        }
    }
}

/// The person's chosen look for their cat: breed/coat, optional custom or odd-eyes, nose tone, and accessories.
/// Kept in `AppSettings` (App Group) so the app, widgets, share cards and notifications always draw one cat.
public struct CatLook: Codable, Hashable, Sendable {
    public var coat: CatCoat
    /// Nil follows `AppSettings.accent`.
    public var leftEye: CatEyeColor?
    /// Nil follows `AppSettings.accent`.
    public var rightEye: CatEyeColor?
    public var nose: CatNoseRule
    public var headwear: CatHeadwear
    public var eyewear: CatEyewear

    public init(
        coat: CatCoat = .classicBlack,
        leftEye: CatEyeColor? = nil,
        rightEye: CatEyeColor? = nil,
        nose: CatNoseRule = .breed,
        headwear: CatHeadwear = .none,
        eyewear: CatEyewear = .none
    ) {
        self.coat = coat
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.nose = nose
        self.headwear = headwear
        self.eyewear = eyewear
    }

    public static let standard = CatLook()

    public var isDefault: Bool { self == .standard }

    public var usesCustomEyes: Bool { leftEye != nil || rightEye != nil }

    /// Resolved left and right eye colours given the app's accent.
    public func resolvedEyes(accent: AppSettings.Accent) -> (left: CatEyeColor, right: CatEyeColor) {
        let fallback = CatEyeColor(accent: accent)
        return (leftEye ?? fallback, rightEye ?? fallback)
    }

    /// True when the left and right eyes show two different colours.
    public func isOddEyes(accent: AppSettings.Accent) -> Bool {
        let eyes = resolvedEyes(accent: accent)
        return eyes.left != eyes.right
    }

    /// The headwear actually drawn today: a person's chosen headwear stays on; otherwise a seasonal party hat shows.
    public func effectiveHeadwear(seasonalHat: Bool) -> CatHeadwear {
        if headwear != .none { return headwear }
        return seasonalHat ? .party : .none
    }

    /// Drops any Pro or milestone items that are not currently unlocked.
    public func sanitized(isPro: Bool, awards: AwardBook?, memory: CatMemory, now: Date = .now, calendar: Calendar = .current) -> CatLook {
        var copy = self
        if !copy.coat.access.isUnlocked(isPro: isPro, awards: awards, memory: memory, now: now, calendar: calendar) {
            copy.coat = .classicBlack
        }
        if let left = copy.leftEye, !left.access.isUnlocked(isPro: isPro, awards: awards, memory: memory, now: now, calendar: calendar) {
            copy.leftEye = nil
        }
        if let right = copy.rightEye, !right.access.isUnlocked(isPro: isPro, awards: awards, memory: memory, now: now, calendar: calendar) {
            copy.rightEye = nil
        }
        if !copy.headwear.access.isUnlocked(isPro: isPro, awards: awards, memory: memory, now: now, calendar: calendar) {
            copy.headwear = .none
        }
        if !copy.eyewear.access.isUnlocked(isPro: isPro, awards: awards, memory: memory, now: now, calendar: calendar) {
            copy.eyewear = .none
        }
        return copy
    }

    enum CodingKeys: String, CodingKey {
        case coat, leftEye, rightEye, nose, headwear, eyewear
    }

    /// Resilient decoding so future fields or removed cases never lose the rest of the cat's look.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        coat = (try? container.decodeIfPresent(CatCoat.self, forKey: .coat)) ?? .classicBlack
        leftEye = try? container.decodeIfPresent(CatEyeColor.self, forKey: .leftEye)
        rightEye = try? container.decodeIfPresent(CatEyeColor.self, forKey: .rightEye)
        nose = (try? container.decodeIfPresent(CatNoseRule.self, forKey: .nose)) ?? .breed
        headwear = (try? container.decodeIfPresent(CatHeadwear.self, forKey: .headwear)) ?? .none
        eyewear = (try? container.decodeIfPresent(CatEyewear.self, forKey: .eyewear)) ?? .none
    }
}
