import Foundation

public actor MockSetupService: SetupService {
    private let repository: MockRepository
    private var homeID = ""
    private var pairing: PairingCode?
    private var joined = false
    private var submitted = false
    private var wifiIssue: String?
    private var result: Device?
    private let id = UUID().uuidString.lowercased()
    public init(repository: MockRepository) { self.repository = repository }
    public func prepare(pairing: PairingCode, homeID: String) async throws -> SetupPreparation {
        guard pairing.isValid, Wire.validID(homeID) else { throw SetupIssue.invalidCode }
        self.homeID = homeID; self.pairing = pairing
        return .ready
    }
    public func join() async throws { joined = true }
    public func verify() async throws {
        guard pairing != nil else { throw SetupIssue.pairing }
        joined = true
    }
    public func scan(force: Bool) async throws -> WiFiScan {
        guard joined else { throw SetupIssue.hotspot }
        return WiFiScan(status: "COMPLETED", items: [
            WiFiNetwork(ssid: "Home-2.4G", rssi: -42, channel: 6, secured: true, band: "2.4GHz"),
            WiFiNetwork(ssid: "Garden", rssi: -64, channel: 11, secured: true, band: "2.4GHz"),
            WiFiNetwork(ssid: "Guest", rssi: -78, channel: 1, secured: false, band: "2.4GHz")
        ])
    }
    public func submit(ssid: String, password: String) async throws {
        guard joined else { throw SetupIssue.hotspot }
        wifiIssue = password == "wrong-password" ? "WIFI_AUTH_FAILED" : nil
        submitted = true
    }
    public func localStatus() async throws -> WiFiStatus {
        guard submitted else { throw SetupIssue.pending }
        return WiFiStatus(status: wifiIssue == nil ? "REGISTERED" : "FAILED", errorCode: wifiIssue)
    }
    public func leave() async { joined = false }
    public func registration() async throws -> SetupRegistration {
        guard submitted, wifiIssue == nil, let pairing else { throw SetupIssue.pending }
        if let result { return .completed(result) }
        let now = Date()
        return .ready(Device(id: id, hardwareId: pairing.hardwareId + "-" + id, homeId: homeID, roomId: nil, name: "智能浇水设备",
                             type: "SMART_IRRIGATION", model: "Demo", firmwareVersion: "mock", protocolVersion: 1,
                             capabilities: [], sortOrder: 0, createdAt: now, updatedAt: now))
    }
    public func finish(name: String, roomID: String?) async throws -> Device {
        guard submitted, wifiIssue == nil, let pairing else { throw SetupIssue.pending }
        if let result { return result }
        let value = try await repository.addSetupDevice(id: id, hardwareID: pairing.hardwareId + "-" + id,
                                                        homeID: homeID, roomID: roomID, name: name)
        result = value
        return value
    }
    public func renew() async throws { submitted = false; wifiIssue = nil }
    public func cancel() async throws {
        guard result == nil else { throw SetupIssue.conflict }
        pairing = nil; joined = false; submitted = false
    }
}
