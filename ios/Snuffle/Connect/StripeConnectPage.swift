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
    @State private var error: String?

    @State private var useKey = false
    @State private var checkedSignIn = false

    var body: some View {
        ConnectionEntry(platform: .stripe, subtitle: String(localized: "查看整个账户的收入、订单和订阅"),
                        back: backToLogin,
                        busy: busy, error: error,
                        reuse: { saved in Task { await connect(saved) } }) {
            if let signIn, !useKey {
                Button(busy ? "等待授权…" : "用 Stripe 账号登录") { Task { await connect(nil, auth: signIn) } }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("stripeSignIn")
                ConnectionLink(title: "使用密钥连接", symbol: "key") { useKey = true; error = nil }
                    .accessibilityIdentifier("stripeUseKey")
            } else if checkedSignIn || useKey {
                KeyActions(platform: .stripe, placeholder: "输入受限密钥", key: $key,
                           valid: StripeClient.accepts(key.trimmingCharacters(in: .whitespacesAndNewlines)),
                           busy: busy, connect: { Task { await connect(nil) } }) {
                    NumberedStep(number: 1, text: "创建受限密钥，将账户、付款与退款、余额设为只读。")
                    NumberedStep(number: 2, text: "要查看订阅数量，请同时开启 Subscriptions 的读取权限。")
                    NumberedStep(number: 3, text: "复制密钥，回到这里粘贴。")
                    OutLink(title: String(localized: "打开 Stripe"), url: URL(string: "https://dashboard.stripe.com/apikeys")!)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(Palette.card, in: Capsule())
                ConnectionLink(title: "使用密钥连接", symbol: "key") { useKey = true }
            }
        }
        .task {
            guard !checkedSignIn else { return }
            signIn = await StripeOAuth.available()
            checkedSignIn = true
        }
    }

    private var backToLogin: (() -> Void)? {
        if useKey && signIn != nil { return { showLogin() } }
        return nil
    }

    private func showLogin() {
        useKey = false
        key = ""
        error = nil
    }

    private func connect(_ existing: Connection?, auth: StripeOAuth? = nil) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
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
            if session.signsInAgain, let current = session.original?.stripe, current.resourceId != link.resourceId {
                throw SourceError.invalidKey(String(localized: "没找到「\(current.name)」"))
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
