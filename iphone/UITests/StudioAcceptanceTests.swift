import XCTest
import UIKit

final class StudioAcceptanceTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app = XCUIApplication()
        // Only honored by the Debug simulator build. Never connect real equipment.
        app.launchEnvironment["SMART_HOME_UI_TEST_DEMO"] = "1"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "demoMode").firstMatch.waitForExistence(timeout: 20))
        let dismiss = app.buttons["知道了"].firstMatch
        if dismiss.exists && dismiss.isHittable { dismiss.tap() }
    }
    override func tearDownWithError() throws {
        app?.terminate()
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func tap(_ element: XCUIElement, scroll: Bool = true,
                     file: StaticString = #filePath, line: UInt = #line) {
        // Wait for actual visible/enabled controls; support offscreen scrollable content.
        for _ in 0..<10 {
            if element.waitForExistence(timeout: 1), element.isHittable, element.isEnabled {
                element.tap()
                return
            }
            if scroll && (!element.exists || !element.isHittable) {
                let scrollView = app.scrollViews.firstMatch
                if scrollView.exists && scrollView.isHittable { scrollView.swipeUp() }
                else { app.swipeUp() }
            }
        }
        XCTFail("Control not reachable: \(element.debugDescription)", file: file, line: line)
    }
    private func assertText(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 15), label, file: file, line: line)
    }
    private func openSettings() {
        let tab = app.tabBars.buttons["设置"].firstMatch
        if tab.exists { tap(tab, scroll: false) }
        else { tap(app.descendants(matching: .any).matching(identifier: "studioSection.settings").firstMatch, scroll: false) }
    }
    func testConfiguredServiceLoadsWithoutManualConnect() throws {
        app.terminate()
        app.launchEnvironment["SMART_HOME_UI_TEST_DEMO"] = "0"
        app.launchEnvironment["SMART_HOME_UI_TEST_CONFIGURED"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["deviceCard.mock-soil"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["连接服务"].exists)
        XCTAssertFalse(app.buttons["配置服务"].exists)
    }
    func testHomeAndDevice() throws {
        capture("01-home")
        let card = app.buttons["deviceCard.mock-soil"].firstMatch
        tap(card)
        assertText("设备详情")
        capture("02-device-detail")
        tap(app.buttons["编辑养护设置"].firstMatch)
        assertText("养护设置")
        XCTAssertTrue(app.buttons["config.save"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["保存设置"].exists)
        capture("03-config")
        tap(app.buttons["取消"].firstMatch, scroll: false)
        assertText("设备详情")
    }
    func testAutomationNavigationAndFavorites() throws {
        let automation = app.tabBars.buttons["自动化"].firstMatch
        if automation.exists { tap(automation, scroll: false) }
        else { tap(app.descendants(matching: .any).matching(identifier: "studioSection.automation").firstMatch, scroll: false) }
        assertText("设备自动化")
        tap(app.buttons["automation.device.mock-soil"].firstMatch)
        assertText("设备详情")
        let favorite = app.buttons["detail.favorite"].firstMatch
        XCTAssertTrue(favorite.waitForExistence(timeout: 10))
        if favorite.label == "取消常用设备" { tap(favorite, scroll: false) }
        tap(favorite, scroll: false)
        let home = app.tabBars.buttons["家庭"].firstMatch
        if home.exists { tap(home, scroll: false) }
        else { tap(app.descendants(matching: .any).matching(identifier: "studioSection.home").firstMatch, scroll: false) }
        XCTAssertTrue(app.buttons["favoriteCard.mock-soil"].firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons["favoriteCard.mock-soil"].firstMatch)
        tap(app.buttons["detail.favorite"].firstMatch, scroll: false)
    }
    func testPermissionHelp() throws {
        tap(app.buttons["使用帮助"].firstMatch, scroll: false)
        assertText("按需访问")
        capture("04-permission-help")
        assertText("演示模式不进行真实网络检查。")
        XCTAssertFalse(app.buttons["检查局域网访问"].exists)
        tap(app.buttons["完成"].firstMatch, scroll: false)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "demoMode").firstMatch.waitForExistence(timeout: 10))
        // Reopening the same help sheet must still have a complete payload.
        tap(app.buttons["使用帮助"].firstMatch, scroll: false)
        assertText("按需访问")
        tap(app.buttons["完成"].firstMatch, scroll: false)
    }
    func testClosingUnchangedSetupKeepsExistingDeviceControls() throws {
        let card = app.buttons["deviceCard.mock-soil"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        tap(app.buttons["添加设备"].firstMatch, scroll: false)
        assertText("识别设备")
        tap(app.buttons["关闭"].firstMatch, scroll: false)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["正在刷新设备状态"].exists)
        XCTAssertFalse(app.staticTexts["正在连接服务并加载家庭"].exists)
    }
    func testDemoSetupAndBinding() throws {
        tap(app.buttons["添加设备"].firstMatch, scroll: false)
        assertText("识别设备")
        capture("05-setup-identify")
        tap(app.buttons["使用演示设备"].firstMatch)
        tap(app.buttons["连接设备热点"].firstMatch)
        XCTAssertTrue(app.buttons["setup.network.Guest"].firstMatch.waitForExistence(timeout: 15))
        capture("06-setup-network")
        tap(app.buttons["setup.network.Guest"].firstMatch)
        tap(app.buttons["连接 Wi-Fi"].firstMatch)
        tap(app.buttons["返回家庭 Wi-Fi"].firstMatch)
        tap(app.buttons["已返回，检查注册结果"].firstMatch)
        assertText("设置名称与房间")
        capture("07-setup-binding")
        tap(app.buttons["完成绑定"].firstMatch)
        assertText("设备添加成功")
        capture("08-setup-success")
        tap(app.buttons["返回家庭"].firstMatch)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "demoMode").firstMatch.waitForExistence(timeout: 10))
    }
    func testAppearanceSelectionPersistsAcrossLaunch() throws {
        openSettings()
        tap(app.buttons["settings.category.appearance"].firstMatch)
        let dark = app.buttons["appearance.dark"].firstMatch
        let light = app.buttons["appearance.light"].firstMatch
        let system = app.buttons["appearance.system"].firstMatch
        tap(dark)
        XCTAssertTrue(dark.isSelected)
        let effective = app.descendants(matching: .any).matching(identifier: "appearance.effective").firstMatch
        XCTAssertTrue(effective.waitForExistence(timeout: 5))
        XCTAssertEqual(effective.value as? String, "深色")
        app.terminate()
        app.launch()
        openSettings()
        tap(app.buttons["settings.category.appearance"].firstMatch)
        XCTAssertTrue(dark.isSelected)
        XCTAssertEqual(effective.value as? String, "深色")
        tap(light)
        XCTAssertTrue(light.isSelected)
        XCTAssertEqual(effective.value as? String, "浅色")
        tap(system)
        XCTAssertTrue(system.isSelected)
    }
    func testManagementAddAndSwipeActions() throws {
        openSettings()
        tap(app.buttons["settings.category.homes"].firstMatch)
        let addHome = app.buttons["settings.addHome"].firstMatch
        XCTAssertTrue(addHome.waitForExistence(timeout: 10))
        tap(addHome, scroll: false)
        assertText("新增家庭")
        capture("management-compact-home-editor")
        tap(app.buttons["取消"].firstMatch, scroll: false)

        // Return to settings root on compact screens; the split menu remains on iPad.
        if !app.buttons["settings.category.devices"].firstMatch.isHittable {
            tap(app.navigationBars.buttons["设置"].firstMatch, scroll: false)
        }
        tap(app.buttons["settings.category.rooms"].firstMatch)
        XCTAssertTrue(app.buttons["settings.addRoom"].firstMatch.waitForExistence(timeout: 10))
        tap(app.buttons["settings.addRoom"].firstMatch, scroll: false)
        assertText("新增房间")
        tap(app.buttons["取消"].firstMatch, scroll: false)

        if !app.buttons["settings.category.devices"].firstMatch.isHittable {
            tap(app.navigationBars.buttons["设置"].firstMatch, scroll: false)
        }
        tap(app.buttons["settings.category.devices"].firstMatch)
        XCTAssertTrue(app.buttons["settings.addDevice"].firstMatch.waitForExistence(timeout: 10))
        let row = app.buttons["settings.editDevice.mock-soil"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let unbind = app.buttons["解除绑定 Smart Soil"].firstMatch
        XCTAssertFalse(unbind.exists && unbind.isHittable)
        let closedFrame = row.frame
        // A thumb swipe often contains a small vertical component. It must
        // move the row horizontally without scrolling the entire page.
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(unbind.waitForExistence(timeout: 10))
        XCTAssertTrue(unbind.isHittable)
        XCTAssertEqual(row.frame.minY, closedFrame.minY, accuracy: 2, "A horizontal swipe must not scroll vertically")
        XCTAssertLessThan(row.frame.minX, closedFrame.minX - 8, "The leading edge must move too")
        XCTAssertLessThan(row.frame.maxX, closedFrame.maxX - 20, "The entire item should translate left")
        // Wait past the settling animation to verify release does not close the row.
        let closesUnexpectedly = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false OR hittable == false"), object: unbind)
        closesUnexpectedly.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [closesUnexpectedly], timeout: 0.7), .completed)
        XCTAssertEqual(unbind.frame.width, unbind.frame.height, accuracy: 2, "Swipe action should be circular")
        XCTAssertEqual(unbind.frame.width, 48, accuracy: 2)
        capture("management-icon-only-swipe")
        // Tapping a section header dismisses the open swipe without editing or deleting.
        tap(app.staticTexts["未完成绑定"].firstMatch, scroll: false)
        let headerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false OR hittable == false"), object: unbind)
        XCTAssertEqual(XCTWaiter.wait(for: [headerDismissed], timeout: 5), .completed)
        row.swipeLeft()
        XCTAssertTrue(unbind.waitForExistence(timeout: 10))
        row.swipeRight()
        let hidden = NSPredicate(format: "exists == false OR hittable == false")
        expectation(for: hidden, evaluatedWith: unbind)
        waitForExpectations(timeout: 5)
        row.swipeLeft()
        XCTAssertTrue(unbind.waitForExistence(timeout: 10))
        tap(unbind, scroll: false)
        let safetySwitch = app.switches["已断开设备及水泵电源"].firstMatch
        XCTAssertTrue(safetySwitch.waitForExistence(timeout: 10))
        let confirm = app.navigationBars.buttons["settings.confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.isHittable)
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertGreaterThan(confirm.frame.midX, app.navigationBars.firstMatch.frame.midX)
        safetySwitch.tap()
        XCTAssertTrue(confirm.isEnabled)
        safetySwitch.tap()
        XCTAssertFalse(confirm.isEnabled)
        tap(app.buttons["取消"].firstMatch, scroll: false)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
    }
    func testSettingsNavigation() throws {
        openSettings()
        tap(app.buttons["settings.category.connection"].firstMatch)
        assertText("连接与诊断")
        capture("09-settings-connection")
        let save = app.buttons["保存服务地址"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        tap(app.buttons["settings.scanServerQR"].firstMatch)
        XCTAssertTrue(app.navigationBars["扫描服务二维码"].waitForExistence(timeout: 10))
        tap(app.buttons["取消"].firstMatch, scroll: false)
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
    }
}
