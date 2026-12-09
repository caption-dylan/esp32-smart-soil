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
        guard !isBusy(id), let card = card(id), card.canWater else { return false }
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
        guard isDemo, !refreshing, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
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
}
