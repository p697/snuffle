import SnuffleKit
import SwiftUI

/// A project's two stores side by side: App Store on the left, Google Play on the right, each with its own rating,
/// both for every region or for the one picked. A store the project does not connect keeps its place as a slot to
/// connect it, unless the person said the product is not on it.
struct ListingPair: View {
    var project: Project
    /// The storefront picked (lowercase alpha-2); nil is every region.
    var region: String?
    @Binding var stars: Int?
    @Environment(AppModel.self) private var model

    var body: some View {
        let slots = [ConnectorID.appStore, .googlePlay].filter { connects($0) || !project.storesLeftOut.contains($0) }
        HStack(alignment: .top, spacing: 10) {
            ForEach(slots) { platform in
                if connects(platform) {
                    let listing = model.listings(project.id)?[platform]
                    ListingCard(
                        platform: platform,
                        listing: listing,
                        region: region,
                        added: model.markFade.isFaded(.rating(project.id, platform)) || region != nil ? nil : model.ratingMarks[project.id]?[platform],
                        stars: $stars
                    )
                    .overlay(alignment: .topTrailing) {
                        AskItemButton(title: "问问这个评分", identifier: "ratingMenu-\(platform.rawValue)", item: { .rating(of: project, platform, listing: listing, region: region) }, suggestions: {
                            [String(localized: "评分为什么变了？"), String(localized: "差评都在说什么？"), String(localized: "哪些国家评分最低？")]
                        })
                        .padding(.top, 12)
                        .padding(.trailing, 12)
                    }
                    .marksSeen(.rating(project.id, platform), marked: region == nil && model.ratingMarks[project.id]?[platform] != nil)
                } else {
                    ConnectSlot(project: project, platform: platform)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func connects(_ platform: ConnectorID) -> Bool {
        platform == .appStore ? project.appStore != nil : project.googlePlay != nil
    }
}

extension AskAttachment {
    /// One store's rating as the Store tab's card shows it, for every region or the one picked (lowercase alpha-2).
    static func rating(of project: Project, _ platform: ConnectorID, listing: StoreListing?, region: String?) -> AskAttachment? {
        let shown = ShownRating(listing, platform: platform, region: region)
        guard shown.rating != nil || shown.count != nil else { return nil }
        var values: [String: JSONValue] = ["store": .string(platform.rawValue), "region": .string(region ?? "all")]
        if let rating = shown.rating { values["rating"] = .number((rating * 100).rounded() / 100) }
        if let count = shown.count { values["ratings"] = .number(Double(count)) }
        if let stars = shown.stars { values["starsOneToFive"] = .array(stars.map { .number(Double($0)) }) }
        if let country = shown.country { values["ratingCountry"] = .string(country) }
        if let version = listing?.version { values["version"] = .string(version) }
        if let installs = listing?.installs { values["installs"] = .string(installs) }
        let visual = AskVisual(kind: .ratings, points: [], ratings: [AskVisual.Rating(platform: platform, shown: shown)])
        return .screenChart(
            id: "rating-\(platform.rawValue)-\(AskContext.id(project))-\(region ?? "all")", title: platform.displayName,
            about: "The store's rating on the Store tab\(region.map { " in the region \($0)" } ?? ", every region together"), with how many rated and how the stars split.",
            values: .object(values), visual: visual, project: project.id, readAt: listing?.readAt ?? .now
        )
    }
}

/// One store's rating card on the Store tab: the rating (a star bar picks reviews with that many stars) and the
/// release it is for.
struct ListingCard: View {
    var platform: ConnectorID
    var listing: StoreListing?
    var region: String?
    /// New ratings the latest refresh found.
    var added: Int?
    @Binding var stars: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RatingSummary(
                platform: platform,
                shown: ShownRating(listing, platform: platform, region: region),
                read: listing?.readAt != nil,
                added: added,
                stars: $stars
            )
            Spacer(minLength: 4)
            if let footer {
                Text(verbatim: footer).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// "v3.0.0 · 9/22" on the App Store, "1K+ 安装 · 10/7 更新" on Google Play.
    private var footer: String? {
        guard let listing else { return nil }
        let date = listing.updated.map { Format.day($0) }
        let parts: [String?] = platform == .appStore
            ? [listing.version.map { "v" + $0 }, date]
            : [listing.installs.map { String(localized: "\($0) 安装") }, date.map { String(localized: "\($0) 更新") }]
        let found = parts.compactMap { $0 }
        return found.isEmpty ? nil : found.joined(separator: " · ")
    }
}

/// One store's rating: the average, how many rated and how the stars split. The 商店 tab's cards and an answer's
/// ratings chart both draw it.
struct RatingSummary: View {
    var platform: ConnectorID
    var shown: ShownRating
    /// The store was read, so no rating means it has none yet.
    var read: Bool
    var added: Int?
    var numberSize: CGFloat = 52
    /// The star bar picked to filter reviews; nil where bars pick nothing.
    var stars: Binding<Int?>?
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("listing-\(platform.rawValue)")
            countLine
            StarBars(split: shown.stars, shares: platform == .googlePlay, selected: stars)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PlatformLogo(platform: platform, size: 18)
                Text(verbatim: [platform.displayName, shown.country.flatMap { Format.place($0) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: shown.rating.map(Format.rating) ?? "—")
                    .font(Typeface.number(numberSize))
                    .foregroundStyle(shown.rating == nil ? Palette.faint : Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let rating = shown.rating { Stars(rating: Int(rating.rounded()), size: 10) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var countLine: some View {
        if shown.rating != nil, let count = shown.count {
            HStack(spacing: 6) {
                Text(platform == .googlePlay ? "全球 \(count) 个评分" : "\(count) 个评分").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                if let added {
                    Text(verbatim: Format.delta(users: added))
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .transition(.opacity)
                }
            }
        } else if read {
            // Google Play shows a country its rating only once enough of its own people rated.
            Text(platform == .googlePlay ? "人数太少，暂不公开" : "还没有评分")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
        }
    }
}

/// Five rows from five stars down, each as long as its share of the most given; a row picks reviews with that many
/// stars, and picking it again lets them all back.
struct StarBars: View {
    var split: [Int]?
    /// Google Play's split is only proportions: each row says its share, not a count.
    var shares = false
    /// The row picked; nil where rows pick nothing.
    var selected: Binding<Int?>?
    @Environment(\.accent) private var accent

    var body: some View {
        let most = max(1, split?.max() ?? 1)
        let total = max(1, split?.reduce(0, +) ?? 1)
        VStack(spacing: 2) {
            ForEach((1...5).reversed(), id: \.self) { star in
                let count = split.map { $0[star - 1] }
                let label = count.map { shares ? Format.percent((Double($0) / Double(total) * 100).rounded() / 100) : Format.number($0) }
                let chosen = selected?.wrappedValue == star
                Button {
                    selected?.wrappedValue = chosen ? nil : star
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(star)").frame(width: 10, alignment: .leading)
                        Capsule()
                            .fill(Palette.pill)
                            .frame(height: 6)
                            .overlay(alignment: .leading) {
                                GeometryReader { geometry in
                                    Capsule()
                                        .fill(Palette.ink)
                                        .frame(width: count.map { $0 == 0 ? 0 : max(4, geometry.size.width * Double($0) / Double(most)) } ?? 0)
                                }
                            }
                        Text(verbatim: label ?? "").frame(minWidth: 26, alignment: .trailing)
                    }
                    .font(.system(size: 11, weight: chosen ? .heavy : .regular))
                    .foregroundStyle(chosen ? Palette.onAccent : Palette.ink2)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                    .background(chosen ? accent : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, -3)
                .disabled(split == nil)
                .allowsHitTesting(selected != nil)
                .accessibilityRemoveTraits(selected == nil ? .isButton : [])
                .accessibilityLabel(Text("\(star) 星"))
                .accessibilityValue(Text(verbatim: label ?? ""))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}

/// A store the project could be on: one tap connects it, a long press says the product is not there.
struct ConnectSlot: View {
    var project: Project
    var platform: ConnectorID
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets

    var body: some View {
        Button(action: connect) {
            VStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.navIcon)
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 40, height: 40)
                    .background(Palette.pill, in: Circle())
                Text(verbatim: platform.displayName).font(.system(size: 14, weight: .bold)).foregroundStyle(Palette.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 200)
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: connect) { Label(String(localized: "连接 \(platform.displayName)"), systemImage: "plus") }
            Button(role: .destructive) {
                model.leaveOut(platform, of: project)
            } label: {
                Label(platform == .appStore ? String(localized: "没有 iOS 版") : String(localized: "没有 Android 版"), systemImage: "eye.slash")
            }
        }
        .accessibilityLabel(Text("连接 \(platform.displayName)"))
        .accessibilityIdentifier("connectSlot-\(platform.rawValue)")
    }

    private func connect() {
        guard !model.settings.demoMode else { return }
        sheets.openSignIn(to: platform, of: project)
    }
}

/// 全部: each project's two ratings in a row; a row opens that project.
struct StoreOverview: View {
    var projects: [Project]
    var pick: (Project) -> Void
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                AskPillButton(label: "问问", accessibilityLabel: "问问商店", pullCorner: false) {
                    ask.ask(String(localized: "最近各个项目的商店评分和差评怎么样？"), about: nil, from: .store)
                }
                .padding(.vertical, -8)
                .accessibilityIdentifier("askStoreOverview")
                Spacer(minLength: 0)
                header(.appStore)
                header(.googlePlay)
            }
            .frame(minHeight: 28)
            ForEach(projects) { project in
                Button { pick(project) } label: {
                    HStack(spacing: 8) {
                        ProjectBadge(project: project, size: 24)
                        Text(verbatim: project.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        cell(project, .appStore)
                        cell(project, .googlePlay)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                    .refreshLift(model.stage(project.id), cornerRadius: 14, bleed: 8)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !model.isLocked(project) {
                        Button("问问这个项目", image: .askBubble) {
                            ask.openHome(scope: project.id)
                        }
                    }
                }
                .accessibilityIdentifier("storeRow-\(project.name)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func header(_ platform: ConnectorID) -> some View {
        HStack(spacing: 5) {
            PlatformLogo(platform: platform, size: 16)
            Text(verbatim: platform.displayName).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(Palette.ink2)
        .frame(width: Self.cellWidth, alignment: .leading)
    }

    private func cell(_ project: Project, _ platform: ConnectorID) -> some View {
        let connected = platform == .appStore ? project.appStore != nil : project.googlePlay != nil
        let shown = ShownRating(connected ? model.listings(project.id)?[platform] : nil, platform: platform, region: nil)
        let added = model.markFade.isFaded(.rating(project.id, platform)) ? nil : model.ratingMarks[project.id]?[platform]
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: shown.rating.map(Format.rating) ?? "—")
                .font(Typeface.number(24))
                .foregroundStyle(shown.rating == nil ? Palette.faint : Palette.ink)
            if let count = shown.count, shown.rating != nil {
                Text(verbatim: Format.number(count)).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
            if let added {
                Text(verbatim: Format.delta(users: added)).font(.system(size: 10, weight: .heavy)).foregroundStyle(Palette.ink2)
            }
        }
        .frame(width: Self.cellWidth, alignment: .leading)
        .marksSeen(.rating(project.id, platform), marked: model.ratingMarks[project.id]?[platform] != nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: platform.displayName))
        .accessibilityValue(Text(verbatim: shown.rating.map { Format.rating($0) + " · " + Format.number(shown.count ?? 0) } ?? "—"))
    }

    static let cellWidth: CGFloat = 88
}

/// The store numbers beside the ratings: where the newest App Store version is in review, and Google Play's vitals,
/// marked past Google's threshold. Only the ones a store gave.
struct StoreTiles: View {
    var project: Project
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask

    var body: some View {
        let listings = model.listings(project.id)
        let tiles = tiles(listings)
        if !tiles.isEmpty {
            HStack(spacing: 8) {
                ForEach(tiles, id: \.id) { tile in
                    Button {
                        guard !model.isLocked(project) else { return }
                        ask.attach(tile.attachment, suggestions: tile.suggestions, from: .pageMenu)
                    } label: {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    PlatformLogo(platform: tile.platform, size: 14)
                                    Text(verbatim: tile.title).font(.system(size: 12, weight: .bold)).foregroundStyle(tile.bad ? Palette.bad : Palette.ink2).lineLimit(1)
                                }
                                Text(verbatim: tile.value)
                                    .font(tile.isNumber ? Typeface.number(26) : .system(size: 15, weight: .heavy))
                                    .foregroundStyle(tile.bad ? Palette.bad : Palette.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            Spacer(minLength: 4)
                            if !model.isLocked(project) {
                                AskIcon(size: 15)
                                    .foregroundStyle(tile.bad ? Palette.bad : Palette.ink)
                                    .frame(width: 28, height: 28)
                                    .background(tile.bad ? Palette.card.opacity(0.85) : Palette.pill, in: Circle())
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tile.bad ? Palette.badSoft : Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isLocked(project))
                    .contextMenu {
                        if !model.isLocked(project) {
                            AskThisButton(title: "问问这个状态", item: { tile.attachment }, suggestions: { tile.suggestions })
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("storeTile-\(tile.id)")
                }
            }
        }
    }

    private struct Tile {
        var id: String
        var platform: ConnectorID
        var title: String
        var value: String
        var isNumber = false
        var bad = false
        var attachment: AskAttachment
        var suggestions: [String]
    }

    private func tiles(_ listings: StoreListings?) -> [Tile] {
        var tiles: [Tile] = []
        let projectKey = AskContext.id(project)
        if let release = listings?.appStore?.release, project.appStore != nil {
            let value = release.version + " " + release.state.title
            let item = AskAttachment.screenChart(
                id: "release-\(projectKey)", title: String(localized: "审核") + " · " + value,
                about: "The newest App Store version and its review state on the Store tab.",
                values: .object(["store": .string(ConnectorID.appStore.rawValue), "version": .string(release.version), "state": .string(release.state.rawValue)]),
                visual: nil, project: project.id, readAt: listings?.appStore?.readAt ?? .now
            )
            let ways = release.state == .rejected
                ? [String(localized: "最近有哪些改动可能影响审核？"), String(localized: "最近差评里提到什么问题？")]
                : [String(localized: "这个版本上线后评论怎么样？"), String(localized: "最近评分有变化吗？")]
            tiles.append(Tile(id: "release", platform: .appStore, title: String(localized: "审核"), value: value, bad: release.state == .rejected, attachment: item, suggestions: ways))
        }
        if let play = listings?.googlePlay, project.googlePlay != nil {
            for (metric, value) in [(Metric.crashRate, play.crashRate), (.anrRate, play.anrRate)] {
                guard let value else { continue }
                let formatted = Format.rate(value)
                let item = model.snapshot(project.id).flatMap { snapshot in
                    AskAttachment.cardNumber(metric, label: metric.title, text: formatted, project: project, snapshot: snapshot)
                } ?? AskAttachment.screenChart(
                    id: "vital-\(metric.id)-\(projectKey)", title: metric.title,
                    about: "Google Play 28-day user-perceived \(metric.id) on the Store tab.",
                    values: .object(["store": .string(ConnectorID.googlePlay.rawValue), "metric": .string(metric.id), "rate": .number((value * 10_000).rounded() / 10_000)]),
                    visual: nil, project: project.id, readAt: play.readAt ?? .now
                )
                let ways = [
                    String(localized: "\(metric.title)为什么这么高？"),
                    String(localized: "最近差评里有人提到闪退或卡顿吗？")
                ]
                tiles.append(Tile(id: metric.id, platform: .googlePlay, title: metric.title, value: formatted, isNumber: true, bad: value > (metric.threshold ?? 1), attachment: item, suggestions: ways))
            }
        }
        return tiles
    }
}

extension AppRelease.State {
    var title: String {
        switch self {
        case .preparing: String(localized: "准备提交")
        case .waiting: String(localized: "等待审核")
        case .inReview: String(localized: "审核中")
        case .rejected: String(localized: "被拒")
        case .pendingRelease: String(localized: "待发布")
        case .processing: String(localized: "处理中")
        case .live: String(localized: "已上架")
        case .withdrawn: String(localized: "已撤回")
        }
    }
}

/// Every region either store has a rating in, App Store ratings first by how many: picking one shows both stores
/// as that region sees them, and the App Store reviews written there.
struct RegionsSheet: View {
    var project: Project
    @Binding var region: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let listings = model.listings(project.id)
        let appStore = project.appStore == nil ? nil : listings?.appStore
        let googlePlay = project.googlePlay == nil ? nil : listings?.googlePlay
        let codes = Self.regions(appStore, googlePlay)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("地区").font(.system(size: 20, weight: .heavy)).frame(maxWidth: .infinity, alignment: .leading)
                RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        if appStore != nil { PlatformLogo(platform: .appStore, size: 16).frame(width: Self.column, alignment: .leading) }
                        if googlePlay != nil { PlatformLogo(platform: .googlePlay, size: 16).frame(width: Self.column, alignment: .leading) }
                    }
                    .frame(minHeight: 32)
                    .accessibilityHidden(true)
                    row(nil, appStore: appStore, googlePlay: googlePlay)
                    ForEach(codes, id: \.self) { code in
                        VStack(spacing: 0) {
                            RowDivider()
                            row(code, appStore: appStore, googlePlay: googlePlay)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .background(Palette.paper)
        .presentationDetents([.medium, .large])
    }

    /// The App Store's storefronts, most ratings first, then the Google Play countries it has no ratings in.
    static func regions(_ appStore: StoreListing?, _ googlePlay: StoreListing?) -> [String] {
        let first = appStore?.regions.map(\.country) ?? []
        let appStoreCodes = Set(first)
        return first + (googlePlay?.regions.map(\.country) ?? []).filter { !appStoreCodes.contains($0) }
    }

    private func row(_ code: String?, appStore: StoreListing?, googlePlay: StoreListing?) -> some View {
        let chosen = region == code
        return Button {
            region = code
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.metaIcon)
                    .opacity(chosen ? 1 : 0)
                Text(verbatim: code.map { Format.place($0) ?? $0.uppercased() } ?? String(localized: "全部地区"))
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if appStore != nil { cell(ShownRating(appStore, platform: .appStore, region: code), withCount: true) }
                if googlePlay != nil { cell(ShownRating(googlePlay, platform: .googlePlay, region: code), withCount: false) }
            }
            .foregroundStyle(Palette.ink)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("region-\(code ?? "all")")
    }

    /// Google Play's count is the whole store's, so only the App Store's is shown per region.
    private func cell(_ shown: ShownRating, withCount: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(verbatim: shown.rating.map(Format.rating) ?? "—")
                .font(Typeface.number(20))
                .foregroundStyle(shown.rating == nil ? Palette.faint : Palette.ink)
            if withCount, shown.rating != nil, let count = shown.count {
                Text(verbatim: Format.number(count)).font(.system(size: 11)).foregroundStyle(Palette.ink2).lineLimit(1)
            }
        }
        .frame(width: Self.column, alignment: .leading)
    }

    static let column: CGFloat = 72
}
