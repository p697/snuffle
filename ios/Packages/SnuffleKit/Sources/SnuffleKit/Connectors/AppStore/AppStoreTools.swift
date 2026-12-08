import Foundation

/// 问问 reads the App Store's ratings and the reviews the phone keeps (`ReviewsTool`, shared with Google Play).
extension AppStoreConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(ReviewsTool()), ToolSpec(AppReleaseTool())] }
}

struct AppReleaseTool: SourceTool {
    let name = "app_store_release"
    let summary = "Latest authenticated iOS version and App Review state from App Store Connect. Use for submission or approval status."
    let parameters: [ToolParameter] = []
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(arguments: "`project`", result: "Newest iOS version, App Store Connect state and read time. A null state means no current state was returned.")
    func offered(to project: Project) -> Bool { project.appStore?.connectionId != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) {}
    func title(_ arguments: Void, project: Project?) -> String { "App Store Connect" }
    func source(_ arguments: Void, project: Project?) -> ConnectorID? { .appStore }

    func live(_ arguments: Void, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.appStore, let connection = link.connectionId else {
            return AskRun.notAvailable(.appStore, "Connect App Store Connect to read review state.")
        }
        let now = provider.now()
        if let listing = cache.listings[project.id]?.appStore, let readAt = listing.releaseReadAt,
           (0..<StoreListing.readInterval).contains(now.timeIntervalSince(readAt)) {
            return output(listing.release, readAt: readAt)
        }
        do {
            return output(try await provider.appStore(connection).release(appId: link.appId), readAt: now)
        } catch { return AskRun.failed(.appStore, error) }
    }

    func demo(_ arguments: Void, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        let listing = world.held(project, cache: cache).listings[project.id]?.appStore
        return output(listing?.release, readAt: world.now)
    }

    private func output(_ release: AppRelease?, readAt: Date) -> AskOutcome {
        AskOutcome(json: .obj(["source": "app_store_connect", "platform": "iOS", "version": release.map { .string($0.version) } ?? .null,
                               "state": release.map { .string($0.state.rawValue) } ?? .null, "readAt": .string(ISO8601DateFormatter().string(from: readAt))]), source: .appStore)
    }
}
