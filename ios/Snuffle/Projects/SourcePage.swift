import SnuffleKit
import SwiftUI

/// One source of a saved project, from its tile on 添加 or a number marked "停在 10:42": signing in again or retrying
/// when it failed, the account it reads with, what it reads and which numbers on the card it gives, whether to be told
/// when it fails, and letting it go.
struct SourcePage: View {
    var projectId: UUID
    var platform: ConnectorID
    /// Connecting it again: signing in, or picking something else to read.
    enum Intent { case renew, change, enableReplies }
    var reconnect: (Intent) -> Void
    var disconnected: () -> Void
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        ScrollView {
            if let project = model.workspace.projects.first(where: { $0.id == projectId }) {
                VStack(alignment: .leading, spacing: 14) {
                    BackButton()
                    header(project)
                    if let failure = model.snapshot(projectId)?.failures.first(where: { $0.connector == platform }) {
                        problem(failure)
                    }
                    facts(project)
                    if platform == .appStore, project.appStore?.hasKey == false {
                        ConnectionLink(title: "开启评论回复", symbol: "bubble.left") { reconnect(.enableReplies) }
                    }
                    if let other = model.workspace.project(sharing: platform, with: project) {
                        Text("\(other.name) 也连着它")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.warn)
                            .padding(.horizontal, 6)
                    }
                    CardGroup {
                        Toggle("没连上时提醒我", isOn: reminder)
                            .toggleStyle(InkToggleStyle())
                            .frame(minHeight: 52)
                            .accessibilityIdentifier("remind-\(platform.rawValue)")
                    }
                    Button(role: .destructive) { confirming = true } label: {
                        Text("从 \(project.name) 断开")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.bad)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .overlay(Capsule().strokeBorder(Palette.line))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 12)
                    .accessibilityIdentifier("disconnectSource")
                }
                .padding(16)
                .confirmationDialog("断开 \(platform.displayName)？", isPresented: $confirming, titleVisibility: .visible) {
                    Button("断开", role: .destructive) { disconnect(project) }
                } message: {
                    Text("登录过的账号会保留，随时可以再接上。")
                }
            }
        }
        .sheetPage()
    }

    private func header(_ project: Project) -> some View {
        HStack(spacing: 12) {
            PlatformLogo(platform: platform, size: 44)
            Image(systemName: "arrow.right").font(.metaIcon).foregroundStyle(Palette.faint)
            ProjectBadge(project: project, size: 44)
            Text(verbatim: project.name)
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(platform.displayName) 接到 \(project.name)"))
    }

    /// What went wrong, with the one thing to do about it.
    private func problem(_ failure: SourceFailure) -> some View {
        let signIn = failure.kind?.needsSignIn == true
        return HStack(spacing: 12) {
            Circle().fill(Palette.warn).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(signIn ? String(localized: "要重新登录") : String(localized: "没读到"))
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.warn)
                Text(failure.message)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isRefreshing, model.stage(projectId) != .rest {
                ProgressView().controlSize(.small).frame(minWidth: 44, minHeight: 44)
            } else {
                Button(signIn ? String(localized: "重新登录") : String(localized: "重试")) {
                    if signIn {
                        reconnect(.renew)
                    } else {
                        Task { await model.retry([projectId]) }
                    }
                }
                .font(.system(size: 14, weight: .heavy))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(Palette.ink, in: Capsule())
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("sourceFix")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func facts(_ project: Project) -> some View {
        let links = project.links(platform)
        let accounts = model.workspace.connections.filter { connection in links.contains { $0.connectionId == connection.id } }
        let uses = Self.uses(platform, in: project)
        return CardGroup {
            ForEach(accounts) { account in
                row(String(localized: "账号")) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: account.title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                        if !account.subtitle.isEmpty {
                            Text(verbatim: account.subtitle).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(1)
                        }
                    }
                }
                RowDivider()
            }
            row(String(localized: "读的")) {
                HStack(spacing: 8) {
                    Text(verbatim: ListFormatter.localizedString(byJoining: links.map(\.name)))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("换一个") { reconnect(.change) }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sourceChange")
                }
            }
            if !uses.isEmpty {
                RowDivider()
                row(String(localized: "卡片上")) {
                    Text(verbatim: uses).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2)
                }
            }
            if let read = model.snapshot(projectId)?.readAt[platform] {
                RowDivider()
                row(String(localized: "上次读到")) {
                    Text(verbatim: Format.ago(read)).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink)
                }
            }
        }
    }

    private func row<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink2)
                .frame(width: 64, alignment: .leading)
            value()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }

    private var reminder: Binding<Bool> {
        Binding(get: { !model.settings.mutedSources.contains(platform) }, set: { model.setReminder($0, for: platform) })
    }

    /// Stops reading it. A card left as Snuffle made it follows the sources that are left.
    private func disconnect(_ project: Project) {
        var edited = project
        edited.unlink(platform)
        if project.card == CardLayout.standard(for: project) { edited.card = CardLayout.standard(for: edited) }
        model.save(project: edited)
        Task { await model.reread([edited]) }
        disconnected()
    }

    /// The numbers on the card read from `platform`: "累计用户、今日活跃和收入".
    private static func uses(_ platform: ConnectorID, in project: Project) -> String {
        var seen = Set<String>()
        let titles = project.card.visible(in: project).metrics
            .filter { $0.connectors(in: project).contains(platform) }
            .map { $0.title(in: project) }
            .filter { seen.insert($0).inserted }
        return ListFormatter.localizedString(byJoining: titles)
    }
}
