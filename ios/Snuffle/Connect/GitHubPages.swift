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
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .github, title: String(localized: "连接 GitHub"), subtitle: String(localized: "未合 PR、未关 issue，和等你 review 的"))
                if account != nil, let repositories {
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
            Button("在 GitHub 选择仓库") { Task { await install() } }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("githubInstall")
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// GitHub's install page, which returns to the Setup URL once the app is installed or its repositories change.
    /// Closed early, it may still have changed something, so the repositories are read again either way.
    private func install() async {
        _ = try? await webAuth.authenticate(
            using: GitHubAuth.installURL,
            callback: .https(host: GitHubAuth.callbackHost, path: GitHubAuth.callbackPath),
            preferredBrowserSession: .shared,
            additionalHeaderFields: [:]
        )
        if let account { await load(account, quietly: true) }
    }

    private func pick(_ repositories: [GitHubClient.Repository]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(session.project.name.isEmpty ? String(localized: "选这个产品的仓库") : String(localized: "选 \(session.project.name) 的仓库"))
            CardGroup {
                ForEach(Array(repositories.enumerated()), id: \.element.id) { index, repository in
                    if index > 0 { RowDivider() }
                    repositoryRow(repository)
                }
            }
            Button("在 GitHub 添加更多仓库") { Task { await install() } }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 36)
                .padding(.horizontal, 4)
        }
    }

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
