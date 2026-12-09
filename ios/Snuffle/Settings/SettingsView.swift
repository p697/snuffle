import SnuffleKit
import SwiftUI

/// Pages pushed inside 设置.
enum SettingsRoute: Hashable { case projects, project(UUID), connections, connection(UUID), changes, awards, cat }

/// 设置: Pro, the projects, the connections, 问问's model and memory, app language, how the app looks and refreshes, and demo mode.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @State private var paywall = false
    @State private var manage = false
    @State private var scenario = DemoWorld.Scenario.natural
    @State private var path: [SettingsRoute]
    @State private var askShown = false
    /// How many awards the cat brought, read when 设置 opens.
    @State private var awards = 0
    @State private var restoring = false
    @Environment(\.openURL) private var openURL

    /// `path` opens on a page inside, as 总览's 调整顺序 does with the projects.
    init(path: [SettingsRoute] = []) {
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: SettingsRoute.self) { route in
                    switch route {
                    case .projects:
                        ProjectsView()
                    case .project(let id):
                        if let project = model.projects.first(where: { $0.id == id }) { ProjectDetailView(project: project) }
                    case .connections:
                        ConnectionsView()
                    case .connection(let id):
                        if let connection = model.workspace.connections.first(where: { $0.id == id }) { ConnectionView(connection: connection) }
                    case .changes:
                        ChangeLogView()
                    case .awards:
                        AwardsView()
                    case .cat:
                        CatWardrobeView()
                    }
                }
        }
        // Not a tab: no room kept for the tab bar, and a project opened here is not the one the refresh button reads first.
        .environment(\.tabBarClearance, 0)
        .environment(\.pageTab, nil)
    }

    private var root: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("设置").font(Typeface.title(34)).foregroundStyle(Palette.ink)
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                }
                .padding(.leading, 4)
                if model.settings.demoMode { leaveDemo }
                pro
                places
                language
                SectionLabel(String(localized: "外观")).padding(.top, 8)
                appearance
                SectionLabel(String(localized: "刷新")).padding(.top, 8)
                CardGroup {
                    Toggle("打开 App 时自动刷新", isOn: setting(\.refreshOnOpen))
                    RowDivider()
                    Toggle("触感反馈", isOn: setting(\.haptics))
                    RowDivider()
                    Toggle("提示音", isOn: setting(\.sound))
                }
                .toggleStyle(InkToggleStyle())
                SectionLabel(String(localized: "示例数据")).padding(.top, 8)
                demo
                rate.padding(.top, 8)
                links.padding(.top, 20)
            }
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .sheet(isPresented: $paywall) { PaywallView(reason: .general) }
        .askPanel(isPresented: $askShown)
        .task {
            let count = await Task.detached(priority: .utility) { SharedContainer.awards.load()?.awards.count ?? 0 }.value
            if !Task.isCancelled { awards = count }
        }
        .manageSubscriptionsSheet(isPresented: $manage)
    }

    private var leaveDemo: some View {
        Button {
            model.update { $0.demoMode = false }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("退出示例模式").font(.system(size: 17, weight: .heavy))
                    Text(model.workspace.projects.isEmpty ? "现在看的是示例数据，退出后连接你的产品" : "现在看的是示例数据，退出后回到你的项目")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.onAccent.opacity(0.7))
                }
                Spacer()
                Image(systemName: "arrow.forward").font(.rowIcon)
            }
            .foregroundStyle(Palette.onAccent)
            .padding(18)
            .background(accent, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("settingsLeaveDemo")
    }

    /// Free and subscribed people open the paywall from the card: a subscriber to switch to lifetime or manage the
    /// subscription. Lifetime has nothing left to sell.
    private var opensPaywall: Bool { model.pro.activeProductId != ProStore.lifetime }

    private var pro: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button {
                if opensPaywall { paywall = true }
            } label: {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(verbatim: "Snuffle").font(.system(size: 19, weight: .heavy))
                            Text(verbatim: "Pro")
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundStyle(Palette.onAccent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 2)
                                .background(accent, in: Capsule())
                        }
                        Text(model.pro.isPro ? proPlan : String(localized: "问问 · 不限项目 · 小组件 · 30 天历史"))
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.stripMuted)
                    }
                    Spacer(minLength: 8)
                    if !model.pro.isPro {
                        Text("看看 Pro")
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 36)
                            .background(accent, in: Capsule())
                    } else if opensPaywall {
                        Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.stripMuted)
                    }
                }
                .foregroundStyle(Palette.stripText)
                .padding(18)
                .background(Palette.strip, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .buttonStyle(CardPressStyle())
            .accessibilityIdentifier("upgradePro")
            HStack(spacing: 18) {
                // Also the way out of a subscription kept after buying lifetime.
                if model.pro.subscriptionId != nil {
                    Button("管理订阅") { manage = true }
                        .buttonStyle(TactilePressStyle(scale: 0.95))
                        .accessibilityIdentifier("settingsManageSubscription")
                }
                Button {
                    guard !restoring else { return }
                    restoring = true
                    Task {
                        defer { restoring = false }
                        await model.pro.restore()
                        if model.pro.isPro { model.feedback.success() } else { model.feedback.select() }
                        Analytics.restoreResolved(.settings, restored: model.pro.isPro)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if restoring { ProgressView().controlSize(.mini) }
                        Text("恢复购买")
                    }
                }
                .buttonStyle(TactilePressStyle(scale: 0.95))
                .disabled(restoring)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.ink2)
            .frame(minHeight: 36)
            .padding(.horizontal, 4)
        }
    }

    /// The projects and, outside demo mode, the connections; one a service turned away says so.
    private var places: some View {
        CardGroup {
            NavigationLink(value: SettingsRoute.projects) {
                placeRow(String(localized: "项目"), icon: RowIcon(symbol: "square.grid.2x2"), value: String(localized: "\(model.projects.count) 个", comment: "How many projects, signed-in accounts or notes Ask keeps, on a Settings row."))
            }
            .accessibilityIdentifier("settingsProjects")
            if !model.settings.demoMode, !model.workspace.connections.isEmpty {
                RowDivider()
                NavigationLink(value: SettingsRoute.connections) {
                    placeRow(String(localized: "连上的服务"), icon: RowIcon(symbol: "link"), value: String(localized: "\(model.workspace.connections.count) 个", comment: "How many projects, signed-in accounts or notes Ask keeps, on a Settings row."), warning: signInWarning)
                }
                .accessibilityIdentifier("connections")
            }
            RowDivider()
            Button {
                Analytics.askSettingsOpened(.settings)
                askShown = true
            } label: {
                placeRow(String(localized: "问问设置"), icon: RowIcon(glyph: .trendBubble),
                         subtitle: String(localized: "额度、模型与记忆"))
            }
            .accessibilityIdentifier("settingsAsk")
            RowDivider()
            NavigationLink(value: SettingsRoute.changes) {
                placeRow(String(localized: "改动记录"), icon: RowIcon(symbol: "clock.arrow.circlepath"), subtitle: String(localized: "你和问问改过的设置"))
            }
            .accessibilityIdentifier("settingsChanges")
            // Once the cat has brought one, outside demo mode.
            if !model.settings.demoMode, awards > 0 {
                RowDivider()
                NavigationLink(value: SettingsRoute.awards) {
                    placeRow(String(localized: "它叼来的"), icon: RowIcon(symbol: "rosette"), value: String(localized: "\(awards) 张奖状", comment: "How many awards the cat brought, on a Settings row."))
                }
                .accessibilityIdentifier("settingsAwards")
            }
        }
        .buttonStyle(.plain)
    }

    /// Opens Snuffle's page in iOS Settings so the person can switch the app language natively (including widgets,
    /// formatting, Siri shortcuts and RTL layout).
    private var language: some View {
        CardGroup {
            Button {
                if let url = AppLanguage.settingsURL { openURL(url) }
            } label: {
                placeRow(
                    String(localized: "语言"),
                    icon: RowIcon(symbol: "globe"),
                    value: AppLanguage.currentDisplayName,
                    subtitle: String(localized: "在系统设置中切换"),
                    trailing: "arrow.up.forward"
                )
            }
            .accessibilityIdentifier("settingsLanguage")
        }
        .buttonStyle(.plain)
    }

    /// "PostHog 要重新登录", while a service turns a connection away.
    private var signInWarning: String? {
        model.connections.first(where: model.needsSignIn).map { String(localized: "\($0.connector.displayName) 要重新登录") }
    }

    private func placeRow(_ title: String, icon: RowIcon, value: String = "", subtitle: String? = nil, warning: String? = nil, trailing: String = "chevron.forward") -> some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let warning {
                    HStack(spacing: 6) {
                        Circle().fill(Palette.warn).frame(width: 7, height: 7)
                        Text(warning).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.warn)
                    }
                }
            }
            Spacer(minLength: 8)
            if !value.isEmpty {
                Text(value)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Image(systemName: trailing).font(.metaIcon).foregroundStyle(Palette.faint)
        }
        .padding(.vertical, 4)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var appearance: some View {
        VStack(spacing: 14) {
            ChoiceBar(options: [(.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")], selection: setting(\.theme))
                .accessibilityLabel("主题")
            HStack {
                Text("高亮色").font(.system(size: 15)).foregroundStyle(Palette.ink)
                Spacer()
                ForEach(AppSettings.Accent.allCases, id: \.self) { item in
                    Button {
                        if model.settings.accent != item {
                            model.feedback.select()
                            withAnimation(.snappy(duration: 0.22)) { model.update { $0.accent = item } }
                        }
                    } label: {
                        Circle()
                            .fill(item.color)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(Palette.ink, lineWidth: model.settings.accent == item ? 2.5 : 0).padding(-4))
                            .frame(width: 40, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.9))
                    .accessibilityLabel(item.label)
                    .accessibilityAddTraits(model.settings.accent == item ? .isSelected : [])
                }
            }
            RowDivider()
            NavigationLink(value: SettingsRoute.cat) {
                HStack(spacing: 12) {
                    catPreviewThumbnail
                    VStack(alignment: .leading, spacing: 2) {
                        Text("猫猫的样子")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(model.settings.catLook.summary(accent: model.settings.accent))
                            .font(.footnote)
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
                }
                .padding(.vertical, 2)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsCat")
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var catPreviewThumbnail: some View {
        let width: CGFloat = 40
        let unit = width / CatGeometry.size.width
        let look = model.settings.catLook
        let colors = CatColors.resolved(
            cat: Palette.cat,
            accent: model.settings.accent,
            accentColor: accent,
            pupil: Palette.onAccent,
            look: look
        )
        return CatFace(pose: CatPose(), unit: unit, colors: colors, wear: model.catWear, look: look)
            .frame(width: width, height: CatGeometry.size.height * unit)
            .frame(width: 44, height: 40)
            .accessibilityHidden(true)
    }

    private var demo: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: setting(\.demoMode)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("用示例数据看看")
                    Text("虚构的项目和数字，和你的账号互不影响").font(.system(size: 12)).foregroundStyle(Palette.ink2)
                }
            }
            .toggleStyle(InkToggleStyle())
            if model.settings.demoMode {
                Text("下一次刷新带来").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                    ForEach(Array([(DemoWorld.Scenario.natural, String(localized: "按真实速率")), (.sale, String(localized: "一笔订单")), (.quiet, String(localized: "什么都没变")), (.failure, String(localized: "一个来源连不上"))].enumerated()), id: \.offset) { _, item in
                        let chosen = scenario == item.0
                        Button {
                            if scenario != item.0 { model.feedback.select() }
                            withAnimation(.snappy(duration: 0.2)) { scenario = item.0 }
                            Task { await model.setDemoScenario(item.0) }
                        } label: {
                            Text(item.1)
                                .font(.system(size: 13, weight: chosen ? .bold : .semibold))
                                .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(chosen ? Palette.ink : Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.96))
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    /// The App Store's review page; it also holds back the automatic request for a while (`ReviewAsker`).
    private var rate: some View {
        CardGroup {
            Button {
                model.reviews.ratedByHand()
                Analytics.reviewRequested(.settings)
                openURL(ReviewAsker.writeReview)
            } label: {
                placeRow(String(localized: "给 Snuffle 评分"), icon: RowIcon(symbol: "star"))
            }
            .accessibilityIdentifier("settingsRate")
        }
        .buttonStyle(.plain)
    }

    private var links: some View {
        HStack(spacing: 14) {
            Link("隐私政策", destination: URL(string: "https://snuffle.ai/privacy")!)
            Text(verbatim: "·").foregroundStyle(Palette.ink2)
            Link("使用条款", destination: URL(string: "https://snuffle.ai/terms")!)
            Text(verbatim: "·").foregroundStyle(Palette.ink2)
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(Palette.ink2)
        }
        .font(.system(size: 13, weight: .semibold))
        .tint(Palette.ink)
        .frame(maxWidth: .infinity)
    }

    private var proPlan: String {
        switch model.pro.activeProductId {
        case ProStore.monthly: String(localized: "按月订阅中")
        case ProStore.yearly: String(localized: "按年订阅中")
        case ProStore.lifetime: String(localized: "已买断")
        default: String(localized: "已开通")
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in model.update { $0[keyPath: keyPath] = value } })
    }
}
