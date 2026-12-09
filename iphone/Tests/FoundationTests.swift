import XCTest
@testable import SmartHomeCore

final class FoundationTests: XCTestCase {
    func testGoAndLANStateDecoding() throws {
        let json = """
        {"deviceId":"soil","online":true,"bootId":"boot","sequence":3,"configVersion":2,
        "uptimeSeconds":10,"reportedAt":"2026-12-08T19:51:36.2041558Z",
        "properties":{"soilMoisture":46.5,"sensorHealthy":true,"pumpEnabled":false}}
        """
        let state = try Wire.decoder().decode(DeviceState.self, from: Data(json.utf8))
        XCTAssertEqual(state.moisture, 46.5)
        XCTAssertEqual(state.pumpEnabled, false)
        XCTAssertNil(state.receivedAt)
        XCTAssertNotNil(state.reportedAt)
    }
    func testServicePrefixForRESTAndWebSocket() throws {
        let client = try HTTPClient(origin: XCTUnwrap(URL(string: "https://192.0.2.1/soil/")))
        XCTAssertEqual(try client.url(path: "/healthz").absoluteString, "https://192.0.2.1/soil/healthz")
        XCTAssertEqual(try client.url(path: "/api/v1/homes").absoluteString, "https://192.0.2.1/soil/api/v1/homes")
        let socket = try client.webSocket(token: "test")
        XCTAssertEqual(socket.originalRequest?.url?.absoluteString, "wss://192.0.2.1/soil/api/v1/ws/client")
        socket.cancel()
        let root = try HTTPClient(origin: XCTUnwrap(URL(string: "https://example.com")))
        XCTAssertEqual(try root.url(path: "/healthz").absoluteString, "https://example.com/healthz")
        XCTAssertThrowsError(try HTTPClient(origin: XCTUnwrap(URL(string: "https://example.com/soil")), trust: .leafSHA256(String(repeating: "a", count: 64))))
    }
    func testProvisioningEndpointRequiresExactPinAndHTTPS() throws {
        let origin = try XCTUnwrap(URL(string: "https://192.168.4.1:8443"))
        let pin = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertTrue(PinnedLeafTrust.matches(Data("abc".utf8), expected: pin))
        XCTAssertTrue(PinnedLeafTrust.matches(Data("abc".utf8), expected: pin.uppercased()))
        XCTAssertFalse(PinnedLeafTrust.matches(Data("abd".utf8), expected: pin))
        XCTAssertThrowsError(try HTTPClient(origin: origin))
        XCTAssertThrowsError(try HTTPClient(origin: XCTUnwrap(URL(string: "https://192.168.4.1:443")), trust: .leafSHA256(pin)))
        XCTAssertNoThrow(try HTTPClient(origin: origin, trust: .leafSHA256(pin)))
    }
    func testUnsafeOriginsAndIDsRejected() throws {
        XCTAssertThrowsError(try HTTPClient(origin: XCTUnwrap(URL(string: "http://192.168.4.1:8443"))))
        XCTAssertThrowsError(try HTTPClient(origin: XCTUnwrap(URL(string: "https://example.com")), trust: .leafSHA256("bad")))
        XCTAssertThrowsError(try Wire.id("../devices"))
        XCTAssertTrue(Wire.validID("device-123_a"))
        XCTAssertEqual(Wire.base64URL(Data([255, 239])), "_-8")
    }
    func testMockIdempotentAndBoundedPump() async throws {
        let mock = MockRepository()
        let initial = try await mock.reading(deviceID: "mock-soil")
        XCTAssertEqual(initial.state.pumpEnabled, false)
        let params: [String: JSONValue] = ["enabled": .bool(true), "durationSeconds": .number(1)]
        let first = try await mock.command(deviceID: "mock-soil", commandID: "one", action: "SET_PUMP", params: params)
        let duplicate = try await mock.command(deviceID: "mock-soil", commandID: "one", action: "SET_PUMP", params: params)
        XCTAssertEqual(first, duplicate)
        let running = try await mock.reading(deviceID: "mock-soil")
        XCTAssertEqual(running.state.pumpEnabled, true)
        try await Task.sleep(for: .milliseconds(1200))
        let stopped = try await mock.reading(deviceID: "mock-soil")
        XCTAssertEqual(stopped.state.pumpEnabled, false)
        do {
            _ = try await mock.command(deviceID: "mock-soil", commandID: "too-long", action: "SET_PUMP", params: ["enabled": .bool(true), "durationSeconds": .number(99)])
            XCTFail("Unsafe duration accepted")
        } catch SmartHomeError.rejected(let status, _) { XCTAssertEqual(status, 422) }
    }
    func testVersionConflict() async throws {
        let mock = MockRepository()
        let receipt = try await mock.updateConfig(deviceID: "mock-soil", expectedVersion: 1, commandID: "config1", changes: ["moistureThreshold": .number(32)])
        XCTAssertEqual(receipt.desiredConfigVersion, 2)
        do {
            _ = try await mock.updateConfig(deviceID: "mock-soil", expectedVersion: 1, commandID: "config2", changes: ["autoMode": .bool(true)])
            XCTFail("Stale version accepted")
        } catch SmartHomeError.rejected(let status, _) { XCTAssertEqual(status, 409) }
    }
    func testNoCrossRouteReplay() async throws {
        let remote = MockRepository()
        let hybrid = HybridRepository(remote: remote, local: UncertainProvider(mock: remote))
        do {
            _ = try await hybrid.command(deviceID: "mock-soil", commandID: "unknown", action: "SET_PUMP", params: ["enabled": .bool(true), "durationSeconds": .number(5)])
            XCTFail("Uncertain write should not fall back")
        } catch SmartHomeError.commandOutcomeUnknown(let id) { XCTAssertEqual(id, "unknown") }
        let state = try await remote.reading(deviceID: "mock-soil")
        XCTAssertEqual(state.state.pumpEnabled, false)
    }
    func testFreshCloudReadingDoesNotUseLAN() async throws {
        let mock = MockRepository()
        let hybrid = HybridRepository(remote: mock, local: UncertainProvider(mock: mock))
        let reading = try await hybrid.reading(deviceID: "mock-soil")
        // The LAN provider would also return an online state, with route .local.
        XCTAssertEqual(reading.route, .mock)
    }
    func testMissingLANFallsBackBeforeDispatch() async throws {
        let mock = MockRepository()
        let hybrid = HybridRepository(remote: mock, local: MissingProvider())
        let result = try await hybrid.reading(deviceID: "mock-soil")
        XCTAssertEqual(result.route, .mock)
    }
}
private struct MissingProvider: DeviceLocalProvider {
    func client(deviceID: String) async throws -> any DeviceLocalRepository { throw SmartHomeError.noLocalCredential }
}
private struct UncertainProvider: DeviceLocalProvider {
    let mock: MockRepository
    func client(deviceID: String) async throws -> any DeviceLocalRepository { UncertainLocal(mock: mock) }
}
private struct UncertainLocal: DeviceLocalRepository {
    let mock: MockRepository
    func info() async throws -> DeviceInfo { throw SmartHomeError.unavailable }
    func state() async throws -> DeviceState { try await mock.reading(deviceID: "mock-soil").state }
    func config() async throws -> DeviceConfig { try await mock.config(deviceID: "mock-soil") }
    func command(id: String, action: String, params: [String: JSONValue]) async throws -> LocalCommandResult { throw SmartHomeError.commandOutcomeUnknown(id: id) }
    func commandStatus(id: String) async throws -> LocalCommandResult { throw SmartHomeError.unavailable }
}
