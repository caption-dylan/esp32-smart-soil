import SwiftUI
import SmartHomeCore

// Shared rule editor: one set of trigger/condition/action controls for every home device.
struct AutomationEditor: View {
    let devices: [Device]
    let editing: Bool
    let onSave: (AutomationRuleInput) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input: AutomationRuleInput
    @State private var saving = false
    @State private var failure: String?
    @State private var timeSheet: TimeField?
    @FocusState private var focusedField: Field?
    @State private var customFields: Set<Field> = []

    private enum Field: Hashable {
        case name, triggerNumber, triggerText
        case conditionValue(Int)
        case actionMessage(Int), propertyKey(Int), propertyValue(Int)
    }

    private enum TimeField: String, Identifiable {
        case schedule, from, to
        var id: String { rawValue }
        var title: String {
            switch self {
            case .schedule: return "执行时间"
            case .from: return "开始时间"
            case .to: return "结束时间"
            }
        }
    }

    init(devices: [Device], input: AutomationRuleInput, editing: Bool,
         onSave: @escaping (AutomationRuleInput) async throws -> Void) {
        self.devices = devices; self.editing = editing; self.onSave = onSave
        _input = State(initialValue: input)
    }

    private var defaultDevice: String { devices.first?.id ?? "" }
    private var selectedDevice: Device? {
        devices.first { $0.id == (input.trigger.deviceId ?? defaultDevice) }
    }
    private var stateKeys: [String] {
        selectedDevice.map { monitorKeys(for: $0) } ?? []
    }

    private func monitorKeys(for device: Device) -> [String] {
        var result = ["online", "errorCode"]
        if device.type == "SMART_IRRIGATION" {
            result += ["soilMoisture", "sensorHealthy", "safetyLocked", "pumpEnabled", "autoMode"]
        }
        result += device.capabilities?.filter(\.readable).map(\.key) ?? []
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    private func availableTriggerKeys(_ device: Device) -> [String] {
        let used = Set(input.conditions.filter { $0.deviceId == device.id }.map(\.key))
        return monitorKeys(for: device).filter { !used.contains($0) }
    }

    private func availableConditionKeys(deviceID: String, excluding index: Int? = nil) -> [String] {
        guard let device = devices.first(where: { $0.id == deviceID }) else { return [] }
        var used = Set(input.conditions.enumerated().compactMap { offset, condition in
            offset != index && condition.deviceId == deviceID ? condition.key : nil
        })
        if input.trigger.type == "STATE", (input.trigger.deviceId ?? defaultDevice) == deviceID {
            used.insert(input.trigger.key ?? "online")
        }
        return monitorKeys(for: device).filter { !used.contains($0) }
    }

    private func conditionIsValid(_ index: Int) -> Bool {
        let condition = input.conditions[index]
        return availableConditionKeys(deviceID: condition.deviceId, excluding: index).contains(condition.key)
    }

    private var nextCondition: (deviceID: String, key: String)? {
        for device in devices {
            let keys = availableConditionKeys(deviceID: device.id)
            if let key = (device.type == "SMART_IRRIGATION" && keys.contains("soilMoisture") ? "soilMoisture" : keys.first) {
                return (device.id, key)
            }
        }
        return nil
    }

    private func newCondition(deviceID: String, key: String) -> AutomationCondition {
        if isBoolean(key, deviceID: deviceID) {
            return AutomationCondition(deviceId: deviceID, key: key, op: "==", value: .bool(true))
        }
        if isText(key, deviceID: deviceID) {
            return AutomationCondition(deviceId: deviceID, key: key, op: "==", value: .string(""))
        }
        return AutomationCondition(deviceId: deviceID, key: key, op: "<=", value: .number(30))
    }

    private func conditionDevice(_ index: Int) -> Binding<String> {
        Binding(get: { input.conditions[index].deviceId }, set: { id in
            guard id != input.conditions[index].deviceId else { return }
            let keys = availableConditionKeys(deviceID: id, excluding: index)
            guard let first = keys.first else { return }
            focusedField = nil
            let previous = input.conditions[index].key
            if keys.contains(previous) {
                input.conditions[index].deviceId = id
            } else {
                input.conditions[index] = newCondition(deviceID: id, key: first)
            }
        })
    }

    private func keyName(_ key: String) -> String {
        switch key {
        case "online": return "在线状态"
        case "soilMoisture": return "土壤湿度（%）"
        case "sensorHealthy": return "传感器健康状态"
        case "safetyLocked": return "安全锁定状态"
        case "pumpEnabled": return "水泵运行状态"
        case "autoMode": return "自动养护状态"
        case "errorCode": return "设备错误码"
        case "pump": return "水泵控制状态"
        case "durationSeconds": return "运行时长（秒）"
        case "temperature": return "温度"
        case "humidity": return "湿度"
        case "power": return "电源状态"
        case "brightness": return "亮度"
        case "batteryLevel": return "电池电量"
        case "soilRaw": return "土壤传感器原始值"
        case "moistureThreshold": return "湿度阈值（%）"
        case "wifiRssi": return "无线网络信号强度"
        case "maxPumpDuration": return "最长浇水时长（秒）"
        case "wateringRequested": return "浇水请求状态"
        case "wateringTimeAllowed": return "浇水时段许可状态"
        case "trustVersion": return "信任配置版本"
        case "pumpRunningSeconds": return "已浇水时长（秒）"
        case "pumpRemainingSeconds": return "剩余浇水时长（秒）"
        case "cooldownRemainingSeconds": return "剩余冷却时长（秒）"
        case "pumpSafetyReason": return "水泵安全限制原因"
        case "uptimeSeconds": return "设备运行时长（秒）"
        case "configVersion": return "配置版本"
        case "sequence": return "状态序号"
        case "bootId": return "启动标识"
        default: return "自定义属性"
        }
    }
    private func isBoolean(_ key: String, deviceID: String? = nil) -> Bool {
        if ["online", "sensorHealthy", "safetyLocked", "pumpEnabled", "autoMode",
            "pump", "wateringRequested", "wateringTimeAllowed"].contains(key) { return true }
        return capabilityType(key, deviceID: deviceID) == "boolean"
    }

    private func capabilityType(_ key: String, deviceID: String?) -> String? {
        let device = deviceID.flatMap { id in devices.first { $0.id == id } } ?? selectedDevice
        return device?.capabilities?.first { $0.key == key }?.type.lowercased()
    }

    private func isText(_ key: String, deviceID: String? = nil) -> Bool {
        ["errorCode", "pumpSafetyReason", "bootId"].contains(key) ||
            ["string", "text", "enum"].contains(capabilityType(key, deviceID: deviceID) ?? "")
    }

    private func stateLabels(_ key: String) -> (String, String) {
        switch key {
        case "online": return ("在线", "离线")
        case "sensorHealthy": return ("正常", "异常")
        case "safetyLocked": return ("已锁定", "未锁定")
        case "pumpEnabled": return ("运行中", "已停止")
        case "pump", "power": return ("已开启", "已关闭")
        case "autoMode": return ("已开启", "已关闭")
        case "wateringRequested": return ("有浇水请求", "无浇水请求")
        case "wateringTimeAllowed": return ("允许浇水", "禁止浇水")
        default: return ("是", "否")
        }
    }

    // The UI presents a single effective Boolean state. Preserve legacy != rules
    // by inverting their displayed value, and only normalize when the user edits.
    private func booleanStateRow(_ key: String, op: Binding<String>, value: Binding<Bool>) -> some View {
        let labels = stateLabels(key)
        let effective = Binding<Bool>(
            get: { op.wrappedValue == "!=" ? !value.wrappedValue : value.wrappedValue },
            set: { selected in
                op.wrappedValue = "=="
                value.wrappedValue = selected
            }
        )
        return pickerRow("目标状态", selection: effective) {
            Text(labels.0).tag(true)
            Text(labels.1).tag(false)
        }
    }
    private var triggerDevice: Binding<String> {
        Binding(get: { input.trigger.deviceId ?? defaultDevice },
                set: { id in
                    guard let device = devices.first(where: { $0.id == id }),
                          let key = availableTriggerKeys(device).first else { return }
                    input.trigger.deviceId = id
                    input.trigger.key = key
                    let condition = newCondition(deviceID: id, key: key)
                    input.trigger.op = condition.op
                    input.trigger.value = condition.value
                })
    }
    private var triggerKey: Binding<String> {
        Binding(get: { input.trigger.key ?? "online" }, set: { key in
            guard let device = selectedDevice, availableTriggerKeys(device).contains(key) else { return }
            input.trigger.key = key
            input.trigger.op = isBoolean(key) || isText(key) ? "==" : "<="
            input.trigger.value = isBoolean(key) ? .bool(true) : (isText(key) ? .string("") : .number(25))
        })
    }
    private var triggerOp: Binding<String> {
        Binding(get: { input.trigger.op ?? "<=" }, set: { input.trigger.op = $0 })
    }
    private var triggerAt: Binding<String> {
        Binding(get: { input.trigger.at ?? "08:00" }, set: { input.trigger.at = $0 })
    }
    private var triggerEvent: Binding<String> {
        Binding(get: { input.trigger.event ?? "weather.rain" }, set: { input.trigger.event = $0 })
    }
    private var triggerInterval: Binding<Int> {
        Binding(get: { input.trigger.intervalSeconds ?? 21600 },
                set: { input.trigger.intervalSeconds = $0 })
    }
    private var triggerNumber: Binding<String> {
        Binding(get: {
            if let value = input.trigger.value?.double { return value.formatted() }
            return "25"
        }, set: { input.trigger.value = .number(Double($0) ?? 0) })
    }
    private var triggerBool: Binding<Bool> {
        Binding(get: { input.trigger.value?.bool ?? true },
                set: { input.trigger.value = .bool($0) })
    }
    private var triggerText: Binding<String> {
        Binding(get: { input.trigger.value?.string ?? "" },
                set: { input.trigger.value = .string($0) })
    }
    private var hasWindow: Binding<Bool> {
        Binding(get: { input.window != nil }, set: { input.window = $0 ? AutomationWindow(from: "06:00", to: "20:00") : nil })
    }
    private var fromTime: Binding<String> {
        Binding(get: { input.window?.from ?? "06:00" }, set: { input.window?.from = $0 })
    }
    private var toTime: Binding<String> {
        Binding(get: { input.window?.to ?? "20:00" }, set: { input.window?.to = $0 })
    }
    private var canSave: Bool {
        !saving && !input.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !input.actions.isEmpty &&
        input.conditions.indices.allSatisfy { conditionIsValid($0) } &&
        (input.trigger.type != "STATE" || (selectedDevice.map { availableTriggerKeys($0).contains(input.trigger.key ?? "online") } ?? false))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                editorSection("基本信息") {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "bolt.circle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("自动化名称").font(.caption).foregroundStyle(.secondary)
                            TextField("输入名称", text: $input.name)
                                .font(.title3.weight(.semibold))
                                .focused($focusedField, equals: .name)
                                .submitLabel(.done)
                        }
                    }
                    Divider()
                    Toggle("启用规则", isOn: $input.enabled)
                }
                editorSection("触发条件", detail: "何时触发") {
                    pickerRow("触发方式", selection: $input.trigger.type) {
                        Text("设备状态").tag("STATE")
                        Text("定时执行").tag("TIME")
                        Text("固定间隔").tag("INTERVAL")
                        Text("手动场景").tag("MANUAL")
                        Text("外部事件").tag("EVENT")
                    }
                    switch input.trigger.type {
                    case "STATE":
                        pickerRow("监控设备", selection: triggerDevice) {
                            ForEach(devices.filter { !availableTriggerKeys($0).isEmpty }) { device in Text(device.name).tag(device.id) }
                        }
                        pickerRow("监控属性", selection: triggerKey) {
                            ForEach(Array(stateKeys.enumerated()), id: \.offset) { index, key in
                                Text(keyName(key) == "自定义属性" ? "自定义属性 \(index + 1)" : keyName(key)).tag(key)
                                    .disabled(!(selectedDevice.map { availableTriggerKeys($0).contains(key) } ?? false))
                            }
                        }
                        comparisonField(key: input.trigger.key ?? "online", op: triggerOp,
                                        number: triggerNumber, boolean: triggerBool, text: triggerText)
                        Text("设备状态从不满足变为满足时触发，持续满足不会反复触发。")
                            .font(.caption).foregroundStyle(.secondary)
                    case "TIME":
                        timeSelectionRow("执行时间", value: triggerAt.wrappedValue, field: .schedule)
                        Text("重复周期").font(.body)
                        Text("按当前规则时区执行，星期全部不选代表每天。").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { day in
                                let selected = input.trigger.weekdays?.contains(day) == true
                                Button(["日", "一", "二", "三", "四", "五", "六"][day]) {
                                    var days = input.trigger.weekdays ?? []
                                    if selected { days.removeAll { $0 == day } } else { days.append(day) }
                                    input.trigger.weekdays = days.sorted()
                                }
                                .buttonStyle(.bordered)
                                .tint(selected ? .accentColor : .secondary)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    case "INTERVAL":
                        Stepper("每隔 \(max(1, triggerInterval.wrappedValue / 60)) 分钟检查一次",
                                value: triggerInterval, in: 60...86400, step: 60)
                    case "EVENT":
                        pickerRow("事件来源", selection: triggerEvent) {
                            Text("开始下雨").tag("weather.rain")
                            Text("天气转晴").tag("weather.clear")
                            Text("回到家").tag("geofence.arrive")
                            Text("离开家").tag("geofence.leave")
                            Text("日出").tag("solar.sunrise")
                            Text("日落").tag("solar.sunset")
                        }
                        Text("外部事件需由可信客户端或天气／位置服务上报。未连接事件来源前不会自动触发。")
                            .font(.caption).foregroundStyle(.secondary)
                    default:
                        Label("在自动化列表中点击运行场景。", systemImage: "hand.tap")
                            .font(.subheadline)
                    }
                }
                editorSection("附加条件", detail: "执行前检查 · 可选") {
                    ForEach(input.conditions.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("条件 \(index + 1)").font(.subheadline.bold())
                                Spacer()
                                Button(role: .destructive) {
                                    focusedField = nil
                                    input.conditions.remove(at: index)
                                } label: {
                                    Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("删除条件 \(index + 1)")
                            }
                            pickerRow("设备", selection: conditionDevice(index)) {
                                ForEach(devices.filter { $0.id == input.conditions[index].deviceId ||
                                    !availableConditionKeys(deviceID: $0.id, excluding: index).isEmpty }) { device in
                                    Text(device.name).tag(device.id)
                                }
                            }
                            conditionPropertyRow(index)
                            if conditionIsValid(index) {
                                conditionValueFields(index)
                            }
                            if let notice = conditionNotice(index) {
                                Label(notice, systemImage: "exclamationmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                    Button {
                        guard let next = nextCondition else { return }
                        focusedField = nil
                        input.conditions.append(newCondition(deviceID: next.deviceID, key: next.key))
                    } label: { Label("添加条件", systemImage: "plus.circle") }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .disabled(nextCondition == nil || input.conditions.count >= 12)
                    Text("触发后检查，全部附加条件满足才允许执行；未添加则不额外限制。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                editorSection("执行动作", detail: "则") {
                    ForEach(input.actions.indices, id: \.self) { index in
                        actionEditor(index)
                        Divider()
                    }
                    Menu {
                        if devices.contains(where: { $0.type == "SMART_IRRIGATION" && $0.supports("pump", writable: true) }) {
                            Button("浇水／停止水泵", systemImage: "drop") { addAction("SET_PUMP") }
                        }
                        if !devices.isEmpty {
                            Button("读取设备状态", systemImage: "arrow.clockwise") { addAction("REQUEST_STATE") }
                            if devices.contains(where: { $0.type != "SMART_IRRIGATION" && $0.capabilities?.contains(where: { $0.writable }) == true }) {
                                Button("设置设备属性", systemImage: "slider.horizontal.3") { addAction("SET_PROPERTY") }
                            }
                        }
                        Button("应用内提醒记录", systemImage: "bell") { addAction("NOTIFY") }
                    } label: { Label("添加动作", systemImage: "plus.circle").frame(minHeight: 44) }
                        .buttonStyle(.borderless)
                        .disabled(input.actions.count >= 12)
                }
                editorSection("执行限制") {
                    Toggle("限制执行时间段", isOn: hasWindow)
                    if input.window != nil {
                        timeSelectionRow("开始时间", value: fromTime.wrappedValue, field: .from)
                        timeSelectionRow("结束时间", value: toTime.wrappedValue, field: .to)
                    }
                    Stepper("每天最多 \(input.maxPerDay) 次", value: $input.maxPerDay, in: 1...30)
                    Stepper("至少间隔 \(input.cooldownSeconds) 秒", value: $input.cooldownSeconds, in: 0...3600, step: 30)
                    LabeledContent("时区", value: Locale(identifier: "zh_Hans").localizedString(forIdentifier: input.timezone) ?? TimeZone(identifier: input.timezone)?.localizedName(for: .generic, locale: Locale(identifier: "zh_Hans")) ?? "自定义时区")
                    Text("开启水泵的规则至少间隔 60 秒、每天最多执行 3 次（未设置时），并且继续遵守设备固件的独立安全限制。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .onSubmit { focusedField = nil }
        .sheet(item: $timeSheet) { field in
            AutomationTimeWheel(title: field.title, initialTime: timeValue(field)) { value in
                switch field {
                case .schedule: triggerAt.wrappedValue = value
                case .from: fromTime.wrappedValue = value
                case .to: toTime.wrappedValue = value
                }
            }
        }
        .navigationTitle(editing ? "编辑自动化" : "新增自动化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button { focusedField = nil } label: { SheetActionLabel(title: "完成", symbol: "checkmark") }
                    .accessibilityLabel("完成")
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
            }
            SheetToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }
                    .accessibilityLabel("取消").disabled(saving)
            }
            SheetToolbarItem(placement: .confirmationAction) {
                Button {
                    focusedField = nil
                    saving = true; failure = nil
                    Task {
                        do { try await onSave(input); dismiss() }
                        catch { failure = error.localizedDescription }
                        saving = false
                    }
                } label: { ToolbarSaveLabel(busy: saving) }
                .accessibilityLabel("保存")
                .accessibilityValue(saving ? "正在保存" : "")
                .buttonStyle(StableRequestButtonStyle(busy: saving))
                .disabled(!canSave)
            }
        }
        .onChange(of: input.trigger.type) { _, newType in
            switch newType {
            case "STATE":
                if let device = devices.first(where: { !availableTriggerKeys($0).isEmpty }) {
                    triggerDevice.wrappedValue = device.id
                }
            case "TIME": input.trigger.at = "08:00"
            case "INTERVAL": input.trigger.intervalSeconds = 21600
            case "EVENT": input.trigger.event = "weather.rain"
            default: break
            }
        }
    }

    // Advisory only: do not alter saved comparisons or prevent saving a rule.
    private func conditionNotice(_ index: Int) -> String? {
        let condition = input.conditions[index]
        if condition.key == "online",
           let value = condition.value.bool,
           ["==", "!="].contains(condition.op),
           (condition.op == "!=" ? !value : value) == false {
            return "当前服务要求附加条件设备在线，此条件无法通过执行检查。"
        }
        return nil
    }

    private func conditionKey(_ index: Int) -> Binding<String> {
        Binding(get: { input.conditions[index].key }, set: { key in
            let deviceID = input.conditions[index].deviceId
            guard input.conditions[index].key != key,
                  availableConditionKeys(deviceID: deviceID, excluding: index).contains(key) else { return }
            input.conditions[index].key = key
            if isBoolean(key, deviceID: deviceID) {
                input.conditions[index].op = "=="
                input.conditions[index].value = .bool(true)
            } else if isText(key, deviceID: deviceID) {
                input.conditions[index].op = "=="
                input.conditions[index].value = .string("")
            } else {
                input.conditions[index].op = "<="
                input.conditions[index].value = .number(30)
            }
        })
    }

    @ViewBuilder
    private func conditionValueFields(_ index: Int) -> some View {
        let key = input.conditions[index].key
        let deviceID = input.conditions[index].deviceId
        let op = $input.conditions[index].op
        if isBoolean(key, deviceID: deviceID) {
            booleanStateRow(key, op: op, value: Binding(
                get: { input.conditions[index].value.bool ?? true },
                set: { input.conditions[index].value = .bool($0) }
            ))
        } else if isText(key, deviceID: deviceID) {
            pickerRow("比较方式", selection: op) {
                Text("等于").tag("==")
                Text("不等于").tag("!=")
            }
            TextField(key == "errorCode" ? "错误码（空代表无错误）" : "目标文本", text: Binding(
                get: { input.conditions[index].value.string ?? "" },
                set: { input.conditions[index].value = .string($0) }
            ))
            .focused($focusedField, equals: .conditionValue(index))
        } else {
            pickerRow("比较方式", selection: op) { comparatorOptions }
            HStack(spacing: 12) {
                Text("目标数值")
                Spacer(minLength: 8)
                TextField("输入数值", text: Binding(
                    get: { String(input.conditions[index].value.double ?? 0) },
                    set: { input.conditions[index].value = .number(Double($0) ?? 0) }
                ))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .focused($focusedField, equals: .conditionValue(index))
            }
        }
    }

    private func conditionPropertyRow(_ index: Int) -> some View {
        let deviceID = input.conditions[index].deviceId
        let selection = conditionKey(index)
        let keys = availableConditionKeys(deviceID: deviceID, excluding: index)
        let allKeys = devices.first(where: { $0.id == deviceID }).map { monitorKeys(for: $0) } ?? []
        return HStack(spacing: 12) {
            Text("监控属性")
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Menu {
                ForEach(Array(allKeys.enumerated()), id: \.offset) { _, key in
                    Button {
                        focusedField = nil
                        selection.wrappedValue = key
                    } label: {
                        let title = conditionPropertyName(key, in: allKeys)
                        if selection.wrappedValue == key {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                    .disabled(!keys.contains(key))
                }
            } label: {
                Label(keys.contains(selection.wrappedValue) ? conditionPropertyName(selection.wrappedValue, in: allKeys) : "请选择",
                      systemImage: "chevron.up.chevron.down")
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(keys.isEmpty)
            .accessibilityLabel("监控属性")
            .accessibilityValue(keys.contains(selection.wrappedValue) ? conditionPropertyName(selection.wrappedValue, in: allKeys) : "请选择")
        }
        .frame(minHeight: 44)
    }

    private func conditionPropertyName(_ key: String, in keys: [String]) -> String {
        guard !key.isEmpty else { return "请选择" }
        guard let index = keys.firstIndex(of: key) else { return "请重新选择属性" }
        let name = keyName(key)
        return name == "自定义属性" ? "自定义属性 \(index + 1)" : name
    }

    private func propertyIdentifierRow(
        _ title: String, selection: Binding<String>, deviceID: String, writable: Bool, field: Field
    ) -> some View {
        let device = devices.first { $0.id == deviceID }
        let builtIn = writable ? [] : ["online", "errorCode"] +
            (device?.type == "SMART_IRRIGATION" ? ["soilMoisture", "sensorHealthy", "safetyLocked", "pumpEnabled", "autoMode"] : [])
        let capabilities = device?.capabilities?.filter { writable ? $0.writable : $0.readable }.map(\.key) ?? []
        let keys = Array(Set(builtIn + capabilities)).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(title)
                Spacer(minLength: 8)
                Menu {
                    ForEach(Array(keys.enumerated()), id: \.offset) { index, key in
                        Button {
                            focusedField = nil
                            selection.wrappedValue = key
                            customFields.remove(field)
                        } label: {
                            Text(keyName(key) == "自定义属性" ? "自定义属性 \(index + 1)" : keyName(key))
                        }
                    }
                    Button("手动输入属性标识") { customFields.insert(field) }
                } label: {
                    Label(selection.wrappedValue.isEmpty ? "请选择" : keyName(selection.wrappedValue),
                          systemImage: "chevron.up.chevron.down")
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.borderless)
            }
            // Preserve free-form protocol identifiers, including capabilities unknown to this app.
            if customFields.contains(field) || (!selection.wrappedValue.isEmpty && keyName(selection.wrappedValue) == "自定义属性") {
                TextField("自定义属性标识", text: selection)
                    .textInputAutocapitalization(.never)
                    .focused($focusedField, equals: field)
                    .onAppear { if customFields.contains(field) { focusedField = field } }
            } else {
                Button("手动输入属性标识") { customFields.insert(field) }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
        }
    }

    private func pickerRow<Selection: Hashable, Options: View>(
        _ title: String, selection: Binding<Selection>, @ViewBuilder options: () -> Options
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Picker(title, selection: selection, content: options)
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityLabel(title)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44)
    }

    private func editorSection<Content: View>(
        _ title: String, detail: String? = nil, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { focusedField = nil }
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func timeValue(_ field: TimeField) -> String {
        switch field {
        case .schedule: return triggerAt.wrappedValue
        case .from: return fromTime.wrappedValue
        case .to: return toTime.wrappedValue
        }
    }
    private func timeSelectionRow(_ title: String, value: String, field: TimeField) -> some View {
        Button { focusedField = nil; timeSheet = field } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock")
                    .font(.body)
                    .foregroundStyle(.tint)
                    .frame(width: 28, height: 32)
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 12)
                Text(value).monospacedDigit()
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityHint("打开时间滚轮")
    }

    private var comparatorOptions: some View {
        Group {
            Text("等于").tag("==")
            Text("不等于").tag("!=")
            Text("小于").tag("<")
            Text("小于等于").tag("<=")
            Text("大于").tag(">")
            Text("大于等于").tag(">=")
        }
    }
    @ViewBuilder
    private func comparisonField(key: String, op: Binding<String>,
                                 number: Binding<String>, boolean: Binding<Bool>, text: Binding<String>) -> some View {
        if isBoolean(key) {
            booleanStateRow(key, op: op, value: boolean)
        } else if isText(key) {
            pickerRow("比较方式", selection: op) {
                Text("等于").tag("==")
                Text("不等于").tag("!=")
            }
            TextField(key == "errorCode" ? "错误码（空代表无错误）" : "目标文本", text: text)
                .focused($focusedField, equals: .triggerText)
        } else {
            pickerRow("比较方式", selection: op) { comparatorOptions }
            HStack(spacing: 12) {
                Text("目标数值")
                Spacer(minLength: 8)
                TextField("输入数值", text: number)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .focused($focusedField, equals: .triggerNumber)
            }
        }
    }
    private func addAction(_ type: String) {
        focusedField = nil
        let first: String?
        switch type {
        case "SET_PUMP":
            first = devices.first(where: { $0.supports("pump", writable: true) })?.id
        case "SET_PROPERTY":
            first = devices.first(where: { $0.type != "SMART_IRRIGATION" && $0.capabilities?.contains(where: { $0.writable }) == true })?.id
        default:
            first = devices.first?.id
        }
        let action: AutomationAction
        switch type {
        case "SET_PUMP":
            action = AutomationAction(type: type, deviceId: first,
                        params: ["enabled": .bool(true), "durationSeconds": .number(5)])
        case "SET_PROPERTY":
            action = AutomationAction(type: type, deviceId: first,
                        params: ["key": .string(""), "value": .number(1)])
        case "NOTIFY":
            action = AutomationAction(type: type, message: "自动化已触发")
        default:
            action = AutomationAction(type: "REQUEST_STATE", deviceId: first, params: [:])
        }
        input.actions.append(action)
    }
    private func eligibleDevices(for type: String) -> [Device] {
        switch type {
        case "SET_PUMP": return devices.filter { $0.supports("pump", writable: true) }
        case "SET_PROPERTY": return devices.filter { $0.type != "SMART_IRRIGATION" }
        default: return devices
        }
    }
    private func actionDevice(_ index: Int) -> Binding<String> {
        Binding(get: { input.actions[index].deviceId ?? defaultDevice },
                set: { input.actions[index].deviceId = $0 })
    }
    private func pumpEnabled(_ index: Int) -> Binding<Bool> {
        Binding(get: { input.actions[index].params?["enabled"]?.bool ?? true },
                set: { input.actions[index].params?["enabled"] = .bool($0) })
    }
    private func pumpSeconds(_ index: Int) -> Binding<Int> {
        Binding(get: { Int(input.actions[index].params?["durationSeconds"]?.double ?? 5) },
                set: { input.actions[index].params?["durationSeconds"] = .number(Double($0)) })
    }
    private func propertyKey(_ index: Int) -> Binding<String> {
        Binding(get: { input.actions[index].params?["key"]?.string ?? "" },
                set: { input.actions[index].params?["key"] = .string($0) })
    }
    private func propertyValue(_ index: Int) -> Binding<String> {
        Binding(get: {
            let value = input.actions[index].params?["value"]
            if let number = value?.double { return number.formatted() }
            if let boolean = value?.bool { return boolean ? "是" : "否" }
            return value?.string ?? ""
        }, set: {
            if let number = Double($0) { input.actions[index].params?["value"] = .number(number) }
            else if ["true", "false", "是", "否"].contains($0) { input.actions[index].params?["value"] = .bool($0 == "true" || $0 == "是") }
            else { input.actions[index].params?["value"] = .string($0) }
        })
    }
    private func actionTitle(_ type: String) -> String {
        switch type {
        case "SET_PUMP": return "控制水泵"
        case "SET_PROPERTY": return "设置属性"
        case "NOTIFY": return "应用内提醒"
        default: return "读取状态"
        }
    }

    private func actionIcon(_ type: String) -> String {
        switch type {
        case "SET_PUMP": return "drop"
        case "SET_PROPERTY": return "slider.horizontal.3"
        case "NOTIFY": return "bell"
        default: return "arrow.clockwise"
        }
    }

    private func actionDeviceSelector(_ index: Int) -> some View {
        let candidates = eligibleDevices(for: input.actions[index].type)
        let selection = actionDevice(index)
        let name = candidates.first(where: { $0.id == selection.wrappedValue })?.name
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设备").font(.caption).foregroundStyle(.secondary)
                Text(name ?? "未选择设备")
                    .font(.body.weight(.medium))
            }
            Spacer(minLength: 0)
            Menu {
                ForEach(candidates) { device in
                    Button {
                        focusedField = nil
                        selection.wrappedValue = device.id
                    } label: {
                        if device.id == selection.wrappedValue {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                Label(name == nil ? "选择" : "更换", systemImage: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(candidates.isEmpty)
            .accessibilityLabel("选择设备")
            .accessibilityValue(name ?? "未选择设备")
        }
    }

    @ViewBuilder
    private func actionEditor(_ index: Int) -> some View {
        let type = input.actions[index].type
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: actionIcon(type))
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(actionTitle(type)).font(.body.weight(.semibold))
                    Text("动作 \(index + 1)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    focusedField = nil
                    input.actions.remove(at: index)
                } label: {
                    Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("删除动作 \(index + 1)")
            }
            if type == "NOTIFY" {
                TextField("提醒内容", text: Binding(
                    get: { input.actions[index].message ?? "" },
                    set: { input.actions[index].message = $0 }
                ))
                .focused($focusedField, equals: .actionMessage(index))
            } else {
                actionDeviceSelector(index)
                if type == "SET_PUMP" {
                    Divider()
                    Toggle("启动水泵", isOn: pumpEnabled(index))
                        .frame(minHeight: 44)
                    if pumpEnabled(index).wrappedValue {
                        Divider()
                        Stepper(value: pumpSeconds(index), in: 1...30) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("浇水持续时间").font(.subheadline)
                                Text("\(pumpSeconds(index).wrappedValue) 秒")
                                    .font(.headline)
                                    .monospacedDigit()
                            }
                        }
                        .frame(minHeight: 44)
                    }
                } else if type == "SET_PROPERTY" {
                    Divider()
                    propertyIdentifierRow("可写属性", selection: propertyKey(index),
                                          deviceID: actionDevice(index).wrappedValue,
                                          writable: true, field: .propertyKey(index))
                    Divider()
                    TextField("输入数值、是、否或文本", text: propertyValue(index))
                        .textInputAutocapitalization(.never)
                        .focused($focusedField, equals: .propertyValue(index))
                }
            }
        }
        .padding(.vertical, 4)
    }
}
