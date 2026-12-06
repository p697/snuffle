import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// The `.p8` private key App Store Connect downloads. Declared in Info.plist so Files and AirDrop offer
    /// "用 Snuffle 打开".
    static let appStoreConnectKey = UTType(importedAs: "ai.snuffle.p8")
}

/// An App Store Connect key file: its PEM text and, from Apple's `AuthKey_<KEYID>.p8` name, the key ID.
nonisolated struct KeyFile: Equatable, Sendable {
    var pem: String
    var keyId: String?
    /// Handed over as a `snuffle://asc-key` link, the QR code an agent on the person's computer shows
    /// (`AgentKeyPrompt`), rather than as a file.
    var fromLink = false

    /// A file handed over by "Open in", or the link an agent's QR code opens; nil for anything else.
    init?(opened url: URL) {
        if url.isFileURL {
            self.init(url: url)
        } else {
            self.init(link: url)
        }
    }

    /// Reads a file chosen in the picker or handed over by "Open in"; nil when it is not a private key.
    init?(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("PRIVATE KEY") else { return nil }
        pem = text
        let name = url.deletingPathExtension().lastPathComponent
        keyId = name.hasPrefix("AuthKey_") ? String(name.dropFirst("AuthKey_".count)) : nil
    }

    /// `snuffle://asc-key?id=<KEYID>&p8=<base64 between the PEM lines>`: the key itself, so it goes from the
    /// computer's screen to the phone's camera and nowhere else.
    init?(link url: URL) {
        guard url.scheme == AgentKeyPrompt.scheme, url.host() == AgentKeyPrompt.host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value?.trimmingCharacters(in: .whitespaces), !id.isEmpty,
              let body = items.first(where: { $0.name == "p8" })?.value
        else { return nil }
        // A `+` left unencoded arrives as a space; base64url is accepted too.
        let base64 = body.filter { !$0.isNewline }
            .replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let der = Data(base64Encoded: padded), !der.isEmpty else { return nil }
        let lines = der.base64EncodedString(options: .lineLength64Characters).replacingOccurrences(of: "\r\n", with: "\n")
        pem = "-----BEGIN PRIVATE KEY-----\n\(lines)\n-----END PRIVATE KEY-----\n"
        keyId = id
        fromLink = true
    }
}
