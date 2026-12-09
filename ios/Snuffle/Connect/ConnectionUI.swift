import SnuffleKit
import SwiftUI

private let entryHeight: CGFloat = 428

/// Entrances share one short sheet. Pickers, results and credential forms can use the full height.
struct ConnectionDetents: ViewModifier {
    var platform: ConnectorID?
    var session: ConnectSession
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var size: PresentationDetent
    private let short: PresentationDetent

    init(platform: ConnectorID?, session: ConnectSession) {
        self.platform = platform
        self.session = session
        short = .height(platform == .posthog && session.postHogReconnectProject != nil ? 340 : entryHeight)
        _size = State(initialValue: short)
    }

    private var compact: Bool {
        guard let platform else { return false }
        return session.expandedSource != platform && !textSize.isAccessibilitySize
    }

    func body(content: Content) -> some View {
        content
            .presentationDetents(compact ? [short, .large] : [.large], selection: compact ? $size : .constant(.large))
            .presentationDragIndicator(compact ? .visible : .automatic)
            .onChange(of: compact) { _, compact in if compact { size = short } }
    }
}

enum SourceAccess {
    case read, edit, reply, catalog, key

    var title: String {
        switch self {
        case .read: String(localized: "只读权限")
        case .edit: String(localized: "读写权限")
        case .reply: String(localized: "回复权限")
        case .catalog: String(localized: "公开数据")
        case .key: String(localized: "密钥权限")
        }
    }

    var symbol: String {
        switch self {
        case .read: "lock"
        case .edit: "pencil"
        case .reply: "bubble.left"
        case .catalog: "globe"
        case .key: "key"
        }
    }
}

struct PermissionsButton: View {
    var platform: ConnectorID
    var access: SourceAccess
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: access.symbol)
                Text(access.title)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sourcePermissions")
        .sheet(isPresented: $showing) {
            SourceExplanation(platform: platform, title: String(localized: "权限与隐私")) {
                explanation(access.symbol, title: access.title, text: scope)
                if access != .catalog {
                    Label("账号和密钥只存在这台 iPhone 上。", systemImage: "iphone")
                        .font(.subheadline).foregroundStyle(Palette.ink2)
                }
                if let connector = platform.connector {
                    explanation("bubble.left.and.bubble.right", title: String(localized: "发给模型"), text: connector.sendsToModel)
                }
            }
        }
    }

    private func explanation(_ symbol: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).frame(width: 22)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.bold())
                Text(text).font(.subheadline).foregroundStyle(Palette.ink2)
            }
        }
        .foregroundStyle(Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var scope: String {
        switch platform {
        case .stripe: String(localized: "通过 Stripe 登录时，Snuffle 服务器只在授权和续期时中转令牌，不保存或记录。手机直接读取整个账户的收入和订阅。")
        case .github: String(localized: "读取所选仓库的 PR 代码改动、issue 和提交。")
        case .linear: String(localized: "跟进所选团队的进度和指派给你的任务")
        case .googlePlay: String(localized: "用能打开 Google Play 管理中心的那个 Google 账号登录。只请求读取 App 列表、读取和回复评论的权限。")
        case .appStore: access == .catalog
            ? String(localized: "不用登录，只读 App Store 上公开的评分和评论，看不到哪些回复过，也不能回复；需要时随时改用密钥。手机直接向 Apple 请求，不会经过我们的服务器。")
            : String(localized: "账户持有人、管理员和客服可回复评论。")
        case .posthog: PostHogConnector().writes ?? access.title
        case .revenueCat: String(localized: "RevenueCat 的每把密钥只能读它所在的项目。如果这不是你要的产品，到那个产品的 RevenueCat 项目里新建一把密钥。")
        default: platform.connector?.purpose ?? platform.displayName
        }
    }
}

struct SourceExplanation<Content: View>: View {
    var platform: ConnectorID
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BackButton()
                SourceHeader(platform: platform, title: title)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ConnectionLink: View {
    var title: LocalizedStringKey
    var symbol: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Palette.ink2)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ConnectionEntry<Actions: View>: View {
    var platform: ConnectorID
    var subtitle: String
    var access: SourceAccess = .read
    var back: (() -> Void)?
    var busy = false
    var error: String?
    var reuse: ((Connection) -> Void)?
    @ViewBuilder var actions: Actions
    @Environment(AppModel.self) private var model
    @Environment(ConnectSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var another = false

    private var saved: [Connection] {
        guard reuse != nil, !session.signsInAgain else { return [] }
        return model.workspace.connections.filter { $0.connector == platform && !model.needsSignIn($0) }
    }

    var body: some View {
        let accounts = saved
        let choosing = !another && !accounts.isEmpty
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    HStack {
                        RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回")) {
                            if let back { back() }
                            else if another && !accounts.isEmpty { another = false }
                            else { dismiss() }
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("connectionBack")
                        Spacer()
                        PermissionsButton(platform: platform, access: choosing && platform == .appStore ? .reply : access)
                    }
                    Spacer(minLength: 16)
                    hero(choosing && platform == .appStore ? String(localized: "全部评论和回复状态，在这里直接回复") : subtitle)
                    Spacer(minLength: 22)
                    VStack(spacing: 8) {
                        if choosing, let first = accounts.first {
                            if accounts.count == 1 {
                                Button { reuse?(first) } label: {
                                    if busy { ProgressView().tint(Palette.paper) }
                                    else { Text("用 \(first.title) 继续").padding(.horizontal, 18) }
                                }
                                .buttonStyle(PrimaryButtonStyle())
                                .accessibilityIdentifier("reuseAccount")
                            } else {
                                Menu {
                                    ForEach(accounts) { account in
                                        Button { reuse?(account) } label: {
                                            Text(verbatim: account.title)
                                            Text(verbatim: account.subtitle)
                                        }
                                    }
                                } label: { Text("用已登录的账号") }
                                .buttonStyle(PrimaryButtonStyle())
                            }
                            ConnectionLink(title: "换个账号") { another = true }
                                .accessibilityIdentifier("useAnotherAccount")
                        } else {
                            actions
                        }
                        ErrorText(text: error)
                    }
                    .disabled(busy)
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, minHeight: min(entryHeight, geometry.size.height))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheetPage()
        .onAppear { session.expandedSource = nil }
    }

    private func hero(_ summary: String) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                Image("logo-snuffle").resizable().frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                HStack(spacing: 5) {
                    ForEach(0..<3) { _ in Circle().fill(Palette.faint).frame(width: 4, height: 4) }
                }
                PlatformLogo(platform: platform, size: 64)
            }
            .shadow(color: Palette.shadow.opacity(0.09), radius: 4, y: 2)
            .padding(.bottom, 14)
            .accessibilityHidden(true)
            Text("连接 \(platform.displayName)").font(.title.bold()).foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(summary).font(.subheadline).foregroundStyle(Palette.ink2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
    }
}

struct ConnectionDetail<Content: View>: View {
    var platform: ConnectorID
    var title: String
    var subtitle: String?
    var access: SourceAccess?
    var expanded = true
    var back: (() -> Void)?
    var change: (() -> Void)?
    @ViewBuilder var content: Content
    @Environment(ConnectSession.self) private var session

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    if let back {
                        RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回"), action: back)
                    } else { BackButton() }
                    Spacer()
                    if let change {
                        Button("换个账号", action: change)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink2)
                            .frame(minHeight: 44).accessibilityIdentifier("changeAccount")
                    } else if let access { PermissionsButton(platform: platform, access: access) }
                }
                SourceHeader(platform: platform, title: title, subtitle: subtitle)
                content
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheetPage()
        .onAppear { session.expandedSource = expanded ? platform : nil }
        .onChange(of: expanded) { _, value in session.expandedSource = value ? platform : nil }
    }
}

/// A local filter over the account's already loaded, paginated list. Build at most 100 rows.
struct SourceChoices<Item: Identifiable, Row: View>: View {
    var items: [Item]
    var name: (Item) -> String
    @ViewBuilder var row: (Item) -> Row
    @State private var search = ""

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? items : items.filter { name($0).localizedCaseInsensitiveContains(query) }
        if items.count > 1 {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.ink2)
                TextField("搜索", text: $search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(Palette.mute).accessibilityLabel(Text("清除"))
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 52)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 18))
        }
        if matches.isEmpty {
            Text("没找到「\(query)」").foregroundStyle(Palette.ink2)
        } else {
            CardGroup {
                ForEach(matches.prefix(100)) { item in
                    if item.id != matches.first?.id { RowDivider() }
                    row(item)
                }
            }
            if matches.count > 100 {
                Text("还有 \(matches.count - 100) 个，搜一下名字").font(.subheadline).foregroundStyle(Palette.ink2)
            }
        }
    }
}
