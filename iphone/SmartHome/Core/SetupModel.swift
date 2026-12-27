import Foundation
import Observation

public enum SetupStep: Int, CaseIterable, Sendable {
    case identify = 1, connect, network, password, registering, finish, complete
}
public enum SetupIssue: String, Error, Sendable {
    case invalidCode, noHome, hotspot, pairing, scan, invalidWiFi, wifiPassword, wifiMissing, wifiNetwork
    case expired, proof, conflict, cloud, pending, storage, cancelled, unknown
}
public struct PairingVerificationFailure: Error, Sendable {
    public enum Stage: String, Sendable {
        case info = "info", challenge = "challenge", verify = "verify"
    }
    public let stage: Stage
    public let detail: String

    init(stage: Stage, error: Error) {
        self.stage = stage
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: detail = "请求超时 (NSURLError \(url.errorCode))"
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected,
                 .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
                detail = "TLS 或证书信任验证失败 (NSURLError \(url.errorCode))"
            default: detail = "网络连接失败 (NSURLError \(url.errorCode))"
            }
        } else if let failure = error as? SmartHomeError {
            switch failure {
            case .rejected(let status, _): detail = "设备返回 HTTP \(status)"
            case .invalidResponse: detail = "响应格式、设备标识或绑定状态不符合要求"
            default: detail = "设备验证失败"
            }
        } else {
            detail = "设备验证失败"
        }
    }

    public var message: String { "验证阶段：\(stage.rawValue) · \(detail)" }
}
public enum SetupPreparation: Sendable { case ready, resumeRegistration, resumeFinish }
public enum SetupRegistration: Sendable { case waiting, ready(Device), completed(Device) }
public protocol SetupService: Sendable {
    func prepare(pairing: PairingCode, homeID: String) async throws -> SetupPreparation
    func join() async throws
    func verify() async throws
    func scan(force: Bool) async throws -> WiFiScan
    func submit(ssid: String, password: String) async throws
    func localStatus() async throws -> WiFiStatus
    func leave() async
    func registration() async throws -> SetupRegistration
    func diagnosticSnapshot() async -> [String]
    func finish(name: String, roomID: String?) async throws -> Device
    func renew() async throws
    func cancel() async throws
    func attachLAN(host: String) async throws
}
public extension SetupService {
    func diagnosticSnapshot() async -> [String] { [] }
    func attachLAN(host: String) async throws { throw SetupIssue.pending }
}
public protocol SetupHotspot: Sendable {
    func join(ssid: String, password: String) async throws
    func leave(ssid: String) async
}

public extension PairingCode {
    static func parse(_ text: String) throws -> Self {
        guard text.utf8.count <= 4096, let data = text.data(using: .utf8),
              let code = try? JSONDecoder().decode(Self.self, from: data), code.isValid else { throw SetupIssue.invalidCode }
        return code
    }
    private static func token32(_ s: String) -> Bool {
        guard s.utf8.count == 43, s.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              let bytes = Data(base64Encoded: s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="),
              bytes.count == 32 else { return false }
        return Wire.base64URL(bytes) == s
    }
    var isValid: Bool {
        Wire.validID(hardwareId) && hardwareId.utf8.count <= 40 &&
        Self.token32(devicePublicKey) && Self.token32(ownershipProof) &&
        (ssid.hasPrefix("SmartSoil-") || ssid.hasPrefix("SmartHome-")) && (1...32).contains(ssid.utf8.count) &&
        ssid.utf8.allSatisfy { $0 >= 32 && $0 != 127 } &&
        (16...63).contains(apPassword.utf8.count) && apPassword.utf8.allSatisfy { (33...126).contains($0) } &&
        localPort == 8443 && localCertificateSHA256.utf8.count == 64 &&
        localCertificateSHA256.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
    static var demo: Self {
        Self(hardwareId: "demo-setup", devicePublicKey: Wire.base64URL(Data(repeating: 1, count: 32)),
             ownershipProof: Wire.base64URL(Data(repeating: 2, count: 32)), ssid: "SmartSoil-demo",
             apPassword: "demo-password-only", localCertificateSHA256: String(repeating: "a", count: 64), localPort: 8443)
    }
}
public enum SetupInput {
    public static func validWiFi(ssid: String, password: String, secured: Bool) -> Bool {
        guard (1...32).contains(ssid.utf8.count), ssid.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }),
              !password.utf8.contains(0) else { return false }
        if !secured { return password.isEmpty }
        let n = password.utf8.count
        return (8...63).contains(n) || (n == 64 && password.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
    }
    public static func lanOrigin(_ value: String) -> URL? {
        let host = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { Int($0) }
        let privateIPv4 = parts.count == 4 && octets.count == 4 &&
            octets.allSatisfy { (0...255).contains($0) } &&
            parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && ($0.count == 1 || $0.first != "0") } &&
            (octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
             (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254))
        let localName = host.hasSuffix(".local") && host.utf8.count <= 253 &&
            parts.allSatisfy { !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" &&
                $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }
        guard (privateIPv4 || localName), host != "192.168.4.1" else { return nil }
        var url = URLComponents()
        url.scheme = "https"; url.host = host; url.port = 8443
        return url.url
    }
    public static func deviceLocationPrefix(homeName: String, roomName: String?) -> String {
        homeName + "." + (roomName ?? "未分配房间") + "."
    }

    public static func defaultDeviceName(homeName: String, roomName: String?, deviceName: String) -> String {
        deviceLocationPrefix(homeName: homeName, roomName: roomName) + deviceName
    }

    // Normalize a local editing draft, never persist or modify the device here.
    public static func deviceNameDraft(_ name: String, homeName: String, roomName: String?) -> String {
        let prefix = deviceLocationPrefix(homeName: homeName, roomName: roomName)
        if name.hasPrefix(prefix) { return name }
        let roomPrefix = (roomName ?? "未分配房间") + "."
        // Older display conventions may have included only the room name.
        let base = name.hasPrefix(roomPrefix) ? String(name.dropFirst(roomPrefix.count)) : name
        return defaultDeviceName(homeName: homeName, roomName: roomName, deviceName: base)
    }

    // Replace only the known old location prefix, preserving the device-name suffix.
    public static func relocatedDeviceName(_ name: String, oldHome: String, oldRoom: String?,
                                           newHome: String, newRoom: String?) -> String {
        let oldPrefix = deviceLocationPrefix(homeName: oldHome, roomName: oldRoom)
        guard name.hasPrefix(oldPrefix), name.count > oldPrefix.count else { return name }
        return defaultDeviceName(homeName: newHome, roomName: newRoom,
                                 deviceName: String(name.dropFirst(oldPrefix.count)))
    }

    public static func validName(_ name: String) -> Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf8.count <= 80 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

@MainActor @Observable
public final class SetupModel {
    private let service: any SetupService
    public let isDemo: Bool
    public let homeID: String
    public private(set) var step: SetupStep = .identify
    public private(set) var issue: SetupIssue?
    public private(set) var pairingDiagnostic: String?
    public private(set) var registrationDiagnostics: [String] = []
    public private(set) var busy = false
    public private(set) var networks: [WiFiNetwork] = []
    public private(set) var device: Device?
    public private(set) var hotspotName = ""
    public private(set) var hotspotPassword = ""
    public private(set) var submitted = false
    public private(set) var prepared = false
    public private(set) var leftHotspot = false
    public private(set) var lanAttached = false
    public private(set) var lanAttachedHost: String?
    public var ssid = ""
    public var secured = true
    public var name = ""
    public var roomID: String? {
        didSet {
            guard oldValue != roomID, step == .finish, let homeName else { return }
            name = SetupInput.relocatedDeviceName(name, oldHome: homeName, oldRoom: roomName(oldValue),
                                                  newHome: homeName, newRoom: roomName(roomID))
        }
    }
    private let homeName: String?
    private let rooms: [Room]

    public init(service: any SetupService, homeID: String, isDemo: Bool,
                homeName: String? = nil, rooms: [Room] = []) {
        self.service = service; self.homeID = homeID; self.isDemo = isDemo
        self.homeName = homeName; self.rooms = rooms
    }

    private func roomName(_ id: String?) -> String? {
        rooms.first { $0.id == id }?.name
    }
    private func run(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; issue = nil; pairingDiagnostic = nil
        defer { busy = false }
        do { try await work() }
        catch is CancellationError { issue = .cancelled }
        catch let e as PairingVerificationFailure { issue = .pairing; pairingDiagnostic = e.message }
        catch let e as SetupIssue { issue = e }
        catch SmartHomeError.rejected(let status, _) {
            issue = status == 410 ? .expired : status == 403 ? .proof : status == 409 ? .conflict : .cloud
        }
        catch SmartHomeError.keychain(_) { issue = .storage }
        catch { issue = .unknown }
        registrationDiagnostics = await service.diagnosticSnapshot()
    }
    public func identify(_ text: String) async {
        await run {
            let pairing = try PairingCode.parse(text)
            try await prepare(pairing)
        }
    }
    public func demoCode() async {
        guard isDemo else { return }
        await run { try await prepare(.demo) }
    }
    private func prepare(_ code: PairingCode) async throws {
        guard step == .identify, Wire.validID(homeID) else { throw SetupIssue.noHome }
        let result = try await service.prepare(pairing: code, homeID: homeID)
        prepared = true; hotspotName = code.ssid; hotspotPassword = code.apPassword
        switch result {
        case .ready: step = .connect
        case .resumeRegistration, .resumeFinish:
            submitted = true; step = .registering
        }
    }
    public func connect(manual: Bool = false) async {
        await run {
            guard step == .connect, prepared else { return }
            if !manual { try await service.join() }
            try await service.verify()
            step = .network
            try await scanNetworks()
        }
    }
    private func scanNetworks() async throws {
        networks = []
        for attempt in 0..<12 {
            try Task.checkCancellation()
            let result = try await service.scan(force: attempt == 0)
            if result.status == "COMPLETED" {
                var seen = Set<String>()
                networks = result.items.sorted { $0.rssi > $1.rssi }.filter { $0.band == "2.4GHz" && seen.insert($0.ssid).inserted }
                return
            }
            if result.status == "FAILED" { throw SetupIssue.scan }
            try await Task.sleep(for: .seconds(1))
        }
        throw SetupIssue.scan
    }
    public func rescan() async {
        await run {
            guard step == .network else { return }
            try await service.verify()
            try await scanNetworks()
        }
    }
    public func select(_ ssid: String, secured: Bool) {
        guard step == .network, !busy, (1...32).contains(ssid.utf8.count) else { return }
        self.ssid = ssid; self.secured = secured; issue = nil; step = .password
    }
    public func backToNetworks() {
        guard step == .password, !busy, !submitted else { return }
        issue = nil; step = .network
    }
    public func sendWiFi(password: String) async {
        await run {
            guard step == .password, !submitted else { return }
            guard SetupInput.validWiFi(ssid: ssid, password: password, secured: secured) else { throw SetupIssue.invalidWiFi }
            try await service.verify()
            // Mark as submitted before awaiting the write; transport failure is not proof of failure.
            submitted = true; step = .registering
            do { try await service.submit(ssid: ssid, password: password) }
            catch let e as SetupIssue { throw e }
            catch { throw SetupIssue.pending }
            try await pollLocal()
        }
    }
    private func pollLocal() async throws {
        for _ in 0..<10 {
            try Task.checkCancellation()
            let status: WiFiStatus
            do { status = try await service.localStatus() }
            catch {
                // The device intentionally shuts down its provisioning AP as soon as
                // cloud registration succeeds. A lost local HTTPS connection is therefore
                // an expected hand-off signal, not a registration failure.
                return
            }
            if status.status == "REGISTERED" { return }
            if let code = status.errorCode {
                switch code {
                case "WIFI_AUTH_FAILED": submitted = false; step = .password; throw SetupIssue.wifiPassword
                case "WIFI_NOT_FOUND": submitted = false; step = .network; throw SetupIssue.wifiMissing
                case "SESSION_EXPIRED": throw SetupIssue.expired
                case "INVALID_DEVICE_PROOF": throw SetupIssue.proof
                case "RESOURCE_CONFLICT": throw SetupIssue.conflict
                case "NETWORK_UNREACHABLE": throw SetupIssue.wifiNetwork
                default: throw SetupIssue.pending
                }
            }
            if status.status == "FAILED" { throw SetupIssue.wifiNetwork }
            try await Task.sleep(for: .seconds(1))
        }
        // Do not report a failed connection merely because the device did not
        // answer within the local polling window. Keep the submitted state and let
        // the user switch back to the home Wi-Fi to confirm the cloud session.
        return
    }
    public func queryLocal() async {
        await run {
            guard step == .registering, !leftHotspot else { return }
            try await pollLocal()
        }
    }
    public func reconnectForStatus(manual: Bool = false) async {
        await run {
            guard step == .registering else { return }
            leftHotspot = false
            if !manual { try await service.join() }
            try await service.verify()
            try await pollLocal()
        }
    }
    public func returnToHomeWiFi() async {
        await run {
            guard step == .registering else { return }
            await service.leave(); leftHotspot = true
        }
    }
    public func checkRegistration() async {
        await run {
            guard step == .registering, leftHotspot else { return }
            // User explicitly confirms that the phone is back on its normal network.
            leftHotspot = true
            for _ in 0..<8 {
                try Task.checkCancellation()
                switch try await service.registration() {
                case .waiting: try await Task.sleep(for: .seconds(2))
                case .ready(let value):
                    device = value; roomID = value.roomId
                    if let homeName {
                        let prefix = SetupInput.deviceLocationPrefix(homeName: homeName, roomName: roomName(roomID))
                        name = value.name.hasPrefix(prefix) ? value.name :
                            SetupInput.defaultDeviceName(homeName: homeName, roomName: roomName(roomID), deviceName: value.name)
                    } else { name = value.name }
                    step = .finish; return
                case .completed(let value):
                    // A resumed completed binding may already have a user-defined name.
                    device = value; name = value.name; roomID = value.roomId; step = .finish; return
                }
            }
            throw SetupIssue.pending
        }
    }
    public func renewClaim() async {
        await run {
            guard step == .registering, leftHotspot else { return }
            try await service.renew()
            submitted = false; leftHotspot = false; step = .connect
        }
    }
    public func finish() async {
        await run {
            guard step == .finish, SetupInput.validName(name) else { throw SetupIssue.invalidCode }
            device = try await service.finish(name: name.trimmingCharacters(in: .whitespacesAndNewlines), roomID: roomID)
            hotspotPassword = ""; step = .complete
        }
    }
    public func attachLAN(host: String) async {
        await run {
            guard step == .complete, !isDemo, SetupInput.lanOrigin(host) != nil else { throw SetupIssue.invalidCode }
            lanAttached = false; lanAttachedHost = nil
            try await service.attachLAN(host: host)
            lanAttached = true; lanAttachedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    public func suspend() async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        await service.leave()
        hotspotPassword = ""
        return true
    }
    public func cancelSetup() async -> Bool {
        guard !busy, step != .complete else { return false }
        if !prepared { return true }
        var cancelled = false
        await run { try await service.cancel(); hotspotPassword = ""; cancelled = true }
        return cancelled
    }
}
