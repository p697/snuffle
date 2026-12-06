import Foundation
import Testing
@testable import SnuffleKit

/// The connector core, and storage written by builds before connectors (`LegacyStorage.swift`). The fixtures were
/// encoded by the last build before connectors, so they are exactly what phones hold.
struct ConnectorTests {
    private static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json"))
    }

    @Test func everyConnectorIsRegisteredOnce() {
        let ids = Connectors.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(Connectors.all.map(\.wireName)).count == ids.count)
        #expect(ids == [.posthog, .revenueCat, .stripe, .appStore, .googlePlay, .github, .linear])
        for id in ids { #expect(Connectors[id]?.id == id && id.displayName == Connectors[id]?.name) }
        // Each connection's page says what goes to 问问's model from it.
        for connector in Connectors.all { #expect(!connector.purpose.isEmpty && !connector.sendsToModel.isEmpty) }
        let unknown = ConnectorID(rawValue: "fromANewerBuild")
        #expect(unknown.connector == nil && unknown.displayName == "fromANewerBuild")
        #expect(Connectors.ordered([unknown, .googlePlay, .posthog, .googlePlay]) == [.posthog, .googlePlay, unknown])
    }

    @Test func workspacesFromBeforeConnectorsKeepEveryLinkAndAccount() throws {
        let workspace = try JSONDecoder().decode(Workspace.self, from: Self.fixture("legacy-workspace"))
        let ph = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let rc = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let asc = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let gp = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        #expect(workspace.connections.map(\.id) == [ph, rc, asc, gp])
        #expect(workspace.connections.map(\.connector) == [.posthog, .revenueCat, .appStore, .googlePlay])
        #expect(workspace.connection(ph)?.title == "me@example.com" && workspace.connection(ph)?.subtitle == "美国区")

        let full = workspace.projects[0]
        #expect(full.connectors == [.posthog, .revenueCat, .appStore, .googlePlay])
        #expect(full.posthog == PostHogLink(connectionId: ph, projectId: 1234, projectName: "Isaac Codex", timeZone: "Asia/Shanghai", baseCurrency: "USD"))
        #expect(full.revenueCat == RevenueCatLink(connectionId: rc, projectId: "proj1a2b", projectName: "Isaac"))
        #expect(full.appStore == AppStoreLink(connectionId: asc, appId: "6400000000", appName: "Isaac Codex: TBOI Guide", bundleId: "com.example.isaac", countries: ["us", "cn"]))
        #expect(full.googlePlay == GooglePlayLink(connectionId: gp, packageName: "com.example.isaac"))
        #expect(full.metrics.revenue == .revenueCat && full.boards == [DashboardRef(id: 7, name: "Main")] && full.dashboardChecked && full.iconVersion == 3)
        #expect(full.card == CardLayout.standard(for: full))
        #expect(full.connectionIds == [ph, rc, asc, gp])
        #expect(workspace.projects(using: asc).map(\.name) == ["Isaac Codex"])

        let lone = workspace.projects[1]
        #expect(lone.connectors == [.appStore] && lone.appStore?.hasKey == false && lone.appStore?.countries == ["us"])
        #expect(lone.storesLeftOut == [.googlePlay])

        // Saved again, the workspace reads back the same in today's shape, with no field of the old one left.
        let saved = try JSONEncoder().encode(workspace)
        let reread = try JSONDecoder().decode(Workspace.self, from: saved)
        #expect(reread == workspace)
        let text = String(decoding: saved, as: UTF8.self)
        #expect(!text.contains("accountId") && !text.contains("\"accounts\"") && !text.contains("\"posthog\":{"))
    }

    @Test func credentialsFromBeforeConnectorsReadAsTheirShape() throws {
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let expected: [String: Credential] = [
            "posthogOAuth": .oauth(OAuthToken(host: "https://us.posthog.com", clientId: PostHogOAuth.clientId, accessToken: "pha_test", refreshToken: "phr_test", expiresAt: date)),
            "posthogPersonalKey": .token(APIToken(host: "https://eu.posthog.com", value: "phx_test")),
            "revenueCat": .token(APIToken(value: "sk_test")),
            "appStoreConnect": .signingKey(SigningKey(issuerId: "issuer-test", keyId: "KEYTEST", privateKeyPEM: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----")),
            "googleOAuth": .oauth(OAuthToken(clientId: "client-test", accessToken: "ya29_test", refreshToken: "1//r_test", expiresAt: date))
        ]
        for (name, credential) in expected {
            let data = try Self.fixture("legacy-credential-\(name)")
            #expect(Credential.isLegacy(data), "\(name)")
            let read = try JSONDecoder().decode(Credential.self, from: data)
            #expect(read == credential, "\(name)")
            let again = try JSONEncoder().encode(credential)
            let decoded = try JSONDecoder().decode(Credential.self, from: again)
            #expect(!Credential.isLegacy(again) && decoded == credential, "\(name)")
        }
    }

    @Test func settingsFromBeforeConnectorsKeepTheirMutedSources() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Self.fixture("legacy-settings"))
        #expect(settings.mutedSources == [.revenueCat])
    }

    @Test func aProjectBindsAnyNumberOfResourcesAndUnlinksThemTogether() {
        let connection = UUID()
        let repo = ConnectorID(rawValue: "code")
        var project = Project(name: "Lumen", tint: .ink, posthog: PostHogLink(connectionId: connection, projectId: 5, projectName: "Lumen", timeZone: "UTC"), metrics: MetricSettings(newUsers: .firstSeen, revenue: .none))
        project.cardCharts = [InsightTile(id: 1, name: "Chart", kind: .trends, query: .null, dashboard: DashboardRef(id: 1, name: "Main"))]
        project.links += [
            SourceLink(connector: repo, connectionId: connection, resourceId: "lumen/app", name: "lumen/app"),
            SourceLink(connector: repo, connectionId: connection, resourceId: "lumen/site", name: "lumen/site")
        ]
        #expect(project.links(repo).count == 2 && project.connectors == [.posthog, repo])
        #expect(project.knownNames == ["Lumen", "Lumen", "lumen/app", "lumen/site"])
        project.unlink(repo)
        #expect(project.links(repo).isEmpty && project.posthog != nil)
        project.unlink(.posthog)
        #expect(project.links.isEmpty && project.cardCharts.isEmpty, "PostHog's own cleanup ran")
    }

    @Test func typedLinksWriteInPlace() {
        let connection = UUID()
        var project = Project(name: "Lumen", tint: .ink, posthog: PostHogLink(connectionId: connection, projectId: 5, projectName: "Lumen", timeZone: "UTC"), googlePlay: GooglePlayLink(connectionId: connection, packageName: "com.lumen"))
        project.posthog?.timeZone = "Europe/Berlin"
        #expect(project.posthog?.timeZone == "Europe/Berlin" && project.connectors == [.posthog, .googlePlay])
        #expect(project.links.map(\.connector) == [.posthog, .googlePlay], "kept in its place")
        project.posthog = nil
        #expect(project.connectors == [.googlePlay])
    }

    @Test func theBrokerRenewsAStaleTokenThroughItsConnector() async throws {
        let id = UUID()
        let store = MemoryCredentialStore([id: .token(APIToken(value: "sk_test"))])
        let broker = TokenBroker(store: store)
        #expect(try await broker.revenueCatKey(id) == "sk_test")
        await #expect(throws: SourceError.missingCredential(.googlePlay)) { try await broker.withGoogle(UUID(), http: HTTPClient()) { _ in 0 } }
        // A key never needs renewing, even when asked to.
        #expect(try await broker.fresh(id, for: .revenueCat, force: true) == .token(APIToken(value: "sk_test")))
    }
}
