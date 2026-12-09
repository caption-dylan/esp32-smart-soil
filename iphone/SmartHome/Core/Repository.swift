import Foundation

public protocol HomeRepository: Sendable {
    func snapshot() async throws -> HomeSnapshot
    func createHome(name: String) async throws -> Home
    func createRoom(homeID: String, name: String) async throws -> Room
    func reading(deviceID: String) async throws -> DeviceReading
    func config(deviceID: String) async throws -> DeviceConfig
    func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt
    func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt
    func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt
    func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint>
}
public protocol ProvisioningRepository: Sendable {
    func createClaim(homeID: String, roomID: String?, pairing: PairingCode) async throws -> ProvisioningClaim
    func retryClaim(sessionID: String) async throws -> RetryClaim
    func provisioning(sessionID: String) async throws -> ProvisioningSession
    func complete(sessionID: String, deviceID: String) async throws -> BindingResult
    func cancel(sessionID: String) async throws
}
public protocol DeviceLocalRepository: Sendable {
    func info() async throws -> DeviceInfo
    func state() async throws -> DeviceState
    func config() async throws -> DeviceConfig
    func command(id: String, action: String, params: [String: JSONValue]) async throws -> LocalCommandResult
    func commandStatus(id: String) async throws -> LocalCommandResult
}
public protocol LocalProvisioningRepository: Sendable {
    func info() async throws -> DeviceInfo
    func verifyPairing() async throws
    func scan(force: Bool) async throws -> WiFiScan
    func configure(ssid: String, password: String, sessionID: String, claimToken: String, localToken: String) async throws
    func status() async throws -> WiFiStatus
    func cancel() async throws
}
public protocol DeviceLocalProvider: Sendable {
    func client(deviceID: String) async throws -> any DeviceLocalRepository
    func isPendingSetup(hardwareID: String) async throws -> Bool
}
public extension DeviceLocalProvider {
    func isPendingSetup(hardwareID: String) async throws -> Bool { false }
}
