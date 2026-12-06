import SnuffleKit
import SwiftUI

struct StripeConnectPage: View {
    @Environment(ConnectSession.self) private var session
    @Environment(AppModel.self) private var model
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
    }

    private func connect(_ existing: Connection?) async {
        guard !busy else { return }
        busy = true
        busyAccount = existing?.id
        error = nil
        defer { busy = false; busyAccount = nil }
        let method: Analytics.ConnectMethod = existing == nil ? .key : .saved
        do {
            let secret: String
            if let existing {
                guard case .token(let token) = try model.credentials.credential(for: existing.id) else { throw SourceError.missingCredential(.stripe) }
                secret = token.value
            } else {
                secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let account = try await StripeClient(key: secret).verify()
            var link = account.link(connectionId: nil, sandbox: StripeClient.isSandboxKey(secret))
            if let project = session.addedAs(.stripe, id: link.resourceId, in: model.workspace) {
                error = String(localized: "已添加：\(project)")
                return
            }
            let saved = try existing ?? model.add(connection: Connection(connector: .stripe, title: link.name, subtitle: account.currency, accountRef: link.resourceId),
                                                  credential: .token(APIToken(value: secret)))
            link.connectionId = saved.id
            session.project.setLink(.stripe, link)
            if session.project.metrics.revenue == .none { session.project.metrics.revenue = .stripe }
            if session.project.name.isEmpty { session.project.name = link.name }
            session.track(.stripe, method, .succeeded)
            key = ""
            linked()
        } catch {
            session.track(.stripe, method, .failed(error))
            self.error = describe(error)
        }
    }
}
