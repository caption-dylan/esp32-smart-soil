import Foundation
import Observation

public enum CameraAccess: Equatable, Sendable {
    case notDetermined, authorized, denied, restricted, unavailable
}
public protocol CameraPermissionService: Sendable {
    func status() async -> CameraAccess
    func request() async -> CameraAccess
}
@MainActor @Observable
public final class CameraPermissionModel {
    private let service: any CameraPermissionService
    public private(set) var access: CameraAccess = .notDetermined
    public private(set) var requesting = false
    public init(service: any CameraPermissionService) { self.service = service }
    public func refresh() async {
        guard !requesting else { return }
        access = await service.status()
    }
    // Only invoked by the scan button; never by initialization or refresh.
    public func scanRequested() async -> Bool {
        guard !requesting else { return false }
        requesting = true
        defer { requesting = false }
        access = await service.status()
        if access == .notDetermined { access = await service.request() }
        return access == .authorized
    }
}

public enum LANAccessObservation: Equatable, Sendable {
    case unchecked, checking, reachable, blocked, inconclusive
}
public protocol LANPermissionProbe: Sendable {
    func check() async -> LANAccessObservation
}
// App routing preference, NOT an operating-system authorization flag.
public actor LocalAccessGate {
    private var enabled = false
    public init() {}
    public func allowsLocalRouting() -> Bool { enabled }
    public func setEnabled(_ value: Bool) { enabled = value }
}
@MainActor @Observable
public final class LANPermissionModel {
    private let probe: any LANPermissionProbe
    private let gate: LocalAccessGate
    public private(set) var observation: LANAccessObservation = .unchecked
    public init(probe: any LANPermissionProbe, gate: LocalAccessGate) {
        self.probe = probe; self.gate = gate
    }
    public func check() async {
        guard observation != .checking else { return }
        observation = .checking
        await gate.setEnabled(false)
        let result = await probe.check()
        if Task.isCancelled { observation = .unchecked; return }
        observation = result
        await gate.setEnabled(result == .reachable)
    }
    public func useRemoteOnly() async {
        guard observation != .checking else { return }
        await gate.setEnabled(false)
        observation = .unchecked
    }
}
