import AuthenticationServices
import SnuffleKit
import SwiftUI
import UniformTypeIdentifiers

// One page per platform: sign in or paste a key, then pick what to read. Each calls `linked` once the project
// reads from it, and the flow around it decides where to go next.

/// Logo, title and what the platform brings, at the top of a connect page.
struct SourceHeader: View {
    var platform: ConnectorID
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PlatformLogo(platform: platform, size: 34)
                Text(title).font(.title2.bold()).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            }
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Palette.ink2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A tappable row inside a card: title, a grey line, and a chevron or a spinner.
struct ChoiceRow: View {
    var title: String
    var detail: String?
    var symbol: String?
    var busy = false
    /// Another project reads this one already: tagged, greyed out and named for VoiceOver.
    var addedAs: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let symbol {
                    Image(systemName: symbol).font(.title3).foregroundStyle(Palette.ink).frame(width: 22)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 13)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if busy {
                    ProgressView()
                } else if addedAs != nil {
                    Text("已添加")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.pill, in: Capsule())
                } else {
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
                }
            }
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(addedAs == nil ? 1 : 0.55)
        .accessibilityValue(addedAs.map { Text("已添加：\($0)") } ?? Text(verbatim: ""))
    }
}

extension ConnectSession {
    /// The name of another saved project that already reads this source, to mark it in a list.
    func addedAs(_ platform: ConnectorID, id: String, in workspace: Workspace) -> String? {
        workspace.project(reading: platform, id: id).flatMap { $0.id == project.id ? nil : $0.name }
    }
}

/// The clipboard is only read by the system Paste button. Secrets are always masked.
struct KeyActions<Help: View>: View {
    var platform: ConnectorID
    var placeholder: LocalizedStringKey
    @Binding var key: String
    var valid: Bool
    var busy: Bool
    var connect: () -> Void
    @ViewBuilder var help: Help
    @State private var showingHelp = false
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 8) {
            SecureField(placeholder, text: $key)
                .focused($editing)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { if valid && !busy { connect() } }
                .frame(minHeight: 44)
                .accessibilityIdentifier(platform.rawValue + "Key")
            if key.isEmpty {
                PasteButton(payloadType: String.self) { values in
                    if let first = values.first { key = first.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .tint(Palette.ink)
            } else {
                Button { key = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.mute).frame(width: 44, height: 44)
                }
                .accessibilityLabel(Text("清除"))
            }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.line))
        if !key.isEmpty {
            Button(busy ? "验证中…" : "连接") { editing = false; connect() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!valid || busy)
        }
        ConnectionLink(title: "如何获取密钥") { editing = false; showingHelp = true }
            .accessibilityIdentifier("sourceKeyHelp")
            .sheet(isPresented: $showingHelp) {
                SourceExplanation(platform: platform, title: String(localized: "如何获取密钥")) { help }
            }
    }
}

// MARK: PostHog

/// PostHog sign-in, used inside the start page's big card and on its own page.
struct PostHogSignIn: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    /// Awaited, so the button keeps saying it is busy while the flow links an obvious project.
    var signedIn: () async -> Void
    var standalone = false
    @State private var region = PostHogOAuth.Region.us
    @State private var restoredRegion = false
    @State private var useKey = false
    @State private var key = ""
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        if standalone {
            Group {
                if let reconnectProject {
                    reconnectEntry(reconnectProject)
                } else {
                    ConnectionEntry(platform: .posthog, subtitle: String(localized: "查看新增、活跃用户和看板"),
                                    access: useKey ? .key : .edit, back: backToLogin,
                                    busy: busy || busyAccount != nil, error: error, reuse: { saved in Task { await reuse(saved) } }) {
                        standaloneActions
                    }
                }
            }
            .onAppear {
                guard !restoredRegion, let id = session.original?.posthog?.connectionId else { return }
                restoredRegion = true
                let host: String?
                switch try? model.credentials.credential(for: id) {
                case .oauth(let token): host = token.host
                case .token(let key): host = key.host
                default: host = nil
                }
                if host == PostHogOAuth.Region.eu.host.absoluteString { region = .eu }
            }
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    PlatformLogo(platform: .posthog, size: 40)
                    Text(verbatim: "PostHog").font(.headline).foregroundStyle(Palette.ink)
                    Spacer(minLength: 2)
                    PermissionsButton(platform: .posthog, access: useKey ? .key : .edit)
                }
                controls
                HStack {
                    regionMenu
                    Spacer()
                    Button(useKey ? "改用账号登录" : "改用 API 密钥", action: switchMethod)
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink2)
                }
                ErrorText(text: error)
                SavedAccountsInline(platform: .posthog, busyId: busyAccount) { saved in Task { await reuse(saved) } }
            }
            .disabled(busy || busyAccount != nil)
        }
    }

    private var reconnectProject: Project? {
        standalone ? session.postHogReconnectProject : nil
    }

    @ViewBuilder private var standaloneActions: some View {
        regionMenu
        controls
        if !useKey { ConnectionLink(title: "使用密钥连接", symbol: "key", action: switchMethod) }
    }

    private func reconnectEntry(_ project: Project) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回")) {
                        if useKey { switchMethod() } else { dismiss() }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("connectionBack")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("重连 PostHog")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    PermissionsButton(platform: .posthog, access: useKey ? .key : .edit)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                HStack(spacing: 14) {
                    ProjectBadge(project: project, size: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: project.name)
                            .font(.title3.weight(.semibold))
                            .accessibilityIdentifier("reconnectProject")
                        if let id = project.posthog?.connectionId, let title = model.workspace.connection(id)?.title, title.contains("@") {
                            Text("上次使用：\(title)").font(.subheadline).foregroundStyle(Palette.ink2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 26)
                Divider()
                VStack(spacing: 8) {
                    standaloneActions
                    ErrorText(text: error)
                }
                .disabled(busy)
                .padding(.top, 12)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheetPage()
        .onAppear { session.expandedSource = nil }
    }

    private var backToLogin: (() -> Void)? {
        if useKey { return { switchMethod() } }
        return nil
    }

    private func switchMethod() {
        key = ""
        error = nil
        useKey.toggle()
    }

    @ViewBuilder private var controls: some View {
        if useKey {
            KeyActions(platform: .posthog, placeholder: "phx_ 开头的个人 API 密钥", key: $key,
                       valid: key.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("phx_"),
                       busy: busy, connect: { Task { await connectWithKey() } }) {
                Text("在 PostHog 的 **设置 → 个人 API 密钥** 新建一把，权限勾选 project:read、query:read、user:read、dashboard:read、insight:read。")
                OutLink(title: region.label, url: region.host.appendingPathComponent("settings/user-api-keys"))
            }
        } else {
            Button { Task { await signIn() } } label: {
                HStack(spacing: 8) {
                    if reconnectProject != nil { PlatformLogo(platform: .posthog, size: 24) }
                    Text(busy ? String(localized: "等待授权…") : String(localized: "用 PostHog 账号登录"))
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("posthogSignIn")
        }
    }

    private var regionMenu: some View {
        Menu {
            ForEach(PostHogOAuth.Region.allCases) { item in
                Button(item.label) { region = item; error = nil }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe")
                if reconnectProject != nil {
                    Text("数据区域")
                    Spacer()
                } else {
                    Text("数据在")
                }
                Text(region.label).bold()
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(.subheadline).foregroundStyle(Palette.ink).frame(minHeight: 44)
        }
        .accessibilityIdentifier("posthogRegion")
    }

    private func signIn() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let pkce = PKCE()
            let callback = try await webAuth.authenticate(
                using: PostHogOAuth.authorizeURL(region: region, pkce: pkce),
                callback: .https(host: PostHogOAuth.callbackHost, path: PostHogOAuth.callbackPath),
                // PostHog's consent page has no account switcher and rejects prompt=login, so a shared session
                // always lands on whoever is signed in to Safari. Once an account is saved (it has its own
                // continue button), signing in means adding another one: start without Safari's cookies.
                preferredBrowserSession: model.workspace.connections.contains { $0.connector == .posthog } ? .ephemeral : .shared,
                additionalHeaderFields: [:]
            )
            let code = try PostHogOAuth.code(from: callback, pkce: pkce)
            let token = try await PostHogOAuth.exchange(code: code, pkce: pkce, region: region)
            try await finish(credential: .oauth(token), bearer: token.accessToken ?? "", method: .oauth)
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            session.track(.posthog, .oauth, .cancelled)
        } catch {
            session.track(.posthog, .oauth, .failed(error))
            self.error = describe(error)
        }
    }

    private func connectWithKey() async {
        busy = true
        error = nil
        defer { busy = false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await finish(credential: .token(APIToken(host: region.host.absoluteString, value: trimmed)), bearer: trimmed, method: .key)
        } catch {
            session.track(.posthog, .key, .failed(error))
            self.error = describe(error)
        }
    }

    private func finish(credential: Credential, bearer: String, method: Analytics.ConnectMethod) async throws {
        let result = try await PostHogClient(host: region.host) { bearer }.account()
        if session.signsInAgain, let original = session.original?.posthog,
           !result.projects.contains(where: { $0.id == original.projectId }) {
            throw SourceError.invalidKey(String(localized: "没找到「\(original.projectName)」"))
        }
        let saved = try model.add(
            connection: Connection(connector: .posthog, title: result.email ?? String(localized: "PostHog 个人密钥"), subtitle: region.label),
            credential: credential
        )
        session.postHogConnection = saved
        session.postHogProjects = result.projects
        session.track(.posthog, method, .succeeded)
        await signedIn()
    }

    private func reuse(_ account: Connection) async {
        busyAccount = account.id
        error = nil
        defer { busyAccount = nil }
        do {
            let client = try await model.tokens.posthogClient(account.id)
            session.postHogProjects = try await client.account().projects
            session.postHogConnection = account
            session.track(.posthog, .saved, .succeeded)
            await signedIn()
        } catch {
            session.track(.posthog, .saved, .failed(error))
            self.error = describe(error)
        }
    }
}

/// Signed-in accounts as quiet "用 … 继续" buttons, for inside a card.
private struct SavedAccountsInline: View {
    @Environment(AppModel.self) private var model
    var platform: ConnectorID
    var busyId: UUID?
    var use: (Connection) -> Void

    var body: some View {
        ForEach(model.workspace.connections.filter { $0.connector == platform }) { account in
            Button {
                use(account)
            } label: {
                HStack(spacing: 8) {
                    Text("用 \(account.title) 继续").lineLimit(1)
                    if busyId == account.id { ProgressView().controlSize(.small) }
                }
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// After signing in: one tap on a PostHog project links it, names the project and picks how to count.
struct PostHogPickPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    var chosen: () -> Void
    @State private var busyId: Int?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ConnectionDetail(platform: .posthog, title: String(localized: "选择 PostHog 项目"),
                         subtitle: session.postHogConnection?.title, change: { dismiss() }) {
            if session.postHogProjects.isEmpty {
                Text("这个账号下还没有项目。先在 PostHog 里建一个，或换一个账号登录。")
                    .foregroundStyle(Palette.ink2)
            } else {
                SourceChoices(items: session.postHogProjects, name: { $0.displayName + " " + detail($0) }) { item in
                    let added = session.addedAs(.posthog, id: String(item.id), in: model.workspace)
                    ChoiceRow(title: item.displayName, detail: detail(item), busy: busyId == item.id, addedAs: added) {
                        Task { await choose(item) }
                    }
                    .disabled(added != nil)
                    .accessibilityIdentifier("posthogProject-\(item.id)")
                }
            }
        }
        .disabled(busyId != nil)
    }

    private func detail(_ item: PostHogProject) -> String {
        [item.displayName == item.name ? item.organizationName : item.name, item.timezone].compactMap { $0 }.joined(separator: " · ")
    }

    private func choose(_ item: PostHogProject) async {
        guard let account = session.postHogConnection else { return }
        busyId = item.id
        defer { busyId = nil }
        await PostHogLinker.link(item, account: account, session: session, model: model)
        chosen()
    }
}

/// Links a PostHog project and picks counting defaults: the events it really sends, and the counting of its own
/// dashboards when they have one.
enum PostHogLinker {
    static func linkOnlyProject(in session: ConnectSession, model: AppModel) async -> Bool {
        guard let project = session.automaticPostHogProject(in: model.workspace),
              let account = session.postHogConnection else { return false }
        await link(project, account: account, session: session, model: model)
        return true
    }

    static func link(_ item: PostHogProject, account: Connection, session: ConnectSession, model: AppModel) async {
        session.project.workspaceZone = model.workspace.reportingZone
        let zone = item.timezone ?? "UTC"
        // Another PostHog project than the one picked before: its dashboard counting is not this one's.
        if let previous = session.project.posthog, previous.projectId != item.id {
            if session.project.metrics.dashboard != nil {
                session.project.metrics = MetricSettings(newUsers: session.project.metrics.newUsers, revenue: session.project.metrics.revenue)
            }
            session.project.dashboardChecked = false
        }
        let previous = session.project.posthog
        session.project.posthog = PostHogLink(connectionId: account.id, projectId: item.id, projectName: item.displayName,
                                               timeZone: zone, baseCurrency: previous?.projectId == item.id ? previous?.baseCurrency : nil)
        if session.project.name.isEmpty { session.project.name = item.displayName }
        // Signing in again to the project it already reads keeps how it counts.
        guard session.original?.posthog?.projectId != item.id else { return }
        // Keep the standard defaults if the checks fail.
        guard let client = try? await model.tokens.posthogClient(account.id) else { return }
        let query = PostHogQueries.eventsSeen([MetricSettings.signupEvent], since: Date().addingTimeInterval(-30 * 86_400))
        async let rows = try? client.query(projectId: item.id, query, name: "snuffle-defaults")
        // Revenue counts from the event that carries money until a billing service is connected.
        async let revenue = try? client.revenueEvents(projectId: item.id, surfaces: nil)
        // Nil when the dashboards could not be read: the first refresh looks again (`AppModel.followDashboards`).
        async let counting: DashboardReading.Counting?? = {
            do { return .some(try await client.dashboardCounting(projectId: item.id)) } catch { return .none }
        }()
        if let rows = await rows { session.project.adoptDefaults(seenEvents: PostHogParsing.eventNames(rows)) }
        if let events = await revenue { session.project.adoptRevenue(events) }
        guard let checked = await counting else { return }
        session.project.dashboardChecked = true
        if let counting = checked {
            session.project.metrics = counting.applied(to: session.project.metrics, timeZone: session.project.zone)
            Analytics.countingChanged(.dashboard, settings: session.project.metrics)
        }
    }
}

// MARK: RevenueCat

struct RevenueCatConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    var linked: () -> Void
    @State private var key = ""
    @State private var account: Connection?
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        if let account, !session.revenueCatProjects.isEmpty {
            ConnectionDetail(platform: .revenueCat, title: String(localized: "这把密钥能读到的项目"),
                             subtitle: account.title, back: reset) {
                projectList
            }
        } else {
            ConnectionEntry(platform: .revenueCat, subtitle: String(localized: "每日收入、在订人数、试用和 MRR"),
                            busy: busy || busyAccount != nil, error: error,
                            reuse: { saved in Task { await reuse(saved) } }) {
                KeyActions(platform: .revenueCat, placeholder: "sk_ 开头的 V2 密钥", key: $key,
                           valid: key.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("sk_"),
                           busy: busy, connect: { Task { await connect() } }) { steps }
            }
        }
    }

    private func reset() {
        account = nil
        session.revenueCatProjects = []
        key = ""
        error = nil
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            NumberedStep(number: 1, text: "在 RevenueCat 后台切到这个产品对应的 **RevenueCat 项目**，打开 **项目设置 → API keys**，新建一把 **V2 密钥**。")
            NumberedStep(number: 2, text: "**Charts metrics** 和 **Project configuration** 选 **Read only**。如需查找付款人，同时为受众和客户信息开启只读权限。")
            NumberedStep(number: 3, text: "复制密钥，回到这里粘贴。")
            OutLink(title: String(localized: "打开 RevenueCat"), url: URL(string: "https://app.revenuecat.com")!)
                .padding(.leading, 38)
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// Shown when the key's project does not match the product by name. A V2 key reads only the project it was made
    /// in, so the usual mistake is reusing another product's key: say so, and offer a different key.
    private var projectList: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardGroup {
                ForEach(Array(session.revenueCatProjects.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider() }
                    // Two projects reading one RevenueCat project would count its revenue twice.
                    let added = session.addedAs(.revenueCat, id: item.id, in: model.workspace)
                    ChoiceRow(title: item.name, detail: nil, addedAs: added) { link(item) }
                        .disabled(added != nil)
                }
            }
            ConnectionLink(title: "换一把密钥", symbol: "key", action: reset)
                .accessibilityIdentifier("revenueCatOtherKey")
        }
    }

    private func connect() async {
        busy = true
        error = nil
        defer { busy = false }
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let found = try await RevenueCatClient(secretKey: secret).projects()
            let saved = try model.add(
                connection: Connection(connector: .revenueCat, title: found.map(\.name).formatted(.list(type: .and)).ifEmpty("RevenueCat"), subtitle: String(localized: "密钥 ••••\(String(secret.suffix(4)))")),
                credential: .token(APIToken(value: secret))
            )
            session.track(.revenueCat, .key, .succeeded)
            use(saved, projects: found)
        } catch {
            session.track(.revenueCat, .key, .failed(error))
            self.error = describe(error)
        }
    }

    private func reuse(_ saved: Connection) async {
        busyAccount = saved.id
        error = nil
        defer { busyAccount = nil }
        do {
            guard case .token(let key) = try model.credentials.credential(for: saved.id) else { return }
            let secret = key.value
            let projects = try await RevenueCatClient(secretKey: secret).projects()
            session.track(.revenueCat, .saved, .succeeded)
            use(saved, projects: projects)
        } catch {
            session.track(.revenueCat, .saved, .failed(error))
            self.error = describe(error)
        }
    }

    private func use(_ saved: Connection, projects: [RevenueCatProject]) {
        account = saved
        session.revenueCatProjects = projects
        if session.signsInAgain, let current = session.original?.revenueCat {
            if let match = projects.first(where: { $0.id == current.projectId }) { link(match) }
            else { reset(); error = String(localized: "没找到「\(current.projectName)」") }
            return
        }
        if let only = session.obvious(session.free(projects, .revenueCat, id: \.id, in: model.workspace), names: { [$0.name] }) { link(only) }
    }

    private func link(_ item: RevenueCatProject) {
        guard let account else { return }
        session.project.revenueCat = RevenueCatLink(connectionId: account.id, projectId: item.id, projectName: item.name)
        session.project.countRevenue(from: .revenueCat)
        if session.project.name.isEmpty { session.project.name = item.name }
        linked()
    }
}

// MARK: App Store Connect

/// App Store Connect has no sign-in for other apps. Without a key the app is found on the public App Store, which
/// gives its rating and newest reviews but no replies; a new link starts there. A key file adds replies and
/// replying: an individual key from the person's own profile is enough on its own (its name carries the key ID, and
/// individual keys need no issuer ID); a team key, with its issuer ID, is still accepted.
/// A key arriving from Files or an agent's QR takes the user directly to import.
struct AppStoreConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    var searchOnly = false
    var upgrade = false
    var linked: () -> Void
    private enum Step { case start, search, key, fields, help, agent, guide, apps }
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.start
    @State private var directImport = false
    @State private var decided = false
    @State private var pasting = false
    @FocusState private var searchFocused: Bool
    @State private var account: Connection?
    @State private var teamKey = false
    @State private var issuerId = ""
    @State private var keyId = ""
    @State private var pem = ""
    @State private var importing = false
    /// How the key in `pem` arrived, for analytics.
    @State private var method: Analytics.ConnectMethod = .key
    @State private var copied = false
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?
    @State private var term = ""
    /// Search results; nil before a search.
    @State private var found: [PublicApp]?
    @State private var searching = false

    var body: some View {
        page
        .disabled(busy || busyAccount != nil)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.appStoreConnectKey, .plainText, .data]) { result in
            guard case .success(let url) = result else { return }
            guard let file = KeyFile(url: url) else {
                error = String(localized: "读不出这个文件，请确认是 App Store Connect 下载的密钥文件（.p8）")
                return
            }
            use(file)
        }
        .onAppear {
            if !decided {
                decided = true
                if searchOnly {
                    step = .search
                } else if session.project.appStore != nil {
                    directImport = session.signsInAgain || !model.connections.contains { $0.connector == .appStore && !model.needsSignIn($0) }
                    if directImport { step = .key }
                }
                term = session.knownNames.first ?? ""
            }
            takeOpenedFile()
        }
        .onChange(of: model.openedKeyFile) { takeOpenedFile() }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .start:
            ConnectionEntry(platform: .appStore, subtitle: session.project.appStore?.appName ?? String(localized: "免登录查看公开评分和评论"),
                            access: session.project.appStore == nil ? .catalog : .reply, busy: busyAccount != nil,
                            error: error,
                            reuse: { account in Task { await reuse(account) } }) {
                if session.project.appStore == nil {
                    Button { step = .search; error = nil } label: { Label("搜索 App", systemImage: "magnifyingglass") }
                        .buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("ascFindApp")
                    ConnectionLink(title: "我还想回复评论", symbol: "bubble.left", action: startImport)
                        .accessibilityIdentifier("ascUseKey")
                } else {
                    Button("选择密钥文件", action: startImport).buttonStyle(PrimaryButtonStyle())
                }
            }
        case .search:
            ConnectionDetail(platform: .appStore, title: String(localized: "搜索 App"), access: .catalog, back: back) {
                searchForm
            }
        case .key:
            ConnectionDetail(platform: .appStore, title: String(localized: "开启评论回复"),
                             subtitle: session.project.appStore?.appName ?? String(localized: "账户持有人、管理员和客服可回复评论。"),
                             access: .reply, expanded: false, back: back) { keyForm }
        case .fields:
            ConnectionDetail(platform: .appStore, title: teamKey ? String(localized: "团队密钥") : String(localized: "个人密钥"),
                             access: .reply, back: back) {
                if !pasting { CardGroup { fileButton } }
                fields
                Button(busy ? "验证中…" : "导入并读取 App 列表") { Task { await connect() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || pem.isEmpty || keyId.isEmpty || (teamKey && issuerId.isEmpty))
                ErrorText(text: error)
            }
        case .help:
            ConnectionDetail(platform: .appStore, title: String(localized: "如何获取密钥"), expanded: false, back: back) {
                CardGroup {
                    ChoiceRow(title: String(localized: "让电脑上的 AI 帮你"), detail: "Codex · Claude Code", symbol: "sparkles") { step = .agent }
                        .accessibilityIdentifier("ascAgent")
                    RowDivider()
                    ChoiceRow(title: String(localized: "自己生成密钥"), detail: "App Store Connect", symbol: "key") { step = .guide }
                        .accessibilityIdentifier("ascManualSteps")
                }
            }
        case .agent:
            ConnectionDetail(platform: .appStore, title: String(localized: "让电脑上的 AI 帮你"), expanded: false, back: back) {
                agentCard
            }
        case .guide:
            ConnectionDetail(platform: .appStore, title: String(localized: "自己生成密钥"), back: back) { steps }
        case .apps:
            ConnectionDetail(platform: .appStore, title: String(localized: "选一个 App"), subtitle: account?.title,
                             back: back, change: back) { appList }
        }
    }

    private func startImport() { step = .key; error = nil }

    private func back() {
        error = nil
        switch step {
        case .agent, .guide: step = .help
        case .fields, .help: step = .key
        case .key where directImport: dismiss()
        case .search where searchOnly: dismiss()
        case .apps: step = directImport ? .key : .start
        default: step = .start
        }
    }

    // MARK: Without a key

    private var searchForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.rowIcon).foregroundStyle(Palette.ink2)
                TextField("App 名称或 App Store 链接", text: $term)
                    .font(.system(size: 16))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("ascSearch")
                    .focused($searchFocused)
                    .onAppear { if term.isEmpty { searchFocused = true } }
                if searching { ProgressView() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if let found {
                if found.isEmpty {
                    Text("没找到。试试 App Store 上的完整名称，或者粘贴 App 的 App Store 链接。")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 4)
                } else {
                    CardGroup {
                        ForEach(Array(found.enumerated()), id: \.element.id) { index, app in
                            if index > 0 { RowDivider() }
                            let added = session.addedAs(.appStore, id: app.id, in: model.workspace)
                            PublicAppRow(app: app, addedAs: added) { link(app) }
                                .disabled(added != nil)
                        }
                    }
                }
            }
            ErrorText(text: error)
        }
        .task(id: term) { await search() }
    }

    /// Searches as the person types: the phone's storefront and the US one (see `PublicAppStoreClient.find`).
    private func search() async {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            found = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let home = PublicAppStoreClient.home(region: Locale.current.region?.identifier)
            let apps = try await PublicAppStoreClient().find(query, home: home)
            guard !Task.isCancelled else { return }
            found = apps
            error = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            session.track(.appStore, .search, .failed(error))
            self.error = describe(error)
        }
    }

    /// The storefronts it is read in are chosen on the next page, which shows them.
    private func link(_ app: PublicApp) {
        session.project.appStore = AppStoreLink(connectionId: nil, appId: app.id, appName: app.name, bundleId: app.bundleId)
        session.name(fromStore: app.name)
        session.listingIcon = app.icon
        session.track(.appStore, .search, .succeeded)
        linked()
    }

    // MARK: With a key

    private var keyForm: some View {
        VStack(spacing: 14) {
            Picker("密钥权限", selection: $teamKey) {
                Text("个人密钥").tag(false)
                Text("团队密钥").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("ascKeyType")
            .onChange(of: teamKey) { error = nil }
            CardGroup {
                fileButton
                RowDivider()
                ChoiceRow(title: String(localized: "粘贴文件内容"), detail: nil, symbol: "doc.on.clipboard") {
                    if !pasting { keyId = ""; pem = "" }
                    pasting = true
                    method = .key
                    error = nil
                    step = .fields
                }
                .accessibilityIdentifier("ascPasteFile")
            }
            ErrorText(text: error)
            ConnectionLink(title: "如何获取密钥") { step = .help }
                .accessibilityIdentifier("sourceKeyHelp")
        }
    }

    /// Instructions for handing over an individual key from the user's computer.
    private var agentCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            NumberedStep(number: 1, text: "把指令发给电脑上的 **Claude Code** 或 **Codex**")
            NumberedStep(number: 2, text: "跟着它做，最后用 iPhone **相机** 扫屏幕上的二维码")
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = AgentKeyPrompt.text
                    Analytics.agentPromptShared(.appStore, via: .copy)
                    withAnimation(.snappy) { copied = true }
                } label: {
                    Label(copied ? "已复制" : "复制指令", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("ascCopyPrompt")
                ShareLink(item: AgentKeyPrompt.text) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.navIcon)
                        .foregroundStyle(Palette.ink)
                        .frame(width: 56, height: 56)
                        .background(Palette.pill, in: Circle())
                }
                .simultaneousGesture(TapGesture().onEnded { Analytics.agentPromptShared(.appStore, via: .share) })
                .accessibilityLabel("发到电脑")
                .accessibilityIdentifier("ascSharePrompt")
            }
            .padding(.top, 4)
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onDisappear { copied = false }
    }

    /// Manual key creation instructions for the selected key type.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            if teamKey {
                NumberedStep(number: 1, text: "团队密钥在 **用户和访问 → 集成 → 团队密钥** 生成，需要管理员权限；Issuer ID 在同一页最上方。")
                NumberedStep(number: 2, text: "填上 **密钥 ID** 和 **Issuer ID**。")
            } else {
                NumberedStep(number: 1, text: "在 App Store Connect 点右上角你的名字，进入 **个人资料**，在 **个人 API 密钥** 点 **生成 API 密钥**，然后下载。")
                NumberedStep(number: 2, text: "把下载的文件发到这台 iPhone（隔空投送最快），选 **用 Snuffle 打开**；或者在下面选择文件。")
            }
            OutLink(title: String(localized: "打开 App Store Connect"), url: URL(string: "https://appstoreconnect.apple.com")!)
                .padding(.leading, 38)
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var fileButton: some View {
        ChoiceRow(title: String(localized: "选择密钥文件"),
                  detail: step == .fields && !keyId.isEmpty ? String(localized: "密钥 \(keyId) · 点这里重新选择") : "AuthKey_….p8",
                  symbol: "folder", busy: busy) { importing = true }
            .accessibilityIdentifier("ascChooseFile")
    }

    private var fields: some View {
        CardGroup {
            LabeledField(label: "密钥 ID", placeholder: "2X9R4HXF34", text: $keyId, capitalization: .characters, identifier: "ascKeyId")
            if teamKey {
                RowDivider()
                LabeledField(label: "Issuer ID", placeholder: "57246542-96fe-…", text: $issuerId, capitalization: .never, identifier: "ascIssuerId")
            }
            if pasting {
                RowDivider()
                HStack {
                    SecureField(String(".p8"), text: $pem)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("ascPem")
                    PasteButton(payloadType: String.self) { values in
                        if let first = values.first { pem = first }
                    }
                    .labelStyle(.titleOnly).tint(Palette.ink)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var appList: some View {
        SourceChoices(items: session.appStoreApps, name: { $0.name + " " + $0.bundleId }) { app in
            let added = session.addedAs(.appStore, id: app.id, in: model.workspace)
            ChoiceRow(title: app.name, detail: app.bundleId, addedAs: added) { link(app) }
                .disabled(added != nil)
        }
    }

    /// A key file opened from Files or AirDrop while this page is up, or that opened this page.
    private func takeOpenedFile() {
        guard !searchOnly, upgrade == session.upgradingStore, let file = model.openedKeyFile else { return }
        model.openedKeyFile = nil
        use(file)
    }

    /// An individual key with its ID in the file name connects straight away.
    private func use(_ file: KeyFile) {
        method = file.fromLink ? .agent : .key
        if file.fromLink { teamKey = false; issuerId = "" }
        pasting = false
        step = .fields
        pem = file.pem
        keyId = file.keyId ?? ""
        error = nil
        if !teamKey, !keyId.isEmpty { Task { await connect() } }
    }

    private func connect() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let token = try AppStoreConnectToken(issuerId: teamKey ? issuerId.trimmingCharacters(in: .whitespaces) : "", keyId: keyId.trimmingCharacters(in: .whitespaces), privateKeyPEM: pem)
            let found = try await AppStoreConnectClient(token: token).apps()
            let saved = try model.add(
                connection: Connection(connector: .appStore, title: found.first.map { String(localized: "\($0.name) 等 \(found.count) 个 App") } ?? "App Store Connect", subtitle: token.isIndividual ? String(localized: "个人密钥 \(token.keyId)") : String(localized: "团队密钥 \(token.keyId)")),
                credential: .signingKey(SigningKey(issuerId: token.issuerId, keyId: token.keyId, privateKeyPEM: pem))
            )
            session.track(.appStore, method, .succeeded)
            use(saved, apps: found)
        } catch {
            session.track(.appStore, method, .failed(error))
            self.error = describe(error)
        }
    }

    private func reuse(_ saved: Connection) async {
        busyAccount = saved.id
        error = nil
        defer { busyAccount = nil }
        do {
            guard case .signingKey(let key) = try model.credentials.credential(for: saved.id) else { return }
            let apps = try await AppStoreConnectClient(token: AppStoreConnectToken(issuerId: key.issuerId, keyId: key.keyId, privateKeyPEM: key.privateKeyPEM)).apps()
            session.track(.appStore, .saved, .succeeded)
            use(saved, apps: apps)
        } catch {
            session.track(.appStore, .saved, .failed(error))
            self.error = describe(error)
        }
    }

    /// The app the project already reads without a key, or the one that is obviously it, is picked straight away.
    private func use(_ saved: Connection, apps: [AppStoreApp]) {
        if let existing = session.project.appStore, (!existing.hasKey || session.signsInAgain), !apps.contains(where: { $0.id == existing.appId }) {
            error = String(localized: "没找到「\(existing.appName)」")
            return
        }
        account = saved
        session.appStoreApps = apps
        let current = apps.first { $0.id == session.project.appStore?.appId }
        if let app = current ?? session.obvious(session.free(apps, .appStore, id: \.id, in: model.workspace), names: { [$0.name, $0.bundleId] }) {
            link(app)
        } else {
            step = .apps
        }
    }

    /// The same app keeps the storefronts it was read in.
    private func link(_ app: AppStoreApp) {
        guard let account else { return }
        let countries = session.project.appStore?.appId == app.id ? session.project.appStore?.countries ?? [] : []
        session.project.appStore = AppStoreLink(connectionId: account.id, appId: app.id, appName: app.name, bundleId: app.bundleId, countries: countries)
        session.name(fromStore: app.name)
        session.listingIcon = nil
        linked()
    }
}

/// An app found on the public App Store: icon, name, developer and rating.
private struct PublicAppRow: View {
    var app: PublicApp
    var addedAs: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                AsyncImage(url: app.icon) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Palette.pill
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: app.name).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if addedAs != nil {
                    Text("已添加")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.pill, in: Capsule())
                } else {
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
                }
            }
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(addedAs == nil ? 1 : 0.55)
        .accessibilityIdentifier("publicApp-\(app.id)")
    }

    private var detail: String {
        [app.developer, app.rating.map { "★ " + Format.rating($0) }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A label and a field on one row of a card.
private struct LabeledField: View {
    var label: LocalizedStringKey
    var placeholder: String
    @Binding var text: String
    var capitalization: TextInputAutocapitalization
    var identifier: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label).font(.system(size: 15)).foregroundStyle(Palette.ink2)
            TextField(text: $text) { Text(verbatim: placeholder) }
                .accessibilityIdentifier(identifier)
                .font(.system(size: 15).monospaced())
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
        }
        .frame(minHeight: 52)
    }
}

// MARK: Google Play

struct GooglePlayConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    var linked: () -> Void
    @State private var account: Connection?
    @State private var appsUnavailable = false
    @State private var loadingApps = false
    @State private var manualEntry = false
    @State private var packageName = ""
    @State private var busy = false
    @State private var busyApp: String?
    @State private var error: String?

    private var clientId: String? {
        (Bundle.main.object(forInfoDictionaryKey: "SnuffleGoogleClientID") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        if let account {
            ConnectionDetail(platform: .googlePlay, title: String(localized: "选一个 App"), subtitle: account.title,
                             back: goBack, change: reset) {
                if loadingApps {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                } else if manualEntry {
                    manual
                } else {
                    if appsUnavailable {
                        signInButton
                    } else if session.googleApps.isEmpty {
                        Text("这个账号在 Google Play 管理中心里还没有 App。").foregroundStyle(Palette.ink2)
                    } else {
                        SourceChoices(items: session.googleApps, name: { $0.displayName + " " + $0.packageName }) { app in
                            let added = session.addedAs(.googlePlay, id: app.packageName, in: model.workspace)
                            ChoiceRow(title: app.displayName, detail: app.packageName, busy: busyApp == app.packageName, addedAs: added) {
                                Task { await link(app.packageName) }
                            }
                            .disabled(added != nil)
                        }
                    }
                    ConnectionLink(title: "列表里没有？手动填包名") { manualEntry = true; error = nil }
                }
                ErrorText(text: error)
            }
            .disabled(busy || loadingApps || busyApp != nil)
        } else {
            ConnectionEntry(platform: .googlePlay, subtitle: String(localized: "查看和回复应用评论"),
                            access: .reply, busy: busy, error: error, reuse: { saved in
                account = saved
                Task { await loadApps() }
            }) { signInButton }
        }
    }

    private func goBack() {
        if manualEntry { manualEntry = false; error = nil }
        else { reset() }
    }

    private func reset() {
        account = nil
        manualEntry = false
        appsUnavailable = false
        error = nil
    }

    @ViewBuilder private var signInButton: some View {
        if clientId == nil {
            Text("Google Play 登录还没开放，敬请期待。").foregroundStyle(Palette.ink2)
        } else {
            Button(busy ? "等待授权…" : appsUnavailable ? "重新登录以列出 App" : "用 Google 账号登录") { Task { await signIn() } }
                .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("包名，例如 com.example.app", text: $packageName)
                .font(.system(size: 16).monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Button(busyApp != nil ? "验证中…" : "读取评论确认") { Task { await link(packageName) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busyApp != nil || !packageName.contains("."))
        }
    }

    private func loadApps() async {
        guard let account else { return }
        loadingApps = true
        appsUnavailable = false
        defer { loadingApps = false }
        do {
            session.googleApps = try await model.tokens.withGoogle(account.id, http: HTTPClient()) { try await $0.apps() }
            if session.signsInAgain, let current = session.original?.googlePlay {
                await link(current.packageName)
                return
            }
            if let only = session.obvious(session.free(session.googleApps, .googlePlay, id: \.packageName, in: model.workspace), names: { [$0.displayName, $0.packageName] }) {
                await link(only.packageName)
            }
        } catch {
            // Usually a sign-in from before the app list was requested: offer to sign in again, or type the name.
            session.googleApps = []
            appsUnavailable = true
        }
    }

    private func signIn() async {
        guard let clientId else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let pkce = PKCE()
            let callback = try await webAuth.authenticate(
                using: GoogleOAuth.authorizeURL(clientId: clientId, pkce: pkce),
                callbackURLScheme: GoogleOAuth.callbackScheme(clientId: clientId),
                preferredBrowserSession: .shared
            )
            let code = try GoogleOAuth.code(from: callback, pkce: pkce)
            let (token, email) = try await GoogleOAuth.exchange(code: code, pkce: pkce, clientId: clientId)
            account = try model.add(connection: Connection(connector: .googlePlay, title: email ?? String(localized: "Google 账号"), subtitle: "Google Play"), credential: .oauth(token))
            session.track(.googlePlay, .oauth, .succeeded)
            await loadApps()
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            session.track(.googlePlay, .oauth, .cancelled)
        } catch {
            session.track(.googlePlay, .oauth, .failed(error))
            self.error = describe(error)
        }
    }

    /// Reading the reviews once confirms the account can see this app before it is linked.
    private func link(_ rawName: String) async {
        guard let account else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if session.signsInAgain, let current = session.original?.googlePlay, current.packageName != name {
            error = String(localized: "没找到「\(current.packageName)」")
            return
        }
        if let existing = session.addedAs(.googlePlay, id: name, in: model.workspace) {
            error = String(localized: "已添加：\(existing)")
            return
        }
        busyApp = name
        error = nil
        defer { busyApp = nil }
        do {
            let projectId = session.project.id
            _ = try await model.tokens.withGoogle(account.id, http: HTTPClient()) { try await $0.reviews(packageName: name, projectId: projectId) }
            session.project.googlePlay = GooglePlayLink(connectionId: account.id, packageName: name)
            session.name(fromStore: session.googleApps.first { $0.packageName == name }?.displayName ?? name)
            linked()
        } catch {
            self.error = describe(error)
        }
    }
}
