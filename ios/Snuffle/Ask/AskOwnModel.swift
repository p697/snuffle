import CryptoKit
import Foundation
import Observation
import SnuffleKit

/// A model the person pays for with their own key (Pro). Questions to it go straight from the phone to the provider
/// and never count against their questions; snuffle.ai never sees them (`server/PROTOCOL.md`).
nonisolated struct AskOwnModel: Codable, Hashable, Sendable {
    enum Provider: String, Codable, CaseIterable, Identifiable, Sendable {
        case openai, anthropic, gemini, deepseek, openrouter, custom

        var id: String { rawValue }

        var name: String {
            switch self {
            case .openai: "OpenAI"
            case .anthropic: "Anthropic"
            case .gemini: "Gemini"
            case .deepseek: "DeepSeek"
            case .openrouter: "OpenRouter"
            case .custom: String(localized: "自定义")
            }
        }

        var api: AskAPI {
            switch self {
            case .openai: .responses
            case .anthropic: .messages
            case .gemini, .deepseek, .openrouter, .custom: .chat
            }
        }

        /// Where its API lives; a custom endpoint names its own.
        var base: URL? {
            switch self {
            case .openai: URL(string: "https://api.openai.com/v1")
            case .anthropic: URL(string: "https://api.anthropic.com/v1")
            case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")
            case .deepseek: URL(string: "https://api.deepseek.com")
            case .openrouter: URL(string: "https://openrouter.ai/api/v1")
            case .custom: nil
            }
        }

        /// The model a new key starts on, where one is a safe pick.
        var suggested: String? {
            switch self {
            case .openai: "gpt-6.1-terra"
            case .anthropic: "claude-sonnet-5-5"
            case .deepseek: "deepseek-chat"
            case .gemini, .openrouter, .custom: nil
            }
        }
    }

    var provider: Provider
    var model: String
    /// A custom endpoint's base URL, up to `/v1`.
    var base: String?

    var baseURL: URL? {
        guard provider == .custom else { return provider.base }
        return base.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0.scheme == "https" || $0.scheme == "http" ? $0 : nil }
    }

    /// A random revision changes when the person replaces a key. Neither the key nor
    /// anything derived from it enters a checkpoint. Endpoints themselves stay in settings.
    func destination(revision: String) -> Data {
        let fields: JSONValue = [.string(provider.rawValue), .string(baseURL?.absoluteString ?? ""), .string(model), .string(revision)]
        return Data(SHA256.hash(data: fields.wireData))
    }

    /// How feedback names it: `deepseek:deepseek-chat`.
    var transcriptName: String { "\(provider.rawValue):\(model)" }
}

/// The own-key setup: which provider and model, the keys (Keychain, this device only), the provider's model list,
/// and the calls themselves.
@MainActor
@Observable
final class AskOwnModels {
    private static let configKey = "askOwnModel"
    private static let keychain = "ai.snuffle.ask.key"
    static let anthropicVersion = "2026-10-21"

    /// The model questions go to, or nil for the official one.
    var current: AskOwnModel? {
        didSet {
            selectedDestination = nil
            UserDefaults.standard.set(try? JSONEncoder().encode(current), forKey: Self.configKey)
        }
    }

    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 120
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    init() {
        current = UserDefaults.standard.data(forKey: Self.configKey).flatMap { try? JSONDecoder().decode(AskOwnModel.self, from: $0) }
    }

    /// Keys read from the Keychain once per provider: views ask for the active model on every render.
    @ObservationIgnored private var keys: [AskOwnModel.Provider: String?] = [:]
    /// Bumped when a key changes, so whatever read one updates.
    private var keysChanged = 0
    @ObservationIgnored private var selectedDestination: Data?

    private static func revisionKey(_ provider: AskOwnModel.Provider) -> String {
        "askModelRevision." + provider.rawValue
    }

    /// Both official APIs belong to the consented relay. Legacy checkpoints have no stamp.
    static let official = Data([0])
    static let consentKey = "askConsent"

    /// Older builds also persisted JSON null on launch without a configured model.
    /// Preserve a relay grant only with no configured provider or history of direct sends.
    static func consent(in defaults: UserDefaults, usedOwnModel: Bool) -> Data? {
        if let receipt = defaults.data(forKey: Self.consentKey) { return receipt }
        guard defaults.bool(forKey: Self.consentKey) else { return nil }
        let unconfigured = defaults.object(forKey: Self.configKey) == nil
            || defaults.data(forKey: Self.configKey) == Data("null".utf8)
        let relay = unconfigured && !usedOwnModel ? Self.official : nil
        defaults.set(relay, forKey: Self.consentKey)
        return relay
    }

    func destination(isPro: Bool) -> Data {
        guard isPro, current != nil else { return Self.official }
        _ = keysChanged
        if let selectedDestination { return selectedDestination }
        guard let own = active(isPro: true) else { return Self.official }
        let revision = UserDefaults.standard.string(forKey: Self.revisionKey(own.model.provider)) ?? ""
        let stamp = own.model.destination(revision: revision)
        selectedDestination = stamp
        return stamp
    }

    func key(_ provider: AskOwnModel.Provider) -> String? {
        _ = keysChanged
        if let cached = keys[provider] { return cached }
        let read = AskKeychain.read(service: Self.keychain, account: provider.rawValue)
        keys[provider] = .some(read)
        return read
    }

    func setKey(_ key: String, for provider: AskOwnModel.Provider) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        guard keys[provider] != .some(value) else { return }
        AskKeychain.write(service: Self.keychain, account: provider.rawValue, value: value)
        UserDefaults.standard.set(UUID().uuidString, forKey: Self.revisionKey(provider))
        selectedDestination = nil
        keys[provider] = .some(value)
        keysChanged += 1
    }

    /// The own model to ask with now: Pro, a key, a model and an endpoint. Nil asks the official model.
    func active(isPro: Bool) -> (model: AskOwnModel, key: String)? {
        guard isPro, let current, !current.model.isEmpty, current.baseURL != nil, let key = key(current.provider) else { return nil }
        return (current, key)
    }

    // MARK: Calls

    /// One model call straight to the provider. A refusal ends the stream with `key`, `limit` or `provider`.
    func send(_ own: AskOwnModel, key: String, request: JSONValue) -> AsyncThrowingStream<AskEvent, Error> {
        let api = own.provider.api
        let body = AskDialect.direct(api, request, model: own.model).wireData
        let session = self.session
        let base = own.baseURL
        let provider = own.provider
        let path = switch api {
        case .responses: "responses"
        case .messages: "messages"
        case .chat: "chat/completions"
        }
        let urlRequest = base.map { base -> URLRequest in
            var req = self.request(base.appending(path: path), provider, key: key)
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return req
        }
        return AskClient.events {
            guard let urlRequest else { throw AskFailure(code: "provider", message: "No base URL") }
            let (bytes, response) = try await session.bytes(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                var data = Data()
                for try await byte in bytes {
                    if data.count >= 64 * 1024 { break }
                    data.append(byte)
                }
                throw Self.failure(status: status, data)
            }
            return bytes
        }
    }

    /// The provider's models, for picking one; throws the failure a call with this key would meet.
    func models(_ provider: AskOwnModel.Provider, base: URL, key: String) async throws -> [String] {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request(base.appending(path: "models"), provider, key: key))
        } catch {
            throw AskFailure.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data) }
        let ids = (JSONValue.parse(data)?["data"]?.items ?? []).compactMap { $0["id"]?.string }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            .filter { id in !Self.notChat.contains { id.localizedCaseInsensitiveContains($0) } }
        return Array(Set(ids)).sorted()
    }

    /// Models a question cannot go to: they make pictures, sound or embeddings.
    private static let notChat = ["embed", "tts", "whisper", "dall-e", "image", "audio", "realtime", "moderation", "transcribe", "sora", "veo", "imagen"]

    private func request(_ url: URL, _ provider: AskOwnModel.Provider, key: String) -> URLRequest {
        var request = URLRequest(url: url)
        if provider == .anthropic {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if provider == .openrouter {
            request.setValue("https://snuffle.ai", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Snuffle", forHTTPHeaderField: "X-Title")
        }
        return request
    }

    /// A provider's refusal: the key refused, a rate or credit limit, or anything else with its message.
    nonisolated static func failure(status: Int, _ data: Data) -> AskFailure {
        let json = JSONValue.parse(data)
        let error = json?["error"] ?? json?.items?.first?["error"]
        let message = (error?["message"]?.string ?? error?.string ?? json?["message"]?.string).map { String($0.prefix(300)) }
        switch status {
        case 401, 403: return AskFailure(code: "key", message: message)
        case 402, 429: return AskFailure(code: "limit", message: message)
        default: return AskFailure(code: "provider", message: message ?? "HTTP \(status)")
        }
    }
}

/// Generic passwords of this app in this device's Keychain: never synced, kept across reinstalls.
enum AskKeychain {
    static func read(service: String, account: String) -> String? {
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

    /// Saves `value` in place (avoiding a delete-then-add loss window), or deletes the item when nil.
    static func write(service: String, account: String, value: String?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        guard let value else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
