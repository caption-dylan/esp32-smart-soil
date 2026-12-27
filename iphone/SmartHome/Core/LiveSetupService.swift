import Foundation
import CryptoKit

struct SetupJournal: Codable, Sendable {
    let hardwareID: String
    let homeID: String
    let pin: String
    let localToken: String
    var sessionID: String
    var claimToken: String
    var expiresAt: Date
    var submitted: Bool
    var registeredID: String?
}

public actor LiveSetupService: SetupService {
    private let remote: RemoteRepository
    private let provider: KeychainLocalProvider
    private let store: any SecretStore
    private let scope: String
    private let hotspot: any SetupHotspot
    private var code: PairingCode?
    private var local: LocalProvisioningClient?
    private var journal: SetupJournal?
    private var boundID: String?

    public init(remote: RemoteRepository, provider: KeychainLocalProvider,
                store: any SecretStore, scope: String, hotspot: any SetupHotspot) {
        self.remote = remote; self.provider = provider; self.store = store
        self.scope = scope; self.hotspot = hotspot
    }
    private func account(_ id: String) -> String { "setup." + scope + "." + id }
    private func persist(_ value: SetupJournal) throws {
        try store.write(Wire.encoder().encode(value), account: account(value.hardwareID))
        journal = value
    }
    private func active() throws -> SetupJournal {
        guard let journal else { throw SetupIssue.invalidCode }; return journal
    }
    public func prepare(pairing: PairingCode, homeID: String) async throws -> SetupPreparation {
        guard pairing.isValid, Wire.validID(homeID) else { throw SetupIssue.invalidCode }
        code = pairing; local = try LocalProvisioningClient(pairing: pairing)
        if let data = try store.read(account(pairing.hardwareId)) {
            let saved = try Wire.decoder().decode(SetupJournal.self, from: data)
            guard saved.hardwareID == pairing.hardwareId, saved.homeID == homeID,
                  saved.pin == pairing.localCertificateSHA256.lowercased() else { throw SetupIssue.conflict }
            journal = saved
            return saved.registeredID != nil ? .resumeFinish : saved.submitted || saved.expiresAt <= Date() ? .resumeRegistration : .ready
        }
        let token = try LocalCredential.randomToken()
        let claim = try await remote.createClaim(homeID: homeID, roomID: nil, pairing: pairing)
        let value = SetupJournal(hardwareID: pairing.hardwareId, homeID: homeID,
                                 pin: pairing.localCertificateSHA256.lowercased(), localToken: token,
                                 sessionID: claim.sessionId, claimToken: claim.claimToken, expiresAt: claim.expiresAt,
                                 submitted: false, registeredID: nil)
        try persist(value)
        return .ready
    }
    public func join() async throws {
        guard let code else { throw SetupIssue.invalidCode }
        do { try await hotspot.join(ssid: code.ssid, password: code.apPassword) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SetupIssue.hotspot }
    }
    public func verify() async throws {
        guard let local else { throw SetupIssue.invalidCode }
        do { try await local.verifyPairing() }
        catch is CancellationError { throw CancellationError() }
        catch let error as PairingVerificationFailure { throw error }
        catch { throw SetupIssue.pairing }
    }
    public func scan(force: Bool) async throws -> WiFiScan {
        guard let local else { throw SetupIssue.invalidCode }
        do { return try await local.scan(force: force) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SetupIssue.scan }
    }
    public func submit(ssid: String, password: String) async throws {
        guard let local else { throw SetupIssue.invalidCode }
        var value = try active()
        guard !value.submitted, value.registeredID == nil else { throw SetupIssue.pending }
        guard value.expiresAt > Date() else { throw SetupIssue.expired }
        // Persist before the network write; no Wi-Fi password is saved to Keychain.
        value.submitted = true
        try persist(value)
        try await local.configure(ssid: ssid, password: password, sessionID: value.sessionID,
                                  claimToken: value.claimToken, localToken: value.localToken)
    }
    public func localStatus() async throws -> WiFiStatus {
        guard let local else { throw SetupIssue.invalidCode }
        let status = try await local.status()
        if status.status == "FAILED", ["WIFI_AUTH_FAILED", "WIFI_NOT_FOUND"].contains(status.errorCode ?? "") {
            var value = try active()
            if value.registeredID == nil { value.submitted = false; try persist(value) }
        }
        return status
    }
    public func leave() async {
        if let code { await hotspot.leave(ssid: code.ssid) }
    }
    private func checkedSession(_ value: SetupJournal) async throws -> ProvisioningSession {
        let session = try await remote.provisioning(sessionID: value.sessionID)
        guard session.hardwareId == value.hardwareID, session.homeId == value.homeID,
              session.id == value.sessionID else { throw SetupIssue.proof }
        return session
    }
    public func registration() async throws -> SetupRegistration {
        var value = try active()
        let session = try await checkedSession(value)
        switch session.status {
        case "PENDING": return .waiting
        case "EXPIRED": throw SetupIssue.expired
        case "CANCELLED": throw SetupIssue.cancelled
        case "REGISTERED", "COMPLETED":
            guard let id = session.deviceId, value.registeredID == nil || value.registeredID == id else { throw SetupIssue.proof }
            let device = try await remote.deviceInfo(deviceID: id)
            guard device.id == id, device.hardwareId == value.hardwareID, device.homeId == value.homeID else { throw SetupIssue.proof }
            value.registeredID = id
            try persist(value)
            // Registration is an identity/binding milestone. Do not gate it on telemetry:
            // a newly registered device may need time to publish its first sensor reading.
            // Device liveness is evaluated independently by the device detail experience.
            if session.status == "COMPLETED" { return .completed(device) }
            return .ready(device)
        default: throw SetupIssue.unknown
        }
    }
    public func finish(name: String, roomID: String?) async throws -> Device {
        let value = try active()
        guard SetupInput.validName(name), let id = value.registeredID else { throw SetupIssue.pending }
        let session = try await checkedSession(value)
        guard session.deviceId == id, ["REGISTERED", "COMPLETED"].contains(session.status) else { throw SetupIssue.conflict }
        // Persist LAN token and pin before completing; no AP address is treated as a LAN endpoint.
        try await provider.saveBindingSecret(deviceID: id, certificateSHA256: value.pin, token: value.localToken)
        if session.status != "COMPLETED" {
            let result = try await remote.complete(sessionID: value.sessionID, deviceID: id)
            guard result.bindingStatus == "COMPLETED", result.device.id == id,
                  result.device.hardwareId == value.hardwareID, result.device.homeId == value.homeID else { throw SetupIssue.proof }
        }
        let device = try await remote.renameDevice(deviceID: id, name: name, roomID: roomID)
        guard device.id == id, device.hardwareId == value.hardwareID, device.homeId == value.homeID else { throw SetupIssue.proof }
        try store.remove(account(value.hardwareID))
        journal = nil; code = nil; local = nil; boundID = id
        return device
    }
    public func attachLAN(host: String) async throws {
        guard let id = boundID, let origin = SetupInput.lanOrigin(host) else { throw SetupIssue.invalidCode }
        do { try await provider.attachEndpoint(deviceID: id, origin: origin) }
        catch { throw SetupIssue.pairing }
    }
    public func renew() async throws {
        var value = try active()
        let session = try await checkedSession(value)
        guard session.deviceId == nil, ["PENDING", "EXPIRED"].contains(session.status) else { throw SetupIssue.conflict }
        let claim = try await remote.retryClaim(sessionID: value.sessionID)
        value.claimToken = claim.claimToken; value.expiresAt = claim.expiresAt; value.submitted = false
        try persist(value)
    }
    public func cancel() async throws {
        let value = try active()
        // Cancel the known cloud claim only after explicit user action. A completed binding is never deleted here.
        if let local { try? await local.cancel() }
        await leave()
        let session = try await checkedSession(value)
        guard session.status != "COMPLETED" else { throw SetupIssue.conflict }
        if session.status != "CANCELLED" { try await remote.cancel(sessionID: value.sessionID) }
        if let id = session.deviceId ?? value.registeredID { try await provider.removeBindingSecret(deviceID: id) }
        try store.remove(account(value.hardwareID))
        journal = nil; code = nil; local = nil
    }
}
