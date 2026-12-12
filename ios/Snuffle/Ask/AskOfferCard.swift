import SnuffleKit
import SwiftUI

/// A button 问问 put under its answer for what only the person can do (`AppOffer`): connect a service, sign in to one
/// again, start a project, get Pro, or open a screen. Its sheet opens right here. While the question waits on it, it is
/// the one raised card (the cat's line says it waits); offered in passing, a strip; done, a receipt; a screen to open,
/// a strip that goes there; Pro, the one card in the accent.
struct AskOfferCard: View {
    var offer: AppOffer
    var turnId: UUID
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @State private var open = false
    @State private var session: AskOfferSession?

    var body: some View {
        Group {
            if offer.status == .done {
                HStack(spacing: 10) {
                    StateGlyph(kind: .done)
                    if let status { Text(status).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink2).fixedSize() }
                    Text(verbatim: title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2)
                }
                .stripSurface()
            } else if offer.kind == .pro {
                ProCard(line: offer.why, button: action, buttonId: "askOfferAction", go: go)
            } else if offer.kind == .open {
                Button(action: go) {
                    HStack(spacing: 10) {
                        mark(24)
                        Text(verbatim: title).font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").font(.metaIcon).foregroundStyle(Palette.mute)
                    }
                    .padding(.trailing, 6)
                    .stripSurface()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askOfferAction")
            } else if offer.status == .waiting {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        mark(32)
                        Text(verbatim: title).font(.system(size: 19, weight: .heavy)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                        if !offer.why.isEmpty {
                            Text(verbatim: offer.why).font(.system(size: 14)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button(action, action: go)
                        .buttonStyle(WideButtonStyle())
                        .accessibilityIdentifier("askOfferAction")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(raised: true)
            } else {
                // Offered in passing, or gone on without: a strip with its button.
                HStack(spacing: 10) {
                    mark(24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                        if let status {
                            Text(status).font(.system(size: 12)).foregroundStyle(Palette.mute).lineLimit(1)
                        } else if !offer.why.isEmpty {
                            Text(verbatim: offer.why).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button(action, action: go)
                        .buttonStyle(SmallButtonStyle(filled: offer.status == .shown))
                        .accessibilityIdentifier("askOfferAction")
                }
                .stripSurface()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askOffer")
        .sheet(item: presented, onDismiss: {
            if let session { ask.offerClosed(session) }
            session = nil
        }, content: sheet)
    }

    /// Pass the actual session to the sheet on its first frame. Keep it through
    /// dismissal so a reconnect can finish saving before we settle its offer.
    private var presented: Binding<AskOfferSession?> {
        Binding(get: { open ? session : nil }, set: { open = $0 != nil })
    }

    private func go() {
        guard let session = ask.offerOpened(offer, in: turnId) else { return }
        self.session = session
        open = true
    }

    private var project: Project? { model.projects.first { $0.id == offer.projectId } }

    /// The service it connects, the project it opens, or what it is.
    @ViewBuilder
    private func mark(_ size: CGFloat) -> some View {
        if let connector = offer.connector {
            PlatformLogo(platform: connector, size: size)
        } else if let project, offer.kind == .open {
            ProjectBadge(project: project, size: size)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.55, weight: .semibold)).foregroundStyle(Palette.ink).frame(width: size, height: size)
        }
    }

    private var symbol: String {
        switch offer.kind {
        case .newProject: "plus.square"
        case .pro: "sparkles"
        default:
            switch offer.screen {
            case .cardEditor: "rectangle.grid.1x2"
            case .countingEditor: "ruler"
            case .settings: "gearshape"
            case .connections: "link"
            default: "folder"
            }
        }
    }

    private var service: String { offer.connector?.displayName ?? "" }

    private var title: String {
        switch offer.kind {
        case .connect: String(localized: "给 \(project?.name ?? "") 连上 \(service)", comment: "Ask's button card under an answer: connect a service (second) to a project (first).")
        case .signIn: String(localized: "重新登录 \(service)")
        case .newProject: String(localized: "新建一个项目")
        case .pro: String(localized: "开通 Snuffle Pro")
        case .open:
            switch offer.screen {
            case .projectSettings: project?.name ?? String(localized: "项目设置")
            case .cardEditor: String(localized: "编辑卡片")
            case .countingEditor: String(localized: "口径")
            case .connections: String(localized: "连上的服务")
            default: String(localized: "设置")
            }
        }
    }

    private var action: String {
        switch offer.kind {
        case .connect: String(localized: "连接")
        case .signIn: String(localized: "登录")
        case .newProject: String(localized: "新建")
        case .pro: String(localized: "看看 Pro")
        case .open: String(localized: "打开")
        }
    }

    /// What the question is doing about it: waiting, done, or gone on without it.
    private var status: String? {
        switch offer.status {
        case .waiting: String(localized: "等你操作")
        case .done:
            switch offer.kind {
            case .connect: String(localized: "连上了")
            case .signIn: String(localized: "登录好了")
            case .newProject: String(localized: "建好了")
            default: String(localized: "开通了")
            }
        case .closed, .expired: String(localized: "还没做，随时可以点")
        case .shown: nil
        }
    }

    @ViewBuilder
    private func sheet(_ session: AskOfferSession) -> some View {
        switch offer.kind {
        case .connect:
            if let project, let connector = offer.connector {
                AddProjectFlow(model: model, target: .project(project.id), locked: true, opening: .connect(connector), didSave: session.saved)
                    .onAppear { Analytics.addProjectOpened(.ask) }
            }
        case .signIn:
            if let project, let connector = offer.connector {
                ReconnectSheet(project: project, platform: connector, didSignIn: session.signedIn)
            }
        case .newProject:
            if model.canAddProject {
                AddProjectFlow(model: model, target: .newProject, didSave: session.saved).onAppear { Analytics.addProjectOpened(.ask) }
            } else {
                PaywallView(reason: .projects)
            }
        case .pro:
            PaywallView(reason: .ask, didUpgrade: session.upgraded)
        case .open:
            screen
        }
    }

    @ViewBuilder
    private var screen: some View {
        switch offer.screen {
        case .projectSettings: if let project { ProjectEditor(project: project) }
        case .cardEditor: if let project { CardEditor(project: project) }
        case .countingEditor: if let project { CountingEditor(project: project) }
        case .connections: SettingsView(path: [.connections])
        default: SettingsView()
        }
    }
}
