import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture in a pull request or issue (a screenshot, a design) that an answer may show. The model never sees it
/// or its address: a result says "[image 2]" where it was, and the phone fetches it with the person's own sign-in.
public struct AskImage: Hashable, Sendable {
    /// Where it was read: Linear's uploads need the connection's token, GitHub's come signed in its HTML.
    public var source: ConnectorID
    public var connectionId: UUID?
    public var url: URL

    public init(source: ConnectorID, connectionId: UUID?, url: URL) {
        self.source = source
        self.connectionId = connectionId
        self.url = url
    }

    /// As `AskItems` and an answer keep it: "linear|<connection>|https://…".
    public var id: String {
        "\(source.rawValue)|\(connectionId?.uuidString ?? "")|\(url.absoluteString)"
    }

    public init?(id: String) {
        let parts = id.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let url = URL(string: String(parts[2])), url.scheme == "https" else { return nil }
        self.init(source: ConnectorID(rawValue: String(parts[0])), connectionId: UUID(uuidString: String(parts[1])), url: url)
    }

    /// Whether the token of `source` goes with the request: only to the host that serves that service's uploads.
    var needsToken: Bool {
        source == .linear && url.host()?.lowercased() == "uploads.linear.app"
    }

    /// At most this many under an answer.
    static let limit = 4
}

/// Pictures in what the work tools read (`AskWork`): Markdown images, which GitHub's text gets from its HTML.
enum AskPictures {
    /// `![alt](https://…)`, with an optional title.
    static var pattern: Regex<(Substring, Substring)> { /!\[[^\]\n]*\]\(\s*<?(https:\/\/[^\s)>]+)>?(?:\s+"[^"]*")?\s*\)/ }

    /// The text with every picture as "[image]", for lists that name no picture.
    static func unnamed(_ text: String) -> String {
        text.replacing(pattern, with: "[image]")
    }

    /// The text with each picture as "[image n]", numbered on from `images`, which gets their addresses.
    static func numbered(_ text: String, into images: inout [URL]) -> String {
        var found = images
        let text = text.replacing(pattern) { match in
            guard let url = URL(string: String(match.output.1)) else { return "" }
            if let index = found.firstIndex(of: url) { return "[image \(index + 1)]" }
            found.append(url)
            return "[image \(found.count)]"
        }
        images = found
        return text
    }

    /// The images of an HTML body (GitHub's `bodyHTML`) as Markdown to put after its text, which loses them: uploads
    /// only, not badges, emoji or avatars.
    static func markdown(fromHTML html: String?) -> String {
        guard let html else { return "" }
        var urls: [String] = []
        for match in html.matches(of: /<img\b[^>]*?\ssrc="([^"]+)"[^>]*>/) {
            let src = String(match.output.1).replacing("&amp;", with: "&")
            guard let url = URL(string: src), url.scheme == "https", let host = url.host()?.lowercased() else { continue }
            let upload = host == "private-user-images.githubusercontent.com" || host == "user-images.githubusercontent.com"
                || (host == "github.com" && url.path().hasPrefix("/user-attachments/assets/"))
            if upload, !urls.contains(src) { urls.append(src) }
        }
        return urls.map { "![](\($0))" }.joined(separator: " ")
    }

    // MARK: Keeping

    /// Largest side of a picture as the phone keeps it.
    static let maxPixels = 2_048
    /// A download past this is not a picture worth showing.
    public static let maxBytes = 25 * 1_024 * 1_024

    /// The picture as the phone keeps it: JPEG (PNG when it has transparency), no larger than `maxPixels`; nil when
    /// `data` is not an image.
    public static func kept(_ data: Data) -> Data? {
        guard data.count <= maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let output = NSMutableData()
        let type = (alpha ? UTType.png : UTType.jpeg).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, alpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

extension LiveProvider {
    /// The picture `image` names, as the phone keeps it (`AskPictures.kept`). Linear's uploads go with the
    /// connection's token; anything else is fetched without one.
    public func image(_ image: AskImage) async throws -> Data {
        let request = URLRequest(url: image.url, timeoutInterval: 30)
        let data: Data
        if image.needsToken {
            guard let connectionId = image.connectionId else { throw SourceError.missingCredential(.linear) }
            data = try await tokens.withLinear(connectionId, http: http) { client in
                try await client.http.send(client.authorized(request), connector: .linear)
            }
        } else {
            data = try await http.send(request, connector: image.source)
        }
        guard let kept = AskPictures.kept(data) else { throw SourceError.invalidResponse(image.source, "not an image") }
        return kept
    }
}
