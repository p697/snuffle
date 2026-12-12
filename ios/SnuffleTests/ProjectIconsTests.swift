import SnuffleKit
import UIKit
import XCTest
@testable import Snuffle

@MainActor
final class ProjectIconsTests: XCTestCase {
    func testMenuBadgeLoadsSavedArtworkBeforeRenderingAndFallsBackForMissingVersions() async throws {
        var project = Project(name: "Notes", tint: .ink)
        defer { SharedContainer.removeProjectIcons(project.id) }
        let fallback = await ProjectBadge.menuImage(for: project, scheme: .light, scale: 3)
        let tile = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        try ProjectIcons.write(XCTUnwrap(tile.jpegData(compressionQuality: 1)), for: project.id, version: 1)
        project.iconVersion = 1
        let artwork = await ProjectBadge.menuImage(for: project, scheme: .light, scale: 3)
        let image = try XCTUnwrap(artwork)
        XCTAssertEqual(image.renderingMode, .alwaysOriginal)
        XCTAssertEqual(image.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(image.cgImage?.width, 72)
        XCTAssertNotEqual(image.pngData(), try XCTUnwrap(fallback).pngData())
        project.iconVersion = 2
        let missing = await ProjectBadge.menuImage(for: project, scheme: .light, scale: 3)
        XCTAssertEqual(try XCTUnwrap(missing).pngData(), fallback?.pngData())
    }

    func testConcurrentBadgesShareOneDecodedVersion() async throws {
        let project = Project(name: "Example", tint: .ink)
        let key = ProjectIcons.Key(projectId: project.id, version: 1)
        defer { SharedContainer.removeProjectIcons(project.id) }

        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        try ProjectIcons.write(XCTUnwrap(image.jpegData(compressionQuality: 1)), for: project.id, version: key.version)
        XCTAssertNil(ProjectIcons.cached(key))
        async let first = ProjectIcons.load(key)
        async let second = ProjectIcons.load(key)
        let (one, two) = await (first, second)
        let decoded = try XCTUnwrap(one)
        XCTAssertTrue(decoded === two)
        XCTAssertTrue(decoded === ProjectIcons.cached(key))

        let missing = await ProjectIcons.load(.init(projectId: project.id, version: 2))
        XCTAssertNil(missing)
        let staged = try XCTUnwrap(ProjectIcons.stage(image, for: project))
        XCTAssertEqual(staged.version, key.version)
        let replacement = await ProjectIcons.load(key)
        XCTAssertNotNil(replacement)
        XCTAssertFalse(decoded === replacement)
    }

    func testAutoAdoptsAppStoreIconForExistingProjectAndRespectsCustomization() async throws {
        let png = try XCTUnwrap(Self.samplePNG())
        let http = Self.mockHTTP { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "itunes.apple.com" {
                let json = #"{"resultCount":1,"results":[{"wrapperType":"software","trackId":42,"trackName":"Snuffle","bundleId":"ai.snuffle.app","artworkUrl512":"https://cdn.example/appstore.png"}]}"#
                return (200, Data(json.utf8))
            }
            if url.absoluteString == "https://cdn.example/appstore.png" {
                return (200, png)
            }
            return (404, Data())
        }

        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let savedDemo = model.settings.demoMode
        model.update { $0.demoMode = false }

        let project = Project(
            name: "Snuffle",
            tint: .ink,
            posthog: PostHogLink(connectionId: UUID(), projectId: 1, projectName: "Snuffle", timeZone: "UTC"),
            appStore: AppStoreLink(connectionId: nil, appId: "42", appName: "Snuffle", bundleId: "ai.snuffle.app", countries: ["us"])
        )
        defer {
            model.delete(project: project)
            model.update { $0.demoMode = savedDemo }
            SharedContainer.removeProjectIcons(project.id)
        }
        model.save(project: project)

        let task = try XCTUnwrap(model.adoptStoreIcon(for: project.id, from: .appStore(appId: "42", countries: ["us"]), http: http))
        await task.value

        let adopted = try XCTUnwrap(model.workspace.projects.first { $0.id == project.id })
        XCTAssertEqual(adopted.iconVersion, 1)
        XCTAssertFalse(adopted.iconCustomized)

        // Already has an icon: connecting another store does not replace it.
        var withPlay = adopted
        withPlay.googlePlay = GooglePlayLink(connectionId: UUID(), packageName: "ai.snuffle.app")
        model.save(project: withPlay)
        XCTAssertNil(model.adoptStoreIcon(for: project.id, from: .googlePlay(packageName: "ai.snuffle.app"), http: http))

        // Explicitly reverting to the monogram also prevents automatic overwrite later.
        var monogram = withPlay
        monogram.iconVersion = nil
        monogram.iconCustomized = true
        model.save(project: monogram)
        XCTAssertNil(model.adoptStoreIcon(for: project.id, from: .appStore(appId: "42", countries: ["us"]), http: http))
    }

    func testAutoAdoptsGooglePlayIconForExistingProject() async throws {
        let png = try XCTUnwrap(Self.samplePNG())
        let http = Self.mockHTTP { request in
            let url = try XCTUnwrap(request.url)
            if url.host == "play.google.com" {
                let html = #"<img src="https://play-lh.googleusercontent.com/icon=w240-h480" srcset="https://play-lh.googleusercontent.com/icon=w480-h960 2x" alt="Icon image" itemprop="image" />"#
                return (200, Data(html.utf8))
            }
            if url.absoluteString == "https://play-lh.googleusercontent.com/icon=w480-h960" {
                return (200, png)
            }
            return (404, Data())
        }

        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let savedDemo = model.settings.demoMode
        model.update { $0.demoMode = false }

        let project = Project(
            name: "Android App",
            tint: .ocean,
            googlePlay: GooglePlayLink(connectionId: UUID(), packageName: "ai.snuffle.android")
        )
        defer {
            model.delete(project: project)
            model.update { $0.demoMode = savedDemo }
            SharedContainer.removeProjectIcons(project.id)
        }
        model.save(project: project)

        let task = try XCTUnwrap(model.adoptStoreIcon(for: project.id, from: .googlePlay(packageName: "ai.snuffle.android"), http: http))
        await task.value

        let adopted = try XCTUnwrap(model.workspace.projects.first { $0.id == project.id })
        XCTAssertEqual(adopted.iconVersion, 1)
    }

    private static func samplePNG() -> Data? {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        return image.pngData()
    }

    private static func mockHTTP(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> HTTPClient {
        IconMockURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [IconMockURLProtocol.self]
        return HTTPClient(session: URLSession(configuration: config))
    }
}

private final class IconMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
