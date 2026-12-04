import AuthenticationServices
import SnuffleKit
import SwiftUI

/// Linear: sign in on Linear's consent page, where the person also picks the workspace (a token reads one), then pick
/// the product's teams, those named like it already ticked.
struct LinearConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    var linked: () -> Void
    @State private var account: Connection?
    /// The teams the workspace shows the person; nil until read.
    @State private var teams: [LinearClient.Team]?
    @State private var picked: Set<String> = []
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .linear, title: String(localized: "连接 Linear"), subtitle: String(localized: "还没做完的、近 7 天做完的，和指派给你的"))
                if let account, let teams {
                    AccountRow(title: account.title) {
                        self.account = nil
                        self.teams = nil
                    }
                    pick(teams, workspace: account.title)
                } else {
                    SavedAccounts(platform: .linear, busyId: busyAccount) { saved in Task { await reuse(saved) } }
                    Button(busy ? "等待授权…" : "用 Linear 账号登录") { Task { await signIn() } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy)
                        .accessibilityIdentifier("linearSignIn")
                    FinePrint(text: "只读：Snuffle 只数你选的团队里的 issue，不看标题和内容，也改不了任何东西。登录只存在这台 iPhone 上。")
                }
                ErrorText(text: error)
            }
            .padding(16)
        }
        // However long the list, the way on stays in reach.
        .safeAreaInset(edge: .bottom) {
            if let account, let teams, !teams.isEmpty {
                Button(picked.isEmpty ? "选好团队再继续" : "用这 \(picked.count) 个团队") { link(teams, account: account) }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(picked.isEmpty)
                    .accessibilityIdentifier("linearUseTeams")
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
        do {
            let pkce = PKCE()
            let callback = try await webAuth.authenticate(
                using: LinearAuth.authorizeURL(pkce: pkce),
                callback: .https(host: LinearAuth.callbackHost, path: LinearAuth.callbackPath),
                // Linear's consent page always shows (`prompt=consent`) with its workspace switcher, so Safari's
                // sign-in is kept and only the workspace is picked.
                preferredBrowserSession: .shared,
                additionalHeaderFields: [:]
            )
            let token = try await LinearAuth.exchange(code: try LinearAuth.code(from: callback, pkce: pkce), pkce: pkce)
            let who = try await LinearClient(token: token.accessToken ?? "").account()
            let saved = try model.add(connection: Connection(connector: .linear, title: who.workspace, subtitle: who.person, home: who.home), credential: .oauth(token))
            session.track(.linear, .oauth, .succeeded)
            await load(saved)
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            session.track(.linear, .oauth, .cancelled)
        } catch {
            session.track(.linear, .oauth, .failed(error))
            self.error = describe(error)
        }
    }

    private func reuse(_ saved: Connection) async {
        busyAccount = saved.id
        defer { busyAccount = nil }
        await load(saved)
        if error == nil { session.track(.linear, .saved, .succeeded) }
    }

    // MARK: Teams

    /// Reads the teams `saved`'s workspace shows. Ticks those the project reads already, or else the likely ones.
    private func load(_ saved: Connection) async {
        error = nil
        do {
            let found = try await model.tokens.withLinear(saved.id, http: HTTPClient()) { try await $0.teams() }
            let linked = Set(session.project.links(.linear).filter { $0.connectionId == saved.id }.map(\.resourceId))
            picked = linked.isEmpty ? Set(session.likelyTeams(found, workspace: saved.title).map(\.id)) : linked
            account = saved
            teams = found
        } catch is CancellationError {
            // The page went away: nothing to say.
        } catch {
            self.error = describe(error)
        }
    }

    private func pick(_ teams: [LinearClient.Team], workspace: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if teams.isEmpty {
                // Every workspace has a team, but a private one shows only to its members.
                Text("\(workspace) 里没有你能看到的团队。")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink2)
            } else {
                SectionLabel(session.project.name.isEmpty ? String(localized: "选这个产品的团队") : String(localized: "选 \(session.project.name) 的团队"))
                CardGroup {
                    ForEach(Array(teams.enumerated()), id: \.element.id) { index, team in
                        if index > 0 { RowDivider() }
                        teamRow(team)
                    }
                }
            }
            // A token reads one workspace: another is another sign-in, picked on Linear's consent page.
            Button("换一个工作区") { Task { await signIn() } }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.ink2)
                .frame(minHeight: 36)
                .padding(.horizontal, 4)
                .disabled(busy)
                .accessibilityIdentifier("linearOtherWorkspace")
        }
    }

    private func teamRow(_ team: LinearClient.Team) -> some View {
        let on = picked.contains(team.id)
        // Two products can share a team, so another project reading it is only said, not prevented.
        let also = model.workspace.projects.first { project in
            project.id != session.project.id && project.links(.linear).contains { $0.resourceId == team.id }
        }
        return Button {
            if on { picked.remove(team.id) } else { picked.insert(team.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(on ? Palette.ink : Palette.faint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: team.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                    if let also {
                        Text("也用在 \(also.name)").font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(verbatim: team.key).font(.system(size: 12, weight: .semibold).monospaced()).foregroundStyle(Palette.faint)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("linearTeam-\(team.key)")
    }

    /// Reads the ticked teams through `account`, in place of what the project read through it before, and puts
    /// Linear's numbers on a card that has none.
    private func link(_ teams: [LinearClient.Team], account: Connection) {
        var project = session.project
        let chosen = teams.filter { picked.contains($0.id) }
        project.links.removeAll { $0.connector == .linear && $0.connectionId == account.id }
        project.links += chosen.map { SourceLink(connector: .linear, connectionId: account.id, resourceId: $0.id, name: $0.name) }
        project.card.add(LinearConnector().cardRow.map(Metric.reading))
        // A product with no name yet: the workspace's, unless it is one team of several ("Mobile" in "Acme").
        if project.name.isEmpty { project.name = chosen.count == 1 && teams.count > 1 ? chosen[0].name : account.title }
        session.project = project
        linked()
    }
}

extension ConnectSession {
    /// The product's teams by their names, or else every team of a workspace named like it; the only one there is
    /// whatever the names, since the person picked the workspace for this product on Linear's consent page.
    func likelyTeams(_ teams: [LinearClient.Team], workspace: String) -> [LinearClient.Team] {
        if teams.count == 1 { return teams }
        if knownNames.allSatisfy({ Project.comparable($0).isEmpty }) { return [] }
        // Not by key: "APP" or "CL" is in too many names.
        let byName = named(teams) { [$0.name] }
        if !byName.isEmpty { return byName }
        return named([workspace]) { [$0] }.isEmpty ? [] : teams
    }
}
