import XCTest
@testable import SmartHomeCore

final class HIGAuditTests: XCTestCase {
    @MainActor
    func testOfflineAndExpiredReadingsNeverDescribeCurrentPumpState() async throws {
        let model = HomeStudioModel(repository: MockRepository(studio: true), isDemo: true)
        await model.load()
        let online = try XCTUnwrap(model.card("mock-soil"))
        let offline = try XCTUnwrap(model.card("mock-offline"))
        XCTAssertEqual(online.pumpStatusText, "水泵关闭")
        XCTAssertEqual(offline.pumpStatusText, "水泵状态未知")
        XCTAssertTrue(offline.accessibilitySummary.contains("上次记录的湿度"))
        XCTAssertTrue(online.accessibilitySummary.contains("启动阈值"))
        model.expireReadings(now: Date().addingTimeInterval(46))
        let expired = try XCTUnwrap(model.card("mock-soil"))
        XCTAssertEqual(expired.status, .stale)
        XCTAssertEqual(expired.pumpStatusText, "水泵状态未知")
        XCTAssertEqual(expired.reading?.route, .cached)
        XCTAssertFalse(model.startAllowed("mock-soil"))
        XCTAssertEqual(model.card("mock-offline")?.status, .offline)
        await model.load()
        XCTAssertTrue(model.startAllowed("mock-soil"))
    }
    @MainActor
    func testSetupSuspendClearsVisibleSecretAndReleasesBusyState() async {
        let model = SetupModel(service: MockSetupService(repository: MockRepository()), homeID: "mock-home", isDemo: true)
        await model.demoCode()
        XCTAssertFalse(model.hotspotPassword.isEmpty)
        let result = await model.suspend()
        XCTAssertTrue(result)
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.hotspotPassword.isEmpty)
    }
    @MainActor
    func testHomeCreationTrimsNameAndReportsConfirmedResult() async {
        let model = HomeStudioModel(repository: MockRepository(empty: true), isDemo: true)
        await model.load()
        await model.createHome(name: "  Garden  ")
        XCTAssertEqual(model.selectedHome?.name, "Garden")
        XCTAssertEqual(model.managementResult, .saved)
        XCTAssertFalse(model.managing)
    }
}
