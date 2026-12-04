import AuthenticationServices
import SnuffleKit
import SwiftUI

/// GitHub: sign in on GitHub's page, then pick the product's repositories, those named like it already ticked. The
/// token sees only repositories Snuffle's GitHub App was installed on, so when there are none yet the page opens
/// GitHub's install page, which comes back by itself once the repositories are picked.
struct GitHubConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    var linked: () -> Void
    @State private var account: Connection?
    /// The repositories the account reaches; nil until read.
    @State private var repositories: [GitHubClient.Repository]?
    @State private var picked: Set<String> = []
    /// What was ticked when the list was read, kept at the top: ticking more doesn't move rows under the finger.
    @State private var pinned: Set<String> = []
    @State private var query = ""
    /// The account or organization the list is narrowed to; nil for all.
    @State private var owner: String?
    @State private var busy = false
    /// On GitHub's install page, or reading what it changed.
    @State private var adding = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .github, title: String(localized: "连接 GitHub"), subtitle: String(localized: "未合 PR、未关 issue，和等你 review 的"))
                if let account, let repositories {
                    AccountRow(title: account.title) {
                        self.account = nil
                        self.repositories = nil
                    }
                    if repositories.isEmpty { install } else { pick(repositories) }
                } else {
                    SavedAccounts(platform: .github, busyId: busyAccount) { saved in Task { await reuse(saved) } }
                    Button(busy ? "等待授权…" : "用 GitHub 账号登录") { Task { await signIn() } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy)
                        .accessibilityIdentifier("githubSignIn")
                    FinePrint(text: "只读：Snuffle 看得到你选的仓库里的 PR、issue 和提交，改不了任何东西。登录只存在这台 iPhone 上。")
                }
                ErrorText(text: error)
            }
            .padding(16)
        }
        // However long the list, the way on stays in reach.
        .safeAreaInset(edge: .bottom) {
            if let account, let repositories, !repositories.isEmpty {
                Button(picked.isEmpty ? "选好仓库再继续" : "用这 \(picked.count) 个仓库") { link(repositories, account: account) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(picked.isEmpty)
                    .accessibilityIdentifier("githubUseRepositories")
                    .pinnedToBottom()
            }
        }
        .sheetPage()
    }

    // MARK: Signing in

    private func signIn() async {
        busy = true
        error = nil
        defer { busy = false }
        guard let secret = GitHubAuth.clientSecret else {
            // A build made without the secret (scripts/ios-secrets.sh) cannot turn GitHub's code into a token.
            error = String(localized: "这个版本没法登录 GitHub")
            return
        }
        do {
            let pkce = PKCE()
            let callback = try await webAuth.authenticate(
                using: GitHubAuth.authorizeURL(pkce: pkce),
                callback: .https(host: GitHubAuth.callbackHost, path: GitHubAuth.callbackPath),
                // Safari's GitHub sign-in is kept, so most people only tap Authorize.
                preferredBrowserSession: .shared,
                additionalHeaderFields: [:]
            )
            let token = try await GitHubAuth.exchange(code: try GitHubAuth.code(from: callback, pkce: pkce), pkce: pkce, secret: secret)
            let login = try await GitHubClient(token: token.accessToken ?? "").login()
            let saved = try model.add(connection: Connection(connector: .github, title: login, subtitle: ""), credential: .oauth(token))
            session.track(.github, .oauth, .succeeded)
            await load(saved, quietly: false)
            // Signed in, but the app is on none of the person's repositories yet: straight on to installing it.
            if repositories?.isEmpty == true { await install() }
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            session.track(.github, .oauth, .cancelled)
        } catch {
            session.track(.github, .oauth, .failed(error))
            self.error = describe(error)
        }
    }

    private func reuse(_ saved: Connection) async {
        busyAccount = saved.id
        defer { busyAccount = nil }
        await load(saved, quietly: false)
        if error == nil { session.track(.github, .saved, .succeeded) }
    }

    // MARK: Repositories

    /// Reads the repositories `saved` reaches. Ticks those the project reads already, or else those named like it.
    private func load(_ saved: Connection, quietly: Bool) async {
        if !quietly { error = nil }
        do {
            let found = try await model.tokens.withGitHub(saved.id, http: HTTPClient()) { try await $0.repositories() }
            let fresh = account?.id != saved.id
            account = saved
            repositories = found
            if fresh {
                let linked = Set(session.project.links(.github).filter { $0.connectionId == saved.id }.map(\.resourceId))
                picked = linked.isEmpty ? Set(session.likelyRepositories(found).map(\.id)) : linked
                pinned = picked
            } else {
                // Installed on more repositories meanwhile: keep what was ticked, of those still there.
                picked.formIntersection(found.map(\.id))
            }
        } catch is CancellationError {
            // The page went away: nothing to say.
        } catch {
            if !quietly { self.error = describe(error) }
        }
    }

    /// No repository yet: the GitHub App has to be installed on the account or organization that holds them.
    private var install: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("在 GitHub 上把 **Snuffle.ai** 装到放代码的账号或组织，选上这个产品的仓库。")
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Button(adding ? "读取仓库…" : "在 GitHub 选择仓库") { Task { await install() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(adding)
                .accessibilityIdentifier("githubInstall")
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// GitHub's install page, which returns to the Setup URL once the app is installed or its repositories change.
    /// Closed early, it may still have changed something, so the repositories are read again either way. What came
    /// in is put in view: a few repositories, picked on GitHub for this product, come ticked at the top; a whole
    /// account's worth opens on that account.
    private func install() async {
        guard !adding else { return }
        adding = true
        defer { adding = false }
        let before = Set(repositories?.map(\.id) ?? [])
        _ = try? await webAuth.authenticate(
            using: GitHubAuth.installURL,
            callback: .https(host: GitHubAuth.callbackHost, path: GitHubAuth.callbackPath),
            preferredBrowserSession: .shared,
            additionalHeaderFields: [:]
        )
        guard let account else { return }
        await load(account, quietly: false)
        let added = (repositories ?? []).filter { !before.contains($0.id) }
        guard !added.isEmpty else { return }
        query = ""
        if added.count <= Self.tickAdded {
            picked.formUnion(added.map(\.id))
            pinned = picked
            owner = nil
        } else {
            let owners = Set(added.map(\.owner))
            owner = owners.count == 1 ? owners.first : nil
        }
    }

    /// Repositories added on GitHub at once up to this many are ticked: picked there one by one for this product.
    static let tickAdded = 5

    /// Past a handful of repositories (people often reach hundreds, across organizations), a search and a row of
    /// accounts narrow the list; the ticked ones lead it, then the most recently pushed.
    private func pick(_ repositories: [GitHubClient.Repository]) -> some View {
        let many = repositories.count > Self.searchFrom
        let shown = GitHubClient.Repository.narrow(repositories, query: query, owner: owner, first: pinned)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(session.project.name.isEmpty ? String(localized: "选这个产品的仓库") : String(localized: "选 \(session.project.name) 的仓库"))
            if many {
                search
                owners(repositories)
            }
            if shown.isEmpty {
                Text("没找到「\(query)」")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
            } else {
                CardGroup {
                    ForEach(Array(shown.prefix(Self.rowCap).enumerated()), id: \.element.id) { index, repository in
                        if index > 0 { RowDivider() }
                        repositoryRow(repository)
                    }
                }
                if shown.count > Self.rowCap {
                    Text("还有 \(shown.count - Self.rowCap) 个，搜一下名字")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 4)
                }
            }
            // Repositories in an account the app isn't installed on, or left out when it was, are added on GitHub.
            if !many || shown.isEmpty {
                Button(adding ? "读取仓库…" : "在 GitHub 添加更多仓库") { Task { await install() } }
                    .disabled(adding)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .frame(minHeight: 36)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var search: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink2)
            TextField("搜索仓库", text: $query)
                .font(.system(size: 16))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .frame(minHeight: 44)
                .accessibilityIdentifier("githubSearch")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("清除"))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// 全部, then each account in the order of its latest push, then the way to add more on GitHub.
    private func owners(_ repositories: [GitHubClient.Repository]) -> some View {
        var seen = Set<String>()
        let owners = repositories.map(\.owner).filter { seen.insert($0).inserted }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if owners.count > 1 {
                    FilterChip(title: String(localized: "全部"), selected: owner == nil) { owner = nil }
                    ForEach(owners, id: \.self) { name in
                        FilterChip(title: name, selected: owner == name) { owner = owner == name ? nil : name }
                            .accessibilityIdentifier("githubOwner-\(name)")
                    }
                }
                FilterChip(title: String(localized: "添加仓库"), selected: false, icon: "plus", dashed: true, busy: adding) { Task { await install() } }
                    .accessibilityIdentifier("githubAddRepositories")
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
        .padding(.horizontal, -16)
    }

    /// A search past this many repositories.
    static let searchFrom = 8
    /// Rows drawn at once: enough to scroll through, few enough to stay quick with a thousand repositories.
    static let rowCap = 60

    private func repositoryRow(_ repository: GitHubClient.Repository) -> some View {
        let on = picked.contains(repository.id)
        // A monorepo can serve two products, so another project reading it is only said, not prevented.
        let also = model.workspace.projects.first { project in
            project.id != session.project.id && project.links(.github).contains { $0.resourceId == repository.id }
        }
        return Button {
            if on { picked.remove(repository.id) } else { picked.insert(repository.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(on ? Palette.ink : Palette.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: repository.fullName).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                    if let also {
                        Text("也用在 \(also.name)").font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if repository.isPrivate {
                    Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(Palette.faint)
                        .accessibilityLabel(Text("私有"))
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("githubRepo-\(repository.fullName)")
    }

    /// Reads the ticked repositories through `account`, in place of what the project read through it before, and
    /// puts GitHub's numbers on a card that has none.
    private func link(_ repositories: [GitHubClient.Repository], account: Connection) {
        var project = session.project
        project.links.removeAll { $0.connector == .github && $0.connectionId == account.id }
        project.links += repositories.filter { picked.contains($0.id) }.map {
            SourceLink(connector: .github, connectionId: account.id, resourceId: $0.id, name: $0.fullName)
        }
        project.card.add(GitHubConnector().cardRow.map(Metric.reading))
        if project.name.isEmpty, let first = repositories.first(where: { picked.contains($0.id) }) { project.name = first.name }
        session.project = project
        linked()
    }
}

extension ConnectSession {
    /// The product's repositories by their names ("lumen-ios", "lumen-web" for Lumen), or else everything an
    /// organization named like it holds; the only one there is when the product has no name yet.
    func likelyRepositories(_ repositories: [GitHubClient.Repository]) -> [GitHubClient.Repository] {
        if knownNames.allSatisfy({ Project.comparable($0).isEmpty }) { return repositories.count == 1 ? repositories : [] }
        let byName = named(repositories) { [$0.name] }
        return byName.isEmpty ? named(repositories) { [$0.owner] } : byName
    }
}
