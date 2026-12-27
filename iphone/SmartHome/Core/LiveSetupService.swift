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
    private var registrationDiagnostics: [String] = []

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
    private func safeError(_ error: Error) -> String {
        if let error = error as? SmartHomeError {
            switch error {
            case .rejected(let status, let code): return "HTTP \(status), code=\(code)"
            case .invalidResponse: return "响应结构无效"
            case .unavailable: return "服务不可用"
            case .keychain(_): return "Keychain 读取或写入失败"
            default: return "请求失败：\(String(describing: error))"
            }
        }
        if let error = error as? URLError { return "网络错误：\(error.code.rawValue)" }
        return String(describing: error)
    }
    public func diagnosticSnapshot() -> [String] { registrationDiagnostics }

    private func checkedSession(_ value: SetupJournal) async throws -> ProvisioningSession {
        let suffix = String(value.sessionID.suffix(8))
        registrationDiagnostics = ["Session 查询：请求中（ID 尾码 \(suffix)）",
                                   "二维码 Hardware ID：\(value.hardwareID)",
                                   "目标 Home ID：\(value.homeID)"]
        let session: ProvisioningSession
        do {
            session = try await remote.provisioning(sessionID: value.sessionID)
        } catch {
            registrationDiagnostics.append("Session 查询：失败，\(safeError(error))")
            throw error
        }
        registrationDiagnostics[0] = "Session 查询：HTTP 200，status=\(session.status)，deviceId=\(session.deviceId ?? "空")"
        let hardwareMatches = session.hardwareId == value.hardwareID
        let homeMatches = session.homeId == value.homeID
        let idMatches = session.id == value.sessionID
        registrationDiagnostics.append("Session Hardware ID：\(hardwareMatches ? "匹配" : "不匹配")")
        registrationDiagnostics.append("Session Home ID：\(homeMatches ? "匹配" : "不匹配")")
        registrationDiagnostics.append("Session ID：\(idMatches ? "匹配" : "不匹配")")
        guard hardwareMatches, homeMatches, idMatches else { throw SetupIssue.proof }
        return session
    }
    public func registration() async throws -> SetupRegistration {
        let value: SetupJournal
        do { value = try active() }
        catch {
            registrationDiagnostics = ["本地配网记录：读取失败，\(safeError(error))"]
            throw error
        }
        let session = try await checkedSession(value)
        switch session.status {
        case "PENDING":
            registrationDiagnostics.append("服务端判定：设备尚未注册（PENDING）")
            return .waiting
        case "EXPIRED":
            registrationDiagnostics.append("服务端判定：配网会话已过期")
            throw SetupIssue.expired
        case "CANCELLED":
            registrationDiagnostics.append("服务端判定：配网会话已取消")
            throw SetupIssue.cancelled
        case "REGISTERED", "COMPLETED":
            guard let id = session.deviceId else {
                registrationDiagnostics.append("设备查询：未执行，Session 缺少 Device ID")
                throw SetupIssue.proof
            }
            guard value.registeredID == nil || value.registeredID == id else {
                registrationDiagnostics.append("设备查询：未执行，本地记录与 Session Device ID 不一致")
                throw SetupIssue.proof
            }
            registrationDiagnostics.append("设备详情查询：请求中（Device ID 尾码 \(id.suffix(8))）")
            let device: Device
            do {
                device = try await remote.deviceInfo(deviceID: id)
            } catch {
                registrationDiagnostics.append("设备详情查询：失败，\(safeError(error))")
                throw error
            }
            registrationDiagnostics.append("设备详情查询：HTTP 200")
            let deviceIDMatches = device.id == id
            let hardwareMatches = device.hardwareId == value.hardwareID
            let homeMatches = device.homeId == value.homeID
            registrationDiagnostics.append("Device ID：\(deviceIDMatches ? "匹配" : "不匹配")")
            registrationDiagnostics.append("Device Hardware ID：\(hardwareMatches ? "匹配" : "不匹配")")
            registrationDiagnostics.append("Device Home ID：\(homeMatches ? "匹配" : "不匹配")")
            guard deviceIDMatches, hardwareMatches, homeMatches else { throw SetupIssue.proof }
            var updated = value
            updated.registeredID = id
            try persist(updated)
            registrationDiagnostics.append("最终结果：身份验证通过")
            if session.status == "COMPLETED" { return .completed(device) }
            return .ready(device)
        default:
            registrationDiagnostics.append("服务端返回未知 Session Status：\(session.status)")
            throw SetupIssue.unknown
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
