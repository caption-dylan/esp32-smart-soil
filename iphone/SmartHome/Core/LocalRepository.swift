import Foundation
import Security

public struct LocalCredential: Codable, Sendable {
    public let origin: URL
    public let certificateSHA256: String
    public let token: String
    public init(origin: URL, certificateSHA256: String, token: String) {
        self.origin = origin; self.certificateSHA256 = certificateSHA256; self.token = token
    }
    public static func randomToken() throws -> String {
        var bytes = Data(count: 32)
        let result = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw SmartHomeError.keychain(result) }
        return Wire.base64URL(bytes)
    }
}
struct LocalBindingSecret: Codable, Sendable {
    let certificateSHA256: String
    let token: String
}
public actor KeychainLocalProvider: DeviceLocalProvider {
    private let store: any SecretStore
    private let scope: String
    public init(scope: String, store: any SecretStore = KeychainStore()) { self.scope = scope; self.store = store }
    private func account(_ id: String) throws -> String { "local." + scope + "." + (try Wire.id(id)) }
    public func save(_ credential: LocalCredential, deviceID: String) throws {
        try store.write(Wire.encoder().encode(credential), account: account(deviceID))
    }
    public func isPendingSetup(hardwareID: String) throws -> Bool {
        guard Wire.validID(hardwareID) else { return false }
        return try store.read("setup." + scope + "." + hardwareID) != nil
    }
    public func saveBindingSecret(deviceID: String, certificateSHA256: String, token: String) throws {
        let key = try account(deviceID) + ".binding"
        try store.write(Wire.encoder().encode(LocalBindingSecret(certificateSHA256: certificateSHA256, token: token)), account: key)
    }
    public func removeBindingSecret(deviceID: String) throws {
        try store.remove(account(deviceID) + ".binding")
    }
    // Endpoint assignment is explicit; validate pinned TLS and the bound device ID before saving.
    public func attachEndpoint(deviceID: String, origin: URL) async throws {
        let key = try account(deviceID)
        guard let data = try store.read(key + ".binding") else { throw SmartHomeError.noLocalCredential }
        let secret = try Wire.decoder().decode(LocalBindingSecret.self, from: data)
        let credential = LocalCredential(origin: origin, certificateSHA256: secret.certificateSHA256, token: secret.token)
        let client = try LocalRepository(credential: credential)
        let state = try await client.state()
        guard state.deviceId == deviceID else { throw SmartHomeError.invalidResponse }
        try store.write(Wire.encoder().encode(credential), account: key)
    }
    public func remove(deviceID: String) throws {
        try store.remove(account(deviceID))
        try removeBindingSecret(deviceID: deviceID)
    }
    public func client(deviceID: String) throws -> any DeviceLocalRepository {
        guard let data = try store.read(account(deviceID)) else { throw SmartHomeError.noLocalCredential }
        let c = try Wire.decoder().decode(LocalCredential.self, from: data)
        return try LocalRepository(credential: c)
    }
}
public actor LocalRepository: DeviceLocalRepository {
    private let client: HTTPClient
    private let token: String
    public init(credential: LocalCredential) throws {
        client = try HTTPClient(origin: credential.origin, trust: .leafSHA256(credential.certificateSHA256))
        token = credential.token
    }
    private func request<T: Decodable>(_ method: String, _ path: String, body: [String: JSONValue]? = nil) async throws -> T {
        try await client.request(method, "/local/v1" + path, token: token, body: body)
    }
    public func info() async throws -> DeviceInfo { try await request("GET", "/info") }
    public func state() async throws -> DeviceState { try await request("GET", "/state") }
    public func config() async throws -> DeviceConfig { try await request("GET", "/config") }
    public func command(id: String, action: String, params: [String: JSONValue]) async throws -> LocalCommandResult {
        _ = try Wire.id(id)
        guard ["SET_PUMP", "REQUEST_STATE"].contains(action) else { throw SmartHomeError.invalidInput }
        let challenge: Challenge = try await request("GET", "/commands/challenge")
        do {
            let result: LocalCommandResult = try await request("POST", "/commands", body: ["commandId": .string(id), "challenge": .string(challenge.challenge), "action": .string(action), "params": .object(params)])
            guard result.id == id else { throw SmartHomeError.invalidResponse }
            return result
        } catch { throw SmartHomeError.commandOutcomeUnknown(id: id) }
    }
    public func commandStatus(id: String) async throws -> LocalCommandResult {
        try await request("GET", "/commands/" + Wire.id(id))
    }
}

public actor LocalProvisioningClient: LocalProvisioningRepository {
    private let client: HTTPClient
    private let pairing: PairingCode
    public init(pairing: PairingCode) throws {
        guard pairing.localPort == 8443, Wire.validID(pairing.hardwareId),
              let origin = URL(string: "https://192.168.4.1:8443") else { throw SmartHomeError.invalidInput }
        self.pairing = pairing
        client = try HTTPClient(origin: origin, trust: .leafSHA256(pairing.localCertificateSHA256))
    }
    private func request<T: Decodable>(_ method: String, _ path: String, body: [String: JSONValue]? = nil) async throws -> T {
        try await client.request(method, "/local/v1" + path, token: pairing.ownershipProof, body: body)
    }
    public func info() async throws -> DeviceInfo {
        let info: DeviceInfo = try await request("GET", "/info")
        guard info.hardwareId == pairing.hardwareId, info.protocolVersion == 1, !info.bound else { throw SmartHomeError.invalidResponse }
        return info
    }
    public func verifyPairing() async throws {
        var stage = PairingVerificationFailure.Stage.info
        do {
            _ = try await info()
            stage = .challenge
            let c: Challenge = try await request("POST", "/pair/challenge")
            stage = .verify
            let result: Acknowledgement = try await request("POST", "/pair/verify", body: ["challenge": .string(c.challenge)])
            guard result.verified == true else { throw SmartHomeError.invalidResponse }
        } catch is CancellationError { throw CancellationError() }
        catch { throw PairingVerificationFailure(stage: stage, error: error) }
    }
    public func scan(force: Bool) async throws -> WiFiScan { try await request(force ? "POST" : "GET", "/wifi/scan") }
    public func configure(ssid: String, password: String, sessionID: String, claimToken: String, localToken: String) async throws {
        let size = password.utf8.count
        let hex = size == 64 && password.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        guard (1...32).contains(ssid.utf8.count), !ssid.utf8.contains(0), !password.utf8.contains(0),
              size == 0 || (8...63).contains(size) || hex else { throw SmartHomeError.invalidInput }
        let a: Acknowledgement = try await request("POST", "/wifi/configure", body: ["ssid": .string(ssid), "password": .string(password), "sessionId": .string(sessionID), "claimToken": .string(claimToken), "localToken": .string(localToken)])
        guard a.accepted == true else { throw SmartHomeError.invalidResponse }
    }
    public func status() async throws -> WiFiStatus { try await request("GET", "/wifi/status") }
    public func cancel() async throws {
        let _: Acknowledgement = try await request("POST", "/wifi/cancel")
    }
}
