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
    /// The project picked above; nil is 全部.
    @State private var picked: UUID?
    @State private var filter = Filter.toAnswer
    /// Only reviews with this many stars, picked from a rating's bars.
    @State private var stars: Int?
    /// The storefront picked for the project shown (lowercase alpha-2); nil is every region.
    @State private var region: String?
    @State private var replying: Review?
    @State private var pickingRegion = false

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
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ScreenTitle(title: String(localized: "商店"), subtitle: answers ? String(localized: "\(toAnswer) 条待回复") : nil) {
                            if let focused, hasRegions(focused) { regionButton }
                        }
                        .id(Self.top)
                        if storeProjects.isEmpty {
                            noStore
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
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .clearsTabBar()
                .background(Palette.paper)
                .toolbar(.hidden, for: .navigationBar)
                .refreshable {
                    await model.refreshAll()
                    await model.listingsLanded()
                }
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
        picked = id
        stars = nil
        region = nil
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
        .buttonStyle(.plain)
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
                    Button { self.stars = nil } label: {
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
                    .buttonStyle(.plain)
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

    private var noStore: some View {
        VStack(spacing: 8) {
            Text("还没有连接商店").font(.system(size: 17, weight: .bold))
            Text("在项目里连接 App Store Connect 或 Google Play，评论会汇总到这里，可以直接回复。")
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
