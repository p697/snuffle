import CryptoKit
import Foundation
import Security

/// Where secrets live. The app and its widget extension share one Keychain access group.
public protocol CredentialStore: Sendable {
    func credential(for connectionId: UUID) throws -> Credential?
    func save(_ credential: Credential, for connectionId: UUID) throws
    func delete(connectionId: UUID) throws
}

public struct KeychainCredentialStore: CredentialStore {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public var service: String
    public var accessGroup: String?

    public init(service: String = "ai.snuffle.credentials", accessGroup: String?) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func query(_ connectionId: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: connectionId.uuidString
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func credential(for connectionId: UUID) throws -> Credential? {
        var query = query(connectionId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        let decoded = try Self.decoder.decode(Credential.Decoded.self, from: data)
        // Saved by a build before connectors: kept in today's shape from now on (`LegacyCredential`).
        if decoded.isLegacy { try? save(decoded.credential, for: connectionId) }
        return decoded.credential
    }

    // A rotation must not resurrect a deleted account or replace a newer sign-in.
    // Keychain matches this opaque version and writes the replacement atomically.
    private func version(_ credential: Credential) -> Data {
        guard case .oauth(let token) = credential, let refresh = token.refreshToken else { return Data() }
        return Data(SHA256.hash(data: Data(refresh.utf8)))
    }

    func replaceOAuthGrant(_ previous: Credential, with next: Credential, for id: UUID, connector: ConnectorID) throws -> Credential {
        var match = query(id)
        let previousVersion = version(previous)
        if !previousVersion.isEmpty { match[kSecAttrGeneric as String] = previousVersion }
        let update = [kSecValueData as String: try Self.encoder.encode(next), kSecAttrGeneric as String: version(next)]
        let status = SecItemUpdate(match as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            guard let current = try credential(for: id) else { throw SourceError.missingCredential(connector) }
            // Legacy OAuth items written before generic-tag versioning still match by value.
            if current == previous {
                let fallback = SecItemUpdate(query(id) as CFDictionary, update as CFDictionary)
                if fallback == errSecItemNotFound { throw SourceError.missingCredential(connector) }
                guard fallback == errSecSuccess else { throw KeychainError(status: fallback) }
                return next
            }
            return current
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return next
    }

    func replaceStripeGrant(_ previous: Credential, with next: Credential, for id: UUID) throws -> Credential {
        try replaceOAuthGrant(previous, with: next, for: id, connector: .stripe)
    }

    public func save(_ credential: Credential, for connectionId: UUID) throws {
        let data = try Self.encoder.encode(credential)
        let tag = version(credential)
        let update: [String: Any] = [kSecValueData as String: data, kSecAttrGeneric as String: tag]
        let status = SecItemUpdate(query(connectionId) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(connectionId)
            add[kSecValueData as String] = data
            if !tag.isEmpty { add[kSecAttrGeneric as String] = tag }
            // Readable after first unlock so the widget can refresh in the background.
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func delete(connectionId: UUID) throws {
        let status = SecItemDelete(query(connectionId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, LocalizedError {
    public var status: OSStatus
    public var errorDescription: String? { String(localized: "钥匙串读写失败（\(String(status))）", bundle: .module) }
}

/// In-memory store for tests and previews.
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private var items: [UUID: Credential] = [:]
    private let lock = NSLock()

    public init(_ items: [UUID: Credential] = [:]) {
        self.items = items
    }

    public func credential(for connectionId: UUID) throws -> Credential? {
        lock.withLock { items[connectionId] }
    }

    public func save(_ credential: Credential, for connectionId: UUID) throws {
        lock.withLock { items[connectionId] = credential }
    }

    public func delete(connectionId: UUID) throws {
        lock.withLock { _ = items.removeValue(forKey: connectionId) }
    }
}

/// Hands out credentials, renewing OAuth tokens through their connector (`Connector.renew`) as they expire and saving
/// the renewed ones. One renewal at a time per connection, so a refresh of three projects on one connection never
/// races to rotate the same refresh token.
public actor TokenBroker {
    private let store: any CredentialStore
    private let http: HTTPClient
    private var inFlight: [UUID: Task<Credential, Error>] = [:]

    public init(store: any CredentialStore, http: HTTPClient = HTTPClient()) {
        self.store = store
        self.http = http
    }

    public func credential(_ connectionId: UUID, for connector: ConnectorID) throws -> Credential {
        guard let credential = try store.credential(for: connectionId) else { throw SourceError.missingCredential(connector) }
        return credential
    }

    /// The connection's credential, its OAuth token renewed when stale or when `force` is set after a 401.
    public func fresh(_ connectionId: UUID, for connector: ConnectorID, force: Bool = false) async throws -> Credential {
        if let task = inFlight[connectionId] { return try await task.value }
        let current = try credential(connectionId, for: connector)
        guard case .oauth(let token) = current, force || token.isStale(at: Date()) else { return current }
        guard let renewer = connector.connector else { throw SourceError.unauthorized(connector) }
        let http = self.http
        let store = self.store
        let task = Task<Credential, Error> {
            if connector == .stripe {
                return try await StripeOAuth.rotate(connectionId, current: current, store: store, http: http)
            }
            let renewed = Credential.oauth(try await renewer.renew(token, http: http))
            if let keychain = store as? KeychainCredentialStore {
                return try keychain.replaceOAuthGrant(current, with: renewed, for: connectionId, connector: connector)
            }
            guard let latest = try store.credential(for: connectionId) else { throw SourceError.missingCredential(connector) }
            guard latest == current else { return latest }
            try store.save(renewed, for: connectionId)
            return renewed
        }
        inFlight[connectionId] = task
        defer { inFlight[connectionId] = nil }
        return try await task.value
    }

    /// Runs `body` with the connection's fresh credential, once more with a renewed one after the service turned it
    /// away (`SourceError.unauthorized`).
    public nonisolated func using<T: Sendable>(_ connectionId: UUID, for connector: ConnectorID, _ body: @Sendable (Credential) async throws -> T) async throws -> T {
        do {
            return try await body(try await fresh(connectionId, for: connector))
        } catch SourceError.unauthorized(let refused) where refused == connector {
            return try await body(try await fresh(connectionId, for: connector, force: true))
        }
    }
}
