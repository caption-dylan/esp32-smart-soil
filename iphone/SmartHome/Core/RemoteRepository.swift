import Foundation

public actor RemoteRepository: HomeRepository, ProvisioningRepository, ManagementRepository, AutomationRepository {
    private let client: HTTPClient
    private let auth: InstallationAuth
    public init(client: HTTPClient, auth: InstallationAuth) {
        self.client = client
        self.auth = auth
    }
    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let token = try await auth.token()
        do { return try await client.request("GET", "/api/v1" + path, query: query, token: token) }
        catch SmartHomeError.rejected(let status, _) where status == 401 {
            await auth.invalidateAccess(token)
            let refreshed = try await auth.token()
            return try await client.request("GET", "/api/v1" + path, query: query, token: refreshed)
        }
    }
    private func write<T: Decodable>(_ method: String, _ path: String, body: [String: JSONValue]? = nil) async throws -> T {
        let token = try await auth.token()
        return try await client.request(method, "/api/v1" + path, token: token, body: body)
    }
    public func snapshot() async throws -> HomeSnapshot {
        let homes: Items<Home> = try await get("/homes")
        var rooms: [Room] = []
        for home in homes.items ?? [] {
            let result: Items<Room> = try await get("/homes/" + Wire.id(home.id) + "/rooms")
            rooms.append(contentsOf: result.items ?? [])
        }
        let devices: Items<Device> = try await get("/devices")
        return HomeSnapshot(homes: homes.items ?? [], rooms: rooms, devices: devices.items ?? [])
    }
    public func createHome(name: String) async throws -> Home {
        try await write("POST", "/homes", body: ["name": .string(name)])
    }
    public func createRoom(homeID: String, name: String) async throws -> Room {
        try await write("POST", "/homes/" + Wire.id(homeID) + "/rooms", body: ["name": .string(name)])
    }
    public func verifySession() async throws {
        let _: Items<Home> = try await get("/homes")
    }
    public func renameHome(id: String, name: String) async throws -> Home {
        try await write("PATCH", "/homes/" + Wire.id(id), body: ["name": .string(name)])
    }
    public func renameRoom(id: String, name: String) async throws -> Room {
        try await write("PATCH", "/rooms/" + Wire.id(id), body: ["name": .string(name)])
    }
    public func deleteHome(id: String) async throws {
        let result: Acknowledgement = try await write("DELETE", "/homes/" + Wire.id(id))
        guard result.deleted == true else { throw SmartHomeError.invalidResponse }
    }
    public func deleteRoom(id: String) async throws {
        let result: Acknowledgement = try await write("DELETE", "/rooms/" + Wire.id(id))
        guard result.deleted == true else { throw SmartHomeError.invalidResponse }
    }
    public func unbindDevice(id: String) async throws {
        let result: Acknowledgement = try await write("DELETE", "/devices/" + Wire.id(id))
        guard result.unbound == true else { throw SmartHomeError.invalidResponse }
    }
    public func deviceInfo(deviceID: String) async throws -> Device {
        try await get("/devices/" + Wire.id(deviceID))
    }
    public func renameDevice(deviceID: String, name: String, roomID: String?) async throws -> Device {
        try await write("PATCH", "/devices/" + Wire.id(deviceID), body: ["name": .string(name), "roomId": roomID.map(JSONValue.string) ?? .null])
    }
    public func moveDevice(deviceID: String, name: String, homeID: String, roomID: String?) async throws -> Device {
        try await write("PATCH", "/devices/" + Wire.id(deviceID), body: ["name": .string(name), "homeId": .string(homeID), "roomId": roomID.map(JSONValue.string) ?? .null])
    }
    public func reading(deviceID: String) async throws -> DeviceReading {
        let state: DeviceState = try await get("/devices/" + Wire.id(deviceID) + "/state")
        guard state.deviceId == deviceID else { throw SmartHomeError.invalidResponse }
        return DeviceReading(state: state, route: .remote, observedAt: state.receivedAt ?? .distantPast)
    }
    public func config(deviceID: String) async throws -> DeviceConfig {
        try await get("/devices/" + Wire.id(deviceID) + "/config")
    }
    public func command(deviceID: String, commandID: String, action: String, params: [String: JSONValue]) async throws -> CommandReceipt {
        let path = "/devices/" + (try Wire.id(deviceID)) + "/commands"
        _ = try Wire.id(commandID)
        do {
            let c: Command = try await write("POST", path, body: ["commandId": .string(commandID), "action": .string(action), "params": .object(params)])
            guard c.id == commandID, c.deviceId == deviceID else { throw SmartHomeError.invalidResponse }
            return CommandReceipt(id: c.id, route: .remote, status: c.status, errorCode: c.errorCode, completedAt: c.completedAt)
        } catch let error as SmartHomeError {
            if case .rejected(let status, _) = error, (400..<500).contains(status) { throw error }
            throw SmartHomeError.commandOutcomeUnknown(id: commandID)
        } catch { throw SmartHomeError.commandOutcomeUnknown(id: commandID) }
    }
    public func commandStatus(deviceID: String, commandID: String, route: DeviceRoute) async throws -> CommandReceipt {
        guard route == .remote else { throw SmartHomeError.invalidInput }
        let c: Command = try await get("/commands/" + Wire.id(commandID))
        guard c.deviceId == deviceID, c.id == commandID else { throw SmartHomeError.invalidResponse }
        return CommandReceipt(id: c.id, route: .remote, status: c.status, errorCode: c.errorCode, completedAt: c.completedAt)
    }
    public func updateConfig(deviceID: String, expectedVersion: Int, commandID: String, changes: [String: JSONValue]) async throws -> ConfigReceipt {
        let path = "/devices/" + (try Wire.id(deviceID)) + "/config"
        _ = try Wire.id(commandID)
        return try await write("PATCH", path, body: ["expectedVersion": .number(Double(expectedVersion)), "commandId": .string(commandID), "changes": .object(changes)])
    }
    public func history(deviceID: String, start: Date, end: Date, cursor: String?) async throws -> Page<HistoryPoint> {
        let formatter = ISO8601DateFormatter()
        var q = [URLQueryItem(name: "startTime", value: formatter.string(from: start)), URLQueryItem(name: "endTime", value: formatter.string(from: end)), URLQueryItem(name: "metric", value: "soilMoisture")]
        if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get("/devices/" + Wire.id(deviceID) + "/history", query: q)
    }
    public func unfinishedProvisioning() async throws -> [ProvisioningSession] {
        let result: Items<ProvisioningSession> = try await get("/provisioning/sessions")
        return result.items ?? []
    }
    public func createClaim(homeID: String, roomID: String?, pairing: PairingCode) async throws -> ProvisioningClaim {
        try await write("POST", "/provisioning/sessions", body: ["homeId": .string(homeID), "roomId": roomID.map(JSONValue.string) ?? .null, "hardwareId": .string(pairing.hardwareId), "ownershipProof": .string(pairing.ownershipProof)])
    }
    public func retryClaim(sessionID: String) async throws -> RetryClaim {
        try await write("POST", "/provisioning/sessions/" + Wire.id(sessionID) + "/retry")
    }
    public func provisioning(sessionID: String) async throws -> ProvisioningSession {
        try await get("/provisioning/sessions/" + Wire.id(sessionID))
    }
    public func complete(sessionID: String, deviceID: String) async throws -> BindingResult {
        try await write("POST", "/provisioning/sessions/" + Wire.id(sessionID) + "/complete", body: ["deviceId": .string(deviceID)])
    }
    public func cancel(sessionID: String) async throws {
        let result: Acknowledgement = try await write("DELETE", "/provisioning/sessions/" + Wire.id(sessionID))
        guard result.cancelled == true else { throw SmartHomeError.invalidResponse }
    }
    private func automationBody(_ input: AutomationRuleInput) throws -> [String: JSONValue] {
        let data = try Wire.encoder().encode(input)
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }
    public func automationStatistics(homeID: String, timezone: String) async throws -> AutomationStatistics {
        try await get("/homes/" + (try Wire.id(homeID)) + "/automation-statistics",
                      query: [URLQueryItem(name: "timezone", value: timezone)])
    }
    public func automationRules(homeID: String) async throws -> [AutomationRule] {
        let result: Items<AutomationRule> = try await get("/homes/" + (try Wire.id(homeID)) + "/automations")
        return result.items ?? []
    }
    public func automationLogs(homeID: String) async throws -> [AutomationExecutionLog] {
        let result: Items<AutomationExecutionLog> = try await get("/homes/" + (try Wire.id(homeID)) + "/automation-logs")
        return result.items ?? []
    }
    public func createAutomation(homeID: String, input: AutomationRuleInput) async throws -> AutomationRule {
        try await write("POST", "/homes/" + (try Wire.id(homeID)) + "/automations", body: try automationBody(input))
    }
    public func updateAutomation(id: String, input: AutomationRuleInput) async throws -> AutomationRule {
        var body = try automationBody(input)
        if input.window == nil { body["window"] = .null }
        return try await write("PATCH", "/automations/" + (try Wire.id(id)), body: body)
    }
    public func deleteAutomation(id: String) async throws {
        let response: Acknowledgement = try await write("DELETE", "/automations/" + (try Wire.id(id)))
        guard response.deleted == true else { throw SmartHomeError.invalidResponse }
    }
    public func executeAutomation(id: String) async throws -> [AutomationExecutionLog] {
        let result: Items<AutomationExecutionLog> = try await write("POST", "/automations/" + (try Wire.id(id)) + "/execute")
        return result.items ?? []
    }
    private struct EventMatch: Decodable { let matched: Int }
    public func automationEvent(homeID: String, event: String) async throws -> Int {
        let result: EventMatch = try await write("POST", "/homes/" + (try Wire.id(homeID)) + "/automation-events",
                                                 body: ["event": .string(event)])
        return result.matched
    }
    // One connection lifetime. Caller cancels on background and reconnects with fresh snapshots.
    public func events() -> AsyncThrowingStream<DeviceEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            let task = Task {
                do {
                    let token = try await auth.token()
                    let socket = try client.webSocket(token: token)
                    socket.resume()
                    defer { socket.cancel(with: .goingAway, reason: nil) }
                    try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let message = try await socket.receive()
                        let data: Data
                        switch message {
                        case .data(let value): data = value
                        case .string(let value): data = Data(value.utf8)
                        @unknown default: throw SmartHomeError.invalidResponse
                        }
                        let event = try Wire.decoder().decode(DeviceEvent.self, from: data)
                        if case .dropped = continuation.yield(event) { throw SmartHomeError.unavailable }
                    }
                    } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
