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
}
