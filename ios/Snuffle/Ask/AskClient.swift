import CryptoKit
import DeviceCheck
import Foundation
import SnuffleKit

/// What the person may still ask (`server/PROTOCOL.md`, "Account").
nonisolated struct AskAccount: Codable, Hashable, Sendable {
    enum Plan: String, Codable { case free, subscription, lifetime }
    enum State: String, Codable { case ok, low, out }
    struct Trial: Codable, Hashable, Sendable { var used: Int; var limit: Int }
    struct Allowance: Codable, Hashable, Sendable { var used: Int; var limit: Int; var resetsAt: Date? }
    struct Packs: Codable, Hashable, Sendable { var left: Int }

    var plan: Plan
    var trial: Trial
    var allowance: Allowance?
    var packs: Packs
    /// Free test packs left this month while packs are not on sale; nil while they are off.
    var testPacks: Packs?
    var state: State
    var level: Double
    var redeemed: [String]?

    var trialLeft: Int { max(0, trial.limit - trial.used) }
    /// Free and still trying: the dots instead of the bar.
    var onTrial: Bool { plan == .free && packs.left == 0 }
}

/// Why a question stopped without an answer. Server codes (`PROTOCOL.md`) plus the app's own `offline` and
/// `interrupted`.
nonisolated struct AskFailure: Error, Codable, Hashable, Sendable {
    var code: String
    var message: String?

    static let offline = AskFailure(code: "offline")
    static let interrupted = AskFailure(code: "interrupted")
    static let model = AskFailure(code: "model")
}

nonisolated enum AskEvent: Sendable {
    case progress(kind: String, query: String?)
    case delta(String)
    case tools([AskToolCall], state: String)
    case answer(AskAnswer)
    case done(AskAccount?)
    case failed(AskFailure)
}

/// Talks to snuffle.ai's ask endpoints. Every request names this install and, where App Attest works (not in the
/// simulator), proves it comes from the real app.
@MainActor
final class AskClient {
    let base: URL
    private let identity = AskIdentity()
    private let session: URLSession

    nonisolated static let toolset = 1

    init(base: URL = AskClient.defaultBase) {
        self.base = base
        let configuration = URLSessionConfiguration.default
        // Seconds without a byte: a model call can think for a while before its first one.
        configuration.timeoutIntervalForRequest = 90
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    static var defaultBase: URL {
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: "askServer"), let url = URL(string: override) { return url }
        #endif
        let value = Bundle.main.object(forInfoDictionaryKey: "SnuffleAPIURL") as? String
        return value.flatMap(URL.init(string:)) ?? URL(string: "https://snuffle.ai")!
    }

    var installId: UUID { identity.installId }

    // MARK: Account

    func account(entitlement: String?, packs: [String]) async throws -> AskAccount {
        struct Body: Encodable { var entitlement: String?; var packs: [String] }
        let data = try await send("api/v1/ask/account", Body(entitlement: entitlement, packs: packs))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    /// Stops a question on the server, which gives its unit back now. Between steps, while the phone runs tools, no
    /// stream is open for the server to see close.
    func stop(questionId: String, entitlement: String?) async throws -> AskAccount {
        struct Body: Encodable { var questionId: String; var entitlement: String? }
        let data = try await send("api/v1/ask/stop", Body(questionId: questionId, entitlement: entitlement))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    /// Takes a free test pack (`PROTOCOL.md`, "Test packs"): only while the server offers them and only from a build
    /// that is not from the App Store.
    func testPack(entitlement: String?) async throws -> AskAccount {
        struct Body: Encodable { var entitlement: String? }
        let data = try await send("api/v1/ask/test-pack", Body(entitlement: entitlement))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    // MARK: Asking

    nonisolated struct Turn: Encodable, Sendable {
        var question: String
        var answer: String
    }

    nonisolated struct Start: Encodable, Sendable {
        var questionId: String
        var entitlement: String?
        var toolset = AskClient.toolset
        var question: String
        var history: [Turn]
        var context: String
        var locale: String
        var timeZone: String
    }

    nonisolated struct Output: Codable, Hashable, Sendable {
        var callId: String
        var output: String
    }

    nonisolated struct Continue: Encodable, Sendable {
        var questionId: String
        var entitlement: String?
        var toolset = AskClient.toolset
        var state: String
        var outputs: [Output]
    }

    /// The events of one step of a question: a start or a continue. The stream ends after `tools`, `done` or
    /// `failed`; cancelling the consuming task closes the connection, which the server takes as a stop.
    func ask(_ body: some Encodable) -> AsyncThrowingStream<AskEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    let bytes = try await self.open("api/v1/ask", body)
                    var event: String?
                    for try await line in bytes.lines {
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                            if let parsed = Self.event(event ?? "message", data) { continuation.yield(parsed) }
                            event = nil
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func event(_ name: String, _ data: Data) -> AskEvent? {
        let json = try? decoder.decode(JSONValue.self, from: data)
        switch name {
        case "progress":
            return .progress(kind: json?["kind"]?.string ?? "thinking", query: json?["query"]?.string)
        case "delta":
            return json?["text"]?.string.map { .delta($0) } ?? .delta("")
        case "tools":
            struct Tools: Decodable { var calls: [AskToolCall]; var state: String }
            return (try? decoder.decode(Tools.self, from: data)).map { .tools($0.calls, state: $0.state) }
        case "answer":
            return (try? decoder.decode(AskAnswer.self, from: data)).map { .answer($0) }
        case "done":
            struct Done: Decodable { var account: AskAccount? }
            return .done((try? decoder.decode(Done.self, from: data))?.account)
        case "error":
            return .failed((try? decoder.decode(AskFailure.self, from: data)) ?? .model)
        default:
            return nil
        }
    }

    // MARK: Transport

    private func send(_ path: String, _ body: some Encodable) async throws -> Data {
        let bytes = try await open(path, body)
        var data = Data()
        for try await byte in bytes { data.append(byte) }
        return data
    }

    /// Posts `body` and returns the response once it is a 200. App Attest is set up on first use and again when the
    /// server asks for it; other refusals throw their `AskFailure`.
    private func open(_ path: String, _ body: some Encodable, attested: Bool = false) async throws -> URLSession.AsyncBytes {
        let data = try Self.encoder.encode(body)
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(identity.installId.uuidString.lowercased(), forHTTPHeaderField: "X-Snuffle-Install")
        request.setValue(Self.build, forHTTPHeaderField: "X-Snuffle-Build")
        for (name, value) in await identity.assertion(for: data, client: self) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw AskFailure.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return bytes }
        var refusal = Data()
        for try await byte in bytes { refusal.append(byte) }
        let failure = (try? Self.decoder.decode(AskFailure.self, from: refusal)) ?? AskFailure(code: "unavailable")
        if failure.code == "attest", !attested, await identity.attest(client: self) {
            return try await open(path, body, attested: true)
        }
        throw failure
    }

    /// Plain posts for App Attest's own setup, which carries no assertion.
    func post(_ path: String, _ body: some Encodable) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = try Self.encoder.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(identity.installId.uuidString.lowercased(), forHTTPHeaderField: "X-Snuffle-Install")
        request.setValue(Self.build, forHTTPHeaderField: "X-Snuffle-Build")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw (try? Self.decoder.decode(AskFailure.self, from: data)) ?? AskFailure(code: "attest")
        }
        return data
    }

    /// The build number as the server compares it: a preview build's "273.40" (`scripts/ios-build.sh`) is main's 273.
    static var build: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return version.split(separator: ".").first.map(String.init) ?? "0"
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return decoder
    }()
}

/// This install's id and its App Attest key, both in the Keychain of this device only (never synced, kept across
/// reinstalls).
@MainActor
final class AskIdentity {
    private static let service = "ai.snuffle.ask"
    let installId: UUID
    private var keyId: String?

    init() {
        if let stored = Self.read("install").flatMap(UUID.init(uuidString:)) {
            installId = stored
        } else {
            installId = UUID()
            Self.write("install", installId.uuidString)
        }
        keyId = Self.read("attestKey")
    }

    private var service: DCAppAttestService { .shared }

    /// The assertion headers for `body`, attesting a key first when there is none. Empty where App Attest is not
    /// supported (the simulator), or when it fails: the server then decides.
    func assertion(for body: Data, client: AskClient) async -> [String: String] {
        guard service.isSupported else { return [:] }
        if keyId == nil { _ = await attest(client: client) }
        guard let keyId else { return [:] }
        let hash = Data(SHA256.hash(data: body))
        guard let assertion = try? await service.generateAssertion(keyId, clientDataHash: hash) else { return [:] }
        return ["X-Snuffle-Key-Id": keyId, "X-Snuffle-Assertion": assertion.base64EncodedString()]
    }

    /// Makes a new key and has the server check its attestation. True when the server took it.
    func attest(client: AskClient) async -> Bool {
        guard service.isSupported else { return false }
        struct Challenge: Decodable { var challenge: String }
        struct Attestation: Encodable { var keyId: String; var attestation: String; var challenge: String }
        do {
            let challenge = try AskClient.decoder.decode(Challenge.self, from: try await client.post("api/v1/attest/challenge", [String: String]())).challenge
            let key = try await service.generateKey()
            let attestation = try await service.attestKey(key, clientDataHash: Data(SHA256.hash(data: Data(challenge.utf8))))
            _ = try await client.post("api/v1/attest", Attestation(keyId: key, attestation: attestation.base64EncodedString(), challenge: challenge))
            keyId = key
            Self.write("attestKey", key)
            return true
        } catch {
            return false
        }
    }

    private static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ account: String, _ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
