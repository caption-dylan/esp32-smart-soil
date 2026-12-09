import Foundation
import Observation

public protocol ManagementRepository: Sendable {
    func renameHome(id: String, name: String) async throws -> Home
    func renameRoom(id: String, name: String) async throws -> Room
    func renameDevice(deviceID: String, name: String, roomID: String?) async throws -> Device
    func moveDevice(deviceID: String, name: String, homeID: String, roomID: String?) async throws -> Device
    func deleteHome(id: String) async throws
    func deleteRoom(id: String) async throws
    func unbindDevice(id: String) async throws
}
public enum SettingsMutation: Sendable {
    case createHome(String), renameHome(String, String), deleteHome(String)
    case createRoom(String, String), renameRoom(String, String), deleteRoom(String)
    case editDevice(String, String, String?), moveDevice(String, String, String, String?), unbind(String, disconnected: Bool)
}
public enum SettingsResult: Equatable, Sendable {
    case saved, invalid, conflict, unavailable, uncertain
}
public struct ServerConfiguration {
    static func validServicePath(_ path: String) -> Bool {
        ["", "/", "/soil", "/soil/"].contains(path)
    }
    public static func origin(_ input: String) -> URL? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 512, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !value.contains(" "), var parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              validServicePath(parts.percentEncodedPath), parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        parts.scheme = "https"; parts.host = host.lowercased()
        parts.path = parts.path == "/soil" || parts.path == "/soil/" ? "/soil" : ""
        return parts.url
    }
}
public protocol ServerHealthChecking: Sendable {
    func check(origin: URL) async throws
}
public struct ServerHealthCheck: ServerHealthChecking {
    public init() {}
    public func check(origin: URL) async throws {
        let client = try HTTPClient(origin: origin)
        let response: Acknowledgement = try await client.request("GET", "/healthz")
        guard response.healthy == true else { throw SmartHomeError.invalidResponse }
    }
}
public enum ServerCheckState: Equatable, Sendable { case idle, checking, reachable, failed }
@MainActor @Observable
public final class ServerSettingsModel {
    private let checker: any ServerHealthChecking
    public var draft = "" {
        didSet {
            if oldValue != draft { verified = nil; state = .idle }
        }
    }
    public private(set) var verified: URL?
    public private(set) var state: ServerCheckState = .idle
    public private(set) var checking = false
    public init(checker: any ServerHealthChecking = ServerHealthCheck()) { self.checker = checker }
    public var candidate: URL? { ServerConfiguration.origin(draft) }
    public var canSave: Bool { !checking && candidate != nil && candidate == verified && state == .reachable }
    // Scanning only stages a validated address; no network request or save.
    @discardableResult
    public func applyScannedAddress(_ payload: String) -> Bool {
        guard !checking, payload.utf8.count <= 512,
              let origin = ServerConfiguration.origin(payload) else { return false }
        draft = origin.absoluteString
        // Even scanning the same URL requires an explicit new connection test.
        verified = nil; state = .idle
        return true
    }
    public func test() async {
        guard !checking, let origin = candidate else { return }
        checking = true; state = .checking; verified = nil
        defer { checking = false }
        do {
            try await checker.check(origin: origin)
            try Task.checkCancellation()
            guard candidate == origin else { state = .idle; return }
            verified = origin; state = .reachable
        } catch { state = candidate == origin ? .failed : .idle }
    }
}
public struct IdentitySummary: Sendable, Equatable {
    public let fingerprint: String
    public let sessionStored: Bool
}
public protocol SettingsDiagnostics: Sendable {
    func identity() async throws -> IdentitySummary?
    func verifyIdentity() async throws -> IdentitySummary
    func attachLAN(deviceID: String, host: String) async throws
    func checkRemote() async throws
    func pendingSetups() async throws -> [PendingSetupRecord]
    func removePendingSetup(_ record: PendingSetupRecord) async throws
}
public extension SettingsDiagnostics {
    func pendingSetups() async throws -> [PendingSetupRecord] { throw SmartHomeError.unavailable }
    func removePendingSetup(_ record: PendingSetupRecord) async throws { throw SmartHomeError.unavailable }
}
public struct LiveSettingsDiagnostics: SettingsDiagnostics {
    let environment: LiveEnvironment
    public init(environment: LiveEnvironment) { self.environment = environment }
    public func identity() async throws -> IdentitySummary? { try await environment.auth.summary() }
    public func verifyIdentity() async throws -> IdentitySummary {
        try await environment.remote.verifySession()
        guard let summary = try await environment.auth.summary() else { throw SmartHomeError.invalidResponse }
        return summary
    }
    public func attachLAN(deviceID: String, host: String) async throws {
        guard let origin = SetupInput.lanOrigin(host) else { throw SmartHomeError.invalidEndpoint }
        _ = try await environment.remote.deviceInfo(deviceID: deviceID)
        try await environment.local.attachEndpoint(deviceID: deviceID, origin: origin)
        await environment.localAccess.setEnabled(true)
    }
    public func checkRemote() async throws { try await environment.remote.verifySession() }
    public func pendingSetups() async throws -> [PendingSetupRecord] {
        try await environment.pendingSetupManager().records()
    }
    public func removePendingSetup(_ record: PendingSetupRecord) async throws {
        try await environment.pendingSetupManager().remove(record)
    }
}
