import SnuffleKit
import SwiftUI

/// 商店: what each project's stores show, ratings first, then its reviews, unanswered first. With more than one project
/// a row of projects picks one; 全部 lists every project's ratings side by side and mixes their reviews.
struct StoreView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
    @Environment(\.pageShown) private var shown
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive
    /// The project picked above; nil is 全部.
    @State private var picked: UUID?
    @State private var filter = Filter.toAnswer
    /// Only reviews with this many stars, picked from a rating's bars.
    @State private var stars: Int?
    /// The storefront picked for the project shown (lowercase alpha-2); nil is every region.
    @State private var region: String?
    @State private var replying: Review?
    @State private var pickingRegion = false
    /// The project picked on the empty state when the workspace holds more than one.
    @State private var emptyTarget: UUID?
    @State private var connecting: DirectConnectRequest?

    enum Filter: Hashable { case toAnswer, all }

    /// Projects with a store, in the person's order.
    private var storeProjects: [Project] { model.projects.filter(\.hasStore) }

    var body: some View {
        // Worked out once per update: the lists below are read several times.
        let storeProjects = storeProjects
        let focused = storeProjects.first { $0.id == picked } ?? (storeProjects.count == 1 ? storeProjects[0] : nil)
        let scope = focused.map { [$0] } ?? storeProjects
        // Whether a store in scope says which reviews wait for a reply; without one there is nothing to filter by.
        let answers = scope.contains(where: \.answersReviews)
        let projectsByID = Dictionary(uniqueKeysWithValues: scope.map { ($0.id, $0) })
        let scoped = model.reviews(of: scope)
        let toAnswer = scope.reduce(0) { $0 + model.toAnswer($1.id) }
        let now = Date()
        let reviews = scoped.filter { review in
            (filter == .all || !answers || model.waitsForReply(review, at: now)) && (stars == nil || review.rating == stars) && Self.isWritten(review, in: region)
        }
        NavigationStack {
            ScrollViewReader { scroller in
                Group {
                    if adaptive.usesDualPane, !storeProjects.isEmpty {
                        let leftWidth = min(396, max(340, adaptive.contentWidth * 0.45))
                        HStack(spacing: 0) {
                            ScrollView {
                                VStack(spacing: 12) {
                                    ScreenTitle(title: String(localized: "商店"), subtitle: answers ? String(localized: "\(toAnswer) 条待回复") : nil) {
                                        if let focused, hasRegions(focused) { regionButton }
                                    }
                                    if storeProjects.count > 1 { projectPicker(storeProjects, focused: focused) }
                                    if let focused {
                                        ListingPair(project: focused, region: region, stars: $stars)
                                        StoreTiles(project: focused)
                                        lowReviews(focused)
                                    } else {
                                        StoreOverview(projects: storeProjects) { pick($0.id) }
                                    }
                                    reviewControls(answers: answers, toAnswer: toAnswer)
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                                .padding(.bottom, 24)
                            }
                            .scrollIndicators(.hidden)
                            .refreshable {
                                await model.refreshAll()
                                await model.listingsLanded()
                            }
                            .frame(width: leftWidth)

                            Palette.line.frame(width: 1).ignoresSafeArea(edges: .vertical)
                            if adaptive.paneGap > 0 {
                                Palette.paper.frame(width: adaptive.paneGap).ignoresSafeArea(edges: .vertical)
                            }

                            ScrollView {
                                LazyVStack(spacing: 12) {
                                    Color.clear.frame(height: 1).id(Self.top)
                                    if reviews.isEmpty { empty(answers: answers) }
                                    ForEach(reviews) { review in
                                        let project = projectsByID[review.projectId]
                                        ReviewCard(review: review, project: project, showsProject: focused == nil) {
                                            if review.canReply {
                                                replying = review
                                            } else if let project, !model.settings.demoMode {
                                                sheets.openSignIn(to: .appStore, of: project)
                                            }
                                        }
                                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                                    }
                                    if let focused, offersKey(for: focused) { keyRow(focused) }
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                                .padding(.bottom, 24)
                            }
                            .scrollIndicators(.hidden)
                            .refreshable {
                                await model.refreshAll()
                                await model.listingsLanded()
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .background(Palette.paper)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ScreenTitle(title: String(localized: "商店"), subtitle: answers ? String(localized: "\(toAnswer) 条待回复") : nil) {
                                    if let focused, hasRegions(focused) { regionButton }
                                }
                                .id(Self.top)
                                if storeProjects.isEmpty {
                                    StoreEmptyView(
                                        projects: model.projects,
                                        target: EmptyTabTarget.resolve(picked: emptyTarget, recent: model.recentProjectId, in: model.projects),
                                        pick: { emptyTarget = $0 },
                                        connect: connectStore
                                    )
                                    .readableWidth(560, active: adaptive.isRegularWidth)
                                } else {
                                    if storeProjects.count > 1 { projectPicker(storeProjects, focused: focused) }
                                    if let focused {
                                        ListingPair(project: focused, region: region, stars: $stars)
                                        StoreTiles(project: focused)
                                        lowReviews(focused)
                                    } else {
                                        StoreOverview(projects: storeProjects) { pick($0.id) }
                                    }
                                    reviewControls(answers: answers, toAnswer: toAnswer)
                                    if reviews.isEmpty { empty(answers: answers) }
                                    if adaptive.usesWideSingleColumn, reviews.count >= 2 {
                                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: 12) {
                                            ForEach(reviews) { review in
                                                let project = projectsByID[review.projectId]
                                                ReviewCard(review: review, project: project, showsProject: focused == nil) {
                                                    if review.canReply {
                                                        replying = review
                                                    } else if let project, !model.settings.demoMode {
                                                        sheets.openSignIn(to: .appStore, of: project)
                                                    }
                                                }
                                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                                            }
                                        }
                                    } else {
                                        ForEach(reviews) { review in
                                            let project = projectsByID[review.projectId]
                                            ReviewCard(review: review, project: project, showsProject: focused == nil) {
                                                if review.canReply {
                                                    replying = review
                                                } else if let project, !model.settings.demoMode {
                                                    sheets.openSignIn(to: .appStore, of: project)
                                                }
                                            }
                                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                                        }
                                    }
                                    if let focused, offersKey(for: focused) { keyRow(focused) }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 24)
                        }
                        .scrollIndicators(.hidden)
                        .clearsTabBar()
                        .background(Palette.paper)
                        .refreshable {
                            await model.refreshAll()
                            await model.listingsLanded()
                        }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
                // From 待你处理: the reviews waiting for a reply, every project's or one's, from the top.
                .onChange(of: shown ? sheets.reviewsToAnswer : nil, initial: true) { _, request in
                    guard let request else { return }
                    sheets.reviewsToAnswer = nil
                    pick(request.project)
                    filter = .toAnswer
                    scroller.scrollTo(Self.top, anchor: .top)
                }
            }
            .onAppear { model.loadMissingListings() }
            .onChange(of: storeProjects.map(\.id)) { _, ids in
                if let picked, !ids.contains(picked) { pick(nil) }
            }
            .sheet(item: $replying) { review in
                ReplyView(review: review)
            }
            .sheet(isPresented: $pickingRegion) {
                if let focused { RegionsSheet(project: focused, region: $region) }
            }
            .sheet(item: $connecting) { request in
                DirectConnectModal(request: request)
            }
            #if DEBUG
            // `-storeProject "Lumen Notes"` picks that project and `-pickRegions` opens its regions: the site's
            // screenshots use them.
            .task {
                guard let name = UserDefaults.standard.string(forKey: "storeProject") else { return }
                try? await Task.sleep(for: .seconds(1))
                guard let project = storeProjects.first(where: { $0.name == name }) else { return }
                pick(project.id)
                if ProcessInfo.processInfo.arguments.contains("-pickRegions") {
                    try? await Task.sleep(for: .seconds(1))
                    pickingRegion = true
                }
            }
            #endif
        }
    }

    private static let top = "storeTop"

    /// "这周 3 条差评在说什么？" when the project had low reviews this week.
    @ViewBuilder
    private func lowReviews(_ project: Project) -> some View {
        if !model.isLocked(project),
           let suggestion = AskSuggestions.make(projects: [project], cache: model.cache, now: .now).first(where: { $0.kind == .reviews }) {
            AskEntryRow(text: suggestion.text, highlight: suggestion.highlight, kind: suggestion.kind) {
                ask.ask(suggestion.text, about: project.id, from: .store)
            }
            .padding(.horizontal, 16)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityIdentifier("askLowReviews")
        }
    }

    private func pick(_ id: UUID?) {
        withAnimation(.snappy(duration: 0.25)) {
            picked = id
            stars = nil
            region = nil
        }
    }

    // MARK: Regions

    private func hasRegions(_ project: Project) -> Bool {
        let listings = model.listings(project.id)
        return (project.appStore != nil && listings?.appStore?.regions.isEmpty == false)
            || (project.googlePlay != nil && listings?.googlePlay?.regions.isEmpty == false)
    }

    /// Sits on the right of the title line, so picking a region costs no height of its own.
    private var regionButton: some View {
        Button { pickingRegion = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe").font(.system(size: 12, weight: .bold))
                Text(verbatim: region.map { Format.place($0) ?? $0.uppercased() } ?? String(localized: "全部地区"))
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.metaIcon)
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(region == nil ? Palette.ink : Palette.onAccent)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(region == nil ? Palette.card : accent, in: Capsule())
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.95))
        .accessibilityIdentifier("storeRegion")
    }

    /// An App Store review is from the storefront it was written in; Google Play only says the language, so its
    /// reviews stay whatever the region.
    static func isWritten(_ review: Review, in region: String?) -> Bool {
        guard let region, review.platform == .appStore else { return true }
        return review.territory.flatMap { Territory.alpha2(fromAlpha3: $0) }?.lowercased() == region
    }

    // MARK: Projects

    private func projectPicker(_ storeProjects: [Project], focused: Project?) -> some View {
        ProjectPicker(projects: storeProjects, picked: focused?.id, identifier: "storeScope", pick: pick) { project in
            let waiting = model.toAnswer(project.id)
            if waiting > 0 {
                Text(verbatim: Format.number(waiting))
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(Palette.bad, in: Capsule())
                    .accessibilityLabel(Text("\(waiting) 条待回复"))
            }
        }
    }

    // MARK: Reviews

    @ViewBuilder
    private func reviewControls(answers: Bool, toAnswer: Int) -> some View {
        if answers || stars != nil {
            HStack(spacing: 8) {
                if answers {
                    ChoiceBar(options: [(Filter.toAnswer, "待回复 \(toAnswer)"), (Filter.all, "全部")], selection: $filter)
                }
                if let stars {
                    Button {
                        model.feedback.select()
                        withAnimation(.snappy(duration: 0.22)) { self.stars = nil }
                    } label: {
                        HStack(spacing: 6) {
                            Text("\(stars) 星")
                            Image(systemName: "xmark").font(.metaIcon)
                        }
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.95))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                    .accessibilityHint(Text("显示所有星级"))
                    .accessibilityIdentifier("storeStarsFilter")
                    if !answers { Spacer(minLength: 0) }
                }
            }
        }
    }

    /// A project reading the App Store without a key beside Google Play: its App Store reviews are left out of 待回复,
    /// so one row offers the key that would bring them in.
    private func offersKey(for project: Project) -> Bool {
        project.appStore?.hasKey == false && project.answersReviews && filter == .toAnswer && stars == nil && !model.settings.demoMode
    }

    private func keyRow(_ project: Project) -> some View {
        Button { sheets.openSignIn(to: .appStore, of: project) } label: {
            HStack(spacing: 10) {
                PlatformLogo(platform: .appStore, size: 24)
                Text("App Store 评论也在这里回复")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.metaIcon).foregroundStyle(Palette.ink2)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("storeKeyOffer")
    }

    private func connectStore(_ platform: ConnectorID, to project: Project?) {
        guard !model.settings.demoMode else { return }
        Analytics.addProjectOpened(.store)
        connecting = DirectConnectRequest(project: project, platform: platform)
    }

    private func empty(answers: Bool) -> some View {
        Text(stars != nil ? "没有这个星级的评论" : filter == .all || !answers ? "还没有评论" : "都回复完了")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Palette.ink2)
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Empty-tab onboarding for 商店: a compact dual-rating + review preview above direct-connect rows for App Store and
/// Google Play, sized so both connect actions stay above the fold even with multiple projects.
private struct StoreEmptyView: View {
    var projects: [Project]
    var target: Project?
    var pick: (UUID) -> Void
    var connect: (ConnectorID, Project?) -> Void
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            VStack(alignment: .leading, spacing: 8) {
                EmptyTabTargetRow(
                    projects: projects,
                    selected: target,
                    emptyLabel: String(localized: "连上你的应用商店"),
                    identifier: "storeEmptyTarget",
                    pick: pick
                )
                CardGroup {
                    EmptyConnectRow(
                        platform: .appStore,
                        title: ConnectorID.appStore.displayName,
                        tag: "免登录",
                        subtitle: "搜名字即看评分评论，接密钥可回复",
                        actionLabel: "去搜",
                        primary: true,
                        identifier: "storeEmpty-appStore"
                    ) {
                        connect(.appStore, target)
                    }
                    RowDivider()
                    EmptyConnectRow(
                        platform: .googlePlay,
                        title: ConnectorID.googlePlay.displayName,
                        subtitle: "Google 登录 · 看评分并回复评论",
                        actionLabel: "连接",
                        identifier: "storeEmpty-googlePlay"
                    ) {
                        connect(.googlePlay, target)
                    }
                }
            }
        }
    }

    private var preview: some View {
        EmptyTabPreviewCard(
            title: "评分和评论汇总在这里",
            accessibilitySummary: "示例：App Store 与 Google Play 评分及评论回复预览"
        ) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ratingTile(platform: .appStore, rating: 4.8, countLine: Text("\(128) 个评分"), added: 4)
                    ratingTile(platform: .googlePlay, rating: 4.6, countLine: Text("全球 \(94) 个评分"), added: nil)
                }
                HStack(spacing: 8) {
                    Stars(rating: 5, size: 9)
                    Text("早上按一下刷新就能看数据")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("回复")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.paper)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Palette.ink, in: Capsule())
                        .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
        }
    }

    private func ratingTile(platform: ConnectorID, rating: Double, countLine: Text, added: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                PlatformLogo(platform: platform, size: 16)
                Text(verbatim: platform.displayName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: Format.rating(rating))
                    .font(Typeface.number(32))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Stars(rating: 5, size: 9)
            }
            HStack(spacing: 5) {
                countLine
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let added {
                    Text(verbatim: Format.delta(users: added))
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}
