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
        XCTAssertTrue(model.startAllowed("mock-dry"))
        XCTAssertNil(model.wateringStartBlockedReason("mock-dry"))
        XCTAssertEqual(model.wateringStartBlockedReason("mock-offline"), "设备离线")
        XCTAssertEqual(model.wateringStartBlockedReason("mock-error"), "传感器异常")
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
        XCTAssertEqual(model.stopFeedback["mock-soil"]?.phase, .confirmed)
        XCTAssertFalse(model.stopAllowed("mock-soil"))
    }

    @MainActor
    func testStopReceiptDoesNotConfirmPhysicalPumpUntilNewReading() async throws {
        let repository = DelayedStopRepository()
        let model = HomeStudioModel(repository: repository, isDemo: true)
        let id = "mock-soil"
        await model.load()
        await model.water(deviceID: id, enabled: true, duration: 10)
        XCTAssertTrue(model.stopAllowed(id))
        await model.water(deviceID: id, enabled: false)
        XCTAssertEqual(model.feedback[id], .confirmed)
        XCTAssertEqual(model.stopFeedback[id]?.phase, .stopping)
        XCTAssertEqual(model.card(id)?.reading?.state.pumpEnabled, true)
        XCTAssertFalse(model.stopAllowed(id), "Do not send duplicate stops while waiting")
        await model.water(deviceID: id, enabled: false)
        let writes = await repository.stopCount()
        XCTAssertEqual(writes, 1)
        model.expireReadings(now: Date().addingTimeInterval(13))
        XCTAssertEqual(model.stopFeedback[id]?.phase, .uncertain)
        XCTAssertTrue(model.stopAllowed(id), "Allow an explicit retry when still live and running")
        try await repository.publishStop()
        await model.refreshReadings()
        XCTAssertEqual(model.stopFeedback[id]?.phase, .confirmed)
        XCTAssertEqual(model.card(id)?.reading?.state.pumpEnabled, false)
        XCTAssertFalse(model.stopAllowed(id))
    }

    @MainActor
    func testStopFailureAndUnknownDoNotPlaySuccess() async {
        for reject in [true, false] {
            let repository = DelayedStopRepository(reject: reject, unknown: !reject)
            let model = HomeStudioModel(repository: repository, isDemo: true)
            let id = "mock-soil"
            await model.load()
            await model.water(deviceID: id, enabled: true, duration: 10)
            await model.water(deviceID: id, enabled: false)
            XCTAssertEqual(model.stopFeedback[id]?.phase, reject ? .rejected : .uncertain)
            XCTAssertTrue(model.card(id)?.canStop == true)
            XCTAssertTrue(model.stopAllowed(id))
        }
    }
    @MainActor
    func testUnconfiguredRepositoryNeverCreatesDemoData() async {
        let model = HomeStudioModel(repository: UnconfiguredHomeRepository())
        await model.load()
        XCTAssertEqual(model.phase, .failed)
        XCTAssertFalse(model.isDemo)
        XCTAssertTrue(model.homes.isEmpty)
        XCTAssertTrue(model.rooms.isEmpty)
        XCTAssertTrue(model.cards.isEmpty)
        await model.createHome(name: "Garden")
        XCTAssertTrue(model.homes.isEmpty)
    }

    @MainActor
    func testReadOnlyPollingTracksPumpWithoutGlobalRefresh() async throws {
        let repository = MockRepository()
        let model = HomeStudioModel(repository: repository, isDemo: true)
        await model.load()
        let id = "mock-soil"
        XCTAssertTrue(model.startAllowed(id))
        _ = try await repository.command(deviceID: id, commandID: "external-start",
                                         action: "SET_PUMP", params: ["enabled": .bool(true), "durationSeconds": .number(5)])
        await model.refreshReadings()
        XCTAssertTrue(model.card(id)?.canStop == true)
        XCTAssertTrue(model.hasActiveWatering)
        XCTAssertFalse(model.refreshing)
        _ = try await repository.command(deviceID: id, commandID: "external-stop",
                                         action: "SET_PUMP", params: ["enabled": .bool(false)])
        await model.refreshReadings()
        XCTAssertEqual(model.card(id)?.reading?.state.pumpEnabled, false)
        XCTAssertFalse(model.hasActiveWatering)
        XCTAssertFalse(model.refreshing)
    }

    @MainActor
    func testManualDeviceRefreshDoesNotReloadInventoryOrOtherDevices() async throws {
        let repository = ScopedRefreshRepository()
        let model = HomeStudioModel(repository: repository, isDemo: true)
        await model.load()
        let original = try XCTUnwrap(model.card("mock-dry"))
        await repository.resetCounts()
        let result = await model.reconcileConfig(deviceID: "mock-soil")
        XCTAssertEqual(result, .updated)
        let counts = await repository.counts()
        XCTAssertEqual(counts.0, 0)
        XCTAssertEqual(counts.1, ["mock-soil"])
        XCTAssertEqual(counts.2, ["mock-soil"])
        XCTAssertEqual(model.card("mock-dry"), original)
        XCTAssertFalse(model.refreshing)
        XCTAssertFalse(model.isRefreshingDevice("mock-soil"))
        XCTAssertTrue(model.startAllowed("mock-dry"))
        let offline = await model.reconcileConfig(deviceID: "mock-offline")
        XCTAssertEqual(offline, .offline)
        let missing = await model.reconcileConfig(deviceID: "missing")
        XCTAssertEqual(missing, .unavailable)
    }
    @MainActor
    func testCooldownCountdownDoesNotUnlockPump() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        var card = try XCTUnwrap(model.card("mock-soil"))
        let original = try XCTUnwrap(card.reading?.state)
        let observed = Date().addingTimeInterval(-2)
        var properties = original.properties
        properties["safetyLocked"] = .bool(true)
        properties["pumpSafetyReason"] = .string("COOLDOWN")
        properties["cooldownRemainingSeconds"] = .number(30)
        let locked = DeviceState(deviceId: original.deviceId, online: true,
                                 bootId: original.bootId, sequence: original.sequence + 1,
                                 configVersion: original.configVersion, wifiRssi: original.wifiRssi,
                                 uptimeSeconds: original.uptimeSeconds, errorCode: nil,
                                 reportedAt: observed, receivedAt: observed, properties: properties)
        card.reading = DeviceReading(state: locked, route: .remote, observedAt: observed)
        XCTAssertEqual(card.wateringCooldownRemaining(at: observed), 30)
        XCTAssertEqual(card.wateringCooldownRemaining(at: observed.addingTimeInterval(5)), 25)
        XCTAssertEqual(card.wateringCooldownRemaining(at: observed.addingTimeInterval(31)), 0)
        XCTAssertFalse(card.canWater)
        properties["interactivePumpSupported"] = .bool(true)
        let interactive = DeviceState(deviceId: original.deviceId, online: true,
                                      bootId: original.bootId, sequence: original.sequence + 2,
                                      configVersion: original.configVersion, wifiRssi: original.wifiRssi,
                                      uptimeSeconds: original.uptimeSeconds, errorCode: nil,
                                      reportedAt: observed, receivedAt: observed, properties: properties)
        card.reading = DeviceReading(state: interactive, route: .remote, observedAt: observed)
        XCTAssertTrue(card.canWater)
        XCTAssertNil(card.wateringCooldownDeadline)
        card.reading = DeviceReading(state: locked, route: .cached, observedAt: observed)
        XCTAssertNil(card.wateringCooldownDeadline)
        XCTAssertFalse(card.canWater)
    }

    @MainActor
    func testAcceptedWateringRecoversAfterConfirmedCompletionAndSafeState() async throws {
        let repository = AcceptedWateringRepository()
        let model = HomeStudioModel(repository: repository, isDemo: true)
        let id = "mock-soil"
        await model.load()
        await model.water(deviceID: id, enabled: true, duration: 5)
        XCTAssertEqual(model.feedback[id], .accepted)
        XCTAssertFalse(model.startAllowed(id))
        await model.refreshReadings()
        XCTAssertEqual(model.feedback[id], .confirmed)
        XCTAssertFalse(model.startAllowed(id), "Old pre-command report must not unlock")
        await repository.publishSafeState()
        await model.refreshReadings()
        XCTAssertTrue(model.startAllowed(id), "Fresh unlocked state must not wait 90 seconds")
        XCTAssertNil(model.feedback[id])
        let count = await repository.writeCount()
        XCTAssertEqual(count, 1, "Only read back the original command")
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

private actor ScopedRefreshRepository: HomeRepository {
    let mock = MockRepository(studio: true)
    private var snapshots = 0
    private var reads: [String] = []
    private var configs: [String] = []
    func resetCounts() { snapshots = 0; reads = []; configs = [] }
    func counts() -> (Int, [String], [String]) { (snapshots, reads, configs) }
    func snapshot() async throws -> HomeSnapshot { snapshots += 1; return try await mock.snapshot() }
    func createHome(name: String) async throws -> Home { try await mock.createHome(name: name) }
    func createRoom(homeID: String, name: String) async throws -> Room { try await mock.createRoom(homeID: homeID, name: name) }
    func reading(deviceID: String) async throws -> DeviceReading { reads.append(deviceID); return try await mock.reading(deviceID: deviceID) }
    func config(deviceID: String) async throws -> DeviceConfig { configs.append(deviceID); return try await mock.config(deviceID: deviceID) }
    func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt { try await mock.command(deviceID: deviceID, commandID: commandID, action: action, params: params) }
    func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt { try await mock.commandStatus(deviceID: deviceID, commandID: commandID, route: route) }
    func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt { try await mock.updateConfig(deviceID: deviceID, expectedVersion: expectedVersion, commandID: commandID, changes: changes) }
    func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> { try await mock.history(deviceID: deviceID, start: start, end: end, cursor: cursor) }
}

private actor AcceptedWateringRepository: HomeRepository {
    private let mock = MockRepository()
    private var completion: Date?
    private var reportTime = Date().addingTimeInterval(-5)
    private var writes = 0
    func writeCount() -> Int { writes }
    func publishSafeState() { reportTime = Date() }
    func snapshot() async throws -> HomeSnapshot { try await mock.snapshot() }
    func createHome(name: String) async throws -> Home { try await mock.createHome(name: name) }
    func createRoom(homeID: String, name: String) async throws -> Room { try await mock.createRoom(homeID: homeID, name: name) }
    func reading(deviceID: String) async throws -> DeviceReading {
        let reading = try await mock.reading(deviceID: deviceID)
        return DeviceReading(state: reading.state, route: .remote, observedAt: reportTime)
    }
    func config(deviceID: String) async throws -> DeviceConfig { try await mock.config(deviceID: deviceID) }
    func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        writes += 1
        completion = Date()
        return CommandReceipt(id: commandID, route: .remote, status: "SENT", errorCode: nil)
    }
    func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt {
        CommandReceipt(id: commandID, route: route, status: "SUCCESS", errorCode: nil, completedAt: completion)
    }
    func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt { try await mock.updateConfig(deviceID: deviceID, expectedVersion: expectedVersion, commandID: commandID, changes: changes) }
    func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> { try await mock.history(deviceID: deviceID, start: start, end: end, cursor: cursor) }
}


// A successful receipt can arrive before any new pump telemetry. The mock
// deliberately leaves the physical state running until publishStop().
private actor DelayedStopRepository: HomeRepository {
    private let mock = MockRepository()
    private let reject: Bool
    private let unknown: Bool
    private var stops = 0
    init(reject: Bool = false, unknown: Bool = false) {
        self.reject = reject
        self.unknown = unknown
    }
    func snapshot() async throws -> HomeSnapshot { try await mock.snapshot() }
    func createHome(name: String) async throws -> Home { try await mock.createHome(name: name) }
    func createRoom(homeID: String, name: String) async throws -> Room { try await mock.createRoom(homeID: homeID, name: name) }
    func reading(deviceID: String) async throws -> DeviceReading { try await mock.reading(deviceID: deviceID) }
    func config(deviceID: String) async throws -> DeviceConfig { try await mock.config(deviceID: deviceID) }
    func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        if action == "SET_PUMP", params["enabled"] == .bool(false) {
            stops += 1
            if unknown { throw SmartHomeError.commandOutcomeUnknown(id: commandID) }
            return CommandReceipt(id: commandID, route: .mock, status: reject ? "FAILED" : "SUCCESS", errorCode: nil)
        }
        return try await mock.command(deviceID: deviceID, commandID: commandID, action: action, params: params)
    }
    func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt { throw SmartHomeError.unavailable }
    func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt { try await mock.updateConfig(deviceID: deviceID, expectedVersion: expectedVersion, commandID: commandID, changes: changes) }
    func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> { try await mock.history(deviceID: deviceID, start: start, end: end, cursor: cursor) }
    func stopCount() -> Int { stops }
    func publishStop() async throws {
        _ = try await mock.command(deviceID: "mock-soil", commandID: UUID().uuidString, action: "SET_PUMP", params: ["enabled": .bool(false)])
    }
}
