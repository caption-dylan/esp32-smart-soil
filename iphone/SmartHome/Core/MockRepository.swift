import Foundation

public actor MockRepository: HomeRepository {
    private var homes: [Home]
    private var rooms: [Room]
    private var devices: [Device]
    private var states: [String: DeviceState]
    private var configs: [String: DeviceConfig]
    private var commands: [String: Command] = [:]
    private var stopTasks: [String: Task<Void, Never>] = [:]
    public init(empty: Bool = false) {
        let now = Date()
        let home = Home(id: "mock-home", name: "My Home", ownerId: "mock-owner", createdAt: now, updatedAt: now)
        let room = Room(id: "mock-balcony", homeId: home.id, name: "Balcony", icon: "leaf", sortOrder: 0, createdAt: now, updatedAt: now)
        let caps = ["soilMoisture", "pump", "autoMode", "moistureThreshold"].map {
            Capability(key: $0, type: $0 == "pump" || $0 == "autoMode" ? "Boolean" : "Percentage", readable: true, writable: $0 != "soilMoisture", unit: nil, minValue: nil, maxValue: nil, step: nil)
        }
        let device = Device(id: "mock-soil", hardwareId: "demo-soil", homeId: home.id, roomId: room.id, name: "Smart Soil", type: "SMART_IRRIGATION", model: "Demo", firmwareVersion: "mock", protocolVersion: 1, capabilities: caps, sortOrder: 0, createdAt: now, updatedAt: now)
        homes = empty ? [] : [home]
        rooms = empty ? [] : [room]
        devices = empty ? [] : [device]
        states = empty ? [:] : [device.id: DeviceState(deviceId: device.id, online: true, bootId: "mock-boot", sequence: 1, configVersion: 1, wifiRssi: -48, uptimeSeconds: 100, errorCode: nil, reportedAt: now, receivedAt: now, properties: ["soilMoisture": .number(46), "soilRaw": .number(520), "pumpEnabled": .bool(false), "autoMode": .bool(false), "sensorHealthy": .bool(true), "safetyLocked": .bool(false)])]
        configs = empty ? [:] : [device.id: DeviceConfig(deviceId: device.id, autoMode: false, moistureThreshold: 30, moistureHysteresis: 10, maxPumpDurationSeconds: 10, pumpCooldownSeconds: 60, reportIntervalSeconds: 5, dryRaw: 712, wetRaw: 294, version: 1, updatedAt: now)]
    }
    public func snapshot() async throws -> HomeSnapshot { HomeSnapshot(homes: homes, rooms: rooms, devices: devices) }
    public func createHome(name: String) async throws -> Home {
        let home = Home(id: UUID().uuidString, name: name, ownerId: "mock-owner", createdAt: Date(), updatedAt: Date())
        homes.append(home); return home
    }
    public func createRoom(homeID: String, name: String) async throws -> Room {
        guard homes.contains(where: { $0.id == homeID }) else { throw SmartHomeError.invalidInput }
        let room = Room(id: UUID().uuidString, homeId: homeID, name: name, icon: "", sortOrder: rooms.count, createdAt: Date(), updatedAt: Date())
        rooms.append(room); return room
    }
    public func reading(deviceID: String) async throws -> DeviceReading {
        guard let state = states[deviceID] else { throw SmartHomeError.unavailable }
        return DeviceReading(state: state, route: .mock, observedAt: Date())
    }
    public func config(deviceID: String) async throws -> DeviceConfig {
        guard let config = configs[deviceID] else { throw SmartHomeError.unavailable }
        return config
    }
    private func replaceState(_ state: DeviceState, properties: [String: JSONValue], version: Int) {
        states[state.deviceId] = DeviceState(deviceId: state.deviceId, online: state.online, bootId: state.bootId, sequence: state.sequence + 1, configVersion: version, wifiRssi: state.wifiRssi, uptimeSeconds: state.uptimeSeconds, errorCode: state.errorCode, reportedAt: Date(), receivedAt: Date(), properties: properties)
    }
    private func stop(_ id: String) {
        guard let state = states[id] else { return }
        var p = state.properties; p["pumpEnabled"] = .bool(false)
        replaceState(state, properties: p, version: state.configVersion)
    }
    private func receipt(_ c: Command) -> CommandReceipt {
        CommandReceipt(id: c.id, route: .mock, status: c.status, errorCode: c.errorCode)
    }
    private func record(id: String, deviceID: String, action: String, params: [String: JSONValue]) -> Command {
        let now = Date()
        let c = Command(id: id, deviceId: deviceID, action: action, params: params, source: "MOCK", status: "SUCCESS", issuedBy: "mock-owner", createdAt: now, expiresAt: now.addingTimeInterval(10), acknowledgedAt: now, completedAt: now, errorCode: nil)
        commands[id] = c; return c
    }
    public func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        if let existing = commands[commandID] {
            guard existing.deviceId == deviceID, existing.action == action, existing.params == params else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
            return receipt(existing)
        }
        guard let state = states[deviceID], let config = configs[deviceID], state.online else { throw SmartHomeError.unavailable }
        if action == "SET_PUMP" {
            guard let enabled = params["enabled"]?.bool else { throw SmartHomeError.invalidInput }
            let seconds = params["durationSeconds"]?.double ?? 0
            if enabled && (!(1...Double(config.maxPumpDurationSeconds)).contains(seconds) || seconds.rounded() != seconds || state.pumpEnabled == true || state.safetyLocked == true || state.properties["sensorHealthy"]?.bool != true) {
                throw SmartHomeError.rejected(status: 422, code: "SAFETY_LIMIT_REACHED")
            }
            stopTasks.removeValue(forKey: deviceID)?.cancel()
            var p = state.properties; p["pumpEnabled"] = .bool(enabled)
            replaceState(state, properties: p, version: state.configVersion)
            if enabled {
                stopTasks[deviceID] = Task {
                    do { try await Task.sleep(for: .seconds(seconds)); self.stop(deviceID) } catch {}
                }
            }
        } else if action != "REQUEST_STATE" { throw SmartHomeError.invalidInput }
        return receipt(record(id: commandID, deviceID: deviceID, action: action, params: params))
    }
    public func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt {
        guard route == .mock, let c = commands[commandID], c.deviceId == deviceID else { throw SmartHomeError.unavailable }
        return receipt(c)
    }
    public func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt {
        guard var c = configs[deviceID], let state = states[deviceID] else { throw SmartHomeError.unavailable }
        if let old = commands[commandID] {
            guard old.deviceId == deviceID, old.action == "CONFIG_SYNC", old.params["changes"] == .object(changes), old.params["expectedVersion"] == .number(Double(expectedVersion)) else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
            return ConfigReceipt(desiredConfigVersion: expectedVersion + 1, command: old)
        }
        guard c.version == expectedVersion else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
        for (key, value) in changes {
            switch key {
            case "autoMode": guard let v = value.bool else { throw SmartHomeError.invalidInput }; c.autoMode = v
            case "moistureThreshold": guard let v = value.double else { throw SmartHomeError.invalidInput }; c.moistureThreshold = v
            case "moistureHysteresis": guard let v = value.double else { throw SmartHomeError.invalidInput }; c.moistureHysteresis = v
            default: throw SmartHomeError.invalidInput
            }
        }
        guard (0...95).contains(c.moistureThreshold), c.moistureHysteresis >= 1, c.stopThreshold <= 100, !c.autoMode || c.calibrated else { throw SmartHomeError.invalidInput }
        c.version += 1; c.updatedAt = Date(); configs[deviceID] = c
        stopTasks.removeValue(forKey: deviceID)?.cancel()
        var p = state.properties; p["autoMode"] = .bool(c.autoMode); p["pumpEnabled"] = .bool(false)
        replaceState(state, properties: p, version: c.version)
        let cmd = record(id: commandID, deviceID: deviceID, action: "CONFIG_SYNC", params: ["changes": .object(changes), "expectedVersion": .number(Double(expectedVersion))])
        return ConfigReceipt(desiredConfigVersion: c.version, command: cmd)
    }
    public func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> {
        guard states[deviceID] != nil else { throw SmartHomeError.unavailable }
        return Page(items: [], nextCursor: nil)
    }
}
