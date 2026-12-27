import SnuffleKit
import SwiftUI

/// Pages pushed inside 设置.
enum SettingsRoute: Hashable { case projects, project(UUID), connections, connection(UUID), changes, awards, cat }

/// 设置: Pro, projects, connections, 问问, appearance, preferences and demo mode.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.adaptive) private var adaptive
    @State private var paywall = false
    @State private var scenario = DemoWorld.Scenario.natural
    @State private var path: [SettingsRoute]
    @State private var askShown = false
    @State private var choosingZone = false
    /// How many awards the cat brought, read when 设置 opens.
    @State private var awards = 0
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
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("设置").font(Typeface.title(34)).foregroundStyle(Palette.ink)
                    Spacer()
                    RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                }
                .padding(.leading, 4)
                .padding(.bottom, 14)

                if model.settings.demoMode {
                    leaveDemo.padding(.bottom, 12)
                }
                pro

                sectionHeader(String(localized: "数据与问问"))
                workspace

                sectionHeader(String(localized: "外观"))
                appearance

                sectionHeader(String(localized: "偏好"))
                preferences

                sectionHeader(String(localized: "更多"))
                more
                Text("示例数据仅展示虚构的项目和数字，与你的账号互不影响。")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.top, 7)

                links.padding(.top, 28).padding(.bottom, 8)
            }
            .readableWidth(600, active: adaptive.isRegularWidth)
            .padding(16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .disableVerticalToolbarIfAvailable()
        .sheet(isPresented: $paywall) { PaywallView(reason: .general) }
        .askPanel(isPresented: $askShown)
        .sheet(isPresented: $choosingZone) {
            ReportingZonePicker(selection: model.workspace.reportingZone) { zone in
                if let zone { model.setReportingZone(zone) }
            }
        }
        .task {
            let count = await Task.detached(priority: .utility) { SharedContainer.awards.load()?.awards.count ?? 0 }.value
            if !Task.isCancelled { awards = count }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        SectionLabel(title)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

    private var insetDivider: some View {
        RowDivider().padding(.leading, 44)
    }

    private var leaveDemo: some View {
        Button {
            model.update { $0.demoMode = false }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("退出示例模式").font(.system(size: 16, weight: .heavy))
                    Text(model.workspace.projects.isEmpty ? "现在看的是示例数据，退出后连接你的产品" : "现在看的是示例数据，退出后回到你的项目")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.onAccent.opacity(0.74))
                }
                Spacer()
                Image(systemName: "arrow.forward").font(.rowIcon)
            }
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("settingsLeaveDemo")
    }

    /// Every plan state opens the paywall so the card is always interactive and restore / manage subscription stay inside.
    private var pro: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return Button {
            paywall = true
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
                    HStack(spacing: 4) {
                        Text("看看 Pro")
                        Image(systemName: "chevron.forward").font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 13.5, weight: .heavy))
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(accent, in: Capsule())
                } else {
                    Image(systemName: "chevron.forward")
                        .font(.metaIcon)
                        .foregroundStyle(Palette.stripText)
                        .frame(width: 32, height: 32)
                        .background(Palette.stripText.opacity(colorScheme == .dark ? 0.09 : 0.13), in: Circle())
                }
            }
            .foregroundStyle(Palette.stripText)
            .padding(.horizontal, 18)
            .padding(.vertical, 17)
            .background(Palette.strip, in: shape)
            .overlay(shape.strokeBorder(Palette.stripText.opacity(colorScheme == .dark ? 0.08 : 0.10), lineWidth: 1))
            .shadow(color: Palette.shadow.opacity(colorScheme == .dark ? 0.35 : 0.13), radius: 14, y: 6)
        }
        .buttonStyle(CardPressStyle())
        .accessibilityIdentifier("upgradePro")
    }

    /// Projects, connections (outside demo mode), 问问 settings and the change log.
    private var workspace: some View {
        CardGroup {
            NavigationLink(value: SettingsRoute.projects) {
                placeRow(String(localized: "项目"), icon: RowIcon(symbol: "square.grid.2x2"), value: String(localized: "\(model.projects.count) 个", comment: "How many projects, signed-in accounts or notes Ask keeps, on a Settings row."))
            }
            .accessibilityIdentifier("settingsProjects")
            if !model.settings.demoMode {
                insetDivider
                Button { choosingZone = true } label: {
                    placeRow(String(localized: "统计时区"), icon: RowIcon(symbol: "clock"), value: model.workspace.reportingZone.title)
                }
                .accessibilityIdentifier("settingsZone")
            }
            if !model.settings.demoMode, !model.workspace.connections.isEmpty {
                insetDivider
                NavigationLink(value: SettingsRoute.connections) {
                    placeRow(String(localized: "连上的服务"), icon: RowIcon(symbol: "link"), value: String(localized: "\(model.workspace.connections.count) 个", comment: "How many projects, signed-in accounts or notes Ask keeps, on a Settings row."), warning: signInWarning)
                }
                .accessibilityIdentifier("connections")
            }
            insetDivider
            Button {
                Analytics.askSettingsOpened(.settings)
                askShown = true
            } label: {
                placeRow(String(localized: "问问设置"), icon: RowIcon(glyph: .trendBubble))
            }
            .accessibilityIdentifier("settingsAsk")
            insetDivider
            NavigationLink(value: SettingsRoute.changes) {
                placeRow(String(localized: "改动记录"), icon: RowIcon(symbol: "clock.arrow.circlepath"))
            }
            .accessibilityIdentifier("settingsChanges")
        }
        .buttonStyle(.plain)
    }

    /// Language (in iOS Settings), automatic refresh on open, haptics and sound.
    private var preferences: some View {
        CardGroup {
            Button {
                if let url = AppLanguage.settingsURL { openURL(url) }
            } label: {
                placeRow(
                    String(localized: "语言"),
                    icon: RowIcon(symbol: "globe"),
                    value: AppLanguage.currentDisplayName,
                    trailing: "arrow.up.forward"
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsLanguage")
            insetDivider
            toggleRow("打开 App 时自动刷新", icon: "arrow.clockwise", isOn: setting(\.refreshOnOpen))
            insetDivider
            toggleRow("触感反馈", icon: "iphone.radiowaves.left.and.right", isOn: setting(\.haptics))
            insetDivider
            toggleRow("提示音", icon: "speaker.wave.2", isOn: setting(\.sound))
            insetDivider
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    RowIcon(symbol: "bubble.left.and.text.bubble.right")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("猫猫主动冒泡")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text("发现异动或待办时，从底部探头提醒你")
                            .font(.footnote)
                            .foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ChoiceBar(
                    options: [
                        (.natural, "自然"),
                        (.importantOnly, "仅异动"),
                        (.off, "关闭")
                    ],
                    selection: Binding<AppSettings.CatNudgeFrequency>(
                        get: { model.settings.catNudges },
                        set: { value in
                            guard model.settings.catNudges != value else { return }
                            model.feedback.select()
                            model.update { $0.catNudges = value }
                            Analytics.catNudgeFrequencyChanged(value)
                        }
                    )
                )
                .accessibilityLabel("猫猫主动冒泡")
                .accessibilityIdentifier("settingsCatNudges")
            }
            .padding(.vertical, 10)
        }
    }

    /// Awards (once the cat has brought one outside demo mode), App Store rating, and demo mode.
    private var more: some View {
        CardGroup {
            if !model.settings.demoMode, awards > 0 {
                NavigationLink(value: SettingsRoute.awards) {
                    placeRow(String(localized: "它叼来的"), icon: RowIcon(symbol: "rosette"), value: String(localized: "\(awards) 张奖状", comment: "How many awards the cat brought, on a Settings row."))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settingsAwards")
                insetDivider
            }
            Button {
                model.reviews.ratedByHand()
                Analytics.reviewRequested(.settings)
                openURL(ReviewAsker.writeReview)
            } label: {
                placeRow(String(localized: "给 Snuffle 评分"), icon: RowIcon(symbol: "star"), trailing: "arrow.up.forward")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsRate")
            insetDivider
            toggleRow("用示例数据看看", icon: "sparkles", isOn: setting(\.demoMode))
            if model.settings.demoMode {
                VStack(alignment: .leading, spacing: 8) {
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
                                    .frame(maxWidth: .infinity, minHeight: 42)
                                    .background(chosen ? Palette.ink : Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(TactilePressStyle(scale: 0.96))
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
        }
    }

    /// "PostHog 要重新登录", while a service turns a connection away.
    private var signInWarning: String? {
        model.connections.first(where: model.needsSignIn).map { String(localized: "\($0.connector.displayName) 要重新登录") }
    }

    private func placeRow(_ title: String, icon: RowIcon, value: String = "", warning: String? = nil, trailing: String = "chevron.forward") -> some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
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
                    .font(.system(size: 14))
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

    private func toggleRow(_ title: LocalizedStringKey, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                RowIcon(symbol: icon)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(InkToggleStyle())
        .padding(.vertical, 4)
        .frame(minHeight: 52)
    }

    private var appearance: some View {
        VStack(spacing: 0) {
            ChoiceBar(options: [(.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")], selection: setting(\.theme))
                .accessibilityLabel("主题")
                .padding(.top, 14)
                .padding(.bottom, 12)
            RowDivider()
            HStack(spacing: 12) {
                RowIcon(symbol: "paintpalette")
                Text("高亮色").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                HStack(spacing: 0) {
                    ForEach(AppSettings.Accent.allCases, id: \.self) { item in
                        Button {
                            if model.settings.accent != item {
                                model.feedback.select()
                                withAnimation(.snappy(duration: 0.22)) { model.update { $0.accent = item } }
                            }
                        } label: {
                            Circle()
                                .fill(item.color)
                                .frame(width: 24, height: 24)
                                .overlay(Circle().strokeBorder(Palette.ink, lineWidth: model.settings.accent == item ? 2.5 : 0).padding(-4))
                                .frame(width: 38, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(TactilePressStyle(scale: 0.9))
                        .accessibilityLabel(item.label)
                        .accessibilityAddTraits(model.settings.accent == item ? .isSelected : [])
                    }
                }
                .padding(.trailing, -7)
            }
            .padding(.vertical, 4)
            .frame(minHeight: 52)
            RowDivider()
            NavigationLink(value: SettingsRoute.cat) {
                HStack(spacing: 12) {
                    catPreviewThumbnail
                    VStack(alignment: .leading, spacing: 2) {
                        Text("猫猫的样子")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(model.settings.catLook.summary(accent: model.settings.accent))
                            .font(.footnote)
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.faint)
                }
                .padding(.vertical, 4)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsCat")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var catPreviewThumbnail: some View {
        let width: CGFloat = 34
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
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)
    }

    private var links: some View {
        HStack(spacing: 14) {
            Link("隐私政策", destination: URL(string: "https://snuffle.ai/privacy")!)
            Text(verbatim: "·").foregroundStyle(Palette.ink2)
            Link("使用条款", destination: URL(string: "https://snuffle.ai/terms")!)
            Text(verbatim: "·").foregroundStyle(Palette.ink2)
            Text("版本 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").foregroundStyle(Palette.ink2)
        }
        .font(.system(size: 12.5, weight: .semibold))
        .tint(Palette.ink)
        .frame(maxWidth: .infinity)
    }

    private var proPlan: String {
        switch model.pro.activeProductId {
        case ProStore.monthly: String(localized: "按月订阅中")
        case ProStore.yearly: String(localized: "按年订阅中")
        case ProStore.lifetime: String(localized: "已买断 · 永久有效")
        default: String(localized: "已开通")
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in model.update { $0[keyPath: keyPath] = value } })
    }
}
