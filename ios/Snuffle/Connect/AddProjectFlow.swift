import SnuffleKit
import SwiftUI

/// The two destinations a source tile can open.
enum ConnectRoute: Hashable {
    case connect(ConnectorID)
    case source(ConnectorID)
}

private enum HubRoute: Hashable {
    case source(ConnectorID), pickPostHog, connected
}

/// A dismissed setup can still have a request in flight. It edits its own project until completion.
private struct SourceSetup: Identifiable {
    let id = UUID()
    let platform: ConnectorID
    let draft: ConnectSession
    let searchOnly: Bool

    init(_ platform: ConnectorID, from session: ConnectSession, renew: Bool = false, searchOnly: Bool = false) {
        self.searchOnly = searchOnly
        self.platform = platform
        draft = ConnectSession(project: session.project, isNewProject: session.isNewProject)
        draft.signsInAgain = renew
    }
}

/// The project 添加 connects to when it opens.
enum ConnectTarget: Equatable {
    /// The project opened last, else the first; a new one when there is none.
    case recent
    case newProject
    case project(UUID)
}

/// 添加: the person's projects in a row with 新项目 last, and under them the services as they stand for the one picked.
/// A missing service is connected from here and lands in that project at once; a connected one opens what it reads.
/// 新项目 starts a project from one source (PostHog suggested) and ends on the project with today's numbers, whose
/// name and picture can be changed there, the rest in project settings. Locked to one project (from its page, its
/// settings or a number that stopped) the row is left out.
struct AddProjectFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The first project from the welcome screen also offers sample data instead.
    let offersDemo: Bool
    let locked: Bool
    /// Connecting PostHog from the empty 收入 tab turns on its default purchase event automatically.
    let enablePostHogRevenue: Bool
    /// For an Ask button, report only a save made by this presentation. A nil connector
    /// identifies a newly created project, never a merge into an existing one.
    let didSave: ((UUID, ConnectorID?) -> Void)?
    @State private var session: ConnectSession
    @State private var path: [HubRoute]
    @State private var connecting: SourceSetup?
    /// The service just connected to the target, marked on its tile for a moment.
    @State private var justAdded: ConnectorID?

    init(model: AppModel, offersDemo: Bool = false, target: ConnectTarget = .recent, locked: Bool = false, opening: ConnectRoute? = nil,
         enablePostHogRevenue: Bool = false, didSave: ((UUID, ConnectorID?) -> Void)? = nil) {
        self.offersDemo = offersDemo
        self.locked = locked
        self.enablePostHogRevenue = enablePostHogRevenue
        self.didSave = didSave
        let session = Self.session(for: target, in: model)
        _session = State(initialValue: session)
        if case .source(let platform) = opening {
            _path = State(initialValue: [.source(platform)])
        } else {
            _path = State(initialValue: [])
        }
        if case .connect(let platform) = opening {
            _connecting = State(initialValue: SourceSetup(platform, from: session))
        }
    }

    private var targetId: UUID? { session.original?.id }

    var body: some View {
        NavigationStack(path: $path) {
            HubPage(
                offersDemo: offersDemo,
                locked: locked,
                targetId: targetId,
                justAdded: justAdded,
                choose: choose,
                open: open,
                postHogSignedIn: postHogSignedIn
            )
            .accessibilityHidden(connecting != nil)
            .navigationDestination(for: HubRoute.self) { route in
                page(route).accessibilityHidden(connecting != nil)
            }
        }
        .sheet(item: $connecting) { setup in
            ConnectorSetup(platform: setup.platform, searchOnly: setup.searchOnly) {
                guard connecting?.id == setup.id else { return }
                // The parent owns any project icon fetch running while a second source is connected.
                var project = setup.draft.project
                project.iconVersion = session.project.iconVersion
                project.iconCustomized = session.project.iconCustomized
                session.project = project
                let iconURL = setup.platform == .appStore ? setup.draft.listingIcon : nil
                if setup.platform == .appStore { session.listingIcon = iconURL }
                if session.isNewProject, let source = project.iconStoreSource(for: setup.platform) {
                    session.adoptIcon(from: source, knownURL: iconURL)
                }
                connecting = nil
                linked(added: setup.platform, iconURL: iconURL)
            }
            .environment(setup.draft)
        }
        .environment(session)
        .onAppear { model.openConnectFlows += 1 }
        .onDisappear { model.openConnectFlows -= 1 }
        // A key file opened from Files or AirDrop while this flow is up: show the App Store page, which takes it.
        .onChange(of: model.openedKeyFile) { _, file in
            if file != nil, connecting?.platform != .appStore || connecting?.searchOnly == true {
                open(.connect(.appStore))
            }
        }
        .task(id: justAdded) {
            guard justAdded != nil else { return }
            guard (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
            withAnimation(.easeOut(duration: 0.4)) { justAdded = nil }
        }
    }

    /// Resolve the initial selection before laying out the hub. A saved project never mounts the sign-in form.
    private static func session(for target: ConnectTarget, in model: AppModel) -> ConnectSession {
        let projects = model.workspace.projects
        let saved: Project? = switch target {
        case .newProject: nil
        case .project(let id): projects.first { $0.id == id }
        case .recent: model.recentProjectId.flatMap { id in projects.first { $0.id == id } } ?? projects.first
        }
        if let saved { return ConnectSession(project: saved, isNewProject: false) }
        let used = Set(projects.map(\.tint))
        let tint = ProjectTint.allCases.first { !used.contains($0) } ?? .ink
        return ConnectSession(project: Project(name: "", tint: tint), isNewProject: true)
    }

    private func choose(_ id: UUID?) {
        session = Self.session(for: id.map(ConnectTarget.project) ?? .newProject, in: model)
    }

    /// Present the entrance over the hub so the list keeps its height and scroll position.
    private func open(_ route: ConnectRoute) {
        switch route {
        case .connect(let platform): connecting = SourceSetup(platform, from: session)
        case .source(let platform): path.append(.source(platform))
        }
    }

    @ViewBuilder
    private func page(_ route: HubRoute) -> some View {
        switch route {
        case .pickPostHog: PostHogPickPage { linked(added: .posthog) }
        case .connected:
            ConnectedPage(addSource: { open(.connect($0)) }, merge: merge, finish: finish)
        case .source(let platform):
            if let targetId {
                SourcePage(projectId: targetId, platform: platform, reconnect: { intent in
                    let search = intent == .change && platform == .appStore && session.project.appStore?.hasKey == false
                    connecting = SourceSetup(platform, from: session, renew: intent == .renew, searchOnly: search)
                }) {
                    choose(targetId)
                    path.removeAll()
                }
            }
        }
    }

    /// One PostHog project is obviously the one, unless another project reads it; otherwise a choice.
    private func postHogSignedIn() async {
        if await PostHogLinker.linkOnlyProject(in: session, model: model) {
            linked(added: .posthog)
        } else {
            path.append(.pickPostHog)
        }
    }

    /// A source linked: a new project goes on to its summary, a saved one keeps it now and is read again.
    private func linked(added: ConnectorID, iconURL: URL? = nil) {
        if enablePostHogRevenue, added == .posthog, session.project.posthog != nil, session.project.metrics.revenue == .none {
            session.project.metrics.revenue = .posthogEvent(event: "purchase", valueProperty: "value")
        }
        guard let original = session.original else { return showConnected() }
        let saved = session.finished
        model.save(project: saved)
        if saved.canAutoAdoptIcon, let source = saved.iconStoreSource(for: added) {
            model.adoptStoreIcon(for: saved.id, from: source, knownURL: iconURL)
        }
        Task { await model.reread([saved]) }
        choose(saved.id)
        path.removeAll()
        if saved.links(added) != original.links(added) {
            didSave?(saved.id, added)
            withAnimation(.snappy) { justAdded = added }
        }
    }

    /// Back to the summary if it is already in the stack (a source added from there), otherwise to it for the first time.
    private func showConnected() {
        if let index = path.firstIndex(of: .connected) {
            path.removeSubrange(path.index(after: index)...)
        } else {
            path = [.connected]
        }
    }

    private func finish() {
        session.keepIcon()
        let saved = session.finished
        model.save(project: saved)
        didSave?(saved.id, nil)
        if saved.canAutoAdoptIcon, let source = saved.iconStoreSources.first {
            model.adoptStoreIcon(for: saved.id, from: source, knownURL: source.connector == .appStore ? session.listingIcon : nil)
        }
        dismiss()
        Task { await model.refreshAll(trigger: .connect) }
    }

    /// The new sources go into the project the person already had for this product, instead of a second one.
    private func merge(into twin: Project) {
        let staged = session.takeStagedIcon()
        var merged = twin.merging(session.finished)
        if merged.canAutoAdoptIcon, let staged, let image = UIImage(data: staged),
           let version = try? ProjectIcons.save(image, for: merged) {
            merged.iconVersion = version
        }
        model.save(project: merged)
        if merged.canAutoAdoptIcon, let source = merged.iconStoreSources.first {
            model.adoptStoreIcon(for: merged.id, from: source, knownURL: source.connector == .appStore ? session.listingIcon : nil)
        }
        dismiss()
        Task { await model.refresh([merged], trigger: .connect) }
    }
}

// MARK: 添加

/// The first page: which project, then which service. For a saved project the services are its tiles (connected,
/// missing, failed); for a new one PostHog in a big card with its sign-in right there and the others as tiles.
private struct HubPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var offersDemo: Bool
    var locked: Bool
    var targetId: UUID?
    var justAdded: ConnectorID?
    var choose: (UUID?) -> Void
    var open: (ConnectRoute) -> Void
    var postHogSignedIn: () async -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var paywall = false

    private var target: Project? { targetId.flatMap { id in model.workspace.projects.first { $0.id == id } } }

    var body: some View {
        let target = target
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    Spacer()
                    if offersDemo {
                        Button("先用示例数据看看") {
                            model.update { $0.demoMode = true }
                            dismiss()
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("startDemo")
                    }
                }
                if locked, let target {
                    HStack(spacing: 12) {
                        ProjectBadge(project: target, size: 40)
                        Text(verbatim: target.name)
                            .font(Typeface.title(28))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                } else {
                    PageTitle(title: String(localized: "添加"))
                        .padding(.top, 4)
                    if !model.workspace.projects.isEmpty {
                        TargetRow(selected: targetId, pick: pick)
                    }
                }
                if let target {
                    SourceSlots(
                        project: target,
                        failed: failed(target),
                        highlighted: justAdded,
                        detail: { detail($0, in: target) },
                        open: { open(.source($0)) },
                        connect: { open(.connect($0)) }
                    )
                } else {
                    newProject
                }
            }
            .padding(16)
        }
        .sheetPage()
        .sheet(isPresented: $paywall) { PaywallView(reason: .projects) }
    }

    private func pick(_ id: UUID?) {
        if id == nil, !model.canAddProject {
            paywall = true
            return
        }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy) { choose(id) }
    }

    private func failed(_ project: Project) -> Set<ConnectorID> {
        Set(model.snapshot(project.id)?.failures.map(\.connector) ?? [])
    }

    /// Under a tile: what went wrong, or what it reads when that says more than the project's name.
    private func detail(_ platform: ConnectorID, in project: Project) -> String? {
        if let failure = model.snapshot(project.id)?.failures.first(where: { $0.connector == platform }) {
            return failure.kind?.needsSignIn == true ? String(localized: "要重新登录") : String(localized: "没读到")
        }
        let links = project.links(platform)
        if links.count > 1 { return String(localized: "\(links.count) 个") }
        return links.first.map(\.name).flatMap { Project.comparable($0) == Project.comparable(project.name) ? nil : $0 }
    }

    // MARK: New project

    @ViewBuilder
    private var newProject: some View {
        PostHogSignIn(signedIn: postHogSignedIn)
            .padding(18)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2))
        LazyVGrid(columns: SourceSlots.columns, spacing: 10) {
            ForEach(Connectors.ids.filter { $0 != .posthog }) { platform in
                Button {
                    open(.connect(platform))
                } label: {
                    VStack(spacing: 10) {
                        PlatformLogo(platform: platform, size: 44)
                        Text(platform.displayName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("connect-\(platform.rawValue)")
            }
        }
    }
}

/// The projects to connect to, each a picture with its name and a mark when a source failed, then 新项目.
private struct TargetRow: View {
    @Environment(AppModel.self) private var model
    var selected: UUID?
    var pick: (UUID?) -> Void

    private static let size: CGFloat = 54

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 6) {
                ForEach(model.workspace.projects) { project in
                    chip(name: project.name, on: selected == project.id, failed: !(model.snapshot(project.id)?.failures.isEmpty ?? true)) {
                        ProjectBadge(project: project, size: Self.size)
                    } action: {
                        pick(project.id)
                    }
                    .accessibilityIdentifier("target-\(project.name)")
                }
                chip(name: String(localized: "新项目"), on: selected == nil, failed: false) {
                    RoundedRectangle(cornerRadius: Self.size * 0.29, style: .continuous)
                        .strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .frame(width: Self.size, height: Self.size)
                        .overlay(Image(systemName: "plus").font(.navIcon).foregroundStyle(Palette.ink2))
                } action: {
                    pick(nil)
                }
                .accessibilityIdentifier("targetNew")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
    }

    private func chip<Picture: View>(name: String, on: Bool, failed: Bool, @ViewBuilder picture: () -> Picture, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                picture()
                    .overlay {
                        if on {
                            RoundedRectangle(cornerRadius: Self.size * 0.29 + 5, style: .continuous)
                                .strokeBorder(Palette.ink, lineWidth: 2.5)
                                .padding(-5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if failed {
                            Image(systemName: "exclamationmark")
                                .font(.system(size: 10, weight: .black))
                                .foregroundStyle(Color.white)
                                .frame(width: 20, height: 20)
                                .background(Palette.warn, in: Circle())
                                .overlay(Circle().strokeBorder(Palette.paper, lineWidth: 2))
                                .offset(x: 8, y: -8)
                        }
                    }
                Text(verbatim: name)
                    .font(.system(size: 12, weight: on ? .heavy : .semibold))
                    .foregroundStyle(on ? Palette.ink : Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(failed ? String(localized: "\(name)，有来源没连上") : name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Connected

/// The new project: its picture and name on top, today's numbers on the real home card, and its sources as tiles
/// with the missing ones a tap away. A product that already has a project is asked about first.
private struct ConnectedPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var addSource: (ConnectorID) -> Void
    var merge: (Project) -> Void
    var finish: () -> Void
    @State private var preview: ProjectSnapshot?
    /// The surfaces the first preview found, which the project took.
    @State private var foundSurfaces: [ProjectSurface]?
    @State private var loading = false
    @State private var confirmingCancel = false
    /// "另建一个": the person wants a project of its own.
    @State private var keepApart = false

    var body: some View {
        @Bindable var session = session
        // Until the person says it is another product, the page asks one thing: whether this goes into the project
        // they already have. Nothing on it saves a second one.
        let twin = keepApart ? nil : model.workspace.sameProduct(as: session.project)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    RoundIconButton(systemName: "xmark", label: String(localized: "不保存，关闭")) { confirmingCancel = true }
                    Spacer()
                }
                if let twin {
                    MergeCard(twin: twin, merge: { merge(twin) }, keepApart: { keepApart = true })
                }
                HStack(spacing: 14) {
                    ProjectIconPicker(project: $session.project)
                    TextField("项目名称", text: $session.project.name)
                        .font(Typeface.title(26))
                        .foregroundStyle(Palette.ink)
                        .submitLabel(.done)
                        .accessibilityIdentifier("projectName")
                    Image(systemName: "pencil").foregroundStyle(Palette.ink2)
                }
                .padding(.horizontal, 4)
                ProjectCard(project: session.finished, preview: preview, previewLoading: loading)
                SourceSlots(project: session.project, connect: addSource)
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom) {
            if twin == nil {
                Button("完成", action: finish)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(session.project.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("finishProject")
                    .pinnedToBottom()
            }
        }
        .sheetPage()
        .navigationBarBackButtonHidden()
        .interactiveDismissDisabled()
        .task(id: numbersKey) { await loadPreview() }
        .confirmationDialog("不保存这个项目？", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("不保存，关闭", role: .destructive) { dismiss() }
            Button("继续设置", role: .cancel) {}
        } message: {
            Text("登录过的账号会保留，下次添加时可以直接用。")
        }
    }

    /// What decides the numbers; the name, colour and picture do not.
    private var numbersKey: Project {
        var key = session.project
        key.name = ""
        key.tint = .ink
        key.iconVersion = nil
        key.iconCustomized = false
        // Taking the surfaces the first preview found must not read it again; changing them does.
        if key.metrics.surfaces == foundSurfaces { key.metrics.surfaces = nil }
        return key
    }

    private func loadPreview() async {
        loading = true
        let project = session.finished
        let result = await model.provider.refresh(project, metrics: Set(project.card.metrics), previous: nil)
        preview = result.snapshot
        if session.project.metrics.surfaces == nil, let found = result.surfaces {
            foundSurfaces = found
            session.project.metrics.surfaces = found
        }
        loading = false
    }
}

/// "已有「Isaac Codex」": a new project going by the name of one the person has, which reads none of the same sources,
/// offered to go into that one.
private struct MergeCard: View {
    var twin: Project
    var merge: () -> Void
    var keepApart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ProjectBadge(project: twin, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("已有「\(twin.name)」")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(Palette.ink)
                    HStack(spacing: 4) {
                        ForEach(twin.connectors) { PlatformLogo(platform: $0, size: 18) }
                    }
                }
            }
            HStack(spacing: 10) {
                Button(String(localized: "加到这个项目"), action: merge)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("mergeProject")
                Button(String(localized: "另建一个"), action: keepApart)
                    .buttonStyle(PrimaryButtonStyle(filled: false))
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2))
    }
}

// MARK: Connecting one more source to a saved project

/// Connects one platform to an existing project; writes the result back when done.
struct ConnectSourceSheet: View {
    var platform: ConnectorID
    @Binding var project: Project
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var session: ConnectSession

    init(platform: ConnectorID, project: Binding<Project>, signsInAgain: Bool = false) {
        self.platform = platform
        _project = project
        let session = ConnectSession(project: project.wrappedValue, isNewProject: false)
        session.signsInAgain = signsInAgain
        _session = State(initialValue: session)
    }

    var body: some View {
        ConnectorSetup(platform: platform) {
            project = session.finished
            dismiss()
        }
        .environment(session)
        .onAppear { model.openConnectFlows += 1 }
        .onDisappear { model.openConnectFlows -= 1 }
    }
}

/// The same sheet hosts account confirmation, resource selection and results from every entrance.
private struct ConnectorSetup: View {
    var platform: ConnectorID
    var searchOnly = false
    var done: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(ConnectSession.self) private var session
    private enum Step: Hashable { case pickPostHog, result }
    @State private var path: [Step] = []

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .pickPostHog: PostHogPickPage(chosen: done)
                    case .result where platform == .revenueCat: RevenueCatDonePage(next: done)
                    case .result: StoreDonePage(platform: platform, next: done)
                    }
                }
        }
        .modifier(ConnectionDetents(platform: path.isEmpty && !searchOnly ? platform : nil, session: session))
        .onChange(of: model.openedKeyFile) { _, file in
            if file != nil, platform == .appStore, !searchOnly, !session.upgradingStore, !path.isEmpty {
                path.removeAll()
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        switch platform {
        case .posthog:
            PostHogSignIn(signedIn: {
                if await PostHogLinker.linkOnlyProject(in: session, model: model) {
                    done()
                } else {
                    path.append(.pickPostHog)
                }
            }, standalone: true)
        case .stripe: StripeConnectPage(linked: done)
        case .revenueCat: RevenueCatConnectPage { path.append(.result) }
        case .appStore: AppStoreConnectPage(searchOnly: searchOnly) { path.append(.result) }
        case .googlePlay: GooglePlayConnectPage { path.append(.result) }
        case .github: GitHubConnectPage(linked: done)
        case .linear: LinearConnectPage(linked: done)
        default: EmptyView()
        }
    }
}

/// Connects one source of a saved project, a new one or signing in to one again, then saves and reads the project.
struct ReconnectSheet: View {
    var project: Project
    var platform: ConnectorID
    let didSignIn: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var draft: Project
    @State private var finished = false

    init(project: Project, platform: ConnectorID, didSignIn: (() -> Void)? = nil) {
        self.project = project
        self.platform = platform
        self.didSignIn = didSignIn
        _draft = State(initialValue: project)
    }

    var body: some View {
        // A sign-in to the same account can leave the link as it was: finishing is what counts, not a change.
        ConnectSourceSheet(platform: platform, project: Binding(get: { draft }, set: { draft = $0; finished = true }), signsInAgain: true)
            .onDisappear {
                guard finished else { return }
                model.save(project: draft)
                didSignIn?()
                Task { await model.reread([draft]) }
            }
    }
}

/// Connects a missing source directly to a saved project in a single compact sheet, reusing saved accounts when
/// offered. Optionally turns on PostHog's default purchase event once PostHog links.
struct DirectConnectSheet: View {
    var project: Project
    var platform: ConnectorID
    var enablePostHogRevenue = false
    @Environment(AppModel.self) private var model
    @State private var draft: Project
    @State private var finished = false

    init(project: Project, platform: ConnectorID, enablePostHogRevenue: Bool = false) {
        self.project = project
        self.platform = platform
        self.enablePostHogRevenue = enablePostHogRevenue
        _draft = State(initialValue: project)
    }

    var body: some View {
        ConnectSourceSheet(platform: platform, project: Binding(get: { draft }, set: { draft = $0; finished = true }), signsInAgain: false)
            .onDisappear {
                guard finished else { return }
                if enablePostHogRevenue, draft.posthog != nil, draft.metrics.revenue == .none {
                    draft.metrics.revenue = .posthogEvent(event: "purchase", valueProperty: "value")
                }
                model.save(project: draft)
                Task { await model.reread([draft]) }
            }
    }
}
