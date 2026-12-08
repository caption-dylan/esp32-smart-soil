import XCTest
@testable import SmartHomeCore

final class HomeStudioTests: XCTestCase {
    @MainActor
    func testRoomGroupingAndStatus() async {
        let model = HomeStudioModel(repository: MockRepository(studio: true), isDemo: true)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.groups.count, 2)
        XCTAssertEqual(model.visibleCards.count, 4)
        XCTAssertEqual(model.onlineCount, 3)
        XCTAssertEqual(model.attentionCount, 3)
        XCTAssertEqual(model.card("mock-dry")?.status, .dry)
        XCTAssertEqual(model.card("mock-offline")?.status, .offline)
        XCTAssertEqual(model.card("mock-error")?.status, .error)
        XCTAssertFalse(model.startAllowed("mock-offline"))
        XCTAssertFalse(model.startAllowed("mock-error"))
        XCTAssertTrue(model.startAllowed("mock-soil"))
        XCTAssertEqual(model.card("mock-soil")?.appliedConfig?.stopThreshold, 40)
    }
    @MainActor
    func testEmptyAndCreateDemoHome() async {
        let model = HomeStudioModel(repository: MockRepository(empty: true), isDemo: true)
        await model.load()
        XCTAssertEqual(model.phase, .ready)
        XCTAssertTrue(model.homes.isEmpty)
        await model.createDemoHome(name: "New Home")
        XCTAssertEqual(model.selectedHome?.name, "New Home")
        XCTAssertTrue(model.visibleCards.isEmpty)
    }
    @MainActor
    func testWateringRequiresReadbackAndRejectsUnsafeDuration() async {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        await model.water(deviceID: "mock-soil", enabled: true, duration: 99)
        XCTAssertNil(model.feedback["mock-soil"])
        XCTAssertEqual(model.card("mock-soil")?.reading?.state.pumpEnabled, false)
        await model.water(deviceID: "mock-soil", enabled: true, duration: 5)
        XCTAssertEqual(model.feedback["mock-soil"], .confirmed)
        XCTAssertEqual(model.card("mock-soil")?.status, .watering)
        XCTAssertFalse(model.startAllowed("mock-soil"))
        await model.water(deviceID: "mock-soil", enabled: false)
        XCTAssertEqual(model.card("mock-soil")?.reading?.state.pumpEnabled, false)
    }
    @MainActor
    func testUncertainWriteDoesNotReplay() async {
        let model = HomeStudioModel(repository: UncertainHomeRepository(), isDemo: true)
        await model.load()
        await model.water(deviceID: "mock-soil", enabled: true, duration: 5)
        XCTAssertEqual(model.feedback["mock-soil"], .uncertain)
        XCTAssertEqual(model.card("mock-soil")?.reading?.state.pumpEnabled, false)
        XCTAssertFalse(model.startAllowed("mock-soil"))
        await model.load()
        XCTAssertFalse(model.startAllowed("mock-soil"))
    }
}
private actor UncertainHomeRepository: HomeRepository {
    let mock = MockRepository()
    func snapshot() async throws -> HomeSnapshot { try await mock.snapshot() }
    func createHome(name: String) async throws -> Home { try await mock.createHome(name: name) }
    func createRoom(homeID: String, name: String) async throws -> Room { try await mock.createRoom(homeID: homeID, name: name) }
    func reading(deviceID: String) async throws -> DeviceReading { try await mock.reading(deviceID: deviceID) }
    func config(deviceID: String) async throws -> DeviceConfig { try await mock.config(deviceID: deviceID) }
    func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        throw SmartHomeError.commandOutcomeUnknown(id: commandID)
    }
    func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt { throw SmartHomeError.unavailable }
    func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt { try await mock.updateConfig(deviceID: deviceID, expectedVersion: expectedVersion, commandID: commandID, changes: changes) }
    func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> { try await mock.history(deviceID: deviceID, start: start, end: end, cursor: cursor) }
}
