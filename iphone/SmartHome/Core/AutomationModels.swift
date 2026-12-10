import Foundation

// Device-neutral automation contract shared by the real and mock clients.
public struct AutomationTrigger: Codable, Sendable, Equatable {
    public var type: String
    public var deviceId: String?
    public var key: String?
    public var op: String?
    public var value: JSONValue?
    public var at: String?
    public var weekdays: [Int]?
    public var intervalSeconds: Int?
    public var event: String?

    public init(type: String, deviceId: String? = nil, key: String? = nil, op: String? = nil,
                value: JSONValue? = nil, at: String? = nil, weekdays: [Int]? = nil,
                intervalSeconds: Int? = nil, event: String? = nil) {
        self.type = type; self.deviceId = deviceId; self.key = key; self.op = op
        self.value = value; self.at = at; self.weekdays = weekdays
        self.intervalSeconds = intervalSeconds; self.event = event
    }
}
public struct AutomationCondition: Codable, Sendable, Equatable, Identifiable {
    public var deviceId: String
    public var key: String
    public var op: String
    public var value: JSONValue
    public var id: String { deviceId + ":" + key }
    public init(deviceId: String, key: String, op: String, value: JSONValue) {
        self.deviceId = deviceId; self.key = key; self.op = op; self.value = value
    }
}
public struct AutomationAction: Codable, Sendable, Equatable, Identifiable {
    public var type: String
    public var deviceId: String?
    public var params: [String: JSONValue]?
    public var message: String?
    public var id: String { type + ":" + (deviceId ?? "") + ":" + (message ?? "") }
    public init(type: String, deviceId: String? = nil, params: [String: JSONValue]? = nil, message: String? = nil) {
        self.type = type; self.deviceId = deviceId; self.params = params; self.message = message
    }
}
public struct AutomationWindow: Codable, Sendable, Equatable {
    public var from: String
    public var to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}
public struct AutomationRuleInput: Codable, Sendable, Equatable {
    public var name: String
    public var enabled: Bool
    public var trigger: AutomationTrigger
    public var conditions: [AutomationCondition]
    public var actions: [AutomationAction]
    public var cooldownSeconds: Int
    public var maxPerDay: Int
    public var window: AutomationWindow?
    public var timezone: String

    public init(name: String = "", enabled: Bool = true, trigger: AutomationTrigger = AutomationTrigger(type: "STATE"),
                conditions: [AutomationCondition] = [], actions: [AutomationAction] = [],
                cooldownSeconds: Int = 60, maxPerDay: Int = 3, window: AutomationWindow? = nil,
                timezone: String = TimeZone.current.identifier) {
        self.name = name; self.enabled = enabled; self.trigger = trigger
        self.conditions = conditions; self.actions = actions; self.cooldownSeconds = cooldownSeconds
        self.maxPerDay = maxPerDay; self.window = window; self.timezone = timezone
    }
    public init(rule: AutomationRule) {
        self.init(name: rule.name, enabled: rule.enabled, trigger: rule.trigger,
                  conditions: rule.conditions, actions: rule.actions,
                  cooldownSeconds: rule.cooldownSeconds, maxPerDay: rule.maxPerDay,
                  window: rule.window, timezone: rule.timezone)
    }
}
public struct AutomationRule: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let homeId: String
    public var name: String
    public var enabled: Bool
    public var trigger: AutomationTrigger
    public var conditions: [AutomationCondition]
    public var actions: [AutomationAction]
    public var cooldownSeconds: Int
    public var maxPerDay: Int
    public var window: AutomationWindow?
    public var timezone: String
    public let createdAt: Date
    public let updatedAt: Date
    public let lastTriggeredAt: Date?
    public let lastTriggerKey: String?
    public let countDay: String?
    public let dailyCount: Int
}
public struct AutomationExecutionLog: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let homeId: String
    public let ruleId: String
    public let ruleName: String
    public let executionId: String
    public let deviceId: String?
    public let commandId: String?
    public let action: String
    public let status: String
    public let reason: String?
    public let createdAt: Date
    public let completedAt: Date?
}
public struct AutomationDailyCount: Codable, Sendable, Equatable, Identifiable {
    public let date: String
    public let count: Int
    public var id: String { date }
}
public struct AutomationStatistics: Codable, Sendable, Equatable {
    public let lastSevenDays: Int
    public let previousSevenDays: Int
    public let today: Int
    public let successful: Int
    public let daily: [AutomationDailyCount]
    public var successRate: Int? {
        guard lastSevenDays > 0 else { return nil }
        return Int((Double(successful) / Double(lastSevenDays) * 100).rounded())
    }
}

public protocol AutomationRepository: Sendable {
    func automationStatistics(homeID: String, timezone: String) async throws -> AutomationStatistics
    func automationRules(homeID: String) async throws -> [AutomationRule]
    func automationLogs(homeID: String) async throws -> [AutomationExecutionLog]
    func createAutomation(homeID: String, input: AutomationRuleInput) async throws -> AutomationRule
    func updateAutomation(id: String, input: AutomationRuleInput) async throws -> AutomationRule
    func deleteAutomation(id: String) async throws
    func executeAutomation(id: String) async throws -> [AutomationExecutionLog]
    func automationEvent(homeID: String, event: String) async throws -> Int
}
