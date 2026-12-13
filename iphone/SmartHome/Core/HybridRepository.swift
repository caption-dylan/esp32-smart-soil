import Foundation

public actor HybridRepository: HomeRepository, ManagementRepository, AutomationRepository {
    private let remote: any HomeRepository
    private let local: any DeviceLocalProvider
    private let accessGate: LocalAccessGate?
    private var cached: [String: DeviceReading] = [:]
    private var pending: Set<String> = []
    public init(remote: any HomeRepository, local: any DeviceLocalProvider, accessGate: LocalAccessGate? = nil) {
        self.remote = remote; self.local = local; self.accessGate = accessGate
    }
    private func localAllowed() async -> Bool {
        guard let accessGate else { return true }
        return await accessGate.allowsLocalRouting()
    }
    public func snapshot() async throws -> HomeSnapshot {
        let snapshot = try await remote.snapshot()
        var devices: [Device] = []
        // Stage 3 lists registered devices even before completion. Hide known local in-progress setup.
        for device in snapshot.devices {
            if try await local.isPendingSetup(hardwareID: device.hardwareId) == false { devices.append(device) }
        }
        return HomeSnapshot(homes: snapshot.homes, rooms: snapshot.rooms, devices: devices)
    }
    private func automation() throws -> any AutomationRepository {
        guard let value = remote as? any AutomationRepository else { throw SmartHomeError.unavailable }
        return value
    }
    public func automationStatistics(homeID: String, timezone: String) async throws -> AutomationStatistics {
        try await automation().automationStatistics(homeID: homeID, timezone: timezone)
    }
    public func automationRules(homeID: String) async throws -> [AutomationRule] {
        try await automation().automationRules(homeID: homeID)
    }
    public func automationLogs(homeID: String) async throws -> [AutomationExecutionLog] {
        try await automation().automationLogs(homeID: homeID)
    }
    public func createAutomation(homeID: String, input: AutomationRuleInput) async throws -> AutomationRule {
        try await automation().createAutomation(homeID: homeID, input: input)
    }
    public func updateAutomation(id: String, input: AutomationRuleInput) async throws -> AutomationRule {
        try await automation().updateAutomation(id: id, input: input)
    }
    public func deleteAutomation(id: String) async throws {
        try await automation().deleteAutomation(id: id)
    }
    public func executeAutomation(id: String) async throws -> [AutomationExecutionLog] {
        try await automation().executeAutomation(id: id)
    }
    public func automationEvent(homeID: String, event: String) async throws -> Int {
        try await automation().automationEvent(homeID: homeID, event: event)
    }
    private func management() throws -> any ManagementRepository {
        guard let value = remote as? any ManagementRepository else { throw SmartHomeError.unavailable }
        return value
    }
    public func renameHome(id: String, name: String) async throws -> Home { try await management().renameHome(id: id, name: name) }
    public func renameRoom(id: String, name: String) async throws -> Room { try await management().renameRoom(id: id, name: name) }
    public func renameDevice(deviceID: String, name: String, roomID: String?) async throws -> Device {
        try await management().renameDevice(deviceID: deviceID, name: name, roomID: roomID)
    }
    public func moveDevice(deviceID: String, name: String, homeID: String, roomID: String?) async throws -> Device {
        try await management().moveDevice(deviceID: deviceID, name: name, homeID: homeID, roomID: roomID)
    }
    public func deleteHome(id: String) async throws { try await management().deleteHome(id: id) }
    public func deleteRoom(id: String) async throws { try await management().deleteRoom(id: id) }
    public func unbindDevice(id: String) async throws {
        // Prevent stale LAN credentials from being used during or after revocation.
        if let accessGate { await accessGate.setEnabled(false) }
        try await management().unbindDevice(id: id)
        cached.removeValue(forKey: id)
        if let provider = local as? KeychainLocalProvider { try await provider.remove(deviceID: id) }
    }
    public func createHome(name: String) async throws -> Home { try await remote.createHome(name: name) }
    public func createRoom(homeID: String, name: String) async throws -> Room { try await remote.createRoom(homeID: homeID, name: name) }
    public func reading(deviceID: String) async throws -> DeviceReading {
        // Routine polling must not repeatedly tear down the MCU's single cloud TLS connection.
        // Prefer a fresh cloud reading; LAN remains available when the cloud is offline or stale.
        var remoteReading: DeviceReading?
        var remoteError: Error?
        do {
            let result = try await remote.reading(deviceID: deviceID)
            if result.isLive {
                cached[deviceID] = result
                return result
            }
            remoteReading = result
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); remoteError = error }
        do {
            guard await localAllowed() else { throw SmartHomeError.noLocalCredential }
            let client = try await local.client(deviceID: deviceID)
            let state = try await client.state()
            guard state.deviceId == deviceID, state.online else { throw SmartHomeError.invalidResponse }
            let result = DeviceReading(state: state, route: .local, observedAt: Date())
            cached[deviceID] = result
            return result
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation() }
        if let remoteReading {
            cached[deviceID] = remoteReading
            return remoteReading
        }
        if let previous = cached[deviceID] {
            return DeviceReading(state: previous.state, route: .cached, observedAt: previous.observedAt)
        }
        throw remoteError ?? SmartHomeError.unavailable
    }
    public func config(deviceID: String) async throws -> DeviceConfig {
        // Remote desired state is authoritative for editing. LAN config is applied state.
        try await remote.config(deviceID: deviceID)
    }
    public func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        guard pending.insert(deviceID).inserted else { throw SmartHomeError.rejected(status: 409, code: "COMMAND_IN_PROGRESS") }
        defer { pending.remove(deviceID) }
        // Choose a route before dispatch. Never retry a dispatched write on another route.
        // A recent cloud report indicates an active device connection. Avoid tearing
        // down that TLS session merely to probe LAN before an interactive pump command.
        if action == "SET_PUMP", let reading = cached[deviceID],
           reading.route == .remote, reading.isLive,
           (0..<10).contains(Date().timeIntervalSince(reading.observedAt)) {
            return try await remote.command(deviceID: deviceID, commandID: commandID, action: action, params: params)
        }
        var candidate: (any DeviceLocalRepository)?
        if ["SET_PUMP", "REQUEST_STATE"].contains(action), await localAllowed() {
            do {
                let client = try await local.client(deviceID: deviceID)
                let state = try await client.state()
                if state.deviceId == deviceID && state.online { candidate = client }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        if let candidate, await localAllowed() {
            let result = try await candidate.command(id: commandID, action: action, params: params)
            return CommandReceipt(id: result.id, route: .local, status: result.status, errorCode: result.errorCode)
        }
        return try await remote.command(deviceID: deviceID, commandID: commandID, action: action, params: params)
    }
    public func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt {
        if route == .local {
            guard await localAllowed() else { throw SmartHomeError.noLocalCredential }
            let client = try await local.client(deviceID: deviceID)
            let result = try await client.commandStatus(id: commandID)
            guard result.id == commandID else { throw SmartHomeError.invalidResponse }
            return CommandReceipt(id: result.id, route: .local, status: result.status, errorCode: result.errorCode)
        }
        return try await remote.commandStatus(deviceID: deviceID, commandID: commandID, route: route)
    }
    public func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt {
        // Firmware does not support offline configuration writes yet.
        try await remote.updateConfig(deviceID: deviceID, expectedVersion: expectedVersion, commandID: commandID, changes: changes)
    }
    public func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> {
        try await remote.history(deviceID: deviceID, start: start, end: end, cursor: cursor)
    }
}
