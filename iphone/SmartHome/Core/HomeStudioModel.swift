import Foundation
import Observation

public struct HomeDeviceCard: Identifiable, Sendable, Equatable {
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
        guard device.isSoil else { return .online }
        if reading.state.pumpEnabled == true { return .watering }
        if reading.state.safetyLocked == true &&
            !(reading.state.properties["interactivePumpSupported"]?.bool == true &&
              reading.state.properties["pumpSafetyReason"]?.string == "COOLDOWN") { return .locked }
        if let moisture = reading.state.moisture, let config = appliedConfig, moisture <= config.moistureThreshold { return .dry }
        return .online
    }
    public var pumpStatusText: String {
        guard reading?.isLive == true, let running = reading?.state.pumpEnabled else { return "水泵状态未知" }
        return running ? "水泵运行中" : "水泵关闭"
    }
    public var accessibilitySummary: String {
        let statusName: String
        switch status {
        case .unknown: statusName = "状态未知"
        case .stale: statusName = "数据未更新"
        case .offline: statusName = "离线"
        case .error: statusName = "设备异常"
        case .watering: statusName = "水泵运行中"
        case .locked: statusName = "安全保护中"
        case .dry: statusName = "湿度偏低"
        case .online: statusName = "在线"
        }
        var parts = [statusName]
        if !device.isSoil {
            parts += device.readableProperties.prefix(3).map { $0.title + " " + $0.display(reading?.state.properties[$0.key]) }
            return parts.joined(separator: "，")
        }
        if device.supports("soilMoisture") {
            let readingName = reading?.isLive == true ? "土壤湿度" : "上次记录的湿度"
            parts.append(reading?.state.moisture.map { readingName + " " + $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "湿度未知")
            if let config = appliedConfig {
                parts.append("启动阈值 " + config.moistureThreshold.formatted() + "%，停止阈值 " + config.stopThreshold.formatted() + "%")
            }
        }
        if device.supports("pump") { parts.append(pumpStatusText) }
        if device.supports("autoMode"), let auto = reading?.state.autoMode {
            parts.append((reading?.isLive == true ? "" : "上次记录：") + (auto ? "自动养护开启" : "自动养护关闭"))
        }
        return parts.joined(separator: "，")
    }
    // Manual watering is independent of soil moisture and automatic-care thresholds.
    // Keep all previous fail-closed conditions; expose the same condition as a UI reason.
    public var wateringStartBlockedReason: String? {
        guard device.isSoil, device.supports("pump", writable: true) else { return "设备不支持手动浇水" }
        guard let reading else { return "等待设备状态" }
        guard reading.route != .cached else { return "设备状态未更新，请刷新" }
        guard reading.state.online else { return "设备离线" }
        guard reading.isLive else { return "设备状态未更新，请刷新" }
        let state = reading.state
        if state.properties["sensorHealthy"]?.bool == false || state.errorCode == "SENSOR_ERROR" { return "传感器异常" }
        if state.errorCode != nil { return "设备异常，请检查设备" }
        guard state.properties["sensorHealthy"]?.bool == true else { return "传感器状态未知" }
        guard let running = state.pumpEnabled else { return "水泵状态未知" }
        if running { return "正在浇水" }
        guard let locked = state.safetyLocked else { return "安全状态未知，请刷新" }
        let interactive = state.properties["interactivePumpSupported"]?.bool == true
        let cooldownOnly = state.properties["pumpSafetyReason"]?.string == "COOLDOWN"
        if locked && !(interactive && cooldownOnly) {
            if state.properties["pumpSafetyReason"]?.string == "PUMP_DISABLED" { return "设备水泵已禁用" }
            if let remaining = state.properties["cooldownRemainingSeconds"]?.double,
               remaining.isFinite, remaining > 0, remaining <= 86400 {
                return "安全冷却中（上次上报剩余 \(Int(remaining.rounded(.up))) 秒）"
            }
            if state.properties["pumpSafetyReason"]?.string == "COOLDOWN" { return "安全冷却中，等待设备确认" }
            return "设备安全保护中"
        }
        guard let config = appliedConfig else { return "等待设备配置同步" }
        guard (1...30).contains(config.maxPumpDurationSeconds) else { return "浇水时长配置无效" }
        return nil
    }
    // Presentation only: base the estimate on the report's observation time,
    // not on the time of the latest HTTP poll. Never unlock a pump on this clock.
    public var wateringCooldownDeadline: Date? {
        guard let reading, reading.isLive, reading.state.pumpEnabled == false,
              reading.state.safetyLocked == true,
              wateringStartBlockedReason?.hasPrefix("安全冷却中") == true,
              let remaining = reading.state.properties["cooldownRemainingSeconds"]?.double,
              remaining.isFinite, remaining > 0, remaining <= 86400 else { return nil }
        return reading.observedAt.addingTimeInterval(remaining.rounded(.up))
    }
    public func wateringCooldownRemaining(at now: Date) -> Int? {
        guard let deadline = wateringCooldownDeadline else { return nil }
        return Int(max(0, min(86400, deadline.timeIntervalSince(now).rounded(.up))))
    }
    public var canWater: Bool { wateringStartBlockedReason == nil }
    public var canStop: Bool {
        device.isSoil && device.supports("pump", writable: true) && reading?.isLive == true && reading?.state.pumpEnabled == true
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
public enum DeviceRefreshResult: Equatable, Sendable {
    case updated, offline, stale, partial, failed, unavailable
}
public enum ConfigSaveResult: Equatable, Sendable { case applied, pending, conflict, rejected, uncertain, unavailable }

public enum HomeActionFeedback: Equatable, Sendable {
    case sending, accepted, confirmed, rejected, uncertain
}

public enum StopWateringPhase: Equatable, Sendable {
    case stopping, confirmed, rejected, uncertain
}

public struct StopWateringFeedback: Equatable, Sendable {
    public let phase: StopWateringPhase
    public let changedAt: Date
}

@MainActor @Observable
public final class HomeStudioModel {
    private let repository: any HomeRepository
    public let isDemo: Bool
    public var automationRepository: (any AutomationRepository)? { repository as? any AutomationRepository }
    public private(set) var phase: HomeLoadPhase = .idle
    public private(set) var homes: [Home] = []
    public private(set) var rooms: [Room] = []
    public private(set) var cards: [HomeDeviceCard] = []
    public private(set) var selectedHomeID: String?
    public private(set) var feedback: [String: HomeActionFeedback] = [:]
    public private(set) var stopFeedback: [String: StopWateringFeedback] = [:]
    private struct StopRequest {
        let reading: DeviceReading
        let startedAt: Date
    }
    private var stopRequests: [String: StopRequest] = [:]

    // Presentation state is independent of the shared command receipt.
    // Only newer live telemetry with an explicit OFF value confirms a stop.
    private func setStopPhase(_ id: String, _ phase: StopWateringPhase, now: Date = Date()) {
        guard stopFeedback[id]?.phase != phase else { return }
        stopFeedback[id] = StopWateringFeedback(phase: phase, changedAt: now)
    }

    private func reconcileStop(_ id: String, now: Date = Date()) {
        guard let request = stopRequests[id] else {
            if card(id)?.canStop == true, stopFeedback[id]?.phase == .confirmed {
                stopFeedback.removeValue(forKey: id)
            }
            return
        }
        if let reading = card(id)?.reading, reading.isLive,
           reading.state.pumpEnabled == false,
           reading.observedAt >= request.reading.observedAt,
           (reading.state.bootId != request.reading.state.bootId ||
            reading.state.sequence > request.reading.state.sequence) {
            stopRequests.removeValue(forKey: id)
            setStopPhase(id, .confirmed, now: now)
        } else if feedback[id] == .rejected {
            setStopPhase(id, .rejected, now: now)
        } else if feedback[id] == .uncertain || now.timeIntervalSince(request.startedAt) >= 12 {
            // This is a UI confirmation deadline, not a command retry or a
            // change to the existing transport/unknown-outcome safety hold.
            setStopPhase(id, .uncertain, now: now)
        }
    }

    public func stopAllowed(_ id: String) -> Bool {
        !refreshing && !isBusy(id) && card(id)?.canStop == true &&
        stopFeedback[id]?.phase != .stopping
    }
    public private(set) var refreshFailed = false
    public private(set) var refreshing = false
    public private(set) var managing = false
    public private(set) var managementResult: SettingsResult?
    private var blockedDevices: Set<String> = []
    public private(set) var configFeedback: [String: ConfigSaveResult] = [:]
    private var pendingConfigVersions: [String: Int] = [:]
    private var pendingConfigCommands: [String: String] = [:]
    private var configBlockedUntil: [String: Date] = [:]
    private var actionIDs: Set<String> = []
    private var readEpoch = 0
    private var polling = false
    private var deviceRefreshIDs: Set<String> = []
    public func isRefreshingDevice(_ id: String) -> Bool { deviceRefreshIDs.contains(id) }
    private var uncertainUntil: [String: Date] = [:]
    private struct PendingWatering: Equatable {
        let id: String
        let route: DeviceRoute
    }
    private var pendingWatering: [String: PendingWatering] = [:]
    private struct PendingProperty {
        let key: String
        let value: JSONValue
        let boot: String
        let sequence: Int64
        let expires: Date
    }
    private var pendingProperties: [String: PendingProperty] = [:]

    // Only query the original command, never resend. Require a fresh device
    // report after a confirmed completion before allowing another start.
    private func reconcileWateringReceipt(_ id: String) async {
        guard let pending = pendingWatering[id], !isBusy(id), !refreshing, !managing else { return }
        let epoch = readEpoch
        let checkedAt = Date()
        guard let receipt = try? await repository.commandStatus(deviceID: id, commandID: pending.id, route: pending.route),
              !Task.isCancelled, epoch == readEpoch, !refreshing, !managing,
              !isBusy(id), pendingWatering[id] == pending,
              receipt.id == pending.id, receipt.route == pending.route else { return }
        switch receipt.status {
        case "SUCCESS", "FAILED":
            pendingWatering.removeValue(forKey: id)
            feedback[id] = receipt.status == "SUCCESS" ? .confirmed : .rejected
            uncertainUntil[id] = receipt.completedAt ?? checkedAt
        case "TIMEOUT":
            pendingWatering.removeValue(forKey: id)
            feedback[id] = .uncertain
            // Retain the existing conservative unknown-outcome hold.
        default:
            break
        }
    }

    private func clearResolvedWateringFeedback(_ id: String) {
        guard let card = card(id), card.canWater, let reading = card.reading, reading.isLive else { return }
        if let until = uncertainUntil[id] {
            guard reading.observedAt >= until else { return }
            uncertainUntil.removeValue(forKey: id)
            pendingWatering.removeValue(forKey: id)
        }
        if feedback[id] == .accepted || feedback[id] == .uncertain || feedback[id] == .confirmed {
            feedback.removeValue(forKey: id)
        }
    }

    public init(repository: any HomeRepository, isDemo: Bool = false) {
        self.repository = repository; self.isDemo = isDemo
    }
    public var selectedHome: Home? { homes.first { $0.id == selectedHomeID } }
    public var visibleCards: [HomeDeviceCard] { cards.filter { $0.device.homeId == selectedHomeID }.sorted { ($0.device.sortOrder, $0.id) < ($1.device.sortOrder, $1.id) } }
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
    public func isBusy(_ id: String) -> Bool { managing || blockedDevices.contains(id) || actionIDs.contains(id) }
    public func wateringStartBlockedReason(_ id: String) -> String? {
        if refreshing { return "正在刷新设备状态" }
        if isBusy(id) { return "正在处理设备操作" }
        guard let card = card(id) else { return "等待设备状态" }
        if let reason = card.wateringStartBlockedReason { return reason }
        if pendingConfigVersions[id] != nil { return "等待设备配置同步" }
        if let until = configBlockedUntil[id], (card.reading?.observedAt ?? .distantPast) < until {
            return "配置结果待确认，请等待最新状态"
        }
        if let until = uncertainUntil[id], (card.reading?.observedAt ?? .distantPast) < until {
            return "上次指令结果待确认，请勿重复启动"
        }
        return nil
    }
    public func startAllowed(_ id: String) -> Bool { wateringStartBlockedReason(id) == nil }
    public var hasActiveWatering: Bool {
        let now = Date()
        return visibleCards.contains {
            $0.canStop || actionIDs.contains($0.id) ||
                (pendingWatering[$0.id] != nil && (uncertainUntil[$0.id] ?? .distantPast) > now) ||
                ($0.wateringCooldownDeadline.map { $0 <= now } ?? false)
        }
    }

    // Poll only device readings, never mutate the global refresh/busy state.
    // Discard reads superseded by a full load or a device write.
    public func refreshReadings() async {
        guard phase == .ready, !refreshing, !managing, !polling else { return }
        polling = true
        defer { polling = false }
        let epoch = readEpoch
        for id in visibleCards.map(\.id) {
            guard !Task.isCancelled, epoch == readEpoch, !refreshing, !managing else { return }
            guard !isBusy(id), !isRefreshingDevice(id), let previous = card(id) else { continue }
            await reconcileWateringReceipt(id)
            guard !Task.isCancelled, epoch == readEpoch, !refreshing, !managing,
                  !isBusy(id), !isRefreshingDevice(id) else { continue }
            guard let reading = try? await repository.reading(deviceID: id) else { continue }
            guard reading.state.deviceId == id else { continue }
            var config = previous.config
            if previous.device.isSoil, reading.isLive, config?.version != reading.state.configVersion {
                config = (try? await repository.config(deviceID: id)) ?? config
            }
            guard !Task.isCancelled, epoch == readEpoch, !refreshing, !managing else { return }
            guard !isBusy(id), !isRefreshingDevice(id), let index = cards.firstIndex(where: { $0.id == id }),
                  cards[index].reading == previous.reading, cards[index].config == previous.config else { continue }
            // Reject an older response from the same device boot and route.
            if let old = previous.reading, old.state.bootId == reading.state.bootId,
               old.route == reading.route, reading.state.sequence < old.state.sequence { continue }
            if cards[index].reading != reading { cards[index].reading = reading }
            if cards[index].config != config { cards[index].config = config }
            reconcileStop(id)
            clearResolvedWateringFeedback(id)
            reconcileProperty(id)
            if let version = pendingConfigVersions[id], reading.isLive,
               cards[index].appliedConfig?.version == version {
                pendingConfigVersions.removeValue(forKey: id)
                pendingConfigCommands.removeValue(forKey: id)
                configFeedback[id] = .applied
            }
        }
        expireReadings()
    }

    // Local clock-only invalidation; no network traffic or command is generated.
    public func expireReadings(now: Date = Date()) {
        for id in Array(stopRequests.keys) where !isBusy(id) {
            reconcileStop(id, now: now)
        }
        for index in cards.indices {
            guard !actionIDs.contains(cards[index].id), !isRefreshingDevice(cards[index].id),
                  let reading = cards[index].reading, reading.route != .cached,
                  reading.state.online, !(0..<45).contains(now.timeIntervalSince(reading.observedAt)) else { continue }
            cards[index].reading = DeviceReading(state: reading.state, route: .cached, observedAt: reading.observedAt)
        }
    }
    // A manual or post-command readback updates only its target. Keep the
    // previous card visible until both requests finish, and discard superseded reads.
    @discardableResult
    private func readbackDevice(_ id: String, ownedWrite: Bool = false) async -> DeviceRefreshResult {
        guard !refreshing, !managing, let previous = card(id),
              (ownedWrite ? actionIDs.contains(id) : !isBusy(id)) else { return .unavailable }
        let epoch = readEpoch
        let reading = try? await repository.reading(deviceID: id)
        let desired = previous.device.isSoil ? (try? await repository.config(deviceID: id)) : nil
        guard !Task.isCancelled, !refreshing, !managing, (ownedWrite || epoch == readEpoch),
              (ownedWrite ? actionIDs.contains(id) : !isBusy(id)),
              let index = cards.firstIndex(where: { $0.id == id }),
              cards[index] == previous else { return .unavailable }
        var next = previous
        var result: DeviceRefreshResult = .failed
        if let reading, reading.state.deviceId == id {
            if let old = previous.reading, old.state.bootId == reading.state.bootId,
               old.route == reading.route, reading.state.sequence < old.state.sequence {
                if ownedWrite { next.reading = DeviceReading(state: old.state, route: .cached, observedAt: old.observedAt) }
                result = .stale
            } else {
                next.reading = reading
                if reading.route == .cached { result = .stale }
                else if !reading.state.online { result = .offline }
                else if !reading.isLive { result = .stale }
                else { result = .updated }
            }
        } else if let old = previous.reading {
            next.reading = DeviceReading(state: old.state, route: .cached, observedAt: old.observedAt)
        }
        if let desired, desired.deviceId == id { next.config = desired }
        else if previous.device.isSoil && result == .updated { result = .partial }
        if next != previous { cards[index] = next }
        reconcileStop(id)
        reconcileProperty(id)
        if let version = pendingConfigVersions[id], next.reading?.isLive == true,
           next.appliedConfig?.version == version {
            pendingConfigVersions.removeValue(forKey: id)
            pendingConfigCommands.removeValue(forKey: id)
            configFeedback[id] = .applied
        }
        return result
    }

    public func load() async {
        guard !refreshing, !managing, actionIDs.isEmpty else { return }
        readEpoch &+= 1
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
                let config = device.isSoil ? (try? await repository.config(deviceID: device.id)) : nil
                let prior = old[device.id]
                let stale = prior?.reading.map { DeviceReading(state: $0.state, route: .cached, observedAt: $0.observedAt) }
                next.append(HomeDeviceCard(device: device, reading: reading ?? stale, config: config ?? prior?.config))
            }
            try Task.checkCancellation()
            if homes != snapshot.homes { homes = snapshot.homes }
            if rooms != snapshot.rooms { rooms = snapshot.rooms }
            if cards != next { cards = next }
            for card in next {
                reconcileStop(card.id)
                clearResolvedWateringFeedback(card.id)
                reconcileProperty(card.id)
                if let version = pendingConfigVersions[card.id], card.reading?.isLive == true,
                   card.appliedConfig?.version == version {
                    pendingConfigVersions.removeValue(forKey: card.id)
                    pendingConfigCommands.removeValue(forKey: card.id)
                    configFeedback[card.id] = .applied
                }
            }
            let remaining = Set(next.map(\.id))
            blockedDevices.formIntersection(remaining)
            pendingWatering = pendingWatering.filter { remaining.contains($0.key) }
            stopRequests = stopRequests.filter { remaining.contains($0.key) }
            stopFeedback = stopFeedback.filter { remaining.contains($0.key) }
            pendingProperties = pendingProperties.filter { remaining.contains($0.key) }
            uncertainUntil = uncertainUntil.filter { remaining.contains($0.key) }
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
        guard !refreshing, !managing, actionIDs.isEmpty, SetupInput.validName(name) else { return }
        readEpoch &+= 1
        managing = true; managementResult = nil
        var createdID: String?
        do {
            let home = try await repository.createHome(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            createdID = home.id
            managementResult = .saved
        } catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            managementResult = status == 409 ? .conflict : .invalid
        } catch { managementResult = .uncertain }
        managing = false
        await load()
        if let createdID { selectHome(createdID) }
    }
    public func requestFirmwareUpdate(deviceID: String) async {
        guard !refreshing, !isBusy(deviceID), let card = card(deviceID),
              card.device.isSoil, card.reading?.isLive == true,
              card.reading?.state.properties["otaAvailable"]?.bool == true else { return }
        readEpoch &+= 1
        actionIDs.insert(deviceID)
        feedback[deviceID] = .sending
        defer { actionIDs.remove(deviceID) }
        let id = UUID().uuidString
        do {
            let receipt = try await repository.command(deviceID: deviceID, commandID: id,
                                                       action: "OTA_INSTALL", params: [:])
            guard receipt.id == id else { throw SmartHomeError.invalidResponse }
            feedback[deviceID] = receipt.status == "FAILED" ? .rejected : .accepted
        } catch SmartHomeError.rejected(_, _) {
            feedback[deviceID] = .rejected
        } catch {
            feedback[deviceID] = .uncertain
        }
        await readbackDevice(deviceID, ownedWrite: true)
    }

    public func water(deviceID: String, enabled: Bool, duration: Int = 5) async {
        guard !refreshing, let card = card(deviceID),
              (enabled ? startAllowed(deviceID) : stopAllowed(deviceID)) else { return }
        if enabled {
            guard let config = card.appliedConfig, duration >= 1, duration <= min(30, config.maxPumpDurationSeconds) else { return }
            stopRequests.removeValue(forKey: deviceID)
            stopFeedback.removeValue(forKey: deviceID)
        } else {
            guard let reading = card.reading else { return }
            let now = Date()
            stopRequests[deviceID] = StopRequest(reading: reading, startedAt: now)
            setStopPhase(deviceID, .stopping, now: now)
        }
        readEpoch &+= 1
        actionIDs.insert(deviceID); feedback[deviceID] = .sending
        pendingWatering.removeValue(forKey: deviceID)
        defer { actionIDs.remove(deviceID) }
        let id = UUID().uuidString
        var params: [String: JSONValue] = ["enabled": .bool(enabled)]
        if enabled {
            params["durationSeconds"] = .number(Double(duration))
            if card.reading?.state.properties["interactivePumpSupported"]?.bool == true {
                params["interactive"] = .bool(true)
            }
        }
        do {
            let receipt = try await repository.command(deviceID: deviceID, commandID: id, action: "SET_PUMP", params: params)
            guard receipt.id == id else { throw SmartHomeError.invalidResponse }
            switch receipt.status {
            case "SUCCESS":
                feedback[deviceID] = .confirmed
                uncertainUntil[deviceID] = receipt.completedAt ?? Date()
            case "FAILED":
                feedback[deviceID] = .rejected
                uncertainUntil[deviceID] = receipt.completedAt ?? Date()
            case "TIMEOUT":
                feedback[deviceID] = .uncertain
                uncertainUntil[deviceID] = Date().addingTimeInterval(90)
            default:
                feedback[deviceID] = .accepted
                pendingWatering[deviceID] = PendingWatering(id: id, route: receipt.route)
                uncertainUntil[deviceID] = Date().addingTimeInterval(90)
            }
        } catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            feedback[deviceID] = .rejected
        } catch {
            feedback[deviceID] = .uncertain
            uncertainUntil[deviceID] = Date().addingTimeInterval(90)
        }
        // Never infer physical pump state from the command response or replay the command.
        await readbackDevice(deviceID, ownedWrite: true)
        if !enabled { reconcileStop(deviceID) }
    }

    public func canSetProperty(deviceID: String, capability: Capability, value: JSONValue) -> Bool {
        guard !refreshing, !isBusy(deviceID), !isRefreshingDevice(deviceID), pendingProperties[deviceID] == nil,
              let card = card(deviceID), card.status == .online,
              card.device.canSet(capability, value: value),
              let current = card.reading?.state.properties[capability.key], current != .null, current != value else { return false }
        return true
    }

    private func reconcileProperty(_ id: String) {
        guard let pending = pendingProperties[id], let reading = card(id)?.reading, reading.isLive else { return }
        let newer = reading.state.bootId != pending.boot || reading.state.sequence > pending.sequence
        if newer && reading.state.properties[pending.key] == pending.value {
            pendingProperties.removeValue(forKey: id)
            feedback[id] = .confirmed
        } else if Date() >= pending.expires && newer {
            pendingProperties.removeValue(forKey: id)
            feedback[id] = .uncertain
        }
    }

    public func setProperty(deviceID: String, capability: Capability, value: JSONValue) async {
        guard canSetProperty(deviceID: deviceID, capability: capability, value: value),
              let state = card(deviceID)?.reading?.state else { return }
        readEpoch &+= 1
        actionIDs.insert(deviceID)
        defer { actionIDs.remove(deviceID) }
        feedback[deviceID] = .sending
        pendingProperties[deviceID] = PendingProperty(key: capability.key, value: value, boot: state.bootId, sequence: state.sequence, expires: Date().addingTimeInterval(60))
        let id = UUID().uuidString
        do {
            let receipt = try await repository.command(deviceID: deviceID, commandID: id, action: "SET_PROPERTY", params: ["key": .string(capability.key), "value": value])
            guard receipt.id == id else { throw SmartHomeError.invalidResponse }
            if receipt.status == "FAILED" {
                pendingProperties.removeValue(forKey: deviceID)
                feedback[deviceID] = .rejected
            } else {
                feedback[deviceID] = receipt.status == "TIMEOUT" ? .uncertain : .accepted
            }
        } catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            pendingProperties.removeValue(forKey: deviceID)
            feedback[deviceID] = .rejected
        } catch {
            feedback[deviceID] = .uncertain
        }
        await readbackDevice(deviceID, ownedWrite: true)
    }

    public func canEditConfig(_ id: String) -> Bool {
        guard let card = card(id), card.device.isSoil, card.reading?.isLive == true, card.config != nil,
              !isBusy(id), pendingConfigVersions[id] == nil else { return false }
        if let until = configBlockedUntil[id], (card.reading?.observedAt ?? .distantPast) < until { return false }
        if let until = uncertainUntil[id], (card.reading?.observedAt ?? .distantPast) < until { return false }
        return card.reading?.route != .cached
    }

    private func supportsPowerMode(_ firmware: String) -> Bool {
        let parts=firmware.split(separator: ".")
        guard parts.count>=2,let major=Int(parts[0]),let minor=Int(parts[1]) else{return false}
        return major>2 || (major==2 && minor>=6)
    }
    public func saveConfig(deviceID: String, draft: DeviceConfigDraft) async -> ConfigSaveResult {
        guard !refreshing, canEditConfig(deviceID), let card = card(deviceID), let config = card.config else { return .unavailable }
        guard draft.expectedVersion == config.version else { return .conflict }
        guard draft.valid, let changes = draft.changes(from: config), !changes.isEmpty else { return .rejected }
        if changes.keys.contains("powerMode") && !supportsPowerMode(card.device.firmwareVersion) { return .rejected }
        if changes.keys.contains("autoMode") && !card.device.supports("autoMode", writable: true) { return .rejected }
        if changes.keys.contains("wateringSchedule") && !card.device.supports("autoMode", writable: true) { return .rejected }
        if (changes.keys.contains("moistureThreshold") || changes.keys.contains("moistureHysteresis")) && !card.device.supports("moistureThreshold", writable: true) { return .rejected }
        if (changes.keys.contains("dryRaw") || changes.keys.contains("wetRaw")) && !card.device.supports("soilMoisture") { return .rejected }
        if changes.keys.contains("maxPumpDurationSeconds") && !card.device.supports("pump", writable: true) { return .rejected }
        readEpoch &+= 1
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
                await readbackDevice(deviceID, ownedWrite: true)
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
        await readbackDevice(deviceID, ownedWrite: true)
        return configFeedback[deviceID] ?? result
    }

    // Explicit recovery of a pending version after a fresh target-device read. No write is retried.
    @discardableResult
    public func reconcileConfig(deviceID: String) async -> DeviceRefreshResult {
        guard phase == .ready, !refreshing, !isBusy(deviceID), !isRefreshingDevice(deviceID) else { return .unavailable }
        deviceRefreshIDs.insert(deviceID)
        defer { deviceRefreshIDs.remove(deviceID) }
        let epoch = readEpoch
        await reconcileWateringReceipt(deviceID)
        let result = await readbackDevice(deviceID)
        guard !Task.isCancelled, epoch == readEpoch, !isBusy(deviceID), !refreshing else { return .unavailable }
        clearResolvedWateringFeedback(deviceID)
        guard let expected = pendingConfigVersions[deviceID], let card = card(deviceID),
              card.reading?.isLive == true, let desired = card.config,
              desired.version >= expected else { return result }
        if card.appliedConfig?.version == desired.version {
            pendingConfigVersions.removeValue(forKey: deviceID)
            pendingConfigCommands.removeValue(forKey: deviceID)
            configFeedback[deviceID] = desired.version == expected ? .applied : .conflict
        } else if let id = pendingConfigCommands[deviceID],
                  let receipt = try? await repository.commandStatus(deviceID: deviceID, commandID: id, route: isDemo ? .mock : .remote),
                  pendingConfigCommands[deviceID] == id, epoch == readEpoch, !isBusy(deviceID), !refreshing {
            if receipt.status == "FAILED" || receipt.status == "TIMEOUT" {
                pendingConfigVersions.removeValue(forKey: deviceID)
                pendingConfigCommands.removeValue(forKey: deviceID)
                configBlockedUntil[deviceID] = Date().addingTimeInterval(90)
                configFeedback[deviceID] = receipt.status == "FAILED" ? .rejected : .uncertain
            }
        }
        return result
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

    public var canManageResources: Bool {
        phase == .ready && !refreshFailed && !refreshing && !managing && actionIDs.isEmpty
    }

    public func manage(_ mutation: SettingsMutation) async -> SettingsResult {
        guard canManageResources, let management = repository as? any ManagementRepository else { return .unavailable }
        readEpoch &+= 1
        managing = true
        managementResult = nil
        var result: SettingsResult = .saved
        var unbinding: String?
        func validName(_ text: String) throws -> String {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard SetupInput.validName(name) else { throw SmartHomeError.invalidInput }
            return name
        }
        do {
            switch mutation {
            case .createHome(let name):
                _ = try await repository.createHome(name: validName(name))
            case .renameHome(let id, let name):
                guard homes.contains(where: { $0.id == id }) else { throw SmartHomeError.invalidInput }
                let value = try await management.renameHome(id: id, name: validName(name))
                guard value.id == id else { throw SmartHomeError.invalidResponse }
            case .deleteHome(let id):
                guard homes.contains(where: { $0.id == id }),
                      !rooms.contains(where: { $0.homeId == id }),
                      !cards.contains(where: { $0.device.homeId == id }) else { throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT") }
                try await management.deleteHome(id: id)
            case .createRoom(let homeID, let name):
                guard homes.contains(where: { $0.id == homeID }) else { throw SmartHomeError.invalidInput }
                _ = try await repository.createRoom(homeID: homeID, name: validName(name))
            case .renameRoom(let id, let name):
                guard rooms.contains(where: { $0.id == id }) else { throw SmartHomeError.invalidInput }
                let value = try await management.renameRoom(id: id, name: validName(name))
                guard value.id == id else { throw SmartHomeError.invalidResponse }
            case .deleteRoom(let id):
                guard rooms.contains(where: { $0.id == id }), !cards.contains(where: { $0.device.roomId == id }) else {
                    throw SmartHomeError.rejected(status: 409, code: "RESOURCE_CONFLICT")
                }
                try await management.deleteRoom(id: id)
            case .editDevice(let id, let name, let roomID):
                guard let device = card(id)?.device, roomID == nil || rooms.contains(where: { $0.id == roomID && $0.homeId == device.homeId }) else {
                    throw SmartHomeError.invalidInput
                }
                let value = try await management.renameDevice(deviceID: id, name: validName(name), roomID: roomID)
                guard value.id == id, value.homeId == device.homeId, value.roomId == roomID else { throw SmartHomeError.invalidResponse }
            case .moveDevice(let id, let name, let homeID, let roomID):
                guard let device = card(id)?.device, homes.contains(where: { $0.id == homeID }),
                      roomID == nil || rooms.contains(where: { $0.id == roomID && $0.homeId == homeID }) else { throw SmartHomeError.invalidInput }
                let name = try validName(name)
                let value: Device
                if device.homeId == homeID {
                    value = try await management.renameDevice(deviceID: id, name: name, roomID: roomID)
                } else {
                    value = try await management.moveDevice(deviceID: id, name: name, homeID: homeID, roomID: roomID)
                }
                guard value.id == id, value.homeId == homeID, value.roomId == roomID, value.name == name else { throw SmartHomeError.invalidResponse }
            case .unbind(let id, let disconnected):
                guard disconnected, card(id) != nil else { throw SmartHomeError.invalidInput }
                unbinding = id
                blockedDevices.insert(id)
                try await management.unbindDevice(id: id)
                cards.removeAll { $0.id == id }
            }
        } catch SmartHomeError.invalidInput { result = .invalid }
        catch SmartHomeError.rejected(let status, _) where (400..<500).contains(status) {
            result = status == 409 ? .conflict : .invalid
        } catch { result = .uncertain }
        managing = false
        await load()
        if let id = unbinding, result != .uncertain || (!refreshFailed && card(id) == nil) {
            blockedDevices.remove(id)
        }
        managementResult = result
        return result
    }
}
