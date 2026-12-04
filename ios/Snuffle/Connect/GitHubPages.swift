import SnuffleKit
import SwiftUI

/// GitHub: sign in with a code entered on github.com (nothing secret on the phone), then pick the product's
/// repositories, those named like it already ticked. The token sees only repositories Snuffle's GitHub App was
/// installed on, so when there are none yet the page sends the person to install it, and reads again on return.
struct GitHubConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    var linked: () -> Void
    @State private var code: GitHubAuth.DeviceCode?
    @State private var account: Connection?
    /// The repositories the account reaches; nil until read.
    @State private var repositories: [GitHubClient.Repository]?
    @State private var picked: Set<String> = []
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .github, title: String(localized: "连接 GitHub"), subtitle: String(localized: "未合 PR、未关 issue，和等你 review 的"))
                if account != nil, let repositories {
                    if repositories.isEmpty { install } else { pick(repositories) }
                } else if let code {
                    enter(code)
                } else {
                    SavedAccounts(platform: .github, busyId: busyAccount) { saved in Task { await reuse(saved) } }
                    Button(busy ? "连接中…" : "用 GitHub 账号登录") { Task { await start() } }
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
        .task(id: code?.deviceCode) {
            if let code { await waitForApproval(code) }
        }
        // Back from installing the app on GitHub: read what it can see now. Scene phase changes do not reach a
        // sheet, so this listens for the app becoming active.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if let account { Task { await load(account, quietly: true) } }
        }
    }

    // MARK: Signing in

    /// The code to enter on GitHub, big enough to read off the screen, and the way there with it copied.
    private func enter(_ code: GitHubAuth.DeviceCode) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                NumberedStep(number: 1, text: "复制下面的码，打开 GitHub。")
                Text(verbatim: code.userCode)
                    .font(.system(size: 40, weight: .heavy, design: .monospaced))
                    .tracking(4)
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("githubUserCode")
                Button(copied ? "已复制，去 GitHub 粘贴" : "复制并打开 GitHub") {
                    UIPasteboard.general.string = code.userCode
                    copied = true
                    openURL(code.verificationURL)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("githubOpen")
                NumberedStep(number: 2, text: "在 GitHub 粘贴这个码，点 **Authorize**，再回到这里。")
            }
            .padding(18)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            HStack(spacing: 10) {
                ProgressView()
                Text("等你在 GitHub 上确认")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
            }
            .padding(.horizontal, 6)
            Button("重新开始") {
                self.code = nil
                copied = false
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 36)
            .padding(.horizontal, 4)
        }
    }

    private func start() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            code = try await GitHubAuth.deviceCode()
            copied = false
        } catch {
            session.track(.github, .deviceCode, .failed(error))
            self.error = describe(error)
        }
    }

    /// Asks GitHub every few seconds whether the code was entered, until it was, the person declined, or it expired.
    /// Leaving the page or starting over cancels it.
    private func waitForApproval(_ code: GitHubAuth.DeviceCode) async {
        var interval = code.interval
        while Date() < code.expiresAt {
            do {
                try await Task.sleep(for: .seconds(interval))
                switch try await GitHubAuth.poll(code) {
                case .pending: continue
                case .slowDown: interval += 5
                case .token(let token):
                    await signedIn(token)
                    return
                case .denied:
                    session.track(.github, .deviceCode, .cancelled)
                    stop(String(localized: "你在 GitHub 上取消了授权"))
                    return
                case .expired:
                    stop(String(localized: "这个码过期了，再登录一次"))
                    return
                }
            } catch is CancellationError {
                return
            } catch SourceError.network {
                // A dropped connection: ask again at the next poll.
                continue
            } catch {
                session.track(.github, .deviceCode, .failed(error))
                stop(describe(error))
                return
            }
        }
        stop(String(localized: "这个码过期了，再登录一次"))
    }

    private func stop(_ message: String) {
        error = message
        code = nil
    }

    /// Runs inside the polling task, which is keyed by the code: clearing the code cancels it, so that comes last.
    private func signedIn(_ token: OAuthToken) async {
        defer { code = nil }
        do {
            let login = try await GitHubClient(token: token.accessToken ?? "").login()
            let saved = try model.add(connection: Connection(connector: .github, title: login, subtitle: ""), credential: .oauth(token))
            session.track(.github, .deviceCode, .succeeded)
            await load(saved, quietly: false)
        } catch {
            session.track(.github, .deviceCode, .failed(error))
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
            // The page went away or started over: nothing to say.
        } catch {
            if !quietly { self.error = describe(error) }
        }
    }

    /// No repository yet: the GitHub App has to be installed on the account or organization that holds them.
    private var install: some View {
        VStack(alignment: .leading, spacing: 14) {
            NumberedStep(number: 1, text: "在 GitHub 上把 **Snuffle.ai** 装到放代码的账号或组织，选上这个产品的仓库。")
            Button("在 GitHub 选择仓库") { openURL(GitHubAuth.installURL) }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("githubInstall")
            NumberedStep(number: 2, text: "回到这里，选好的仓库会出现在这一页。")
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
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
            Button("在 GitHub 添加更多仓库") { openURL(GitHubAuth.installURL) }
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
