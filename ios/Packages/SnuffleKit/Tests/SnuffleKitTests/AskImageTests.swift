import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SnuffleKit

/// Pictures in pull requests and issues: the model reads where they were, never their addresses; the answer names
/// them; the phone fetches them with the person's own sign-in, Linear's token going only to Linear's uploads.
@Suite("Ask pictures", .serialized)
struct AskImageTests {
    let connection = UUID()

    @Test func picturesBecomePlacesTheModelCanName() {
        var found: [URL] = []
        let description = AskPictures.numbered("Four outfits:\n![image.png](https://uploads.linear.app/a/b/c) and ![](<https://uploads.linear.app/d> \"title\")", into: &found)
        #expect(description == "Four outfits:\n[image 1] and [image 2]")
        let comment = AskPictures.numbered("Same one again ![x](https://uploads.linear.app/a/b/c), a new one ![y](https://i.imgur.com/z.png)", into: &found)
        #expect(comment == "Same one again [image 1], a new one [image 3]", "numbered on, a repeated picture keeps its number")
        #expect(found.map(\.absoluteString) == ["https://uploads.linear.app/a/b/c", "https://uploads.linear.app/d", "https://i.imgur.com/z.png"])
        #expect(AskPictures.unnamed("see ![s](https://uploads.linear.app/s) here") == "see [image] here")
        #expect(AskPictures.unnamed("![no https](http://example.com/a.png)") == "![no https](http://example.com/a.png)", "only https is a picture to fetch")
    }

    @Test func gitHubPicturesComeFromItsHTML() {
        let html = #"""
        <p>Before <img src="https://github.githubassets.com/images/icons/emoji/unicode/1f389.png" class="emoji"></p>
        <p><a href="x"><img alt="CI" src="https://camo.githubusercontent.com/badge.svg"></a></p>
        <p><img width="300" alt="after" src="https://private-user-images.githubusercontent.com/1/2.png?jwt=abc&amp;x=1"></p>
        <img src="https://github.com/user-attachments/assets/5f1e">
        <img src="https://github.com/user-attachments/assets/5f1e">
        """#
        #expect(AskPictures.markdown(fromHTML: html) == "![](https://private-user-images.githubusercontent.com/1/2.png?jwt=abc&x=1) ![](https://github.com/user-attachments/assets/5f1e)")
        #expect(GitHubClient.withPictures("Fixes the crash.", html: html)?.hasPrefix("Fixes the crash.\n![](") == true)
        #expect(GitHubClient.withPictures("Text only", html: "<p>Text only</p>") == "Text only")
    }

    @Test func detailNumbersPicturesAndListsThem() throws {
        let project = Project(name: "YouMind", tint: .coral)
        var detail = WorkDetail(item: WorkItem(
            source: .linear, kind: .issue, place: "YouMind", ref: "YOU-42251", title: "Christmas outfit",
            text: "Spread the word ![image.png](https://uploads.linear.app/o/1)"
        ))
        detail.comments = [
            .init(date: nil, text: "Four styles ![image.png](https://uploads.linear.app/o/2)"),
            .init(date: nil, text: "2, 3 and 4 are good")
        ]
        let outcome = AskWork.detail(project: project, detail, connectionId: connection)
        let text = outcome.json.text
        #expect(text.contains("Spread the word [image 1]") && text.contains("Four styles [image 2]"))
        #expect(!text.contains("uploads.linear.app"), "the model never gets a picture's address")
        let items = try #require(outcome.items)
        #expect(items.kind == .image)
        let images = items.ids.compactMap(AskImage.init(id:))
        #expect(images.map(\.url.absoluteString) == ["https://uploads.linear.app/o/1", "https://uploads.linear.app/o/2"])
        #expect(images.allSatisfy { $0.connectionId == connection && $0.source == .linear })

        detail.item.text = "No pictures"
        detail.comments = []
        #expect(AskWork.detail(project: project, detail).items == nil)
    }

    @Test func idsKeepWhereAPictureIsFrom() {
        let linear = AskImage(source: .linear, connectionId: connection, url: URL(string: "https://uploads.linear.app/a/b?x=1|2")!)
        #expect(AskImage(id: linear.id) == linear)
        #expect(linear.needsToken)
        #expect(!AskImage(source: .linear, connectionId: connection, url: URL(string: "https://i.imgur.com/x.png")!).needsToken, "the token goes to Linear only")
        #expect(!AskImage(source: .github, connectionId: nil, url: URL(string: "https://uploads.linear.app/a")!).needsToken)
        #expect(AskImage(id: "linear||http://uploads.linear.app/a") == nil && AskImage(id: "nonsense") == nil)
    }

    @Test func theAnswerShowsOnlyPicturesAResultListed() throws {
        let answer = try #require(AskAnswer.read(#"{"answer":"评论里有四款。","cards":[],"charts":[],"reviews":[],"images":["r1.2","r1.2","r1.9","r1.1","r1.3","r1.4","r1.5"],"followUps":[],"links":[]}"#, pages: [:]))
        #expect(answer.images == ["r1.2", "r1.9", "r1.1", "r1.3"], "at most four, each once")
        let listed = ["r1.1": "linear||https://uploads.linear.app/1", "r1.2": "linear||https://uploads.linear.app/2", "r1.3": "linear||https://uploads.linear.app/3"]
        #expect(answer.verified(outputs: [:], context: "{}", images: listed).images == ["linear||https://uploads.linear.app/2", "linear||https://uploads.linear.app/1", "linear||https://uploads.linear.app/3"])
        let old = try JSONDecoder().decode(AskAnswer.self, from: Data(#"{"answer":"旧的","cards":[],"charts":[],"reviews":[],"followUps":[],"links":[],"mood":"calm"}"#.utf8))
        #expect(old.images.isEmpty, "answers kept before pictures still open")
    }

    @Test func picturesAreKeptSmall() throws {
        let kept = try #require(AskPictures.kept(Self.png(width: 4_000, height: 1_000)))
        let source = try #require(CGImageSourceCreateWithData(kept as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 2_048 && properties[kCGImagePropertyPixelHeight] as? Int == 512)
        #expect(AskPictures.kept(Data("<html>not found</html>".utf8)) == nil)
    }

    @Test func linearTokenGoesOnlyToItsUploads() async throws {
        let png = Self.png(width: 40, height: 20)
        PictureStub.reset(png)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PictureStub.self]
        let http = HTTPClient(session: URLSession(configuration: configuration))
        let store = MemoryCredentialStore([connection: .oauth(OAuthToken(clientId: "c", accessToken: "lin_test", refreshToken: "r", expiresAt: .distantFuture))])
        let provider = LiveProvider(tokens: TokenBroker(store: store, http: http), http: http)

        _ = try await provider.image(AskImage(source: .linear, connectionId: connection, url: URL(string: "https://uploads.linear.app/o/1")!))
        _ = try await provider.image(AskImage(source: .linear, connectionId: connection, url: URL(string: "https://i.imgur.com/x.png")!))
        let seen = PictureStub.seen()
        #expect(seen.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer lin_test", nil])

        PictureStub.reset(Data("{}".utf8))
        await #expect(throws: SourceError.self) {
            try await provider.image(AskImage(source: .github, connectionId: nil, url: URL(string: "https://github.com/user-attachments/assets/1")!))
        }
    }

    static func png(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

/// Answers every request with the same bytes, and keeps the requests.
final class PictureStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset(_ body: Data) {
        lock.withLock {
            self.body = body
            requests = []
        }
    }

    static func seen() -> [URLRequest] { lock.withLock { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.lock.withLock {
            Self.requests.append(request)
            return Self.body
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
