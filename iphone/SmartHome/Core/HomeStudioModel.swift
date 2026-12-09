import Foundation
import Observation

public struct HomeDeviceCard: Identifiable, Sendable {
    public let device: Device
    public var reading: DeviceReading?
    public var config: DeviceConfig?
    public var id: String { device.id }
    public var appliedConfig: DeviceConfig? {
        guard let reading, let config, reading.state.configVersion == config.version else { return nil }
        return config
    }
    public var status: HomeDeviceStatus {
        guard let reading else { return .unknown }
        if reading.route == .cached { return .stale }
        if !reading.state.online { return .offline }
        if !reading.isLive { return .stale }
        if reading.state.errorCode != nil || reading.state.properties["sensorHealthy"]?.bool == false { return .error }
        if reading.state.pumpEnabled == true { return .watering }
        if reading.state.safetyLocked == true { return .locked }
        if let moisture = reading.state.moisture, let config = appliedConfig, moisture <= config.moistureThreshold { return .dry }
        return .online
    }
    public var canWater: Bool {
        guard device.supports("pump", writable: true), let reading, reading.isLive,
              reading.state.errorCode == nil, reading.state.pumpEnabled == false,
              reading.state.safetyLocked == false, reading.state.properties["sensorHealthy"]?.bool == true,
              let config = appliedConfig, (1...30).contains(config.maxPumpDurationSeconds) else { return false }
        return true
    }
    public var canStop: Bool {
        device.supports("pump", writable: true) && reading?.isLive == true && reading?.state.pumpEnabled == true
    }
}

public enum HomeDeviceStatus: String, Sendable {
    case unknown, stale, offline, error, watering, locked, dry, online
}
public struct HomeRoomGroup: Identifiable, Sendable {
    public let id: String
    public let room: Room?
    public let cards: [HomeDeviceCard]
}
public enum HomeLoadPhase: Equatable, Sendable { case idle, loading, ready, failed }
public enum ConfigSaveResult: Equatable, Sendable { case applied, pending, conflict, rejected, uncertain, unavailable }

public enum HomeActionFeedback: Equatable, Sendable {
    case sending, accepted, confirmed, rejected, uncertain
}

@MainActor @Observable
public final class HomeStudioModel {
    private let repository: any HomeRepository
    public let isDemo: Bool
    public private(set) var phase: HomeLoadPhase = .idle
    public private(set) var homes: [Home] = []
    public private(set) var rooms: [Room] = []
    public private(set) var cards: [HomeDeviceCard] = []
    public private(set) var selectedHomeID: String?
    public private(set) var feedback: [String: HomeActionFeedback] = [:]
    public private(set) var refreshFailed = false
    public private(set) var refreshing = false
    public private(set) var configFeedback: [String: ConfigSaveResult] = [:]
    private var pendingConfigVersions: [String: Int] = [:]
    private var pendingConfigCommands: [String: String] = [:]
    private var configBlockedUntil: [String: Date] = [:]
    private var actionIDs: Set<String> = []
    private var uncertainUntil: [String: Date] = [:]

    public init(repository: any HomeRepository, isDemo: Bool = false) {
        self.repository = repository; self.isDemo = isDemo
    }
    public var selectedHome: Home? { homes.first { $0.id == selectedHomeID } }
    public var visibleCards: [HomeDeviceCard] { cards.filter { $0.device.homeId == selectedHomeID } }
    public var groups: [HomeRoomGroup] {
        let selectedRooms = rooms.filter { $0.homeId == selectedHomeID }.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
        let sorted = visibleCards.sorted { ($0.device.sortOrder, $0.id) < ($1.device.sortOrder, $1.id) }
        var result = selectedRooms.map { room in
            HomeRoomGroup(id: room.id, room: room, cards: sorted.filter { $0.device.roomId == room.id })
        }.filter { !$0.cards.isEmpty }
        let known = Set(selectedRooms.map(\.id))
        let unassigned = sorted.filter { card in card.device.roomId.map { !known.contains($0) } ?? true }
        if !unassigned.isEmpty { result.append(HomeRoomGroup(id: "__unassigned__", room: nil, cards: unassigned)) }
        return result
    }
    public var onlineCount: Int { visibleCards.filter { $0.reading?.isLive == true }.count }
    public var attentionCount: Int { visibleCards.filter { [.dry, .error, .offline, .stale, .unknown, .locked].contains($0.status) }.count }
    public func selectHome(_ id: String) {
        guard homes.contains(where: { $0.id == id }) else { return }
        selectedHomeID = id
    }
    public func card(_ id: String) -> HomeDeviceCard? { cards.first { $0.id == id } }
    public func isBusy(_ id: String) -> Bool { actionIDs.contains(id) }
    public func startAllowed(_ id: String) -> Bool {
        guard !isBusy(id), let card = card(id), card.canWater, pendingConfigVersions[id] == nil else { return false }
        if let until = configBlockedUntil[id], (card.reading?.observedAt ?? .distantPast) < until { return false }
        if let until = uncertainUntil[id] {
            // Require a fresh snapshot after the longest command/pump interval.
            return (card.reading?.observedAt ?? .distantPast) >= until
        }
        return true
    }
    public func load() async {
        guard !refreshing else { return }
        refreshing = true
        if phase != .ready { phase = .loading }
        defer { refreshing = false }
        do {
            let snapshot = try await repository.snapshot()
            try Task.checkCancellation()
            let old = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var next: [HomeDeviceCard] = []
            for device in snapshot.devices {
                try Task.checkCancellation()
                let reading = try? await repository.reading(deviceID: device.id)
                let config = try? await repository.config(deviceID: device.id)
                let prior = old[device.id]
                let stale = prior?.reading.map { DeviceReading(state: $0.state, route: .cached, observedAt: $0.observedAt) }
                next.append(HomeDeviceCard(device: device, reading: reading ?? stale, config: config ?? prior?.config))
            }
            try Task.checkCancellation()
            homes = snapshot.homes; rooms = snapshot.rooms; cards = next
            for card in next {
                if let version = pendingConfigVersions[card.id], card.reading?.isLive == true,
                   card.appliedConfig?.version == version {
                    pendingConfigVersions.removeValue(forKey: card.id)
                    pendingConfigCommands.removeValue(forKey: card.id)
                    configFeedback[card.id] = .applied
                }
            }
            if !homes.contains(where: { $0.id == selectedHomeID }) { selectedHomeID = homes.first?.id }
            refreshFailed = false; phase = .ready
        } catch is CancellationError {
            if phase == .loading { phase = .idle }
        } catch {
            if phase == .ready {
                refreshFailed = true
                for index in cards.indices {
                    if let old = cards[index].reading {
                        cards[index].reading = DeviceReading(state: old.state, route: .cached, observedAt: old.observedAt)
                    }
                }
            } else { phase = .failed }
        }
    }
    public func createDemoHome(name: String) async {
        guard isDemo else { return }
        await createHome(name: name)
    }
    public func createHome(name: String) async {
        guard !refreshing, SetupInput.validName(name) else { return }
        do {
            let home = try await repository.createHome(name: name)
            await load()
            selectHome(home.id)
        } catch { refreshFailed = true }
    }
    public func water(deviceID: String, enabled: Bool, duration: Int = 5) async {
        guard !refreshing, let card = card(deviceID),
              (enabled ? startAllowed(deviceID) : (card.canStop && !isBusy(deviceID))) else { return }
        if enabled {
            guard let config = card.appliedConfig, duration >= 1, duration <= min(30, config.maxPumpDurationSeconds) else { return }
        }
        actionIDs.insert(deviceID); feedback[deviceID] = .sending
        defer { actionIDs.remove(deviceID) }
        let id = UUID().uuidString
        var params: [String: JSONValue] = ["enabled": .bool(enabled)]
        if enabled { params["durationSeconds"] = .number(Double(duration)) }
        do {
            let receipt = try await repository.command(deviceID: deviceID, commandID: id, action: "SET_PUMP", params: params)
            switch receipt.status {
            case "SUCCESS": feedback[deviceID] = .confirmed
            case "FAILED": feedback[deviceID] = .rejected
            case "TIMEOUT":
                feedback[deviceID] = .uncertain
                uncertainUntil[deviceID] = Date().addingTimeInterval(90)
            default:
                feedback[deviceID] = .accepted
                uncertainUntil[deviceID] = Date().addingTimeInterval(90)
            }
        } catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            feedback[deviceID] = .rejected
        } catch {
            feedback[deviceID] = .uncertain
            uncertainUntil[deviceID] = Date().addingTimeInterval(90)
        }
        // Never infer physical pump state from the command response or replay the command.
        await load()
    }

    public func canEditConfig(_ id: String) -> Bool {
        guard let card = card(id), card.reading?.isLive == true, card.config != nil,
              !isBusy(id), pendingConfigVersions[id] == nil else { return false }
        if let until = configBlockedUntil[id], (card.reading?.observedAt ?? .distantPast) < until { return false }
        if let until = uncertainUntil[id], (card.reading?.observedAt ?? .distantPast) < until { return false }
        return card.reading?.route != .cached
    }

    public func saveConfig(deviceID: String, draft: DeviceConfigDraft) async -> ConfigSaveResult {
        guard !refreshing, canEditConfig(deviceID), let card = card(deviceID), let config = card.config else { return .unavailable }
        guard draft.expectedVersion == config.version else { return .conflict }
        guard draft.valid, let changes = draft.changes(from: config), !changes.isEmpty else { return .rejected }
        if changes.keys.contains("autoMode") && !card.device.supports("autoMode", writable: true) { return .rejected }
        if changes.keys.contains("moistureThreshold") && !card.device.supports("moistureThreshold", writable: true) { return .rejected }
        if (changes.keys.contains("dryRaw") || changes.keys.contains("wetRaw")) && !card.device.supports("soilMoisture") { return .rejected }
        if changes.keys.contains("maxPumpDurationSeconds") && !card.device.supports("pump", writable: true) { return .rejected }
        actionIDs.insert(deviceID)
        defer { actionIDs.remove(deviceID) }
        let id = UUID().uuidString
        let result: ConfigSaveResult
        do {
            let receipt = try await repository.updateConfig(deviceID: deviceID, expectedVersion: draft.expectedVersion, commandID: id, changes: changes)
            guard receipt.command.id == id, receipt.command.deviceId == deviceID,
                  receipt.desiredConfigVersion == draft.expectedVersion + 1 else {
                configBlockedUntil[deviceID] = Date().addingTimeInterval(90)
                configFeedback[deviceID] = .uncertain
                await load()
                return .uncertain
            }
            switch receipt.command.status {
            case "FAILED":
                result = .rejected
            case "TIMEOUT":
                configBlockedUntil[deviceID] = Date().addingTimeInterval(90)
                result = .uncertain
            default:
                pendingConfigVersions[deviceID] = receipt.desiredConfigVersion
                pendingConfigCommands[deviceID] = id
                result = .pending
            }
        } catch SmartHomeError.rejected(let status, _) where status == 409 {
            result = .conflict
        } catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            result = .rejected
        } catch {
            configBlockedUntil[deviceID] = Date().addingTimeInterval(90)
            result = .uncertain
        }
        configFeedback[deviceID] = result
        await load()
        return configFeedback[deviceID] ?? result
    }

    // Explicit recovery of a pending version after a fresh server snapshot. No write is retried.
    public func reconcileConfig(deviceID: String) async {
        await load()
        guard let expected = pendingConfigVersions[deviceID], let card = card(deviceID),
              card.reading?.isLive == true, let desired = card.config,
              desired.version >= expected else { return }
        if card.appliedConfig?.version == desired.version {
            pendingConfigVersions.removeValue(forKey: deviceID)
            pendingConfigCommands.removeValue(forKey: deviceID)
            configFeedback[deviceID] = desired.version == expected ? .applied : .conflict
        } else if let id = pendingConfigCommands[deviceID],
                  let receipt = try? await repository.commandStatus(deviceID: deviceID, commandID: id, route: isDemo ? .mock : .remote),
                  pendingConfigCommands[deviceID] == id {
            if receipt.status == "FAILED" || receipt.status == "TIMEOUT" {
                pendingConfigVersions.removeValue(forKey: deviceID)
                pendingConfigCommands.removeValue(forKey: deviceID)
                configBlockedUntil[deviceID] = Date().addingTimeInterval(90)
                configFeedback[deviceID] = receipt.status == "FAILED" ? .rejected : .uncertain
            }
        }
    }

    public func moistureHistory(deviceID: String, hours: Int, now: Date = Date()) async throws -> [HistoryPoint] {
        guard [24, 168].contains(hours), card(deviceID)?.device.supports("soilMoisture") == true else { throw SmartHomeError.invalidInput }
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        var cursor: String?
        var seen = Set<String>()
        var points: [String: HistoryPoint] = [:]
        // Bound requests and memory. The server's history endpoint is paginated.
        for _ in 0..<64 {
            try Task.checkCancellation()
            let page = try await repository.history(deviceID: deviceID, start: start, end: now, cursor: cursor)
            for point in page.items where point.deviceId == deviceID && point.metric == "soilMoisture" &&
                (0...100).contains(point.value) && (start...now).contains(point.recordedAt) {
                points[point.id] = point
            }
            guard let next = page.nextCursor, !next.isEmpty else {
                return points.values.sorted { ($0.recordedAt, $0.id) < ($1.recordedAt, $1.id) }
            }
            guard seen.insert(next).inserted else { throw SmartHomeError.invalidResponse }
            cursor = next
        }
        throw SmartHomeError.invalidResponse
    }
}
