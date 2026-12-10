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
        var result = ["online", "errorCode"]
        if selectedDevice?.type == "SMART_IRRIGATION" {
            result += ["soilMoisture", "sensorHealthy", "safetyLocked", "pumpEnabled", "autoMode"]
        }
        result += selectedDevice?.capabilities?.filter(\.readable).map(\.key) ?? []
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }
    private func keyName(_ key: String) -> String {
        switch key {
        case "online": return "在线状态"
        case "soilMoisture": return "土壤湿度（%）"
        case "sensorHealthy": return "传感器正常"
        case "safetyLocked": return "安全锁定"
        case "pumpEnabled": return "水泵运行中"
        case "autoMode": return "自动养护"
        case "errorCode": return "设备错误码"
        default: return key
        }
    }
    private func isBoolean(_ key: String) -> Bool {
        ["online", "sensorHealthy", "safetyLocked", "pumpEnabled", "autoMode"].contains(key)
    }
    private var triggerDevice: Binding<String> {
        Binding(get: { input.trigger.deviceId ?? defaultDevice },
                set: { input.trigger.deviceId = $0; input.trigger.key = "online"; input.trigger.op = "=="; input.trigger.value = .bool(true) })
    }
    private var triggerKey: Binding<String> {
        Binding(get: { input.trigger.key ?? "online" }, set: { key in
            input.trigger.key = key
            input.trigger.op = isBoolean(key) || key == "errorCode" ? "==" : "<="
            input.trigger.value = isBoolean(key) ? .bool(true) : (key == "errorCode" ? .string("") : .number(25))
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
        (input.trigger.type != "STATE" || !defaultDevice.isEmpty)
    }

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("名称", text: $input.name)
                Toggle("启用规则", isOn: $input.enabled)
            }
            Section("触发方式") {
                Picker("当以下事件发生", selection: $input.trigger.type) {
                    Text("设备状态").tag("STATE")
                    Text("定时执行").tag("TIME")
                    Text("固定间隔").tag("INTERVAL")
                    Text("手动场景").tag("MANUAL")
                    Text("外部事件").tag("EVENT")
                }
                switch input.trigger.type {
                case "STATE":
                    Picker("监控设备", selection: triggerDevice) {
                        ForEach(devices) { device in Text(device.name).tag(device.id) }
                    }
                    Picker("监控属性", selection: triggerKey) {
                        ForEach(stateKeys, id: \.self) { key in Text(keyName(key)).tag(key) }
                    }
                    comparisonField(key: input.trigger.key ?? "online", op: triggerOp,
                                    number: triggerNumber, boolean: triggerBool, text: triggerText)
                case "TIME":
                    TextField("时间 HH:mm", text: triggerAt).textInputAutocapitalization(.never)
                        .keyboardType(.numbersAndPunctuation)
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
                        }
                    }
                case "INTERVAL":
                    Stepper("每隔 \(max(1, triggerInterval.wrappedValue / 60)) 分钟检查一次",
                            value: triggerInterval, in: 60...86400, step: 60)
                case "EVENT":
                    Picker("事件来源", selection: triggerEvent) {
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
            Section {
                ForEach(input.conditions.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("条件 \(index + 1)").font(.subheadline.bold())
                            Spacer()
                            Button(role: .destructive) { input.conditions.remove(at: index) } label: {
                                Image(systemName: "minus.circle.fill")
                            }.buttonStyle(.borderless)
                        }
                        Picker("设备", selection: $input.conditions[index].deviceId) {
                            ForEach(devices) { device in Text(device.name).tag(device.id) }
                        }
                        TextField("属性（如 soilMoisture）", text: $input.conditions[index].key)
                            .textInputAutocapitalization(.never)
                        Picker("比较", selection: $input.conditions[index].op) {
                            comparatorOptions
                        }
                        if isBoolean(input.conditions[index].key) {
                            Toggle("目标状态", isOn: Binding(
                                get: { input.conditions[index].value.bool ?? true },
                                set: { input.conditions[index].value = .bool($0) }
                            ))
                        } else if input.conditions[index].key == "errorCode" {
                            TextField("错误码", text: Binding(
                                get: { input.conditions[index].value.string ?? "" },
                                set: { input.conditions[index].value = .string($0) }
                            ))
                        } else {
                            TextField("目标值（数值）", text: Binding(
                                get: { String(input.conditions[index].value.double ?? 0) },
                                set: { input.conditions[index].value = .number(Double($0) ?? 0) }
                            )).keyboardType(.decimalPad)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Button {
                    guard let first = devices.first else { return }
                    input.conditions.append(AutomationCondition(deviceId: first.id, key: first.type == "SMART_IRRIGATION" ? "soilMoisture" : "online",
                        op: first.type == "SMART_IRRIGATION" ? "<=" : "==", value: first.type == "SMART_IRRIGATION" ? .number(30) : .bool(true)))
                } label: { Label("添加条件", systemImage: "plus.circle") }
                .disabled(devices.isEmpty || input.conditions.count >= 12)
                Text("多个条件同时满足时才执行；未添加条件则不额外限制。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("附加条件（全部满足）") }
            Section("执行动作") {
                ForEach(input.actions.indices, id: \.self) { index in
                    actionEditor(index)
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
                } label: { Label("添加动作", systemImage: "plus.circle") }
                    .disabled(input.actions.count >= 12)
            }
            Section("执行限制") {
                Toggle("限制执行时间段", isOn: hasWindow)
                if input.window != nil {
                    TextField("开始 HH:mm", text: fromTime)
                    TextField("结束 HH:mm", text: toTime)
                }
                Stepper("每天最多 \(input.maxPerDay) 次", value: $input.maxPerDay, in: 1...30)
                Stepper("至少间隔 \(input.cooldownSeconds) 秒", value: $input.cooldownSeconds, in: 0...3600, step: 30)
                LabeledContent("时区", value: input.timezone)
                Text("开启水泵的规则至少间隔 60 秒、每天最多执行 3 次（未设置时），并且继续遵守设备固件的独立安全限制。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(editing ? "编辑自动化" : "新增自动化")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(saving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "保存中" : "保存") {
                    saving = true; failure = nil
                    Task {
                        do { try await onSave(input); dismiss() }
                        catch { failure = error.localizedDescription }
                        saving = false
                    }
                }.disabled(!canSave)
            }
        }
        .onChange(of: input.trigger.type) { _, newType in
            switch newType {
            case "STATE":
                input.trigger.deviceId = defaultDevice
                input.trigger.key = "online"; input.trigger.op = "=="; input.trigger.value = .bool(true)
            case "TIME": input.trigger.at = "08:00"
            case "INTERVAL": input.trigger.intervalSeconds = 21600
            case "EVENT": input.trigger.event = "weather.rain"
            default: break
            }
        }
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
        Picker("比较", selection: op) {
            if isBoolean(key) || key == "errorCode" {
                Text("等于").tag("=="); Text("不等于").tag("!=")
            } else { comparatorOptions }
        }
        if isBoolean(key) {
            Toggle("目标状态", isOn: boolean)
        } else if key == "errorCode" {
            TextField("错误码（空代表无错误）", text: text)
        } else {
            TextField("目标数值", text: number).keyboardType(.decimalPad)
        }
    }
    private func addAction(_ type: String) {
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
            return value?.string ?? ""
        }, set: {
            if let number = Double($0) { input.actions[index].params?["value"] = .number(number) }
            else if $0 == "true" || $0 == "false" { input.actions[index].params?["value"] = .bool($0 == "true") }
            else { input.actions[index].params?["value"] = .string($0) }
        })
    }
    @ViewBuilder
    private func actionEditor(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("动作 \(index + 1)").font(.subheadline.bold())
                Spacer()
                Button(role: .destructive) { input.actions.remove(at: index) } label: {
                    Image(systemName: "minus.circle.fill")
                }.buttonStyle(.borderless)
            }
            LabeledContent("类型", value: {
                switch input.actions[index].type {
                case "SET_PUMP": return "控制水泵"
                case "SET_PROPERTY": return "设置属性"
                case "NOTIFY": return "应用内提醒"
                default: return "读取状态"
                }
            }())
            if input.actions[index].type == "NOTIFY" {
                TextField("提醒内容", text: Binding(
                    get: { input.actions[index].message ?? "" },
                    set: { input.actions[index].message = $0 }
                ))
            } else {
                Picker("设备", selection: actionDevice(index)) {
                    ForEach(eligibleDevices(for: input.actions[index].type)) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                if input.actions[index].type == "SET_PUMP" {
                    Toggle("启动水泵", isOn: pumpEnabled(index))
                    if pumpEnabled(index).wrappedValue {
                        Stepper("浇水 \(pumpSeconds(index).wrappedValue) 秒",
                                value: pumpSeconds(index), in: 1...30)
                    }
                } else if input.actions[index].type == "SET_PROPERTY" {
                    TextField("可写属性名称", text: propertyKey(index)).textInputAutocapitalization(.never)
                    TextField("属性值（数值、true、false 或文本）", text: propertyValue(index))
                        .textInputAutocapitalization(.never)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
