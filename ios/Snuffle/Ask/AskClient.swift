import CryptoKit
import DeviceCheck
import Foundation
import SnuffleKit
import StoreKit

/// The balance and terms of the current allowance cycle (`server/PROTOCOL.md`, "Account").
nonisolated struct AskAccount: Codable, Hashable, Sendable {
    enum Plan: String, Codable { case free, trial, pro, lifetime }
    enum State: String, Codable { case ok, low, out }
    /// Credits, whole numbers: $1 of what a question costs us is 1,000, times the model's multiplier. The app shows
    /// them as shares of the allowance, never as numbers (`AskQuota`).
    struct Credits: Codable, Hashable, Sendable {
        /// Left of the cycle's allowance.
        var left: Int
        var allowance: Int
        /// Used since this morning, packs included.
        var today: Int
        /// Packs and grants not used yet, spent once the cycle's are gone; they never expire.
        var bonus: Int
        /// What one pack adds.
        var pack: Int
    }
    struct Feature: Codable, Hashable, Sendable {
        /// The API its official model speaks; nil when it runs without one.
        var `protocol`: String?
        var arm: String
        var searches: Int
    }
    struct Packs: Codable, Hashable, Sendable { var left: Int }

    var plan: Plan
    var credits: Credits
    /// When the allowance comes back.
    var resetsAt: Date
    var state: State
    /// What the paywall promises: Pro's allowance is at least this many times the free plan's.
    var proMultiple: Double
    var features: [String: Feature]
    var tasks: Int
    /// What the free plan and Pro keep, for the paywall; nil from a server before them.
    var freeTasks: Int?
    var proTasks: Int?
    var byok: Bool
    /// Free test packs left this month while packs are not on sale; nil while they are off.
    var testPacks: Packs?
    var redeemed: [String]?

    /// What the paywall promises before an account was read: the server's `promised_multiple`.
    static let defaultProMultiple = 10.0

    var isFree: Bool { plan == .free }
    /// The API official questions use; nil when the server names one this build does not speak.
    var officialAPI: AskAPI? { features["ask"]?.protocol.flatMap(AskAPI.init(rawValue:)) }
}

/// Why a question stopped without an answer. Server codes (`PROTOCOL.md`), the app's own `offline` and
/// `interrupted`, and an own key's `key` (refused), `limit` (rate or credit) and `provider` (anything else, with the
/// provider's message).
nonisolated struct AskFailure: Error, Codable, Hashable, Sendable {
    var code: String
    var message: String?
    /// For `quota`: when the allowance comes back.
    var resetsAt: Date?

    static let offline = AskFailure(code: "offline")
    static let interrupted = AskFailure(code: "interrupted")
    /// Only the phone knows when an attachment lost its source. A server refusal can still be retried.
    static let attachment = AskFailure(code: "attachment")
    static let model = AskFailure(code: "model")
}

/// Talks to snuffle.ai's ask endpoints. Every request names this install and the Apple Account (its AppTransaction),
/// and where App Attest works (not in the simulator) proves it comes from the real app.
@MainActor
final class AskClient {
    let base: URL
    private let identity = AskIdentity()
    private let session: URLSession
    private var appTransaction: String?

    init(base: URL = AskClient.defaultBase) {
        self.base = base
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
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

    /// The JWS of this Apple Account's AppTransaction, read once; nil where StoreKit has none to give.
    private func account() async -> String? {
        if let appTransaction { return appTransaction }
        appTransaction = try? await AppTransaction.shared.jwsRepresentation
        return appTransaction
    }

    // MARK: Account

    func account(entitlement: String?, packs: [String]) async throws -> AskAccount {
        struct Body: Encodable { var appTransaction: String?; var entitlement: String?; var dayStart: Date; var packs: [String] }
        let data = try await send("api/v1/ask/account", Body(appTransaction: await account(), entitlement: entitlement, dayStart: Self.dayStart, packs: packs))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    /// Stops a run on the server, so it takes no more searches; it keeps what it used. Between calls, while the phone
    /// runs tools, no stream is open for the server to see close.
    func stop(runId: String, entitlement: String?) async throws -> AskAccount {
        struct Body: Encodable { var runId: String; var appTransaction: String?; var entitlement: String?; var dayStart: Date }
        let data = try await send("api/v1/ask/stop", Body(runId: runId, appTransaction: await account(), entitlement: entitlement, dayStart: Self.dayStart))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    /// Takes a free test pack (`PROTOCOL.md`, "Test packs"): only while the server offers them and only from a build
    /// that is not from the App Store.
    func testPack(entitlement: String?) async throws -> AskAccount {
        struct Body: Encodable { var appTransaction: String?; var entitlement: String?; var dayStart: Date }
        let data = try await send("api/v1/ask/test-pack", Body(appTransaction: await account(), entitlement: entitlement, dayStart: Self.dayStart))
        return try Self.decoder.decode(AskAccount.self, from: data)
    }

    /// 👍 (1), 👎 (-1) or neither (0) on an official answer, which the admin compares routes by.
    func rate(runId: String, entitlement: String?, rating: Int) async throws {
        struct Body: Encodable { var runId: String; var appTransaction: String?; var entitlement: String?; var rating: Int }
        _ = try await send("api/v1/ask/rate", Body(runId: runId, appTransaction: await account(), entitlement: entitlement, rating: rating))
    }

    // MARK: Asking

    /// One official model call through the relay: the provider's events as they come. The relay's own last event
    /// reports the account (`onAccount`) or the failure, which ends the stream with that `AskFailure`. Every call of
    /// one run (a question) sends its `runId`; follow-ups share their `conversationId`.
    func model(
        runId: String, feature: String, conversationId: String, entitlement: String?, api: AskAPI, request: JSONValue,
        onAccount: @escaping @MainActor @Sendable (AskAccount) -> Void
    ) -> AsyncThrowingStream<AskEvent, Error> {
        nonisolated struct Body: Encodable, Sendable {
            var runId: String
            var feature: String
            var conversationId: String
            var appTransaction: String?
            var entitlement: String?
            var dayStart: Date
            var `protocol`: String
            var request: JSONValue
        }
        let dayStart = Self.dayStart
        return Self.events {
            try await self.open("api/v1/ask/model", Body(
                runId: runId, feature: feature, conversationId: conversationId, appTransaction: await self.account(), entitlement: entitlement,
                dayStart: dayStart, protocol: api.rawValue, request: request
            ))
        } keep: { event in
            switch event.name {
            case "snuffle.error":
                throw (try? Self.decoder.decode(AskFailure.self, from: Data(event.data.utf8))) ?? AskFailure.model
            case "snuffle.done":
                struct Done: Decodable { var account: AskAccount? }
                if let account = (try? Self.decoder.decode(Done.self, from: Data(event.data.utf8)))?.account {
                    Task { @MainActor in onAccount(account) }
                }
                return nil
            default:
                return event
            }
        }
    }

    /// Events read from a response as they arrive off the main actor. `open` runs inside the stream, so a refusal
    /// ends it with its failure; `keep` drops or replaces events, or throws to end the stream.
    nonisolated static func events(
        open: @escaping @Sendable () async throws -> URLSession.AsyncBytes,
        keep: (@Sendable (AskEvent) throws -> AskEvent?)? = nil
    ) -> AsyncThrowingStream<AskEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var parser = AskEventParser()
                    let bytes = try await open()
                    for try await byte in bytes {
                        if let event = parser.push(byte) {
                            if let keep {
                                if let kept = try keep(event) { continuation.yield(kept) }
                            } else {
                                continuation.yield(event)
                            }
                        }
                    }
                    if let event = parser.finish() {
                        if let keep {
                            if let kept = try keep(event) { continuation.yield(kept) }
                        } else {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch let error as URLError where error.code != .cancelled {
                    continuation.finish(throwing: AskFailure.offline)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A web search through snuffle.ai, which holds the search keys: for the official model under the run's limit,
    /// for an own key (Pro) under a daily one.
    func search(runId: String, entitlement: String?, query: String, ownKey: Bool) async throws -> [AskWebPage] {
        struct Body: Encodable {
            var runId: String
            var appTransaction: String?
            var entitlement: String?
            var query: String
            var byok: Bool
        }
        struct Found: Decodable { var results: [AskWebPage] }
        let data = try await send("api/v1/ask/search", Body(runId: runId, appTransaction: await account(), entitlement: entitlement, query: query, byok: ownKey))
        return try Self.decoder.decode(Found.self, from: data).results
    }

    /// Sends one answer the person chose to report, with what the phone had for it (`PROTOCOL.md`, "Feedback").
    func feedback(runId: String, note: String?, transcript: JSONValue) async throws {
        struct Body: Encodable {
            var appTransaction: String?
            var runId: String
            var note: String?
            var transcript: JSONValue
        }
        _ = try await send("api/v1/ask/feedback", Body(appTransaction: await account(), runId: runId, note: note, transcript: transcript))
    }

    // MARK: Transport

    private static let maxBodyBytes = 4 * 1024 * 1024
    private static let maxErrorBytes = 64 * 1024

    private func send(_ path: String, _ body: some Encodable) async throws -> Data {
        let bytes = try await open(path, body)
        var data = Data()
        for try await byte in bytes {
            if data.count >= Self.maxBodyBytes { throw AskFailure.model }
            data.append(byte)
        }
        return data
    }

    /// How far a request has come after the server refused its assertion.
    private enum AttestRetry { case none, freshAssertion, newKey }

    /// Posts `body` and returns the response once it succeeds. App Attest is set up on first use; other refusals throw
    /// their `AskFailure`. When the server refuses the assertion, the request is sent once more with a fresh one: two
    /// requests at once (a stop and the next model call) can arrive in the other order than their counters were made
    /// in, and the server takes the older counter for a replay. Only when that fails too is a new key attested, since
    /// Apple limits how often a device may attest.
    private func open(_ path: String, _ body: some Encodable, retry: AttestRetry = .none) async throws -> URLSession.AsyncBytes {
        let data = try Self.encoder.encode(body)
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(identity.installId.uuidString.lowercased(), forHTTPHeaderField: "X-Snuffle-Install")
        request.setValue(Self.build, forHTTPHeaderField: "X-Snuffle-Build")
        let assertionHeaders = await identity.assertion(for: data, client: self)
        for (name, value) in assertionHeaders {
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
        guard !(200..<300).contains(status) else { return bytes }
        var refusal = Data()
        for try await byte in bytes {
            if refusal.count >= Self.maxErrorBytes { break }
            refusal.append(byte)
        }
        let failure = (try? Self.decoder.decode(AskFailure.self, from: refusal)) ?? AskFailure(code: "unavailable")
        if failure.code == "attest" {
            switch retry {
            case .none:
                return try await open(path, body, retry: .freshAssertion)
            case .freshAssertion:
                if await identity.attest(client: self, replacing: assertionHeaders["X-Snuffle-Key-Id"]) {
                    return try await open(path, body, retry: .newKey)
                }
            case .newKey:
                break
            }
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

    /// The build number the server compares with `min_build`: commits on main (`scripts/ios-build.sh`).
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }

    /// The start of the person's day, which the account's `today` counts from.
    static var dayStart: Date { Calendar.current.startOfDay(for: .now) }

    /// Sorted keys: a conversation sent again is the same bytes, which the providers' prompt caches key on. Dates
    /// as ISO 8601, which `decoder` reads back.
    nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601.parse(text) { return date }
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
    private var attesting: Task<Bool, Never>?
    private let saveKey: (String) -> Void

    init(installId: UUID? = nil, keyId: String? = nil, saveKey: ((String) -> Void)? = nil) {
        if let installId {
            self.installId = installId
            self.keyId = keyId
            self.saveKey = saveKey ?? { _ in }
        } else {
            if let stored = Self.read("install").flatMap(UUID.init(uuidString:)) {
                self.installId = stored
            } else {
                let fresh = UUID()
                self.installId = fresh
                Self.write("install", fresh.uuidString)
            }
            self.keyId = Self.read("attestKey")
            self.saveKey = { Self.write("attestKey", $0) }
        }
    }

    var currentKeyId: String? { keyId }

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
    func attest(client: AskClient, replacing failedKeyId: String? = nil) async -> Bool {
        guard service.isSupported else { return false }
        return await attest(replacing: failedKeyId) { [service] in
            struct Challenge: Decodable { var challenge: String }
            struct Attestation: Encodable { var keyId: String; var attestation: String; var challenge: String }
            do {
                let challenge = try AskClient.decoder.decode(Challenge.self, from: try await client.post("api/v1/attest/challenge", [String: String]())).challenge
                let key = try await service.generateKey()
                let attestation = try await service.attestKey(key, clientDataHash: Data(SHA256.hash(data: Data(challenge.utf8))))
                _ = try await client.post("api/v1/attest", Attestation(keyId: key, attestation: attestation.base64EncodedString(), challenge: challenge))
                return key
            } catch {
                return nil
            }
        }
    }

    /// Coalesces concurrent attestations and skips a retry when another request already replaced `failedKeyId`.
    func attest(replacing failedKeyId: String? = nil, perform: @escaping @MainActor () async -> String?) async -> Bool {
        if let failedKeyId, let keyId, keyId != failedKeyId { return true }
        if let attesting { return await attesting.value }
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self, let key = await perform() else { return false }
            self.keyId = key
            self.saveKey(key)
            return true
        }
        attesting = task
        let ok = await task.value
        if attesting == task { attesting = nil }
        return ok
    }

    private static func read(_ account: String) -> String? { AskKeychain.read(service: service, account: account) }

    private static func write(_ account: String, _ value: String) { AskKeychain.write(service: service, account: account, value: value) }
}
