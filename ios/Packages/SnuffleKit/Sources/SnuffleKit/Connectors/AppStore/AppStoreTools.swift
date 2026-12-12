import Foundation

/// 问问 reads the App Store's ratings and the reviews the phone keeps (`ReviewsTool`, shared with Google Play).
extension AppStoreConnector: ProvidesTools {
    public var tools: [ToolSpec] { [ToolSpec(ReviewsTool()), ToolSpec(AppReleaseTool())] }
}

struct AppReleaseTool: SourceTool {
    let name = "app_store_release"
    let summary = "Compare the observed iOS storefront version with the newest App Store Connect submission and review state. Use for release and upgrade questions. Neither proves which version people installed."
    let parameters: [ToolParameter] = []
    let shapes: [ToolResultShape] = []
    let doc = ToolDoc(arguments: "`project`", result: "Latest authenticated iOS version, App Store Connect state and read time when available. The public storefront observation has a separate version, territory, release date, read time and freshness. A null state is unknown.")
    func offered(to project: Project) -> Bool { project.appStore != nil }
    func arguments(_ read: ToolArguments) throws(ToolInvalid) {}
    func title(_ arguments: Void, project: Project?) -> String { project?.appStore?.connectionId == nil ? "App Store" : "App Store Connect" }
    func source(_ arguments: Void, project: Project?) -> ConnectorID? { .appStore }

    func live(_ arguments: Void, project: Project, provider: LiveProvider, cache: RefreshCache) async throws(ToolInvalid) -> AskOutcome {
        guard let link = project.appStore else {
            return AskRun.notAvailable(.appStore, "This project has no App Store connected.")
        }
        let now = provider.now()
        let listing = cache.listings[project.id]?.appStore
        guard let connection = link.connectionId else {
            return output(listing, now: now, reviewError: "not_connected")
        }
        if let readAt = listing?.releaseReadAt,
           (0..<StoreListing.readInterval).contains(now.timeIntervalSince(readAt)) {
            return output(listing, now: now, release: listing?.release, readAt: readAt)
        }
        do {
            let release = try await provider.appStore(connection).release(appId: link.appId)
            return output(listing, now: now, release: release, readAt: now)
        } catch {
            let failed = AskRun.failed(.appStore, error)
            guard listing?.hasFreshVersion(at: now) == true else { return failed }
            return output(listing, now: now, reviewError: failed.json["error"])
        }
    }

    func demo(_ arguments: Void, project: Project, world: AskDemo, cache: RefreshCache) throws(ToolInvalid) -> AskOutcome {
        guard let link = project.appStore else { return AskRun.notAvailable(.appStore, "This project has no App Store connected.") }
        let listing = world.held(project, cache: cache).listings[project.id]?.appStore
        guard link.connectionId != nil else { return output(listing, now: world.now, reviewError: "not_connected") }
        return output(listing, now: world.now, release: listing?.release, readAt: listing?.releaseReadAt)
    }

    private func output(_ listing: StoreListing?, now: Date, release: AppRelease? = nil, readAt: Date? = nil, reviewError: AskJSON? = nil) -> AskOutcome {
        let iso = ISO8601DateFormatter()
        func stamp(_ date: Date) -> AskJSON { .string(iso.string(from: date)) }
        let storefront = listing.flatMap { listing in
            listing.version.map { version in
                AskJSON.obj([
                    "version": .string(version), "country": listing.versionCountry.map { .string($0.uppercased()) },
                    "releasedAt": listing.updated.map(stamp), "readAt": listing.versionReadAt.map(stamp),
                    "fresh": .bool(listing.hasFreshVersion(at: now))
                ])
            }
        }
        return AskOutcome(json: .obj([
            "source": reviewError == nil ? "app_store_connect" : "app_store", "platform": "iOS",
            "version": release.map { .string($0.version) } ?? .null, "state": release.map { .string($0.state.rawValue) } ?? .null,
            "readAt": readAt.map(stamp), "reviewError": reviewError, "storefront": storefront ?? .null
        ]), source: .appStore)
    }
}
