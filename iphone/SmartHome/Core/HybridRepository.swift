import Foundation

public actor HybridRepository: HomeRepository {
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
    public func createHome(name: String) async throws -> Home { try await remote.createHome(name: name) }
    public func createRoom(homeID: String, name: String) async throws -> Room { try await remote.createRoom(homeID: homeID, name: name) }
    public func reading(deviceID: String) async throws -> DeviceReading {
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
        do {
            let result = try await remote.reading(deviceID: deviceID)
            cached[deviceID] = result
            return result
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard let previous = cached[deviceID] else { throw error }
            return DeviceReading(state: previous.state, route: .cached, observedAt: previous.observedAt)
        }
    }
    public func config(deviceID: String) async throws -> DeviceConfig {
        // Remote desired state is authoritative for editing. LAN config is applied state.
        try await remote.config(deviceID: deviceID)
    }
    public func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        guard pending.insert(deviceID).inserted else { throw SmartHomeError.rejected(status: 409, code: "COMMAND_IN_PROGRESS") }
        defer { pending.remove(deviceID) }
        // Choose a route before dispatch. Never retry a dispatched write on another route.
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
