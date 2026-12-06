import AuthenticationServices
import SnuffleKit
import SwiftUI

struct StripeConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var signIn: StripeOAuth?
    var linked: () -> Void
    @State private var key = ""
    @State private var busy = false
    @State private var busyAccount: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                BackButton()
                SourceHeader(platform: .stripe, title: String(localized: "连接 Stripe"), subtitle: StripeConnector().purpose)
                SavedAccounts(platform: .stripe, busyId: busyAccount, automatic: false) { saved in
                    Task { await connect(saved) }
                }
                if let signIn {
                    Button("用 Stripe 账号登录") { Task { await connect(nil, auth: signIn) } }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("stripeSignIn")
                    FinePrint(text: "通过 Stripe 登录时，Snuffle 服务器只在授权和续期时中转令牌，不保存或记录。手机直接读取整个账户的收入和订阅。")
                    Divider()
                }
                FinePrint(text: "创建受限密钥，将 /v1/account、/v1/charges 和 /v1/refunds 设为只读。此项目将统计整个 Stripe 账户的收入。")
                FinePrint(text: "要查看订阅数量，请同时开启 Subscriptions 的读取权限。")
                OutLink(title: String(localized: "打开 Stripe"), url: URL(string: "https://dashboard.stripe.com/apikeys")!)
                KeyField(placeholder: "rk_test_ / rk_live_", text: $key, secure: true)
                    .accessibilityIdentifier("stripeKey")
                Button(busy ? "验证中…" : "连接") { Task { await connect(nil) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!StripeClient.accepts(key.trimmingCharacters(in: .whitespacesAndNewlines)) || busy)
                ErrorText(text: error)
            }
            .padding(16)
            .disabled(busy)
        }
        .sheetPage()
        .task { signIn = await StripeOAuth.available() }
    }

    private func connect(_ existing: Connection?, auth: StripeOAuth? = nil) async {
        guard !busy else { return }
        busy = true
        busyAccount = existing?.id
        error = nil
        defer { busy = false; busyAccount = nil }
        let method: Analytics.ConnectMethod = existing != nil ? .saved : (auth == nil ? .key : .oauth)
        do {
            let credential: Credential
            if let existing {
                credential = try await model.tokens.fresh(existing.id, for: .stripe)
            } else if let auth {
                let state = PKCE().state
                let callback = try await webAuth.authenticate(
                    using: auth.authorizeURL(state: state),
                    callback: .https(host: StripeOAuth.callbackHost, path: StripeOAuth.callbackPath),
                    preferredBrowserSession: .shared, additionalHeaderFields: [:])
                credential = .oauth(try await auth.exchange(callback: callback, state: state))
            } else {
                credential = .token(APIToken(value: key.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let account = try await StripeClient(credential: credential).verify()
            var link: SourceLink
            switch credential {
            case .oauth(let token):
                link = account.link(connectionId: nil, sandbox: token.accountRef?.hasPrefix("test:") == true)
                guard link.resourceId == token.accountRef else { throw SourceError.unauthorized(.stripe) }
            case .token(let key):
                link = account.link(connectionId: nil, sandbox: StripeClient.isSandboxKey(key.value))
            case .signingKey: throw SourceError.missingCredential(.stripe)
            }
            if let project = session.addedAs(.stripe, id: link.resourceId, in: model.workspace) {
                error = String(localized: "已添加：\(project)")
                return
            }
            let saved = try existing ?? model.add(connection: Connection(connector: .stripe, title: link.name, subtitle: account.currency, accountRef: link.resourceId),
                                                  credential: credential)
            link.connectionId = saved.id
            session.project.setLink(.stripe, link)
            if session.project.metrics.revenue == .none { session.project.metrics.revenue = .stripe }
            if session.project.name.isEmpty { session.project.name = link.name }
            session.track(.stripe, method, .succeeded)
            key = ""
            linked()
        } catch let authError as ASWebAuthenticationSessionError where authError.code == .canceledLogin {
            session.track(.stripe, method, .cancelled)
        } catch is CancellationError {
            session.track(.stripe, method, .cancelled)
        } catch {
            session.track(.stripe, method, .failed(error))
            self.error = describe(error)
        }
    }
}
