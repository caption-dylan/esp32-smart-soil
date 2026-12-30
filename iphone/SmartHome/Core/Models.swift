import Foundation

public enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    public var double: Double? { if case .number(let v) = self { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var string: String? { if case .string(let v) = self { return v }; return nil }
}

public struct Home: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public let ownerId: String
    public let createdAt: Date
    public let updatedAt: Date
}
public struct Room: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let homeId: String
    public var name: String
    public var icon: String
    public var sortOrder: Int
    public let createdAt: Date
    public let updatedAt: Date
}
public struct Capability: Codable, Sendable, Equatable {
    public let key: String
    public let type: String
    public let readable: Bool
    public let writable: Bool
    public let unit: String?
    public let minValue: Double?
    public let maxValue: Double?
    public let step: Double?
}
public struct Device: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let hardwareId: String
    public var homeId: String
    public var roomId: String?
    public var name: String
    public let type: String
    public let model: String
    public let firmwareVersion: String
    public let protocolVersion: Int
    public let capabilities: [Capability]?
    public var sortOrder: Int
    public let createdAt: Date
    public let updatedAt: Date
    public func supports(_ key: String, writable: Bool = false) -> Bool {
        capabilities?.contains { $0.key == key && (writable ? $0.writable : $0.readable) } ?? false
    }
}

public struct DeviceState: Codable, Sendable, Equatable {
    public let deviceId: String
    public var online: Bool
    public let bootId: String
    public let sequence: Int64
    public let configVersion: Int
    public let wifiRssi: Int?
    public let uptimeSeconds: Int64
    public let errorCode: String?
    public let reportedAt: Date?
    public var receivedAt: Date? // Firmware LAN snapshots omit this field.
    public let properties: [String: JSONValue]
    public var moisture: Double? {
        guard properties["sensorHealthy"]?.bool != false,
              let value = properties["soilMoisture"]?.double, (0...100).contains(value) else { return nil }
        return value
    }
    public var pumpEnabled: Bool? { properties["pumpEnabled"]?.bool }
    public var autoMode: Bool? { properties["autoMode"]?.bool }
    public var safetyLocked: Bool? { properties["safetyLocked"]?.bool }
}
public struct WateringSchedule: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var utcOffsetMinutes: Int
    public var morningStartMinute: Int
    public var morningEndMinute: Int
    public var eveningStartMinute: Int
    public var eveningEndMinute: Int

    public static let safeDefault = WateringSchedule(
        enabled: true, utcOffsetMinutes: 480,
        morningStartMinute: 360, morningEndMinute: 600,
        eveningStartMinute: 1020, eveningEndMinute: 1260
    )
    public var valid: Bool {
        (-720...840).contains(utcOffsetMinutes) &&
        [morningStartMinute, morningEndMinute, eveningStartMinute, eveningEndMinute].allSatisfy { (0..<1440).contains($0) } &&
        morningStartMinute != morningEndMinute && eveningStartMinute != eveningEndMinute
    }
    public func allows(minute: Int) -> Bool {
        guard valid, (0..<1440).contains(minute) else { return false }
        if !enabled { return true }
        func inside(_ start: Int, _ end: Int) -> Bool {
            start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
        }
        return inside(morningStartMinute,morningEndMinute) || inside(eveningStartMinute,eveningEndMinute)
    }
    public var offsetDescription: String {
        let sign = utcOffsetMinutes < 0 ? "-" : "+"
        let total = abs(utcOffsetMinutes)
        return String(format: "UTC%@%02d:%02d", sign, total / 60, total % 60)
    }
    public static func clockLabel(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}
public struct DeviceConfig: Codable, Sendable, Equatable {
    public let deviceId: String
    public var autoMode: Bool
    public var moistureThreshold: Double
    public var moistureHysteresis: Double
    public var maxPumpDurationSeconds: Int
    public var pumpCooldownSeconds: Int
    public var reportIntervalSeconds: Int
    // Optional for backward compatibility with older server config records.
    public var powerMode: String?
    public var resolvedPowerMode: String { powerMode ?? "smart" }
    // Optional to decode older server records, which did not include a schedule.
    public var wateringSchedule: WateringSchedule? = nil
    public var resolvedSchedule: WateringSchedule { wateringSchedule ?? .safeDefault }
    public var dryRaw: Int?
    public var wetRaw: Int?
    public var version: Int
    public var updatedAt: Date?
    public var calibrated: Bool {
        guard let dryRaw, let wetRaw else { return false }
        return (0...1023).contains(dryRaw) && (0...1023).contains(wetRaw) && dryRaw - wetRaw >= 20
    }
    public var stopThreshold: Double { moistureThreshold + moistureHysteresis }
    public var idealMoisture: Double { moistureThreshold + moistureHysteresis / 2 }
    public var moistureTolerance: Double { moistureHysteresis / 2 }
}
public struct Command: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let deviceId: String
    public let action: String
    public let params: [String: JSONValue]
    public let source: String
    public let status: String
    public let issuedBy: String
    public let createdAt: Date
    public let expiresAt: Date
    public let acknowledgedAt: Date?
    public let completedAt: Date?
    public let errorCode: String?
    public var terminal: Bool { ["SUCCESS", "FAILED", "TIMEOUT"].contains(status) }
}
public struct HistoryPoint: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let deviceId: String
    public let metric: String
    public let value: Double
    public let recordedAt: Date
}
public struct ProvisioningSession: Codable, Sendable, Equatable {
    public let id: String
    public let hardwareId: String
    public let homeId: String
    public let roomId: String?
    public let deviceId: String?
    public let status: String
    public let errorCode: String?
    public let createdAt: Date
    public let expiresAt: Date
    public let completedAt: Date?
}
public struct ProvisioningClaim: Codable, Sendable {
    public let sessionId: String
    public let claimToken: String
    public let expiresAt: Date
}
public struct RetryClaim: Codable, Sendable {
    public let claimToken: String
    public let expiresAt: Date
}
public struct BindingResult: Codable, Sendable {
    public let device: Device
    public let bindingStatus: String
}
public struct ConfigReceipt: Codable, Sendable {
    public let desiredConfigVersion: Int
    public let command: Command
}
public struct LocalCommandResult: Codable, Sendable, Equatable {
    public let id: String
    public let status: String
    public let errorCode: String?
}
public struct Page<T: Codable & Sendable>: Codable, Sendable {
    public let items: [T]
    public let nextCursor: String?
}
public struct Challenge: Codable, Sendable {
    public let challenge: String
    public let expiresIn: Int
}
public struct DeviceInfo: Codable, Sendable {
    public let hardwareId: String
    public let model: String
    public let bootId: String
    public let protocolVersion: Int
    public let bound: Bool
}
public struct WiFiNetwork: Codable, Sendable, Equatable {
    public let ssid: String
    public let rssi: Int
    public let channel: Int
    public let secured: Bool
    public let band: String
}
public struct WiFiScan: Codable, Sendable {
    public let status: String
    public let items: [WiFiNetwork]
}
public struct WiFiStatus: Codable, Sendable {
    public let status: String
    public let errorCode: String?
}
public struct PairingCode: Codable, Sendable {
    public let hardwareId: String
    public let devicePublicKey: String
    public let ownershipProof: String
    public let ssid: String
    public let apPassword: String
    public let localCertificateSHA256: String
    public let localPort: Int
}
public struct DeviceEvent: Codable, Sendable {
    public let type: String
    public let messageId: String
    public let deviceId: String
    public let timestamp: Date
    public let payload: JSONValue
}
public enum DeviceRoute: String, Codable, Sendable { case local, remote, cached, mock }
public struct DeviceReading: Sendable, Equatable {
    public let state: DeviceState
    public let route: DeviceRoute
    public let observedAt: Date
    public var isLive: Bool { route != .cached && state.online && (0..<45).contains(Date().timeIntervalSince(observedAt)) }
}
public struct CommandReceipt: Sendable, Equatable {
    public let id: String
    public let route: DeviceRoute
    public let status: String
    public let errorCode: String?
    // Server completion time, when available.
    public var completedAt: Date? = nil
}
public struct HomeSnapshot: Sendable {
    public let homes: [Home]
    public let rooms: [Room]
    public let devices: [Device]
}
