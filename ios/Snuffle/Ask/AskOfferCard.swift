import SnuffleKit
import SwiftUI

/// A button 问问 put under its answer for what only the person can do (`AppOffer`): connect a service, sign in to one
/// again, start a project, get Pro, or open a screen. Its sheet opens right here; while the question waits on it the
/// card says so, and once it is done 问问 goes on by itself.
struct AskOfferCard: View {
    var offer: AppOffer
    var turnId: UUID
    @Environment(AskStore.self) private var ask
    @Environment(AppModel.self) private var model
    @State private var open = false

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                if let status { Text(status).font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.ink2) }
                Text(verbatim: title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                if !offer.why.isEmpty {
                    Text(verbatim: offer.why).font(.system(size: 13)).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if offer.status == .done {
                Image(systemName: "checkmark.circle.fill").font(.navIcon).foregroundStyle(Palette.ink)
            } else {
                Button(action) {
                    ask.offerOpened(offer)
                    open = true
                }
                    .buttonStyle(PillButtonStyle(filled: offer.status != .closed && offer.status != .expired))
                    .accessibilityIdentifier("askOfferAction")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(offer.status == .waiting ? Palette.ink.opacity(0.35) : Palette.line))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("askOffer")
        .sheet(isPresented: $open, onDismiss: { ask.offerClosed(offer, in: turnId) }) { sheet }
    }

    private var project: Project? { model.projects.first { $0.id == offer.projectId } }

    @ViewBuilder
    private var icon: some View {
        if let connector = offer.connector {
            PlatformLogo(platform: connector, size: 32)
        } else {
            RowIcon(symbol: symbol)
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
    private var sheet: some View {
        switch offer.kind {
        case .connect:
            if let project, let connector = offer.connector {
                AddProjectFlow(model: model, target: .project(project.id), locked: true, opening: .connect(connector))
                    .onAppear { Analytics.addProjectOpened(.ask) }
            }
        case .signIn:
            if let project, let connector = offer.connector { ReconnectSheet(project: project, platform: connector) }
        case .newProject:
            if model.canAddProject {
                AddProjectFlow(model: model, target: .newProject).onAppear { Analytics.addProjectOpened(.ask) }
            } else {
                PaywallView(reason: .projects)
            }
        case .pro:
            PaywallView(reason: .ask)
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
