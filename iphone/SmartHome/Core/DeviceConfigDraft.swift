import Foundation

public struct DeviceConfigDraft: Equatable, Sendable {
    public let expectedVersion: Int
    public var autoMode: Bool
    public var threshold: Double
    public var hysteresis: Double
    public var maxSeconds: Int
    public var schedule: WateringSchedule
    public var dryRaw: Int?
    public var wetRaw: Int?
    public init(config: DeviceConfig) {
        expectedVersion = config.version
        autoMode = config.autoMode
        threshold = config.moistureThreshold
        hysteresis = config.moistureHysteresis
        maxSeconds = config.maxPumpDurationSeconds
        schedule = config.resolvedSchedule
        dryRaw = config.dryRaw; wetRaw = config.wetRaw
    }
    public var calibrated: Bool {
        guard let dryRaw, let wetRaw, (0...1023).contains(dryRaw), (0...1023).contains(wetRaw) else { return false }
        return dryRaw - wetRaw >= 20
    }
    public var valid: Bool {
        expectedVersion > 0 && expectedVersion < Int.max &&
        (0...95).contains(threshold) && hysteresis >= 1 && threshold + hysteresis <= 100 &&
        (1...30).contains(maxSeconds) && ((dryRaw == nil && wetRaw == nil) || calibrated) &&
        (!autoMode || calibrated) && schedule.valid
    }
    public func changes(from original: DeviceConfig) -> [String: JSONValue]? {
        guard valid, original.version == expectedVersion else { return nil }
        var values: [String: JSONValue] = [:]
        if autoMode != original.autoMode { values["autoMode"] = .bool(autoMode) }
        if threshold != original.moistureThreshold { values["moistureThreshold"] = .number(threshold) }
        if hysteresis != original.moistureHysteresis { values["moistureHysteresis"] = .number(hysteresis) }
        if maxSeconds != original.maxPumpDurationSeconds { values["maxPumpDurationSeconds"] = .number(Double(maxSeconds)) }
        if schedule != original.resolvedSchedule {
            values["wateringSchedule"] = .object([
                "enabled": .bool(schedule.enabled),
                "utcOffsetMinutes": .number(Double(schedule.utcOffsetMinutes)),
                "morningStartMinute": .number(Double(schedule.morningStartMinute)),
                "morningEndMinute": .number(Double(schedule.morningEndMinute)),
                "eveningStartMinute": .number(Double(schedule.eveningStartMinute)),
                "eveningEndMinute": .number(Double(schedule.eveningEndMinute))
            ])
        }
        if dryRaw != original.dryRaw { values["dryRaw"] = dryRaw.map { .number(Double($0)) } ?? .null }
        if wetRaw != original.wetRaw { values["wetRaw"] = wetRaw.map { .number(Double($0)) } ?? .null }
        return values
    }
}
