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
    var subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            PlatformLogo(platform: platform, size: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Typeface.title(26)).foregroundStyle(Palette.ink)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Palette.ink2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// A tappable row inside a card: title, a grey line, and a chevron or a spinner.
struct ChoiceRow: View {
    var title: String
    var detail: String?
    var busy = false
    /// Another project reads this one already: tagged, greyed out and named for VoiceOver.
    var addedAs: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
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

/// Accounts already signed in on a platform, so a second project does not ask to log in again. The only one that
/// still works is used straight away, once per flow; coming back here is how to pick another.
struct SavedAccounts: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectSession.self) private var session
    var platform: ConnectorID
    var busyId: UUID?
    /// Off where an account reaches only one product (a RevenueCat key), which may not be this one.
    var automatic = true
    var use: (Connection) -> Void

    var body: some View {
        let accounts = model.workspace.connections.filter { $0.connector == platform }
        if !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(String(localized: "用已登录的账号"))
                CardGroup {
                    ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 { RowDivider() }
                        ChoiceRow(title: account.title, detail: account.subtitle, busy: busyId == account.id) { use(account) }
                    }
                }
            }
            .task {
                if automatic, let only = session.onlySavedAccount(platform, in: model) { use(only) }
            }
        }
    }
}

/// The account a page reads with, and the way back to the others or to signing in with another.
struct AccountRow: View {
    var title: String
    var change: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill").font(.system(size: 22)).foregroundStyle(Palette.ink)
            Text(verbatim: title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
            Spacer(minLength: 8)
            Button("换个账号", action: change)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 44)
                .buttonStyle(.plain)
                .accessibilityIdentifier("changeAccount")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// A text field in a white card with an ink outline: the one thing to fill on the page.
struct KeyField: View {
    var placeholder: LocalizedStringKey
    @Binding var text: String
    var secure = false
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if secure { SecureField(placeholder, text: $text) }
                else { TextField(placeholder, text: $text) }
            }
                .font(.system(size: 16).monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 44)
            PasteButton(payloadType: String.self) { strings in
                if let first = strings.first { text = first.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .labelStyle(.titleOnly)
            .buttonBorderShape(.capsule)
            .tint(accent)
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2))
    }
}

/// The small print under a form. Markdown, so `**bold**` names what to look for.
struct FinePrint: View {
    var text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Palette.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

// MARK: PostHog

/// PostHog sign-in, used inside the start page's big card and on its own page.
struct PostHogSignIn: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    /// Awaited, so the button keeps saying it is busy while the flow links an obvious project.
    var signedIn: () async -> Void
    /// On its own page the only saved account is used straight away; in the start page's card it waits for a tap.
    var automatic = false
    @State private var region = PostHogOAuth.Region.us
    @State private var useKey = false
    @State private var key = ""
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if useKey {
                SecureField("phx_ 开头的个人 API 密钥", text: $key)
                    .font(.system(size: 16).monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Button(busy ? "验证中…" : "用这把密钥连接") { Task { await connectWithKey() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!key.hasPrefix("phx_") || busy)
                Text("在 PostHog 的 **设置 → 个人 API 密钥** 新建一把，权限勾选 project:read、query:read、user:read、dashboard:read、insight:read。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            } else {
                Button(busy ? "等待授权…" : "用 PostHog 账号登录") { Task { await signIn() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                    .accessibilityIdentifier("posthogSignIn")
            }
            HStack {
                Menu {
                    ForEach(PostHogOAuth.Region.allCases) { item in
                        Button(item.label) { region = item }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("数据在").foregroundStyle(Palette.ink2)
                        Text(region.label).fontWeight(.bold).foregroundStyle(Palette.ink)
                        Image(systemName: "chevron.down").font(.metaIcon).foregroundStyle(Palette.ink)
                    }
                    .font(.system(size: 13))
                    .frame(minHeight: 36)
                }
                Spacer()
                Button(useKey ? "改用账号登录" : "改用 API 密钥") { useKey.toggle() }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(minHeight: 36)
            }
            ErrorText(text: error)
            SavedAccountsInline(platform: .posthog, busyId: busyAccount) { account in Task { await reuse(account) } }
        }
        .task {
            if automatic, let only = session.onlySavedAccount(.posthog, in: model) { await reuse(only) }
        }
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
            let (host, token) = try await TokenBroker(store: model.credentials).posthogToken(account.id)
            session.postHogProjects = try await PostHogClient(host: host) { token }.account().projects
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

/// PostHog on its own page, for adding it after another source.
struct PostHogConnectPage: View {
    var signedIn: () async -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .posthog, title: String(localized: "连接 PostHog"), subtitle: PostHogConnector().purpose)
                PostHogSignIn(signedIn: signedIn, automatic: true)
                    .padding(18)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .padding(16)
        }
        .sheetPage()
    }
}

/// After signing in: one tap on a PostHog project links it, names the project and picks how to count.
struct PostHogPickPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    var chosen: () -> Void
    @State private var busyId: Int?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    BackButton()
                    Spacer()
                    SuccessBadge(text: String(localized: "PostHog 已登录"))
                }
                PageTitle(title: String(localized: "选择 PostHog 项目"), subtitle: session.postHogConnection?.title)
                if session.postHogProjects.isEmpty {
                    Text("这个账号下还没有项目。先在 PostHog 里建一个，或换一个账号登录。")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 4)
                } else {
                    CardGroup {
                        ForEach(Array(session.postHogProjects.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { RowDivider() }
                            let added = session.addedAs(.posthog, id: String(item.id), in: model.workspace)
                            ChoiceRow(title: item.displayName, detail: detail(item), busy: busyId == item.id, addedAs: added) {
                                Task { await choose(item) }
                            }
                            .disabled(busyId != nil || added != nil)
                            .accessibilityIdentifier("posthogProject-\(item.id)")
                        }
                    }
                }
                ErrorText(text: error)
            }
            .padding(16)
        }
        .sheetPage()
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
    static func link(_ item: PostHogProject, account: Connection, session: ConnectSession, model: AppModel) async {
        let zone = item.timezone ?? TimeZone.current.identifier
        // Another PostHog project than the one picked before: its dashboard counting is not this one's.
        if let previous = session.project.posthog, previous.projectId != item.id {
            if session.project.metrics.dashboard != nil {
                session.project.metrics = MetricSettings(newUsers: session.project.metrics.newUsers, revenue: session.project.metrics.revenue)
            }
            session.project.dashboardChecked = false
        }
        session.project.posthog = PostHogLink(connectionId: account.id, projectId: item.id, projectName: item.displayName, timeZone: zone)
        if session.project.name.isEmpty { session.project.name = item.displayName }
        // Signing in again to the project it already reads keeps how it counts.
        guard session.original?.posthog?.projectId != item.id else { return }
        // Keep the standard defaults if the checks fail.
        guard let (host, token) = try? await TokenBroker(store: model.credentials).posthogToken(account.id) else { return }
        let client = PostHogClient(host: host, token: { token })
        let query = PostHogQueries.eventsSeen([MetricSettings.signupEvent], since: Date().addingTimeInterval(-30 * 86_400))
        async let rows = try? client.query(projectId: item.id, query, name: "snuffle-defaults")
        // Nil when the dashboards could not be read: the first refresh looks again (`AppModel.followDashboards`).
        async let counting: DashboardReading.Counting?? = {
            do { return .some(try await client.dashboardCounting(projectId: item.id)) } catch { return .none }
        }()
        if let rows = await rows { session.project.adoptDefaults(seenEvents: PostHogParsing.eventNames(rows)) }
        guard let checked = await counting else { return }
        session.project.dashboardChecked = true
        if let counting = checked {
            session.project.metrics = counting.applied(to: session.project.metrics, timeZone: TimeZone(identifier: zone) ?? .current)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .revenueCat, title: String(localized: "连接 RevenueCat"), subtitle: String(localized: "每日收入、在订人数、试用和 MRR"))
                if account != nil, !session.revenueCatProjects.isEmpty {
                    projectList
                } else {
                    SavedAccounts(platform: .revenueCat, busyId: busyAccount, automatic: false) { saved in Task { await reuse(saved) } }
                    steps
                    KeyField(placeholder: "sk_ 开头的 V2 密钥", text: $key)
                        .accessibilityIdentifier("revenueCatKey")
                    Button(busy ? "验证中…" : "连接") { Task { await connect() } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!key.hasPrefix("sk_") || busy)
                    ErrorText(text: error)
                    FinePrint(text: "这把密钥只能读，不能改任何东西。它只存在这台 iPhone 上，手机直接向 RevenueCat 请求。")
                }
            }
            .padding(16)
        }
        .sheetPage()
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            NumberedStep(number: 1, text: "在 RevenueCat 后台切到这个产品对应的 **RevenueCat 项目**，打开 **项目设置 → API keys**，新建一把 **V2 密钥**。")
            NumberedStep(number: 2, text: "**Charts metrics** 和 **Project configuration** 选 **Read only**；展开 **Customer information**，把 **Customers Configuration** 选 **Read only**。其他保持 **No access**。")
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
            SectionLabel(String(localized: "这把密钥能读到的项目"))
            CardGroup {
                ForEach(Array(session.revenueCatProjects.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider() }
                    // Two projects reading one RevenueCat project would count its revenue twice.
                    let added = session.addedAs(.revenueCat, id: item.id, in: model.workspace)
                    ChoiceRow(title: item.name, detail: nil, addedAs: added) { link(item) }
                        .disabled(added != nil)
                }
            }
            FinePrint(text: "RevenueCat 的每把密钥只能读它所在的项目。如果这不是你要的产品，到那个产品的 RevenueCat 项目里新建一把密钥。")
            Button("换一把密钥") {
                account = nil
                session.revenueCatProjects = []
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 36)
            .padding(.horizontal, 4)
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
        if let only = session.obvious(session.free(projects, .revenueCat, id: \.id, in: model.workspace), names: { [$0.name] }) { link(only) }
    }

    private func link(_ item: RevenueCatProject) {
        guard let account else { return }
        session.project.revenueCat = RevenueCatLink(connectionId: account.id, projectId: item.id, projectName: item.name)
        if session.project.metrics.revenue == .none { session.project.metrics.revenue = .revenueCat }
        if session.project.name.isEmpty { session.project.name = item.name }
        linked()
    }
}

// MARK: App Store Connect

/// App Store Connect has no sign-in for other apps. Without a key the app is found on the public App Store, which
/// gives its rating and newest reviews but no replies; a new link starts there. A key file adds replies and
/// replying: an individual key from the person's own profile is enough on its own (its name carries the key ID, and
/// individual keys need no issuer ID); a team key, with its issuer ID, is still accepted.
///
/// Making a key is too much for most people, so the page leads with a prompt for an AI agent on their computer
/// (`AgentKeyPrompt`), which walks them through it and shows the key as a QR code the Camera opens here. Choosing
/// the file by hand stays below it.
struct AppStoreConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    var linked: () -> Void
    /// Importing a key rather than searching: for a project already reading the App Store, a key file handed over,
    /// or a key already on this phone. Decided once, so coming back from the next page keeps the search.
    @State private var useKey = false
    @State private var decided = false
    @State private var account: Connection?
    @State private var teamKey = false
    @State private var issuerId = ""
    @State private var keyId = ""
    @State private var pem = ""
    @State private var importing = false
    /// How the key in `pem` arrived, for analytics.
    @State private var method: Analytics.ConnectMethod = .key
    @State private var copied = false
    @State private var manualSteps = false
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?
    @State private var term = ""
    /// Search results; nil before a search.
    @State private var found: [PublicApp]?
    @State private var searching = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .appStore, title: String(localized: "连接 App Store"), subtitle: useKey ? String(localized: "全部评论和回复状态，在这里直接回复") : String(localized: "找到你的 App 就能看评分和评论"))
                if account != nil, !session.appStoreApps.isEmpty {
                    appList
                } else if useKey {
                    keyForm
                } else {
                    searchForm
                }
            }
            .padding(16)
        }
        .sheetPage()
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
                useKey = session.project.appStore != nil || model.openedKeyFile != nil || model.workspace.connections.contains { $0.connector == .appStore }
                if !useKey, let name = session.knownNames.first { term = name }
            }
            takeOpenedFile()
        }
        .onChange(of: model.openedKeyFile) { takeOpenedFile() }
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
            Button("要回复评论？改用密钥连接") {
                useKey = true
                error = nil
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 36)
            .padding(.horizontal, 4)
            .accessibilityIdentifier("ascUseKey")
            FinePrint(text: "不用登录，只读 App Store 上公开的评分和评论，看不到哪些回复过，也不能回复；需要时随时改用密钥。手机直接向 Apple 请求，不会经过我们的服务器。")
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
        session.adoptIcon(app.icon, appId: app.id)
        session.track(.appStore, .search, .succeeded)
        linked()
    }

    // MARK: With a key

    private var keyForm: some View {
        VStack(alignment: .leading, spacing: 18) {
            SavedAccounts(platform: .appStore, busyId: busyAccount) { saved in Task { await reuse(saved) } }
            if teamKey {
                steps
            } else if pem.isEmpty {
                agentCard
            }
            fileButton
            if !teamKey, pem.isEmpty {
                manualLink
                if manualSteps { steps }
            }
            if teamKey || (!pem.isEmpty && keyId.isEmpty) {
                fields
                Button(busy ? "验证中…" : "导入并读取 App 列表") { Task { await connect() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || pem.isEmpty || keyId.isEmpty || (teamKey && issuerId.isEmpty))
            }
            ErrorText(text: error)
            Button(teamKey ? "改用个人密钥" : "已有团队密钥？用团队密钥") {
                teamKey.toggle()
                error = nil
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 36)
            .padding(.horizontal, 4)
            .accessibilityIdentifier("ascTeamKey")
            if session.project.appStore?.hasKey != true {
                Button("不用密钥，只看评分和评论") {
                    useKey = false
                    error = nil
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 36)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("ascNoKey")
            }
            FinePrint(text: teamKey
                      ? "团队密钥在 **用户和访问 → 集成 → 团队密钥** 生成，需要管理员权限；Issuer ID 在同一页最上方。"
                      : "个人密钥的权限和你的账号一样：能读评论，回复需要账号有管理员或客户支持权限。密钥只存在这台 iPhone 上，手机直接向 Apple 请求，不会经过我们的服务器。")
        }
    }

    /// The way most people get a key: an agent on their computer does it with them.
    private var agentCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.navIcon)
                Text("让电脑上的 AI 帮你").font(.system(size: 18, weight: .heavy))
            }
            .foregroundStyle(Palette.ink)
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
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            withAnimation(.snappy) { copied = false }
        }
    }

    /// The old way, folded under the file button.
    private var manualLink: some View {
        Button {
            withAnimation(.snappy) { manualSteps.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text("自己生成密钥")
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(manualSteps ? 180 : 0))
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Palette.ink2)
        .frame(minHeight: 36)
        .padding(.horizontal, 4)
        .accessibilityIdentifier("ascManualSteps")
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            if teamKey {
                NumberedStep(number: 1, text: "选择团队密钥的 **.p8 文件**。")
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
        Button {
            method = .key
            importing = true
        } label: {
            HStack(spacing: 12) {
                Group {
                    if busy {
                        ProgressView().tint(Palette.onAccent)
                    } else {
                        Image(systemName: pem.isEmpty ? "doc.badge.plus" : "checkmark").font(.navIcon)
                    }
                }
                .foregroundStyle(Palette.onAccent)
                .frame(width: 44, height: 44)
                .background(pem.isEmpty || busy ? Color(hex: 0xFFDD33) : Palette.up, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(busy ? "正在读取 App 列表…" : pem.isEmpty ? "选择密钥文件" : "已读取密钥文件")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Palette.ink)
                    Text(pem.isEmpty ? "AuthKey_ 开头的 .p8 文件" : keyId.isEmpty ? "点这里重新选择" : "密钥 \(keyId) · 点这里重新选择")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityIdentifier("ascChooseFile")
    }

    private var fields: some View {
        CardGroup {
            LabeledField(label: "密钥 ID", placeholder: "2X9R4HXF34", text: $keyId, capitalization: .characters, identifier: "ascKeyId")
            if teamKey {
                RowDivider()
                LabeledField(label: "Issuer ID", placeholder: "57246542-96fe-…", text: $issuerId, capitalization: .never, identifier: "ascIssuerId")
            }
            if pem.isEmpty {
                RowDivider()
                TextField("或者直接粘贴 .p8 文件内容", text: $pem, axis: .vertical)
                    .lineLimit(2...5)
                    .font(.system(size: 13))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("ascPem")
            }
        }
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "选一个 App"))
            CardGroup {
                ForEach(Array(session.appStoreApps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { RowDivider() }
                    let added = session.addedAs(.appStore, id: app.id, in: model.workspace)
                    ChoiceRow(title: app.name, detail: app.bundleId, addedAs: added) { link(app) }
                        .disabled(added != nil)
                }
            }
        }
    }

    /// A key file opened from Files or AirDrop while this page is up, or that opened this page.
    private func takeOpenedFile() {
        guard let file = model.openedKeyFile else { return }
        model.openedKeyFile = nil
        useKey = true
        use(file)
    }

    /// An individual key with its ID in the file name connects straight away.
    private func use(_ file: KeyFile) {
        method = file.fromLink ? .agent : .key
        pem = file.pem
        if let id = file.keyId { keyId = id }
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
        account = saved
        session.appStoreApps = apps
        let current = apps.first { $0.id == session.project.appStore?.appId }
        if let app = current ?? session.obvious(session.free(apps, .appStore, id: \.id, in: model.workspace), names: { [$0.name, $0.bundleId] }) { link(app) }
    }

    /// The same app keeps the storefronts it was read in.
    private func link(_ app: AppStoreApp) {
        guard let account else { return }
        let countries = session.project.appStore?.appId == app.id ? session.project.appStore?.countries ?? [] : []
        session.project.appStore = AppStoreLink(connectionId: account.id, appId: app.id, appName: app.name, bundleId: app.bundleId, countries: countries)
        session.name(fromStore: app.name)
        session.adoptIcon(nil, appId: app.id)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .googlePlay, title: String(localized: "连接 Google Play"), subtitle: String(localized: "评论和回复，在这里直接回复"))
                if account == nil || appsUnavailable {
                    SavedAccounts(platform: .googlePlay, busyId: nil) { saved in
                        account = saved
                        Task { await loadApps() }
                    }
                    signInCard
                }
                if account != nil {
                    if loadingApps {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    } else if !session.googleApps.isEmpty {
                        appList
                    } else if !appsUnavailable {
                        Text("这个账号在 Google Play 管理中心里还没有 App。")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.ink2)
                            .padding(.horizontal, 4)
                    }
                    if manualEntry || appsUnavailable { manual }
                }
                ErrorText(text: error)
            }
            .padding(16)
        }
        .sheetPage()
    }

    private var signInCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if clientId == nil {
                Text("Google Play 登录还没开放，敬请期待。").foregroundStyle(Palette.ink2)
            } else {
                Button(busy ? "等待授权…" : appsUnavailable ? "重新登录以列出 App" : "用 Google 账号登录") { Task { await signIn() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy)
                Text(appsUnavailable
                     ? "这个登录还没有读取 App 列表的权限，重新登录一次就能直接选。"
                     : "用能打开 Google Play 管理中心的那个 Google 账号登录。只请求读取 App 列表、读取和回复评论的权限。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var appList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "选一个 App"))
            CardGroup {
                ForEach(Array(session.googleApps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { RowDivider() }
                    let added = session.addedAs(.googlePlay, id: app.packageName, in: model.workspace)
                    ChoiceRow(title: app.displayName, detail: app.packageName, busy: busyApp == app.packageName, addedAs: added) {
                        Task { await link(app.packageName) }
                    }
                    .disabled(busyApp != nil || added != nil)
                }
            }
            if !manualEntry {
                Button("列表里没有？手动填包名") { manualEntry = true }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(minHeight: 36)
                    .padding(.horizontal, 4)
            }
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
            session.googleApps = try await TokenBroker(store: model.credentials).withGoogle(account.id, http: HTTPClient()) { try await $0.apps() }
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
        busyApp = name
        error = nil
        defer { busyApp = nil }
        do {
            let projectId = session.project.id
            _ = try await TokenBroker(store: model.credentials).withGoogle(account.id, http: HTTPClient()) { try await $0.reviews(packageName: name, projectId: projectId) }
            session.project.googlePlay = GooglePlayLink(connectionId: account.id, packageName: name)
            session.name(fromStore: session.googleApps.first { $0.packageName == name }?.displayName ?? name)
            linked()
        } catch {
            self.error = describe(error)
        }
    }
}
