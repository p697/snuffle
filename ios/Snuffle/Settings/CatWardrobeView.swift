import SnuffleKit
import SwiftUI

/// Localized display names and unlock labels for the cat's breeds, coats, eyes and accessories.
extension CatBreed {
    var label: String {
        switch self {
        case .bsh: String(localized: "英短")
        case .orange: String(localized: "橘猫")
        case .ragdoll: String(localized: "布偶")
        case .maine: String(localized: "缅因")
        case .classic: String(localized: "经典")
        case .ash: String(localized: "美短")
        case .siamese: String(localized: "暹罗")
        }
    }
}

extension CatCoat {
    var label: String {
        switch self {
        case .classicBlack: String(localized: "经典黑猫")
        case .classicCalico: String(localized: "招财三花")
        case .classicTuxedo: String(localized: "奶牛猫")
        case .classicWhite: String(localized: "奶油白")
        case .orangeTabby: String(localized: "大橘虎斑")
        case .orangeWhite: String(localized: "橘白胖橘")
        case .bshBlueWhite: String(localized: "英短蓝白")
        case .bshGolden: String(localized: "英短金渐层")
        case .bshBlue: String(localized: "英短纯蓝")
        case .bshSilver: String(localized: "英短银渐层")
        case .ragdollSeal: String(localized: "海豹双色")
        case .ragdollBlue: String(localized: "蓝双色")
        case .ragdollPoint: String(localized: "重点色")
        case .maineSilver: String(localized: "银虎斑缅因")
        case .maineSmoke: String(localized: "烟黑缅因")
        case .maineRed: String(localized: "火焰红橘")
        case .ashSilver: String(localized: "美短银虎斑")
        case .ashCheese: String(localized: "加白起司")
        case .siameseSeal: String(localized: "海豹挖煤")
        case .siameseBlue: String(localized: "蓝重点")
        }
    }
}

extension CatEyeColor {
    var label: String {
        switch self {
        case .lemon: String(localized: "柠檬黄")
        case .mint: String(localized: "薄荷绿")
        case .peach: String(localized: "蜜桃橙")
        case .lilac: String(localized: "丁香紫")
        case .ice: String(localized: "冰川蓝")
        case .sakura: String(localized: "樱花粉")
        case .amber: String(localized: "琥珀金")
        case .snow: String(localized: "月光白")
        }
    }
}

extension CatNoseRule {
    var label: String {
        switch self {
        case .breed: String(localized: "随品种")
        case .accent: String(localized: "随高亮色")
        case .pink: String(localized: "粉鼻")
        }
    }
}

extension CatHeadwear {
    var label: String {
        switch self {
        case .none: String(localized: "不戴")
        case .crown: String(localized: "小皇冠")
        case .party: String(localized: "派对帽")
        case .sprout: String(localized: "小嫩芽")
        case .bow: String(localized: "蝴蝶结")
        case .beanie: String(localized: "毛线帽")
        case .headphones: String(localized: "头戴耳机")
        case .halo: String(localized: "小光环")
        }
    }
}

extension CatEyewear {
    var label: String {
        switch self {
        case .none: String(localized: "不戴")
        case .round: String(localized: "圆框眼镜")
        case .monocle: String(localized: "单片眼镜")
        case .shades: String(localized: "半透墨镜")
        case .blush: String(localized: "粉嫩腮红")
        case .plaster: String(localized: "小创可贴")
        }
    }
}

extension CatMilestone {
    var shortBadge: String {
        switch self {
        case .firstRevenue: String(localized: "第一笔收入")
        case .firstFiveStar: String(localized: "首个五星")
        case .bestDay: String(localized: "新用户新高")
        case .refreshes(let count): String(localized: "刷新 \(count) 次", comment: "Short unlock badge on a cat accessory tile: unlocked after refreshing this many times.")
        case .anniversary: String(localized: "满一周年")
        }
    }

    func hint(memory: CatMemory) -> String {
        switch self {
        case .firstRevenue: String(localized: "达成「第一笔收入」后由猫猫叼给你")
        case .firstFiveStar: String(localized: "收到「第一个五星评分」后解锁")
        case .bestDay: String(localized: "达成「新用户最多的一天」后解锁")
        case .refreshes(let target):
            String(localized: "累计刷新 \(target) 次解锁", comment: "Unlock requirement for a cat accessory.") + " · " + Format.number(min(memory.refreshes, target)) + "/" + Format.number(target)
        case .anniversary: String(localized: "陪伴满一周年后永久保留（新年与周年当天会自动戴上）")
        }
    }
}

extension CatKeepsake {
    var label: String {
        switch self {
        case .headwear(let headwear): headwear.label
        case .eyewear(let eyewear): eyewear.label
        }
    }

    var headline: String {
        switch self {
        case .headwear(.crown): String(localized: "它还叼来一顶小皇冠")
        case .headwear(.halo): String(localized: "它还叼来一个小光环")
        case .headwear(.sprout): String(localized: "它还叼来一株小嫩芽")
        default: String(localized: "它还叼来一件新装扮")
        }
    }

    func isWorn(in look: CatLook) -> Bool {
        switch self {
        case .headwear(let headwear): look.headwear == headwear
        case .eyewear(let eyewear): look.eyewear == eyewear
        }
    }

    func apply(to look: inout CatLook) {
        switch self {
        case .headwear(let headwear): look.headwear = headwear
        case .eyewear(let eyewear): look.eyewear = eyewear
        }
    }
}

extension CatLook {
    /// Compact subtitle shown on the Settings row under 「猫猫的样子」.
    func summary(accent: AppSettings.Accent) -> String {
        let eyeText: String
        if !usesCustomEyes {
            eyeText = String(localized: "随高亮色")
        } else if isOddEyes(accent: accent) {
            eyeText = String(localized: "异瞳")
        } else {
            eyeText = resolvedEyes(accent: accent).left.label
        }
        return coat.label + " · " + eyeText
    }
}

/// 设置 › 猫猫的样子: pick breed/coat, odd-eyes, headwear and eyewear with live preview on the peeking cat.
/// Locked Pro or milestone items can still be tried on live; unlocked changes save immediately, while locked try-ons
/// show a clear unlock banner and never overwrite saved settings until unlocked.
struct CatWardrobeView: View {
    private enum Section: Hashable { case breed, eyes, headwear, eyewear }

    private struct EyePreset: Identifiable {
        let id: String
        let label: String
        let left: CatEyeColor
        let right: CatEyeColor
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @State private var section: Section = .breed
    @State private var breed: CatBreed = .bsh
    @State private var draft: CatLook = .standard
    @State private var initialLook: CatLook = .standard
    @State private var awards: AwardBook?
    @State private var memory = CatMemory()
    @State private var paywall = false
    @State private var happyFlash = false
    @State private var flashTask: Task<Void, Never>?

    private static let heroWidth: CGFloat = 112

    private static var eyePresets: [EyePreset] {
        [
            EyePreset(id: "lemon-lilac", label: String(localized: "黄 × 紫"), left: .lemon, right: .lilac),
            EyePreset(id: "mint-peach", label: String(localized: "薄荷 × 蜜桃"), left: .mint, right: .peach),
            EyePreset(id: "amber-ice", label: String(localized: "琥珀 × 冰蓝"), left: .amber, right: .ice),
            EyePreset(id: "sakura-ice", label: String(localized: "樱粉 × 冰蓝"), left: .sakura, right: .ice),
            EyePreset(id: "lilac-lemon", label: String(localized: "紫 × 黄"), left: .lilac, right: .lemon),
        ]
    }

    private var isPro: Bool { model.pro.isPro }

    /// Any currently previewed aspect that is locked (Pro first if multiple).
    private var lockedReason: CatAccess? {
        let checks: [CatAccess] = [
            draft.coat.access,
            draft.leftEye?.access ?? .free,
            draft.rightEye?.access ?? .free,
            draft.headwear.access,
            draft.eyewear.access,
        ]
        var milestoneLock: CatAccess?
        for access in checks where !isUnlocked(access) {
            if access == .pro { return .pro }
            if milestoneLock == nil { milestoneLock = access }
        }
        return milestoneLock
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    BackButton()
                    Spacer()
                    if !draft.isDefault {
                        Button("恢复默认") { resetToDefault() }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(minHeight: 44)
                            .padding(.horizontal, 6)
                            .buttonStyle(TactilePressStyle(scale: 0.95))
                            .accessibilityIdentifier("catWardrobeReset")
                    }
                }

                PageTitle(title: String(localized: "猫猫的样子"))

                // Peeking cat perched right over the wardrobe card.
                VStack(spacing: 16) {
                    ChoiceBar(
                        options: [
                            (.breed, "品种"),
                            (.eyes, "眼睛"),
                            (.headwear, "头饰"),
                            (.eyewear, "眼镜"),
                        ],
                        selection: $section
                    )

                    switch section {
                    case .breed: breedSection
                    case .eyes: eyesSection
                    case .headwear: headwearSection
                    case .eyewear: eyewearSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 22)
                .padding(.bottom, 18)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .background(alignment: .top) {
                    PeekingCat(
                        state: CatState(out: true, reaction: happyFlash ? .glee : nil),
                        width: Self.heroWidth,
                        touchable: true,
                        look: draft
                    )
                }
                .overlay(alignment: .top) {
                    CatPaws(out: true, width: Self.heroWidth, coat: draft.coat)
                        .offset(y: -Self.heroWidth * CatPaws.flatDrop)
                }
                .padding(.top, Self.heroWidth * 0.72)
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .accessibilityIdentifier("catWardrobe")
        .safeAreaInset(edge: .bottom) {
            if let lockedReason {
                tryOnBanner(lockedReason)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.24), value: lockedReason)
        .toolbar(.hidden, for: .navigationBar)
        .swipesBack()
        .sheet(isPresented: $paywall) { PaywallView(reason: .cat) }
        .onAppear {
            initialLook = model.settings.catLook
            draft = model.settings.catLook
            breed = model.settings.catLook.coat.breed
        }
        .task {
            let loadedAwards = await Task.detached(priority: .utility) { SharedContainer.awards.load() }.value
            let loadedMemory = await Task.detached(priority: .utility) { SharedContainer.catMemory.load() ?? CatMemory() }.value
            if !Task.isCancelled {
                awards = loadedAwards
                memory = loadedMemory
            }
        }
        .onChange(of: model.pro.isPro) { _, nowPro in
            if nowPro { commitIfUnlocked() }
        }
        .onDisappear {
            flashTask?.cancel()
            let finalLook = model.settings.catLook
            if finalLook != initialLook {
                Analytics.catLookSaved(finalLook, accent: model.settings.accent)
            }
        }
    }

    // MARK: - Breed & Coat

    private var breedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CatBreed.allCases, id: \.self) { item in
                        let chosen = breed == item
                        Button {
                            if breed != item {
                                model.feedback.select()
                                withAnimation(.snappy(duration: 0.2)) { breed = item }
                            }
                        } label: {
                            Text(item.label)
                                .font(.system(size: 13, weight: chosen ? .bold : .semibold))
                                .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 36)
                                .background(chosen ? Palette.ink : Palette.pill, in: Capsule())
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.95))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("catBreed_\(item.rawValue)")
                    }
                }
                .padding(.vertical, 2)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(breed.coats, id: \.self) { coat in
                    let selected = draft.coat == coat
                    let unlocked = isUnlocked(coat.access)
                    let previewLook = CatLook(
                        coat: coat,
                        leftEye: draft.leftEye,
                        rightEye: draft.rightEye,
                        nose: draft.nose,
                        headwear: .none,
                        eyewear: .none
                    )
                    Button {
                        select { $0.coat = coat }
                    } label: {
                        VStack(spacing: 6) {
                            miniCat(look: previewLook, width: 58)
                                .frame(height: 52)
                            Text(coat.label)
                                .font(.system(size: 13, weight: selected ? .bold : .semibold))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 8)
                        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(selected ? Palette.ink : Color.clear, lineWidth: 2.5)
                        )
                        .overlay(alignment: .topTrailing) {
                            if !unlocked {
                                lockBadge(coat.access)
                                    .padding(8)
                            }
                        }
                    }
                    .buttonStyle(CardPressStyle())
                    .accessibilityLabel(Text(verbatim: unlocked ? coat.label : "\(coat.label), Pro"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("catCoat_\(coat.rawValue)")
                }
            }
        }
    }

    // MARK: - Eyes & Odd-Eyes

    private var eyesSection: some View {
        let followTheme = Binding<Bool>(
            get: { !draft.usesCustomEyes },
            set: { follows in
                if follows {
                    select {
                        $0.leftEye = nil
                        $0.rightEye = nil
                    }
                } else {
                    let current = CatEyeColor(accent: model.settings.accent)
                    let partner: CatEyeColor = current == .lilac ? .lemon : .lilac
                    select {
                        $0.leftEye = current
                        $0.rightEye = partner
                    }
                }
            }
        )

        return VStack(alignment: .leading, spacing: 14) {
            Toggle("跟随 App 高亮色", isOn: followTheme)
                .toggleStyle(InkToggleStyle())
                .accessibilityIdentifier("catEyesFollowTheme")

            // Quick curated odd-eye presets.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.eyePresets) { preset in
                        let selected = draft.usesCustomEyes && draft.leftEye == preset.left && draft.rightEye == preset.right
                        let needsPro = !isUnlocked(preset.left.access) || !isUnlocked(preset.right.access)
                        Button {
                            select {
                                $0.leftEye = preset.left
                                $0.rightEye = preset.right
                            }
                        } label: {
                            HStack(spacing: 6) {
                                HStack(spacing: -3) {
                                    Circle().fill(preset.left.swatchColor).frame(width: 12, height: 12)
                                        .overlay(Circle().strokeBorder(Palette.ink.opacity(0.25), lineWidth: 0.8))
                                    Circle().fill(preset.right.swatchColor).frame(width: 12, height: 12)
                                        .overlay(Circle().strokeBorder(Palette.ink.opacity(0.25), lineWidth: 0.8))
                                }
                                Text(preset.label)
                                    .font(.system(size: 12, weight: selected ? .bold : .semibold))
                                    .foregroundStyle(selected ? Palette.paper : Palette.ink)
                                if needsPro {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(selected ? Palette.paper.opacity(0.8) : Palette.mute)
                                }
                            }
                            .padding(.horizontal, 11)
                            .frame(minHeight: 34)
                            .background(selected ? Palette.ink : Palette.pill, in: Capsule())
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.95))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("catEyePreset_\(preset.id)")
                    }
                }
                .padding(.vertical, 2)
            }

            eyeRow(title: String(localized: "左眼"), selection: draft.resolvedEyes(accent: model.settings.accent).left, side: "left") { picked in
                let other = draft.rightEye ?? CatEyeColor(accent: model.settings.accent)
                select {
                    $0.leftEye = picked
                    $0.rightEye = other
                }
            }

            eyeRow(title: String(localized: "右眼"), selection: draft.resolvedEyes(accent: model.settings.accent).right, side: "right") { picked in
                let other = draft.leftEye ?? CatEyeColor(accent: model.settings.accent)
                select {
                    $0.leftEye = other
                    $0.rightEye = picked
                }
            }

            RowDivider()

            let noseRule = Binding<CatNoseRule>(
                get: { draft.nose },
                set: { value in select { $0.nose = value } }
            )
            VStack(alignment: .leading, spacing: 8) {
                Text("鼻尖颜色")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                ChoiceBar(
                    options: [(.breed, "随品种"), (.accent, "随高亮色"), (.pink, "粉鼻")],
                    selection: noseRule
                )
            }
        }
    }

    private func eyeRow(title: String, selection: CatEyeColor, side: String, pick: @escaping (CatEyeColor) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                Text(selection.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink2)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(CatEyeColor.allCases, id: \.self) { color in
                    let chosen = draft.usesCustomEyes && selection == color
                    let unlocked = isUnlocked(color.access)
                    Button { pick(color) } label: {
                        ZStack(alignment: .bottomTrailing) {
                            Circle()
                                .fill(color.swatchColor)
                                .frame(width: 28, height: 28)
                                .overlay(Circle().strokeBorder(Palette.ink.opacity(0.18), lineWidth: 1))
                                .overlay(Circle().strokeBorder(Palette.ink, lineWidth: chosen ? 2.5 : 0).padding(-4))
                            if !unlocked {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Palette.ink)
                                    .frame(width: 14, height: 14)
                                    .background(Palette.card, in: Circle())
                                    .overlay(Circle().strokeBorder(Palette.line, lineWidth: 0.8))
                                    .offset(x: 4, y: 4)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.9))
                    .accessibilityLabel(Text(verbatim: unlocked ? "\(title), \(color.label)" : "\(title), \(color.label), Pro"))
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("catEye_\(side)_\(color.rawValue)")
                }
            }
        }
    }

    // MARK: - Headwear & Eyewear

    private var headwearSection: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(CatHeadwear.allCases, id: \.self) { item in
                let selected = draft.headwear == item
                let unlocked = isUnlocked(item.access)
                let preview = CatLook(coat: draft.coat, leftEye: draft.leftEye, rightEye: draft.rightEye, nose: draft.nose, headwear: item, eyewear: .none)
                accessoryTile(label: item.label, preview: preview, selected: selected, access: item.access, unlocked: unlocked, id: "catHeadwear_\(item.rawValue)") {
                    select { $0.headwear = item }
                }
            }
        }
    }

    private var eyewearSection: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(CatEyewear.allCases, id: \.self) { item in
                let selected = draft.eyewear == item
                let unlocked = isUnlocked(item.access)
                let preview = CatLook(coat: draft.coat, leftEye: draft.leftEye, rightEye: draft.rightEye, nose: draft.nose, headwear: .none, eyewear: item)
                accessoryTile(label: item.label, preview: preview, selected: selected, access: item.access, unlocked: unlocked, id: "catEyewear_\(item.rawValue)") {
                    select { $0.eyewear = item }
                }
            }
        }
    }

    private func accessoryTile(label: String, preview: CatLook, selected: Bool, access: CatAccess, unlocked: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                miniCat(look: preview, width: 58)
                    .frame(height: 56)
                Text(label)
                    .font(.system(size: 13, weight: selected ? .bold : .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !unlocked, case .milestone(let milestone) = access {
                    Text(milestone.shortBadge)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 104)
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Palette.ink : Color.clear, lineWidth: 2.5)
            )
            .overlay(alignment: .topTrailing) {
                if !unlocked {
                    lockBadge(access)
                        .padding(8)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(verbatim: unlocked ? label : "\(label), \(lockText(access))"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    // MARK: - Helpers

    private func miniCat(look: CatLook, width: CGFloat) -> some View {
        let unit = width / CatGeometry.size.width
        let colors = CatColors.resolved(
            cat: Palette.cat,
            accent: model.settings.accent,
            accentColor: accent,
            pupil: Palette.onAccent,
            look: look
        )
        return CatFace(pose: CatPose(), unit: unit, colors: colors, wear: CatWear(), look: look)
            .frame(width: width, height: CatGeometry.size.height * unit)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func lockBadge(_ access: CatAccess) -> some View {
        switch access {
        case .free:
            EmptyView()
        case .pro:
            Text(verbatim: "Pro")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(accent, in: Capsule())
        case .milestone:
            Image(systemName: "lock.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.ink2)
                .frame(width: 20, height: 20)
                .background(Palette.card, in: Circle())
        }
    }

    private func lockText(_ access: CatAccess) -> String {
        switch access {
        case .free: ""
        case .pro: "Pro"
        case .milestone(let milestone): milestone.shortBadge
        }
    }

    private func tryOnBanner(_ reason: CatAccess) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("正在试穿")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(Palette.stripText)
                switch reason {
                case .pro:
                    Text("开通 Snuffle Pro 即可保存这套品种与装扮")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.stripMuted)
                        .fixedSize(horizontal: false, vertical: true)
                case .milestone(let milestone):
                    Text(milestone.hint(memory: memory))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.stripMuted)
                        .fixedSize(horizontal: false, vertical: true)
                case .free:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            if reason == .pro {
                Button {
                    paywall = true
                } label: {
                    Text("看看 Pro")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(TactilePressStyle(scale: 0.95))
                .accessibilityIdentifier("catWardrobeUpgradePro")
            } else {
                Button {
                    draft = model.settings.catLook
                } label: {
                    Text("撤回试穿")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Palette.stripText)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(Palette.stripText.opacity(0.14), in: Capsule())
                }
                .buttonStyle(TactilePressStyle(scale: 0.95))
            }
        }
        .padding(16)
        .background(Palette.strip, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func isUnlocked(_ access: CatAccess) -> Bool {
        access.isUnlocked(isPro: isPro, awards: awards, memory: memory)
    }

    private func select(_ change: (inout CatLook) -> Void) {
        var next = draft
        change(&next)
        guard next != draft else { return }
        draft = next
        model.feedback.select()
        commitIfUnlocked()
        triggerHappyFlash()
    }

    private func commitIfUnlocked() {
        guard lockedReason == nil else { return }
        if model.settings.catLook != draft {
            model.update { $0.catLook = draft }
        }
    }

    private func resetToDefault() {
        model.feedback.select()
        withAnimation(.snappy(duration: 0.22)) {
            draft = .standard
            breed = .classic
        }
        model.update { $0.catLook = .standard }
    }

    private func triggerHappyFlash() {
        flashTask?.cancel()
        happyFlash = true
        flashTask = Task {
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled else { return }
            happyFlash = false
        }
    }
}
