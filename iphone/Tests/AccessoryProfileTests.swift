import XCTest
@testable import SmartHomeCore

final class AccessoryProfileTests: XCTestCase {
    private func device(_ type: String, capabilities: [Capability]) -> Device {
        Device(id: "id", hardwareId: "hw", homeId: "home", roomId: nil, name: type, type: type, model: "test", firmwareVersion: "1", protocolVersion: 1, capabilities: capabilities, sortOrder: 0, createdAt: Date(), updatedAt: Date())
    }
    func testCategoryAndControls() {
        let power = Capability(key: "power", type: "Boolean", readable: true, writable: true, unit: nil, minValue: nil, maxValue: nil, step: nil)
        let level = Capability(key: "brightness", type: "Percentage", readable: true, writable: true, unit: "%", minValue: 0, maxValue: 100, step: 5)
        let light = device("LIGHT", capabilities: [power, level])
        XCTAssertEqual(light.category, .lighting)
        XCTAssertTrue(light.canSet(power, value: .bool(true)))
        XCTAssertTrue(light.canSet(level, value: .number(65)))
        XCTAssertFalse(light.canSet(level, value: .number(66)))
        XCTAssertFalse(light.canSet(level, value: .number(105)))
        XCTAssertFalse(device("LOCK", capabilities: [power]).canSet(power, value: .bool(true)))
        XCTAssertTrue(device("SMART_IRRIGATION", capabilities: []).isSoil)
        XCTAssertEqual(device("FUTURE", capabilities: [power]).category, .other)
    }
    func testGenericPairingPrefix() {
        let old = PairingCode.demo
        let code = PairingCode(hardwareId: old.hardwareId, devicePublicKey: old.devicePublicKey, ownershipProof: old.ownershipProof, ssid: "SmartHome-demo", apPassword: old.apPassword, localCertificateSHA256: old.localCertificateSHA256, localPort: old.localPort)
        XCTAssertTrue(code.isValid)
        XCTAssertTrue(old.isValid)
    }
}
