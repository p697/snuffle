import SnuffleKit
import SwiftUI

/// 商店: what each project's stores show, ratings first, then its reviews, unanswered first. With more than one project
/// a row of projects picks one; 全部 lists every project's ratings side by side and mixes their reviews.
struct StoreView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @Environment(RootSheets.self) private var sheets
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

    /// The one project shown on its own: the one picked, or the only one with a store.
    private var focused: Project? {
        let list = storeProjects
        return list.first { $0.id == picked } ?? (list.count == 1 ? list[0] : nil)
    }

    var body: some View {
        // Worked out once per update: the lists below are read several times.
        let storeProjects = storeProjects
        let focused = focused
        let scope = focused.map { [$0] } ?? storeProjects
        // Whether a store in scope says which reviews wait for a reply; without one there is nothing to filter by.
        let answers = scope.contains(where: \.answersReviews)
        let scoped = model.reviews(of: scope)
        let toAnswer = scope.reduce(0) { $0 + model.toAnswer($1.id) }
        let reviews = scoped.filter { review in
            (filter == .all || !answers || review.needsReply) && (stars == nil || review.rating == stars) && Self.isWritten(review, in: region)
        }
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ScreenTitle(title: String(localized: "商店"), subtitle: answers ? String(localized: "\(toAnswer) 条待回复") : nil)
                    if storeProjects.isEmpty {
                        noStore
                    } else {
                        if storeProjects.count > 1 { projectPicker(storeProjects, focused: focused) }
                        if let focused {
                            if hasRegions(focused) { regionButton }
                            ListingPair(project: focused, region: region, stars: $stars)
                            StoreTiles(project: focused)
                            lowReviews(focused)
                        } else {
                            StoreOverview(projects: storeProjects) { pick($0.id) }
                        }
                        reviewControls(answers: answers, toAnswer: toAnswer)
                        if reviews.isEmpty { empty(answers: answers) }
                        ForEach(reviews) { review in
                            let project = model.projects.first { $0.id == review.projectId }
                            ReviewCard(review: review, project: project, showsProject: focused == nil) {
                                if review.canReply {
                                    replying = review
                                } else if let project, !model.settings.demoMode {
                                    sheets.openSignIn(to: .appStore, of: project)
                                }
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
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await model.refreshAll()
                await model.listingsLanded()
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
        }
    }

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
        return !RegionsSheet.regions(project.appStore == nil ? nil : listings?.appStore, project.googlePlay == nil ? nil : listings?.googlePlay).isEmpty
    }

    private var regionButton: some View {
        Button { pickingRegion = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.system(size: 13, weight: .bold))
                Text(verbatim: region.map { Format.place($0) ?? $0.uppercased() } ?? String(localized: "全部地区"))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .heavy))
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(region == nil ? Palette.ink : Palette.onAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(region == nil ? Palette.card : accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                chips(storeProjects, focused: focused)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            // The picked chip may sit past the edge, as when a project is picked from 全部.
            .onChange(of: focused?.id) { _, id in
                withAnimation { proxy.scrollTo(id) }
            }
        }
    }

    private func chips(_ storeProjects: [Project], focused: Project?) -> some View {
        HStack(spacing: 8) {
            chip(nil, selected: focused == nil) {
                Text("全部项目")
            }
            .accessibilityIdentifier("storeScope-all")
            .id(UUID?.none)
            ForEach(storeProjects) { project in
                let waiting = model.toAnswer(project.id)
                let selected = focused?.id == project.id
                chip(project.id, selected: selected) {
                    // A dark badge would vanish into the picked chip.
                    ProjectBadge(project: project, size: 24)
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.paper.opacity(0.5), lineWidth: 1)
                            }
                        }
                    Text(verbatim: project.name).lineLimit(1)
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
                .accessibilityIdentifier("storeScope-\(project.name)")
                .id(Optional(project.id))
            }
        }
        .padding(.horizontal, 16)
    }

    private func chip(_ id: UUID?, selected: Bool, @ViewBuilder label: () -> some View) -> some View {
        Button { pick(id) } label: {
            HStack(spacing: 6) { label() }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(selected ? Palette.paper : Palette.ink)
                .padding(.leading, id == nil ? 14 : 8)
                .padding(.trailing, 12)
                .frame(minHeight: 44)
                .background(selected ? Palette.ink : Palette.card, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
                            Image(systemName: "xmark").font(.system(size: 11, weight: .heavy))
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
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink2)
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
