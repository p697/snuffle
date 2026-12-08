import SnuffleKit
import SwiftUI

/// A request from an empty tab (收入 or 商店) to connect a platform directly to a project, or to start a new project
/// when there are none yet.
struct DirectConnectRequest: Identifiable {
    let id = UUID()
    var project: Project?
    var platform: ConnectorID
    var enablePostHogRevenue = false
}

/// Resolves which project an empty tab connects to: the chip the person tapped, else the project opened last, else the
/// first project in workspace order.
enum EmptyTabTarget {
    static func resolve(picked: UUID?, recent: UUID?, in projects: [Project]) -> Project? {
        if let picked, let match = projects.first(where: { $0.id == picked }) { return match }
        if let recent, let match = projects.first(where: { $0.id == recent }) { return match }
        return projects.first
    }
}

/// Compact sample preview card at the top of an empty tab: one headline, an "示例" pill and a miniature real-UI
/// glimpse of what the tab unlocks, sized so every connect action below stays above the fold.
struct EmptyTabPreviewCard<Content: View>: View {
    var title: LocalizedStringKey
    var accessibilitySummary: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 4)
                Text("示例")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1.2))
                    .fixedSize()
            }
            .padding(.horizontal, 2)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }
}

/// Which project the connect rows below attach to: inline chips right above the list when there are two or more
/// projects, a compact badge line when there is one, or a plain section label when there are none yet.
struct EmptyTabTargetRow: View {
    var projects: [Project]
    var selected: Project?
    var emptyLabel: String
    var identifier: String
    var pick: (UUID) -> Void

    var body: some View {
        if projects.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Text("接到")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.ink2)
                        .padding(.leading, 4)
                    ForEach(projects) { project in
                        let chosen = selected?.id == project.id
                        Button { pick(project.id) } label: {
                            HStack(spacing: 6) {
                                ProjectBadge(project: project, size: 20)
                                    .overlay {
                                        if chosen {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(Palette.paper.opacity(0.5), lineWidth: 1)
                                        }
                                    }
                                Text(verbatim: project.name).lineLimit(1)
                            }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                            .padding(.leading, 6)
                            .padding(.trailing, 12)
                            .frame(height: 36)
                            .background(chosen ? Palette.ink : Palette.card, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("\(identifier)-\(project.name)")
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -16)
            .padding(.vertical, -4)
        } else if let project = selected ?? projects.first {
            HStack(spacing: 6) {
                Text("接到")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                ProjectBadge(project: project, size: 17)
                Text(verbatim: project.name)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            SectionLabel(emptyLabel)
        }
    }
}

/// One direct-connect or instant-enable row inside an empty tab's CardGroup.
struct EmptyConnectRow: View {
    var platform: ConnectorID
    var title: String
    var tag: LocalizedStringKey?
    var subtitle: LocalizedStringKey
    var actionLabel: LocalizedStringKey
    var primary = false
    var identifier: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                PlatformLogo(platform: platform, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if let tag {
                            Text(tag)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Palette.up)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Palette.upSoft, in: Capsule())
                                .fixedSize()
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(actionLabel)
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(primary ? Palette.paper : Palette.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(primary ? Palette.ink : Palette.pill, in: Capsule())
                    .fixedSize()
            }
            .padding(.vertical, 8)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// Presents either a single compact connect sheet for an existing project or a new-project connect flow when the
/// workspace has no projects yet.
struct DirectConnectModal: View {
    var request: DirectConnectRequest
    @Environment(AppModel.self) private var model

    var body: some View {
        if let project = request.project {
            DirectConnectSheet(project: project, platform: request.platform, enablePostHogRevenue: request.enablePostHogRevenue)
        } else {
            AddProjectFlow(model: model, target: .newProject, opening: .connect(request.platform), enablePostHogRevenue: request.enablePostHogRevenue)
        }
    }
}
