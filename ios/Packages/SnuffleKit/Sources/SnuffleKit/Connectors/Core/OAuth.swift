import CryptoKit
import Foundation

/// PKCE values for one authorization attempt (RFC 7636).
public struct PKCE: Sendable, Equatable {
    public var verifier: String
    public var challenge: String
    public var state: String

    public init() {
        self.init(verifier: PKCE.random(48), state: PKCE.random(24))
    }

    public init(verifier: String, state: String) {
        self.verifier = verifier
        challenge = AppStoreConnectToken.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        self.state = state
    }

    static func random(_ count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return AppStoreConnectToken.base64URL(Data(bytes))
    }
}

enum FormBody {
    static func encode(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
        return Data(body.utf8)
    }
}
