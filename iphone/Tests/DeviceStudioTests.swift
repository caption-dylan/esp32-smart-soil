import XCTest
@testable import SmartHomeCore

final class DeviceStudioTests: XCTestCase {
    @MainActor
    func testDraftBoundsAndCalibration() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        let config = try XCTUnwrap(model.card("mock-soil")?.config)
        var draft = DeviceConfigDraft(config: config)
        XCTAssertTrue(draft.valid)
        XCTAssertEqual(draft.changes(from: config), [:])
        draft.threshold = 95
        draft.hysteresis = 10
        XCTAssertFalse(draft.valid)
        draft.threshold = 30
        draft.maxSeconds = 31
        XCTAssertFalse(draft.valid)
        draft.maxSeconds = 10
        draft.autoMode = true
        draft.dryRaw = 300
        draft.wetRaw = 294
        XCTAssertFalse(draft.valid)
        draft.dryRaw = 720
        XCTAssertTrue(draft.valid)
        XCTAssertEqual(draft.changes(from: config)?["dryRaw"], .number(720))
    }
    @MainActor
    func testSinglePointCalibrationPreservesSpanAndRejectsOverflow() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        let config = try XCTUnwrap(model.card("mock-soil")?.config)
        var draft = DeviceConfigDraft(config: config)
        draft.dryRaw = 712
        draft.wetRaw = 294
        let corrected = try XCTUnwrap(draft.singlePointCalibrated(raw: 500, moisture: 60))
        XCTAssertEqual(corrected.dryRaw, 751)
        XCTAssertEqual(corrected.wetRaw, 333)
        XCTAssertEqual(draft.dryRaw, 712)
        XCTAssertEqual(draft.wetRaw, 294)
        XCTAssertNil(draft.singlePointCalibrated(raw: 0, moisture: 0))
        XCTAssertNil(draft.singlePointCalibrated(raw: 1023, moisture: 100))
        XCTAssertNil(draft.singlePointCalibrated(raw: 500, moisture: 101))
        XCTAssertNil(draft.singlePointCalibrated(raw: -1, moisture: 50))
        draft.dryRaw = nil
        draft.wetRaw = nil
        let first = try XCTUnwrap(draft.singlePointCalibrated(raw: 500, moisture: 50))
        XCTAssertEqual(first.dryRaw, 709)
        XCTAssertEqual(first.wetRaw, 291)
    }
    @MainActor
    func testIdealMoistureBandAndFactoryCalibration() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        var config = try XCTUnwrap(model.card("mock-soil")?.config)
        config.dryRaw = nil
        config.wetRaw = nil
        var draft = DeviceConfigDraft(config: config)
        draft.autoMode = true
        draft.setMoistureBand(ideal: 90, tolerance: 5)
        XCTAssertTrue(draft.valid)
        XCTAssertEqual(draft.threshold, 85)
        XCTAssertEqual(draft.hysteresis, 10)
        XCTAssertEqual(draft.idealMoisture, 90)
        XCTAssertEqual(draft.moistureTolerance, 5)
        XCTAssertEqual(draft.changes(from: config)?["moistureThreshold"], .number(85))
    }
    @MainActor
    func testWateringScheduleDefaultsAndEdits() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        let config = try XCTUnwrap(model.card("mock-soil")?.config)
        var draft = DeviceConfigDraft(config: config)
        let schedule = draft.schedule
        XCTAssertTrue(schedule.enabled)
        XCTAssertTrue(schedule.allows(minute: 8 * 60))
        XCTAssertFalse(schedule.allows(minute: 12 * 60))
        XCTAssertTrue(schedule.allows(minute: 18 * 60))
        XCTAssertFalse(schedule.allows(minute: 21 * 60))
        draft.schedule.morningStartMinute = 22 * 60
        draft.schedule.morningEndMinute = 2 * 60
        XCTAssertTrue(draft.schedule.allows(minute: 23 * 60))
        XCTAssertTrue(draft.schedule.allows(minute: 1 * 60))
        XCTAssertFalse(draft.schedule.allows(minute: 3 * 60))
        draft.schedule.morningEndMinute = draft.schedule.morningStartMinute
        XCTAssertFalse(draft.valid)
        draft.schedule.morningEndMinute = 2 * 60
        let result = await model.saveConfig(deviceID: "mock-soil", draft: draft)
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(model.card("mock-soil")?.config?.resolvedSchedule.morningStartMinute, 22 * 60)
        XCTAssertEqual(model.card("mock-soil")?.config?.resolvedSchedule.morningEndMinute, 2 * 60)
    }
    @MainActor
    func testSaveReconcilesAppliedVersionAndSharedState() async throws {
        let model = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await model.load()
        let config = try XCTUnwrap(model.card("mock-soil")?.config)
        var draft = DeviceConfigDraft(config: config)
        draft.threshold = 35
        draft.maxSeconds = 8
        draft.autoMode = true
        let result = await model.saveConfig(deviceID: "mock-soil", draft: draft)
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(model.card("mock-soil")?.appliedConfig?.version, 2)
        XCTAssertEqual(model.card("mock-soil")?.appliedConfig?.moistureThreshold, 35)
        XCTAssertEqual(model.card("mock-soil")?.appliedConfig?.maxPumpDurationSeconds, 8)
        XCTAssertEqual(model.card("mock-soil")?.reading?.state.autoMode, true)
        let stale = await model.saveConfig(deviceID: "mock-soil", draft: draft)
        XCTAssertEqual(stale, .conflict)
    }
    @MainActor
    func testOfflineCannotEdit() async throws {
        let model = HomeStudioModel(repository: MockRepository(studio: true), isDemo: true)
        await model.load()
        XCTAssertFalse(model.canEditConfig("mock-offline"))
        var draft = DeviceConfigDraft(config: try XCTUnwrap(model.card("mock-offline")?.config))
        draft.threshold = 35
        let result = await model.saveConfig(deviceID: "mock-offline", draft: draft)
        XCTAssertEqual(result, .unavailable)
    }
    @MainActor
    func testMockHistoryRangeAndEmpty() async throws {
        let now = Date()
        let model = HomeStudioModel(repository: MockRepository(studio: true), isDemo: true)
        await model.load()
        let day = try await model.moistureHistory(deviceID: "mock-soil", hours: 24, now: now)
        let week = try await model.moistureHistory(deviceID: "mock-soil", hours: 168, now: now)
        XCTAssertEqual(day.count, 24)
        XCTAssertEqual(week.count, 42)
        XCTAssertTrue(day.allSatisfy { (0...100).contains($0.value) && $0.recordedAt <= now && $0.deviceId == "mock-soil" })
        let empty = HomeStudioModel(repository: MockRepository(), isDemo: true)
        await empty.load()
        let points = try await empty.moistureHistory(deviceID: "mock-soil", hours: 24)
        XCTAssertTrue(points.isEmpty)
    }
}
