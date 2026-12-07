import SnuffleKit
import SwiftUI

/// The project being connected, shared by every page of one connect flow, plus what each platform returned so a
/// later page (the picker, the "项目建好了" summary) does not ask again.
@MainActor
@Observable
final class ConnectSession {
    var project: Project
    /// The saved project as it was before this flow, for one more source; nil when adding a project.
    let original: Project?
    var isNewProject: Bool { original == nil }
    var expandedSource: ConnectorID?
    var upgradingStore = false
    var postHogConnection: Connection?
    var postHogProjects: [PostHogProject] = []
    var revenueCatProjects: [RevenueCatProject] = []
    var appStoreApps: [AppStoreApp] = []
    var googleApps: [GooglePlayApp] = []
    /// Platforms whose only saved account was already used without asking, so going back lets the person choose.
    @ObservationIgnored private var usedOnlyAccount: Set<ConnectorID> = []
    /// Signing in again (for more access, or after the service turned the account away): never the saved account.
    @ObservationIgnored var signsInAgain = false
    /// The App Store icon fetched for a new project: shown at once, written to disk only when the project is saved.
    @ObservationIgnored private var icon: (version: Int, data: Data)?
    @ObservationIgnored private var iconTask: Task<Void, Never>?

    init(project: Project, isNewProject: Bool) {
        self.project = project
        original = isNewProject ? nil : project
    }

    /// The one account signed in on `platform` that still works, to use without asking; only the first time a flow
    /// asks, so coming back to a page shows the accounts and the way to sign in with another.
    func onlySavedAccount(_ platform: ConnectorID, in model: AppModel) -> Connection? {
        guard !signsInAgain, usedOnlyAccount.insert(platform).inserted else { return nil }
        let accounts = model.workspace.connections.filter { $0.connector == platform }
        guard accounts.count == 1, let only = accounts.first, !model.needsSignIn(only) else { return nil }
        return only
    }

    /// Records one attempt to sign in to or verify a platform account.
    func track(_ platform: ConnectorID, _ method: Analytics.ConnectMethod, _ outcome: Analytics.ConnectOutcome) {
        Analytics.sourceConnectResolved(platform, method: method, newProject: isNewProject, outcome: outcome)
    }

    /// The project as it will be saved. Its card follows the sources connected so far, unless the person already
    /// changed the card of a saved project.
    var finished: Project {
        var finished = project
        if original.map({ $0.card == CardLayout.standard(for: $0) }) ?? true {
            finished.card = CardLayout.standard(for: finished)
        }
        return finished
    }

    /// A copy of the project reading only `connector`, to show what that one source returns right after connecting.
    func probe(_ connector: ConnectorID) -> Project {
        var copy = project
        copy.links = project.links(connector)
        return copy
    }

    /// Names the product is known by so far, to find the same product on the next platform.
    var knownNames: [String] { project.knownNames }

    /// The candidate that is obviously this product: the one whose name matches a known name, or the only one when
    /// nothing is known yet. A lone candidate that matches nothing is asked about, so a key or account that only
    /// sees another product (a RevenueCat key belongs to one project) never links that product silently.
    func obvious<Item>(_ items: [Item], names: (Item) -> [String]) -> Item? {
        if knownNames.allSatisfy({ Project.comparable($0).isEmpty }) { return items.count == 1 ? items[0] : nil }
        let matches = named(items, names: names)
        return matches.count == 1 ? matches[0] : nil
    }

    /// The candidates with a name that contains a known name or is contained in one, ignoring case, spaces and
    /// punctuation: "lumen-ios" and "Lumen" for Lumen Notes.
    func named<Item>(_ items: [Item], names: (Item) -> [String]) -> [Item] {
        let known = knownNames.map(Project.comparable).filter { !$0.isEmpty }
        return items.filter { item in
            names(item).map(Project.comparable).filter { !$0.isEmpty }.contains { name in
                known.contains { name.contains($0) || $0.contains(name) }
            }
        }
    }

    /// The candidates no other saved project reads, so linking on its own never makes a second project for a source.
    func free<Item>(_ items: [Item], _ platform: ConnectorID, id: (Item) -> String, in workspace: Workspace) -> [Item] {
        items.filter { addedAs(platform, id: id($0), in: workspace) == nil }
    }

    /// Renew the original project even when its account now contains other projects.
    func automaticPostHogProject(in workspace: Workspace) -> PostHogProject? {
        if signsInAgain, let current = original?.posthog {
            return postHogProjects.first { $0.id == current.projectId }
        }
        return postHogProjects.count == 1 ? free(postHogProjects, .posthog, id: { String($0.id) }, in: workspace).first : nil
    }

    /// Names a new project after a store listing, without its tagline.
    func name(fromStore listing: String) {
        if project.name.isEmpty { project.name = Project.shortName(listing) }
    }

    /// Uses the App Store icon as a new project's picture unless the person chose one. Without a URL at hand (an app
    /// listed by a key) the app is looked up by its id in the phone's storefront, then the US one.
    func adoptIcon(_ url: URL?, appId: String) {
        guard isNewProject else { return }
        iconTask?.cancel()
        iconTask = Task {
            var found = url
            if found == nil {
                for country in [Locale.current.region?.identifier.lowercased(), "us"].compactMap({ $0 }) {
                    if let icon = try? await PublicAppStoreClient().lookup(appId: appId, country: country)?.icon {
                        found = icon
                        break
                    }
                }
            }
            guard let found, let (data, _) = try? await URLSession.shared.data(from: found), let image = UIImage(data: data),
                  !Task.isCancelled, project.appStore?.appId == appId, project.iconVersion == icon?.version,
                  let staged = ProjectIcons.stage(image, for: project) else { return }
            icon = staged
            project.iconVersion = staged.version
        }
    }

    /// Writes the fetched icon when the project is saved with it.
    func keepIcon() {
        iconTask?.cancel()
        guard let icon, project.iconVersion == icon.version else { return }
        if (try? ProjectIcons.write(icon.data, for: project.id, version: icon.version)) == nil { project.iconVersion = nil }
    }

    /// The project went into another one: its icon is not needed.
    func dropIcon() {
        iconTask?.cancel()
        icon = nil
    }
}
