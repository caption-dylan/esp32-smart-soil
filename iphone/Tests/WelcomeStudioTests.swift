import XCTest
@testable import SmartHomeCore

final class WelcomeStudioTests: XCTestCase {
    @MainActor
    func testCameraRefreshDoesNotRequestAndScanDoes() async {
        let service = TestCamera(status: .notDetermined, response: .denied)
        let model = CameraPermissionModel(service: service)
        await model.refresh()
        let before = await service.requests
        XCTAssertEqual(before, 0)
        let scanned = await model.scanRequested()
        XCTAssertFalse(scanned)
        XCTAssertEqual(model.access, .denied)
        _ = await model.scanRequested()
        let after = await service.requests
        XCTAssertEqual(after, 1)
    }

    @MainActor
    func testCameraRecoveryFromSettingsDoesNotRequestAgain() async {
        let service = TestCamera(status: .denied, response: .denied)
        let model = CameraPermissionModel(service: service)
        let denied = await model.scanRequested()
        XCTAssertFalse(denied)
        await service.setStatus(.authorized)
        await model.refresh()
        XCTAssertEqual(model.access, .authorized)
        let allowed = await model.scanRequested()
        XCTAssertTrue(allowed)
        let requests = await service.requests
        XCTAssertEqual(requests, 0)
    }

    @MainActor
    func testRestrictedAndUnavailableCameraNeverRequest() async {
        for status in [CameraAccess.restricted, .unavailable] {
            let service = TestCamera(status: status, response: .authorized)
            let model = CameraPermissionModel(service: service)
            let allowed = await model.scanRequested()
            XCTAssertFalse(allowed)
            let requests = await service.requests
            XCTAssertEqual(requests, 0)
        }
    }

    @MainActor
    func testLANProbeIsExplicitAndCanBeDisabled() async {
        let gate = LocalAccessGate()
        let probe = TestLANProbe()
        let model = LANPermissionModel(probe: probe, gate: gate)
        let initial = await gate.allowsLocalRouting()
        let calls = await probe.calls
        XCTAssertFalse(initial)
        XCTAssertEqual(calls, 0)
        await model.check()
        XCTAssertEqual(model.observation, .blocked)
        let blocked = await gate.allowsLocalRouting()
        XCTAssertFalse(blocked)
        await probe.setResult(.inconclusive)
        await model.check()
        XCTAssertEqual(model.observation, .inconclusive)
        let uncertain = await gate.allowsLocalRouting()
        XCTAssertFalse(uncertain)
        await probe.setResult(.reachable)
        await model.check()
        XCTAssertEqual(model.observation, .reachable)
        let enabled = await gate.allowsLocalRouting()
        XCTAssertTrue(enabled)
        await model.useRemoteOnly()
        let disabled = await gate.allowsLocalRouting()
        XCTAssertFalse(disabled)
    }

    func testHybridPrefersFreshCloudEvenWhenLANIsEnabled() async throws {
        let remote = MockRepository()
        let provider = CountingLocalProvider()
        let gate = LocalAccessGate()
        let hybrid = HybridRepository(remote: remote, local: provider, accessGate: gate)
        _ = try await hybrid.snapshot()
        _ = try await hybrid.reading(deviceID: "mock-soil")
        _ = try await hybrid.command(deviceID: "mock-soil", commandID: "state1", action: "REQUEST_STATE", params: [:])
        let initial = await provider.calls
        XCTAssertEqual(initial, 0)
        // A fresh cloud state is authoritative and should never trigger a
        // redundant LAN/TLS connection, even after the user opts in.
        await gate.setEnabled(true)
        _ = try await hybrid.reading(deviceID: "mock-soil")
        let enabled = await provider.calls
        XCTAssertEqual(enabled, 0)
        await gate.setEnabled(false)
        _ = try await hybrid.reading(deviceID: "mock-soil")
        let disabled = await provider.calls
        XCTAssertEqual(disabled, 0)
    }
}
private actor TestCamera: CameraPermissionService {
    var current: CameraAccess
    let response: CameraAccess
    private(set) var requests = 0
    init(status: CameraAccess, response: CameraAccess) {
        current = status; self.response = response
    }
    func status() async -> CameraAccess { current }
    func request() async -> CameraAccess { requests += 1; current = response; return current }
    func setStatus(_ value: CameraAccess) { current = value }
}
private actor TestLANProbe: LANPermissionProbe {
    private var result: LANAccessObservation = .blocked
    private(set) var calls = 0
    func setResult(_ value: LANAccessObservation) { result = value }
    func check() async -> LANAccessObservation { calls += 1; return result }
}
private actor CountingLocalProvider: DeviceLocalProvider {
    private(set) var calls = 0
    func client(deviceID: String) async throws -> any DeviceLocalRepository {
        calls += 1
        throw SmartHomeError.noLocalCredential
    }
}
