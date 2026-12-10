import XCTest
@testable import SmartHomeCore

final class SetupStudioTests: XCTestCase {
    func testDeviceNameEditingDraft() {
        XCTAssertEqual(SetupInput.deviceNameDraft("Smart Soil", homeName: "我的家", roomName: "阳台"),
                       "我的家.阳台.Smart Soil")
        XCTAssertEqual(SetupInput.deviceNameDraft("阳台.Smart Soil", homeName: "我的家", roomName: "阳台"),
                       "我的家.阳台.Smart Soil")
        XCTAssertEqual(SetupInput.deviceNameDraft("我的家.阳台.兰花.养护", homeName: "我的家", roomName: "阳台"),
                       "我的家.阳台.兰花.养护")
        XCTAssertEqual(SetupInput.deviceNameDraft("兰花养护", homeName: "我的家", roomName: nil),
                       "我的家.未分配房间.兰花养护")
    }

    func testDeviceLocationNaming() {
        XCTAssertEqual(SetupInput.defaultDeviceName(homeName: "我的家", roomName: nil, deviceName: "Smart Soil"),
                       "我的家.未分配房间.Smart Soil")
        XCTAssertEqual(SetupInput.relocatedDeviceName("我的家.阳台.Smart Soil", oldHome: "我的家", oldRoom: "阳台",
                                                      newHome: "新家", newRoom: "客厅"), "新家.客厅.Smart Soil")
        XCTAssertEqual(SetupInput.relocatedDeviceName("我的家.阳台.兰花.养护", oldHome: "我的家", oldRoom: "阳台",
                                                      newHome: "我的家", newRoom: nil), "我的家.未分配房间.兰花.养护")
        XCTAssertEqual(SetupInput.relocatedDeviceName("兰花养护", oldHome: "我的家", oldRoom: "阳台",
                                                      newHome: "新家", newRoom: "客厅"), "兰花养护")
    }

    func testPairingDiagnosticContainsOnlyStageAndSafeErrorCode() {
        let timeout = PairingVerificationFailure(stage: .info, error: URLError(.timedOut))
        XCTAssertTrue(timeout.message.contains("info"))
        XCTAssertTrue(timeout.message.contains("-1001"))
        let rejected = PairingVerificationFailure(stage: .verify, error: SmartHomeError.rejected(status: 403, code: "private-response"))
        XCTAssertTrue(rejected.message.contains("HTTP 403"))
        XCTAssertFalse(rejected.message.contains("private-response"))
    }
    func testPairingCodeAndWiFiValidation() throws {
        let json = try JSONEncoder().encode(PairingCode.demo)
        let parsed = try PairingCode.parse(String(decoding: json, as: UTF8.self))
        XCTAssertEqual(parsed.hardwareId, "demo-setup")
        XCTAssertThrowsError(try PairingCode.parse("https://example.com"))
        let wrongPort = String(decoding: json, as: UTF8.self).replacingOccurrences(of: "8443", with: "80")
        XCTAssertThrowsError(try PairingCode.parse(wrongPort))
        XCTAssertTrue(SetupInput.validWiFi(ssid: "家庭", password: "password123", secured: true))
        XCTAssertFalse(SetupInput.validWiFi(ssid: "Home", password: "short", secured: true))
        XCTAssertFalse(SetupInput.validWiFi(ssid: "Guest", password: "not-empty", secured: false))
        XCTAssertTrue(SetupInput.validWiFi(ssid: "Guest", password: "", secured: false))
        XCTAssertTrue(SetupInput.validWiFi(ssid: "Home", password: String(repeating: "a", count: 64), secured: true))
        XCTAssertFalse(SetupInput.validWiFi(ssid: "Home", password: String(repeating: "z", count: 64), secured: true))
        XCTAssertEqual(SetupInput.lanOrigin("192.168.1.100")?.absoluteString, "https://192.168.1.100:8443")
        XCTAssertNotNil(SetupInput.lanOrigin("smartsoil-abcdef.local"))
        XCTAssertNil(SetupInput.lanOrigin("192.168.4.1"))
        XCTAssertNil(SetupInput.lanOrigin("example.com"))
        XCTAssertNil(SetupInput.lanOrigin("https://192.168.1.100"))
    }
    @MainActor
    func testDemoFullSetupUpdatesHome() async throws {
        let repository = MockRepository(studio: true)
        let model = SetupModel(service: MockSetupService(repository: repository), homeID: "mock-home", isDemo: true)
        await model.demoCode()
        XCTAssertEqual(model.step, .connect)
        await model.connect()
        XCTAssertEqual(model.step, .network)
        XCTAssertEqual(model.networks.count, 3)
        model.select("Home-2.4G", secured: true)
        XCTAssertEqual(model.step, .password)
        await model.sendWiFi(password: "password123")
        XCTAssertEqual(model.step, .registering)
        await model.returnToHomeWiFi()
        await model.checkRegistration()
        XCTAssertEqual(model.step, .finish)
        model.name = "New irrigation device"
        model.roomID = "mock-garden"
        await model.finish()
        XCTAssertEqual(model.step, .complete)
        let device = try XCTUnwrap(model.device)
        let snapshot = try await repository.snapshot()
        XCTAssertEqual(snapshot.devices.count, 5)
        XCTAssertTrue(snapshot.devices.contains { $0.id == device.id && $0.roomId == "mock-garden" })
        XCTAssertTrue(model.hotspotPassword.isEmpty)
    }
    @MainActor
    func testWrongPasswordReturnsToSameStep() async {
        let model = SetupModel(service: MockSetupService(repository: MockRepository()), homeID: "mock-home", isDemo: true)
        await model.demoCode()
        await model.connect()
        model.select("Home-2.4G", secured: true)
        await model.sendWiFi(password: "wrong-password")
        XCTAssertEqual(model.step, .password)
        XCTAssertEqual(model.issue, .wifiPassword)
        XCTAssertFalse(model.submitted)
        await model.sendWiFi(password: "password123")
        XCTAssertEqual(model.step, .registering)
        XCTAssertTrue(model.submitted)
    }
    @MainActor
    func testUncertainSubmitRequiresReadbackNotReplay() async {
        let service = UncertainSetupService()
        let model = SetupModel(service: service, homeID: "mock-home", isDemo: true)
        await model.demoCode()
        await model.connect()
        model.select("Home-2.4G", secured: true)
        await model.sendWiFi(password: "password123")
        XCTAssertEqual(model.issue, .pending)
        XCTAssertEqual(model.step, .registering)
        await model.sendWiFi(password: "password123")
        let count = await service.writeCount
        XCTAssertEqual(count, 1)
        await model.returnToHomeWiFi()
        await model.checkRegistration()
        XCTAssertEqual(model.step, .finish)
    }
    func testPendingDeviceHiddenFromHybridSnapshot() async throws {
        let repo = MockRepository()
        let hybrid = HybridRepository(remote: repo, local: PendingSetupProvider())
        let snapshot = try await hybrid.snapshot()
        XCTAssertEqual(snapshot.homes.count, 1)
        XCTAssertTrue(snapshot.devices.isEmpty)
    }
    @MainActor
    func testInvalidCodeAndCancel() async {
        let model = SetupModel(service: MockSetupService(repository: MockRepository()), homeID: "mock-home", isDemo: true)
        await model.identify("{}")
        XCTAssertEqual(model.step, .identify)
        XCTAssertEqual(model.issue, .invalidCode)
        await model.demoCode()
        let cancelled = await model.cancelSetup()
        XCTAssertTrue(cancelled)
        XCTAssertTrue(model.hotspotPassword.isEmpty)
    }
}
private actor UncertainSetupService: SetupService {
    private let mock = MockSetupService(repository: MockRepository())
    private(set) var writeCount = 0
    func prepare(pairing: PairingCode, homeID: String) async throws -> SetupPreparation {
        try await mock.prepare(pairing: pairing, homeID: homeID)
    }
    func join() async throws { try await mock.join() }
    func verify() async throws { try await mock.verify() }
    func scan(force: Bool) async throws -> WiFiScan { try await mock.scan(force: force) }
    func submit(ssid: String, password: String) async throws {
        writeCount += 1
        try await mock.submit(ssid: ssid, password: password)
        throw SetupIssue.pending
    }
    func localStatus() async throws -> WiFiStatus { try await mock.localStatus() }
    func leave() async { await mock.leave() }
    func registration() async throws -> SetupRegistration { try await mock.registration() }
    func finish(name: String, roomID: String?) async throws -> Device { try await mock.finish(name: name, roomID: roomID) }
    func renew() async throws { try await mock.renew() }
    func cancel() async throws { try await mock.cancel() }
}

private struct PendingSetupProvider: DeviceLocalProvider {
    func client(deviceID: String) async throws -> any DeviceLocalRepository { throw SmartHomeError.noLocalCredential }
    func isPendingSetup(hardwareID: String) async throws -> Bool { true }
}
