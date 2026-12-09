import XCTest
import CryptoKit
@testable import SmartHomeCore

final class SettingsStudioTests: XCTestCase {
    func testServerOriginRejectsSecretsAndPaths() throws {
        XCTAssertEqual(ServerConfiguration.origin(" HTTPS://Example.COM/ ")?.absoluteString, "https://example.com")
        XCTAssertEqual(ServerConfiguration.origin("https://example.com:8443")?.absoluteString, "https://example.com:8443")
        XCTAssertEqual(ServerConfiguration.origin("https://192.0.2.1/soil/")?.absoluteString, "https://192.0.2.1/soil")
        for value in ["https://example.com/soil/../api", "https://example.com/%73oil", "https://example.com/soil//", "http://example.com", "https://user:pass@example.com", "https://example.com/api", "https://example.com?token=secret", "https://example.com#fragment", "https://example.com:0", ""] {
            XCTAssertNil(ServerConfiguration.origin(value), value)
        }
    }
    @MainActor
    func testScannedServerAddressRequiresExplicitCheck() async {
        let checker = TestHealthChecker()
        let model = ServerSettingsModel(checker: checker)
        model.draft = "https://one.example"
        await model.test()
        XCTAssertTrue(model.canSave)
        XCTAssertFalse(model.applyScannedAddress("http://example.com/soil"))
        XCTAssertFalse(model.applyScannedAddress("https://example.com/soil?token=secret"))
        XCTAssertFalse(model.applyScannedAddress("{\"hardwareId\":\"device\"}"))
        XCTAssertFalse(model.applyScannedAddress(String(repeating: "x", count: 513)))
        XCTAssertEqual(model.draft, "https://one.example")
        XCTAssertTrue(model.canSave)

        XCTAssertTrue(model.applyScannedAddress(" https://192.0.2.1/soil/ "))
        XCTAssertEqual(model.draft, "https://192.0.2.1/soil")
        XCTAssertEqual(model.state, .idle)
        XCTAssertNil(model.verified)
        XCTAssertFalse(model.canSave)
        await model.test()
        XCTAssertTrue(model.canSave)
        XCTAssertTrue(model.applyScannedAddress("https://192.0.2.1/soil"))
        XCTAssertFalse(model.canSave)
    }
    @MainActor
    func testServerSaveRequiresMatchingSuccessfulCheck() async {
        let checker = TestHealthChecker()
        let model = ServerSettingsModel(checker: checker)
        model.draft = "https://one.example"
        XCTAssertFalse(model.canSave)
        await model.test()
        XCTAssertTrue(model.canSave)
        model.draft = "https://two.example"
        XCTAssertFalse(model.canSave)
        await checker.fail()
        await model.test()
        XCTAssertEqual(model.state, .failed)
        XCTAssertFalse(model.canSave)
    }
    @MainActor
    func testHomeAndRoomManagementAndNonemptyProtection() async throws {
        let repo = MockRepository()
        let model = HomeStudioModel(repository: repo, isDemo: true)
        await model.load()
        let rename = await model.manage(.renameHome("mock-home", "Garden Home"))
        XCTAssertEqual(rename, .saved)
        XCTAssertEqual(model.homes.first?.name, "Garden Home")
        let conflict = await model.manage(.deleteHome("mock-home"))
        XCTAssertEqual(conflict, .conflict)
        let create = await model.manage(.createRoom("mock-home", "Garden"))
        XCTAssertEqual(create, .saved)
        let room = try XCTUnwrap(model.rooms.first { $0.name == "Garden" })
        let renamed = await model.manage(.renameRoom(room.id, "Terrace"))
        XCTAssertEqual(renamed, .saved)
        let occupied = await model.manage(.deleteRoom("mock-balcony"))
        XCTAssertEqual(occupied, .conflict)
        let deleted = await model.manage(.deleteRoom(room.id))
        XCTAssertEqual(deleted, .saved)
        XCTAssertFalse(model.rooms.contains { $0.id == room.id })
    }
    @MainActor
    func testDeviceRoomValidationAndExplicitUnbind() async {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        let invalid = await model.manage(.editDevice("mock-soil", "Soil", "invalid-room"))
        XCTAssertEqual(invalid, .invalid)
        let edit = await model.manage(.editDevice("mock-soil", "Soil", nil))
        XCTAssertEqual(edit, .saved)
        XCTAssertEqual(model.card("mock-soil")?.device.name, "Soil")
        XCTAssertNil(model.card("mock-soil")?.device.roomId)
        let refused = await model.manage(.unbind("mock-soil", disconnected: false))
        XCTAssertEqual(refused, .invalid)
        XCTAssertNotNil(model.card("mock-soil"))
        let confirmed = await model.manage(.unbind("mock-soil", disconnected: true))
        XCTAssertEqual(confirmed, .saved)
        XCTAssertNil(model.card("mock-soil"))
    }
    @MainActor
    func testMoveDeviceBetweenHomesKeepsIdentityAndConfiguration() async throws {
        let repo = MockRepository()
        let model = HomeStudioModel(repository: repo, isDemo: true)
        let home = try await repo.createHome(name: "Second home")
        let room = try await repo.createRoom(homeID: home.id, name: "Garden")
        await model.load()
        let original = try XCTUnwrap(model.card("mock-soil"))
        let invalid = await model.manage(.moveDevice("mock-soil", "Soil", home.id, "mock-balcony"))
        XCTAssertEqual(invalid, .invalid)
        let moved = await model.manage(.moveDevice("mock-soil", "Soil", home.id, room.id))
        XCTAssertEqual(moved, .saved)
        let updated = try XCTUnwrap(model.card("mock-soil"))
        XCTAssertEqual(updated.device.homeId, home.id)
        XCTAssertEqual(updated.device.roomId, room.id)
        XCTAssertEqual(updated.device.hardwareId, original.device.hardwareId)
        XCTAssertEqual(updated.config, original.config)
        XCTAssertFalse(model.visibleCards.contains { $0.id == "mock-soil" })
        model.selectHome(home.id)
        XCTAssertTrue(model.visibleCards.contains { $0.id == "mock-soil" })
        let unassigned = await model.manage(.moveDevice("mock-soil", "Soil", "mock-home", nil))
        XCTAssertEqual(unassigned, .saved)
        XCTAssertNil(model.card("mock-soil")?.device.roomId)
    }
    func testPendingSetupRemovalClearsOnlyMatchingJournal() async throws {
        let store = TestSettingsStore()
        let old = SetupJournal(hardwareID: "soil-01", homeID: "home", pin: "old", localToken: "local",
                               sessionID: "session", claimToken: "claim", expiresAt: Date(), submitted: false)
        try store.write(Wire.encoder().encode(old), account: "setup.scope.soil-01")
        try store.write(Data([1]), account: "installation.scope.key")
        let remote = PendingTestRemote(status: "EXPIRED")
        let manager = PendingSetupManager(remote: remote, store: store, scope: "scope")
        let rows = try await manager.records()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.status, "EXPIRED")
        try await manager.remove(XCTUnwrap(rows.first))
        XCTAssertNil(try store.read("setup.scope.soil-01"))
        XCTAssertNotNil(try store.read("installation.scope.key"))
        let remaining = try await manager.records()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testPendingSetupRemovalRefusesCompletedSession() async throws {
        let store = TestSettingsStore()
        let remote = PendingTestRemote(status: "REGISTERED")
        let manager = PendingSetupManager(remote: remote, store: store, scope: "scope")
        let rows = try await manager.records()
        let record = try XCTUnwrap(rows.first)
        await remote.setStatus("COMPLETED")
        do {
            try await manager.remove(record)
            XCTFail("completed session must not be removed")
        } catch SetupIssue.conflict {}
        let status = await remote.status
        XCTAssertEqual(status, "COMPLETED")
    }

    func testIdentitySummaryDoesNotCreateIdentityOrExposeSecret() async throws {
        let store = TestSettingsStore()
        let a = InstallationAuth(client: try HTTPClient(origin: XCTUnwrap(URL(string: "https://one.example"))), store: store)
        let b = InstallationAuth(client: try HTTPClient(origin: XCTUnwrap(URL(string: "https://two.example"))), store: store)
        let initialA = try await a.summary()
        let initialB = try await b.summary()
        XCTAssertNil(initialA)
        XCTAssertNil(initialB)
        XCTAssertEqual(store.count, 0)
        let key = Curve25519.Signing.PrivateKey()
        let scope = SHA256.hash(data: Data("https://one.example".utf8)).map { String(format: "%02x", $0) }.joined()
        try store.write(Wire.encoder().encode(InstallationIdentity(id: "test-installation", seed: key.rawRepresentation)), account: "installation." + scope + ".key")
        let summary = try await a.summary()
        let other = try await b.summary()
        XCTAssertEqual(summary?.fingerprint, SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(summary?.sessionStored, false)
        XCTAssertNil(other)
        XCTAssertEqual(store.count, 1)
    }
}
private actor TestHealthChecker: ServerHealthChecking {
    private var failing = false
    func fail() { failing = true }
    func check(origin: URL) async throws { if failing { throw SmartHomeError.unavailable } }
}
private final class TestSettingsStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    func read(_ account: String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return items[account] }
    func write(_ data: Data, account: String) throws { lock.lock(); defer { lock.unlock() }; items[account] = data }
    func remove(_ account: String) throws { lock.lock(); defer { lock.unlock() }; items.removeValue(forKey: account) }
    func accounts(prefix: String) throws -> [String] { lock.lock(); defer { lock.unlock() }; return items.keys.filter { $0.hasPrefix(prefix) } }
}

private actor PendingTestRemote: PendingSetupRemote {
    private(set) var status: String
    init(status: String) { self.status = status }
    func setStatus(_ status: String) { self.status = status }
    private func session() -> ProvisioningSession {
        ProvisioningSession(id: "session", hardwareId: "soil-01", homeId: "home", roomId: nil,
                            deviceId: nil, status: status, errorCode: nil, createdAt: Date(),
                            expiresAt: Date(), completedAt: nil)
    }
    func unfinishedProvisioning() async throws -> [ProvisioningSession] {
        status == "CANCELLED" || status == "COMPLETED" ? [] : [session()]
    }
    func provisioning(sessionID: String) async throws -> ProvisioningSession {
        guard sessionID == "session" else { throw SmartHomeError.rejected(status: 404, code: "NOT_FOUND") }
        return session()
    }
    func cancel(sessionID: String) async throws {
        guard status != "COMPLETED" else { throw SetupIssue.conflict }
        status = "CANCELLED"
    }
}
