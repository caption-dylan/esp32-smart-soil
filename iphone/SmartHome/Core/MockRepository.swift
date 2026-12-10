import Foundation

public actor MockRepository: HomeRepository, ManagementRepository {
    private var homes: [Home]
    private var rooms: [Room]
    private var devices: [Device]
    private var states: [String: DeviceState]
    private var configs: [String: DeviceConfig]
    private let studioHistory: Bool
    private var commands: [String: Command] = [:]
    private var stopTasks: [String: Task<Void, Never>] = [:]
    public init(empty: Bool = false, studio: Bool = false) {
        studioHistory = studio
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
        if studio && !empty {
            let garden = Room(id: "mock-garden", homeId: home.id, name: "花园", icon: "leaf", sortOrder: 1, createdAt: now, updatedAt: now)
            rooms[0].name = "阳台"; homes[0].name = "我的家"; devices[0].name = "阳台绿植"
            rooms.append(garden)
            for (id, name, roomID, moisture, online, healthy) in [
                ("mock-dry", "香草盆栽", room.id, 24.0, true, true),
                ("mock-offline", "花园花盆", garden.id, 52.0, false, true),
                ("mock-error", "幼苗监测", garden.id, 0.0, true, false)
            ] {
                devices.append(Device(id: id, hardwareId: id, homeId: home.id, roomId: roomID, name: name, type: device.type, model: device.model, firmwareVersion: "mock", protocolVersion: 1, capabilities: caps, sortOrder: devices.count, createdAt: now, updatedAt: now))
                states[id] = DeviceState(deviceId: id, online: online, bootId: "mock-boot-" + id, sequence: 1, configVersion: 1, wifiRssi: online ? -52 : nil, uptimeSeconds: 100, errorCode: healthy ? nil : "SENSOR_ERROR", reportedAt: now, receivedAt: now, properties: ["soilMoisture": .number(moisture), "sensorHealthy": .bool(healthy), "pumpEnabled": .bool(false), "autoMode": .bool(false), "safetyLocked": .bool(!healthy)])
                configs[id] = DeviceConfig(deviceId: id, autoMode: false, moistureThreshold: 30, moistureHysteresis: 10, maxPumpDurationSeconds: 10, pumpCooldownSeconds: 60, reportIntervalSeconds: 5, dryRaw: 712, wetRaw: 294, version: 1, updatedAt: now)
            }
        }
    }
    public func addSetupDevice(id: String, hardwareID: String, homeID: String, roomID: String?, name: String) throws -> Device {
        if let existing = devices.first(where: { $0.id == id }) { return existing }
        guard homes.contains(where: { $0.id == homeID }), SetupInput.validName(name),
              roomID == nil || rooms.contains(where: { $0.id == roomID && $0.homeId == homeID }) else { throw SmartHomeError.invalidInput }
        let now = Date()
        let capabilities = ["soilMoisture", "soilRaw", "pump", "autoMode", "moistureThreshold"].map {
            Capability(key: $0, type: $0 == "pump" || $0 == "autoMode" ? "Boolean" : "Percentage",
                       readable: true, writable: ["pump", "autoMode", "moistureThreshold"].contains($0),
                       unit: nil, minValue: nil, maxValue: nil, step: nil)
        }
        let device = Device(id: id, hardwareId: hardwareID, homeId: homeID, roomId: roomID, name: name,
                            type: "SMART_IRRIGATION", model: "Demo", firmwareVersion: "mock", protocolVersion: 1,
                            capabilities: capabilities, sortOrder: devices.count, createdAt: now, updatedAt: now)
        devices.append(device)
        states[id] = DeviceState(deviceId: id, online: true, bootId: "mock-" + id, sequence: 1, configVersion: 1,
                                 wifiRssi: -52, uptimeSeconds: 0, errorCode: nil, reportedAt: now, receivedAt: now,
                                 properties: ["soilMoisture": .number(46), "soilRaw": .number(520), "pumpEnabled": .bool(false),
                                              "autoMode": .bool(false), "sensorHealthy": .bool(true), "safetyLocked": .bool(false)])
        configs[id] = DeviceConfig(deviceId: id, autoMode: false, moistureThreshold: 30, moistureHysteresis: 10,
                                   maxPumpDurationSeconds: 10, pumpCooldownSeconds: 60, reportIntervalSeconds: 5,
                                   dryRaw: nil, wetRaw: nil, version: 1, updatedAt: now)
        return device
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
    public func renameHome(id: String, name: String) async throws -> Home {
        guard SetupInput.validName(name), let i = homes.firstIndex(where: { $0.id == id }) else { throw SmartHomeError.invalidInput }
        homes[i].name = name; return homes[i]
    }
    public func renameRoom(id: String, name: String) async throws -> Room {
        guard SetupInput.validName(name), let i = rooms.firstIndex(where: { $0.id == id }) else { throw SmartHomeError.invalidInput }
        rooms[i].name = name; return rooms[i]
    }
    public func renameDevice(deviceID: String, name: String, roomID: String?) async throws -> Device {
        guard SetupInput.validName(name), let i = devices.firstIndex(where: { $0.id == deviceID }) else { throw SmartHomeError.invalidInput }
        guard roomID == nil || rooms.contains(where: { $0.id == roomID && $0.homeId == devices[i].homeId }) else { throw SmartHomeError.invalidInput }
        devices[i].name = name; devices[i].roomId = roomID; return devices[i]
    }
    public func moveDevice(deviceID: String, name: String, homeID: String, roomID: String?) async throws -> Device {
        guard SetupInput.validName(name), let i = devices.firstIndex(where: { $0.id == deviceID }),
              homes.contains(where: { $0.id == homeID }),
              roomID == nil || rooms.contains(where: { $0.id == roomID && $0.homeId == homeID }) else { throw SmartHomeError.invalidInput }
        devices[i].name = name; devices[i].homeId = homeID; devices[i].roomId = roomID
        return devices[i]
    }
    public func deleteHome(id: String) async throws {
        guard !rooms.contains(where: { $0.homeId == id }), !devices.contains(where: { $0.homeId == id }) else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
        homes.removeAll { $0.id == id }
    }
    public func deleteRoom(id: String) async throws {
        guard !devices.contains(where: { $0.roomId == id }) else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
        rooms.removeAll { $0.id == id }
    }
    public func unbindDevice(id: String) async throws {
        stopTasks.removeValue(forKey: id)?.cancel()
        devices.removeAll { $0.id == id }
        states.removeValue(forKey: id); configs.removeValue(forKey: id)
        commands = commands.filter { $0.value.deviceId != id }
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
            case "wateringSchedule":
                guard case .object(let values) = value,
                      let enabled = values["enabled"]?.bool,
                      let offset = values["utcOffsetMinutes"]?.double,
                      let a = values["morningStartMinute"]?.double,
                      let b = values["morningEndMinute"]?.double,
                      let x = values["eveningStartMinute"]?.double,
                      let y = values["eveningEndMinute"]?.double,
                      [offset,a,b,x,y].allSatisfy({ $0.isFinite && $0.rounded() == $0 }),
                      [-720.0,840.0].contains(offset),
                      [a,b,x,y].allSatisfy({ (0..<1440).contains(Int($0)) }) else { throw SmartHomeError.invalidInput }
                let schedule = WateringSchedule(
                    enabled: enabled, utcOffsetMinutes: Int(offset),
                    morningStartMinute: Int(a), morningEndMinute: Int(b),
                    eveningStartMinute: Int(x), eveningEndMinute: Int(y)
                )
                guard schedule.valid else { throw SmartHomeError.invalidInput }
                c.wateringSchedule = schedule
            case "maxPumpDurationSeconds":
                guard let v = value.double, (1...30).contains(v), v.rounded() == v else { throw SmartHomeError.invalidInput }; c.maxPumpDurationSeconds = Int(v)
            case "dryRaw", "wetRaw":
                let raw: Int?
                if value == .null { raw = nil }
                else {
                    guard let v = value.double, (0...1023).contains(v), v.rounded() == v else { throw SmartHomeError.invalidInput }
                    raw = Int(v)
                }
                if key == "dryRaw" { c.dryRaw = raw } else { c.wetRaw = raw }
            default: throw SmartHomeError.invalidInput
            }
        }
        guard ((c.dryRaw == nil && c.wetRaw == nil) || c.calibrated), (0...95).contains(c.moistureThreshold), c.moistureHysteresis >= 1, c.stopThreshold <= 100, (!c.autoMode || c.calibrated), c.resolvedSchedule.valid else { throw SmartHomeError.invalidInput }
        c.version += 1; c.updatedAt = Date(); configs[deviceID] = c
        stopTasks.removeValue(forKey: deviceID)?.cancel()
        var p = state.properties; p["autoMode"] = .bool(c.autoMode); p["pumpEnabled"] = .bool(false)
        p["moistureThreshold"] = .number(c.moistureThreshold)
        replaceState(state, properties: p, version: c.version)
        let cmd = record(id: commandID, deviceID: deviceID, action: "CONFIG_SYNC", params: ["changes": .object(changes), "expectedVersion": .number(Double(expectedVersion))])
        return ConfigReceipt(desiredConfigVersion: c.version, command: cmd)
    }
    public func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> {
        guard states[deviceID] != nil else { throw SmartHomeError.unavailable }
        guard studioHistory, cursor == nil, end >= start else { return Page(items: [], nextCursor: nil) }
        let span = end.timeIntervalSince(start)
        let count = span > 86400 ? 42 : 24
        let points = (0..<count).map { index -> HistoryPoint in
            let fraction = Double(index) / Double(count - 1)
            let value = max(0, min(100, 42 + 12 * sin(fraction * 8) - 9 * fraction))
            return HistoryPoint(id: "sample-" + deviceID + "-" + String(index), deviceId: deviceID,
                                metric: "soilMoisture", value: value, recordedAt: start.addingTimeInterval(span * fraction))
        }
        return Page(items: points, nextCursor: nil)
    }
}
