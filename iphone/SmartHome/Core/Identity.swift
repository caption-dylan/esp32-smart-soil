import Foundation
import CryptoKit
import Security

public protocol SecretStore: Sendable {
    func read(_ account: String) throws -> Data?
    func write(_ data: Data, account: String) throws
    func remove(_ account: String) throws
    func accounts(prefix: String) throws -> [String]
}
public extension SecretStore {
    func accounts(prefix: String) throws -> [String] { [] }
}

public struct KeychainStore: SecretStore {
    private let service: String
    public init(service: String = "com.captiondylan.smartsoil") { self.service = service }
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    public func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw SmartHomeError.keychain(status) }
        return data
    }
    public func write(_ data: Data, account: String) throws {
        let q = query(account)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SmartHomeError.keychain(status) }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let inserted = SecItemAdd(add as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw SmartHomeError.keychain(inserted) }
    }
    public func accounts(prefix: String) throws -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = value as? [[String: Any]] else {
            throw SmartHomeError.keychain(status)
        }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
            .filter { $0.hasPrefix(prefix) }
    }
    public func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SmartHomeError.keychain(status) }
    }
}

struct InstallationIdentity: Codable, Sendable {
    let id: String
    let seed: Data
}
struct InstallationChallenge: Decodable, Sendable {
    let installationId: String
    let challengeId: String
    let challenge: String
}
struct TokenResponse: Codable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
}
struct StoredToken: Codable, Sendable {
    let token: TokenResponse
    let expiry: Date
}
public actor InstallationAuth {
    private let client: HTTPClient
    private let store: any SecretStore
    private let account: String
    private var cached: StoredToken?
    private var inFlight: Task<StoredToken, Error>?

    public init(client: HTTPClient, store: any SecretStore = KeychainStore()) {
        self.client = client
        self.store = store
        let key = SHA256.hash(data: Data(client.origin.absoluteString.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")).utf8))
            .map { String(format: "%02x", $0) }.joined()
        account = "installation." + key
    }
    public func summary() throws -> IdentitySummary? {
        guard let data = try store.read(account + ".key") else { return nil }
        let identity = try Wire.decoder().decode(InstallationIdentity.self, from: data)
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.seed)
        let fingerprint = SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
        return IdentitySummary(fingerprint: fingerprint, sessionStored: try store.read(account + ".tokens") != nil)
    }
    public func token() async throws -> String {
        if let cached, cached.expiry.timeIntervalSinceNow > 30 { return cached.token.accessToken }
        if let inFlight { return try await inFlight.value.token.accessToken }
        let task = Task { try await self.obtain() }
        inFlight = task
        defer { inFlight = nil }
        let result = try await task.value
        cached = result
        return result.token.accessToken
    }
    public func invalidateAccess(_ token: String) {
        guard let current = cached, current.token.accessToken == token else { return }
        cached = StoredToken(token: current.token, expiry: .distantPast)
    }
    private func obtain() async throws -> StoredToken {
        let stored: StoredToken?
        if let cached { stored = cached }
        else if let data = try store.read(account + ".tokens") { stored = try Wire.decoder().decode(StoredToken.self, from: data) }
        else { stored = nil }
        if let stored {
            if stored.expiry.timeIntervalSinceNow > 30, cached == nil { return stored }
            do {
                let response: TokenResponse = try await client.request("POST", "/api/v1/auth/refresh",
                    body: ["refreshToken": .string(stored.token.refreshToken)])
                return try persist(response)
            } catch SmartHomeError.rejected(let status, _) where status == 401 {
                // Expired/rotated refresh token: prove possession of the original installation key.
            }
        }
        let identity: InstallationIdentity
        if let data = try store.read(account + ".key") {
            identity = try Wire.decoder().decode(InstallationIdentity.self, from: data)
        } else {
            let privateKey = Curve25519.Signing.PrivateKey()
            identity = InstallationIdentity(id: UUID().uuidString.lowercased(), seed: privateKey.rawRepresentation)
            try store.write(Wire.encoder().encode(identity), account: account + ".key")
        }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: identity.seed)
        let challenge: InstallationChallenge = try await client.request("POST", "/api/v1/auth/installations",
            body: ["installationId": .string(identity.id), "publicKey": .string(Wire.base64URL(key.publicKey.rawRepresentation))])
        guard challenge.installationId == identity.id else { throw SmartHomeError.invalidResponse }
        let message = ["smart-home/install/v1", identity.id, challenge.challengeId, challenge.challenge].joined(separator: "\n")
        let signature = try key.signature(for: Data(message.utf8))
        let response: TokenResponse = try await client.request("POST", "/api/v1/auth/token",
            body: ["installationId": .string(identity.id), "challengeId": .string(challenge.challengeId),
                   "signature": .string(Wire.base64URL(signature))])
        return try persist(response)
    }
    private func persist(_ response: TokenResponse) throws -> StoredToken {
        guard !response.accessToken.isEmpty, !response.refreshToken.isEmpty,
              response.expiresIn > 30 else { throw SmartHomeError.invalidResponse }
        let result = StoredToken(token: response, expiry: Date().addingTimeInterval(Double(response.expiresIn)))
        try store.write(Wire.encoder().encode(result), account: account + ".tokens")
        return result
    }
}
