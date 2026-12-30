import Foundation

public struct DeviceConfigDraft: Equatable, Sendable {
    public let expectedVersion: Int
    public var autoMode: Bool
    public var threshold: Double
    public var hysteresis: Double
    public var maxSeconds: Int
    public var schedule: WateringSchedule
    public var powerMode: String
    public var dryRaw: Int?
    public var wetRaw: Int?
    public init(config: DeviceConfig) {
        expectedVersion = config.version
        autoMode = config.autoMode
        threshold = config.moistureThreshold
        hysteresis = config.moistureHysteresis
        maxSeconds = config.maxPumpDurationSeconds
        schedule = config.resolvedSchedule
        powerMode = config.resolvedPowerMode
        dryRaw = config.dryRaw; wetRaw = config.wetRaw
    }
    public var calibrated: Bool {
        guard let dryRaw, let wetRaw, (0...1023).contains(dryRaw), (0...1023).contains(wetRaw) else { return false }
        return dryRaw - wetRaw >= 20
    }
    /// Single-point calibration translates the existing curve without changing its slope.
    /// For an uncalibrated device use the firmware's SOIL_DRY_RAW - SOIL_WET_RAW (712 - 294).
    public func singlePointCalibrated(raw: Int, moisture: Int) -> DeviceConfigDraft? {
        guard (0...1023).contains(raw), (0...100).contains(moisture) else { return nil }
        let span: Int
        if calibrated, let dryRaw, let wetRaw { span = dryRaw - wetRaw }
        else { span = 418 }
        let dry = raw + Int((Double(span) * Double(moisture) / 100).rounded())
        let wet = dry - span
        guard (0...1023).contains(dry), (0...1023).contains(wet) else { return nil }
        var result = self
        result.dryRaw = dry
        result.wetRaw = wet
        return result.valid ? result : nil
    }
    public var idealMoisture: Double { threshold + hysteresis / 2 }
    public var moistureTolerance: Double { hysteresis / 2 }
    /// Persist the symmetric band using the existing lower-edge and width fields.
    public mutating func setMoistureBand(ideal: Double, tolerance: Double) {
        guard ideal.isFinite, tolerance.isFinite, tolerance >= 0.5,
              ideal - tolerance >= 0, ideal + tolerance <= 100 else { return }
        threshold = ideal - tolerance
        hysteresis = tolerance * 2
    }
    public var valid: Bool {
        expectedVersion > 0 && expectedVersion < Int.max &&
        (0..<100).contains(threshold) && hysteresis >= 1 && threshold + hysteresis <= 100 &&
        (1...30).contains(maxSeconds) && ((dryRaw == nil && wetRaw == nil) || calibrated) &&
        schedule.valid && ["normal", "smart", "super"].contains(powerMode)
    }
    public func changes(from original: DeviceConfig) -> [String: JSONValue]? {
        guard valid, original.version == expectedVersion else { return nil }
        var values: [String: JSONValue] = [:]
        if powerMode != original.resolvedPowerMode { values["powerMode"] = .string(powerMode) }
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
