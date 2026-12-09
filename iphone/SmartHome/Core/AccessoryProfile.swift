import Foundation

public enum AccessoryCategory: String, CaseIterable, Identifiable, Sendable {
    case irrigation, lighting, switches, climate, sensors, security, other
    public var id: Self { self }
    public var title: String {
        switch self {
        case .irrigation: return "植物养护"
        case .lighting: return "照明"
        case .switches: return "开关与插座"
        case .climate: return "环境控制"
        case .sensors: return "传感器"
        case .security: return "安防"
        case .other: return "其他"
        }
    }
    public var symbol: String {
        switch self {
        case .irrigation: return "leaf"
        case .lighting: return "lightbulb"
        case .switches: return "power"
        case .climate: return "fan"
        case .sensors: return "sensor"
        case .security: return "shield"
        case .other: return "square.grid.2x2"
        }
    }
}
public extension Device {
    var isSoil: Bool { type == "SMART_IRRIGATION" || type.isEmpty }
    var category: AccessoryCategory {
        switch type.uppercased() {
        case "SMART_IRRIGATION", "": return .irrigation
        case "LIGHT": return .lighting
        case "SWITCH", "OUTLET": return .switches
        case "FAN", "THERMOSTAT", "AIR_CONDITIONER", "HUMIDIFIER", "AIR_PURIFIER": return .climate
        case "SENSOR", "TEMPERATURE_SENSOR", "HUMIDITY_SENSOR", "MOTION_SENSOR", "CONTACT_SENSOR": return .sensors
        case "LOCK", "CAMERA", "ALARM": return .security
        default: return .other
        }
    }
    var readableProperties: [Capability] {
        guard !isSoil else { return [] }
        var seen = Set<String>()
        return (capabilities ?? []).filter { $0.readable && seen.insert($0.key).inserted }
    }
    func canSet(_ capability: Capability, value: JSONValue) -> Bool {
        guard !isSoil, capability.readable, capability.writable,
              capabilities?.contains(capability) == true else { return false }
        let type = self.type.uppercased()
        if capability.key == "power" {
            return ["LIGHT", "SWITCH", "OUTLET", "FAN"].contains(type) &&
                capability.type.lowercased() == "boolean" && value.bool != nil
        }
        guard (type == "LIGHT" && capability.key == "brightness") || (type == "FAN" && capability.key == "fanSpeed"),
              capability.isNumeric, let n = value.double, n.isFinite,
              let min = capability.minValue, let max = capability.maxValue, let step = capability.step,
              min >= 0, max <= 100, min < max, step > 0, step <= max-min,
              n >= min, n <= max else { return false }
        if capability.type.lowercased() == "integer" && n.rounded() != n { return false }
        let steps = (n-min)/step
        return abs(steps-steps.rounded()) < 1e-7
    }
}
public extension Capability {
    var isNumeric: Bool { ["integer", "number", "float", "double", "percentage"].contains(type.lowercased()) }
    var title: String {
        switch key {
        case "power": return "电源"
        case "brightness": return "亮度"
        case "fanSpeed": return "风速"
        case "temperature": return "温度"
        case "humidity": return "湿度"
        case "illuminance": return "光照"
        case "batteryLevel": return "电量"
        case "motion": return "移动检测"
        case "contact": return "接触状态"
        default: return key
        }
    }
    func display(_ value: JSONValue?) -> String {
        if let v = value?.bool {
            if key == "motion" { return v ? "检测到移动" : "未检测到移动" }
            if key == "contact" { return v ? "闭合" : "断开" }
            return v ? "开启" : "关闭"
        }
        if let v = value?.double, v.isFinite { return v.formatted(.number.precision(.fractionLength(0...2))) + (unit.map { " " + $0 } ?? (type.lowercased() == "percentage" ? "%" : "")) }
        return value?.string ?? "—"
    }
}
