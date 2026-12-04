import SnuffleKit
import SwiftUI

/// 设置 › 连上的服务: every account and key on this phone, by service in registry order. One that a service turned away says
/// so here, so it can be fixed without waiting for a refresh's note.
struct ConnectionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(title: String(localized: "连上的服务"), subtitle: String(localized: "账号和密钥只存在这台 iPhone 上。"))
                let connections = model.connections
                if connections.isEmpty {
                    Text("添加项目时连上的账号会出现在这里。")
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.ink2)
                        .padding(.horizontal, 4)
                } else {
                    CardGroup {
                        ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                            if index > 0 { RowDivider() }
                            NavigationLink(value: SettingsRoute.connection(connection.id)) { row(connection) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("connection-\(connection.connector.rawValue)")
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func row(_ connection: Connection) -> some View {
        let used = model.workspace.projects(using: connection.id).count
        return HStack(spacing: 12) {
            PlatformLogo(platform: connection.connector, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: connection.title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                if model.needsSignIn(connection) {
                    SignInMark()
                } else {
                    Text(verbatim: "\(connection.connector.displayName) · " + String(localized: "\(used) 个项目在用"))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.faint)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// One connection: whether it works, the projects that read through it, what it can put on a card, what 问问's model
/// is sent from it and what it may change; signing in again and removing it.
struct ConnectionView: View {
    var connection: Connection
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    @State private var reconnecting: Project?

    private var connector: (any Connector)? { connection.connector.connector }

    var body: some View {
        let projects = model.workspace.projects(using: connection.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                BackButton()
                header
                if model.needsSignIn(connection), let project = projects.first {
                    signIn(project)
                }
                SectionLabel(String(localized: "用在")).padding(.top, 8)
                used(projects)
                let numbers = Metric.offered(by: connection.connector)
                if !numbers.isEmpty {
                    SectionLabel(String(localized: "能放上卡片")).padding(.top, 8)
                    chips(numbers)
                }
                if let connector {
                    SectionLabel(String(localized: "问问")).padding(.top, 8)
                    CardGroup {
                        fact(String(localized: "发给模型"), connector.sendsToModel)
                        RowDivider()
                        fact(String(localized: "改动"), connector.writes.map { String(localized: "\($0)，每次都先问你") } ?? String(localized: "只读"))
                    }
                }
                Button(role: .destructive) { removing = true } label: {
                    Text("移除这个连接")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.bad)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .overlay(Capsule().strokeBorder(Palette.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 20)
                .accessibilityIdentifier("removeConnection")
            }
            .padding(16)
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("移除这个连接？", isPresented: $removing, titleVisibility: .visible) {
            Button("移除 \(connection.title)", role: .destructive) {
                model.remove(connection: connection)
                dismiss()
            }
        } message: {
            Text(projects.isEmpty ? String(localized: "密钥会从这台手机上删除。") : String(localized: "有 \(projects.count) 个项目在用它。") + String(localized: "移除后这些项目会断开 \(connection.connector.displayName)。密钥会从这台手机上删除。"))
        }
        .sheet(item: $reconnecting) { project in ReconnectSheet(project: project, platform: connection.connector) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            PlatformLogo(platform: connection.connector, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: connection.title)
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                Text(verbatim: [connection.connector.displayName, connection.subtitle].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    /// Turned away by the service: signing in again, through the first project that reads with it.
    private func signIn(_ project: Project) -> some View {
        HStack(spacing: 12) {
            SignInMark()
            Spacer(minLength: 8)
            Button("重新登录") { reconnecting = project }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(Palette.ink, in: Capsule())
                .buttonStyle(.plain)
                .accessibilityIdentifier("reconnect")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
        .background(Palette.warnSoft, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder
    private func used(_ projects: [Project]) -> some View {
        if projects.isEmpty {
            Text("还没有项目在用。")
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .padding(.horizontal, 6)
        } else {
            CardGroup {
                ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { RowDivider() }
                    NavigationLink(value: SettingsRoute.project(project.id)) {
                        HStack(spacing: 12) {
                            ProjectBadge(project: project, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: project.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                                // What it reads there (a PostHog project, an app, a package), unless named like the project.
                                let resources = project.links.filter { $0.connectionId == connection.id && $0.name != project.name }.map(\.name)
                                if !resources.isEmpty {
                                    Text(verbatim: resources.joined(separator: " · "))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.ink2)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.forward").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.faint)
                        }
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func chips(_ numbers: [Metric]) -> some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(numbers, id: \.self) { metric in
                Text(verbatim: metric.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Palette.card, in: Capsule())
            }
        }
        .padding(.horizontal, 2)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink2)
            Text(value).font(.system(size: 15)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "● 要重新登录", in the warning colour.
private struct SignInMark: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Palette.warn).frame(width: 7, height: 7)
            Text("要重新登录").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.warn)
        }
    }
}
