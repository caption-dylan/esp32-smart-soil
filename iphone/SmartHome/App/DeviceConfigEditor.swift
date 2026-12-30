import SwiftUI
import SmartHomeCore

struct DeviceConfigEditor: View {
    let model: HomeStudioModel
    let deviceID: String
    let original: DeviceConfig
    let allowAuto: Bool
    let allowThreshold: Bool
    let allowDuration: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DeviceConfigDraft
    @State private var idealMoisture: Double
    @State private var moistureTolerance: Double
    @State private var saving = false
    @State private var result: ConfigSaveResult?

    init(model: HomeStudioModel, deviceID: String, config: DeviceConfig,
         allowAuto: Bool, allowThreshold: Bool, allowDuration: Bool) {
        self.model = model; self.deviceID = deviceID; self.original = config
        self.allowAuto = allowAuto; self.allowThreshold = allowThreshold; self.allowDuration = allowDuration
        _draft = State(initialValue: DeviceConfigDraft(config: config))
        _idealMoisture = State(initialValue: config.moistureThreshold + config.moistureHysteresis / 2)
        _moistureTolerance = State(initialValue: config.moistureHysteresis / 2)
    }
    private var reading: DeviceReading? { model.card(deviceID)?.reading }
    private var currentMoisture: Double? {
        guard let value = reading?.state.moisture, value.isFinite, (0...100).contains(value) else { return nil }
        return value
    }
    private var canUseCurrentMoisture: Bool {
        guard let reading, reading.isLive, reading.state.errorCode == nil,
              reading.state.properties["sensorHealthy"]?.bool == true,
              reading.state.pumpEnabled == false, currentMoisture != nil else { return false }
        return model.card(deviceID)?.appliedConfig != nil
    }
    private var liveMonitoring: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("当前湿度").foregroundStyle(.secondary)
                    Spacer()
                    Text(currentMoisture.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? "—")
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit().foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("care.currentMoisture")
                }
                if let currentMoisture {
                    ProgressView(value: currentMoisture, total: 100)
                }
                HStack {
                    Text("0%")
                    Spacer()
                    Text("100%")
                }.font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("传感器状态")
                Spacer()
                if reading?.isLive != true {
                    Text("状态未更新").foregroundStyle(.secondary)
                } else if reading?.state.properties["sensorHealthy"]?.bool == true && reading?.state.errorCode == nil {
                    Label("正常", systemImage: "checkmark.circle").foregroundStyle(Color.green)
                } else {
                    Text("异常或未知").foregroundStyle(.orange)
                }
            }.font(.subheadline)
        } header: { Text("实时监测") } footer: {
            Text("插入花盆即可读取相对湿度，无需额外校准。离线时显示上次读数。")
        }
    }
    private func scheduleTime(_ key: WritableKeyPath<WateringSchedule, Int>) -> Binding<Date> {
        Binding<Date>(
            get: {
                let day = Calendar.current.startOfDay(for: Date())
                return Calendar.current.date(byAdding: .minute, value: draft.schedule[keyPath: key], to: day) ?? day
            },
            set: { newValue in
                let time = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                draft.schedule[keyPath: key] = (time.hour ?? 0) * 60 + (time.minute ?? 0)
            }
        )
    }
    private func updateMoistureBand() {
        // Keep the full symmetric band inside 0...100 so it round-trips exactly.
        let tolerance = max(0.5, min(50, moistureTolerance))
        moistureTolerance = tolerance
        idealMoisture = min(100 - tolerance, max(tolerance, idealMoisture))
        draft.setMoistureBand(ideal: idealMoisture, tolerance: tolerance)
    }
    private var supportsLocalSchedule: Bool {
        if model.isDemo { return true }
        guard let firmware = model.card(deviceID)?.device.firmwareVersion else { return false }
        let parts = firmware.split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
        return major > 2 || (major == 2 && minor >= 2)
    }
    private var powerModeDescription: String {
        switch draft.powerMode {
        case "normal": return "保持原有采样和上报频率，Wi-Fi 不启用节能。"
        case "super": return "空闲采样约 30 秒一次，状态上报至少间隔 120 秒。"
        default: return "空闲采样约 5 秒一次，状态上报至少间隔 30 秒。"
        }
    }
    private var supportsPowerMode: Bool {
        if model.isDemo { return true }
        guard let firmware=model.card(deviceID)?.device.firmwareVersion else{return false}
        let parts=firmware.split(separator: ".")
        guard parts.count>=2,let major=Int(parts[0]),let minor=Int(parts[1]) else{return false}
        return major>2 || (major==2 && minor>=6)
    }
    private var versionChanged: Bool { model.card(deviceID)?.config?.version != draft.expectedVersion }
    private var canSave: Bool {
        draft.valid && (supportsPowerMode || draft.powerMode == original.resolvedPowerMode) && draft.changes(from: original)?.isEmpty == false &&
        (supportsLocalSchedule || (draft.changes(from: original)?["wateringSchedule"] == nil && !draft.autoMode)) &&
        model.canEditConfig(deviceID) && !model.refreshing && !saving && result != .conflict && !versionChanged
    }
    var body: some View {
        NavigationStack {
            Form {
                liveMonitoring
                    if supportsPowerMode {
                        Section {
                            Picker("工作模式", selection: $draft.powerMode) {
                                Text("正常模式").tag("normal")
                                Text("智能节能").tag("smart")
                                Text("超级节能").tag("super")
                            }
                            .accessibilityIdentifier("care.powerMode")
                            Text(powerModeDescription).font(.caption).foregroundStyle(.secondary)
                        } header: { Text("电源与节能") } footer: {
                            Text("浇水期间始终保持高频采样；Wi-Fi 节能仅在云端连接稳定且设备空闲时启用。保存后由设备执行并持久化。")
                        }
                    }
                    if allowAuto {
                        Section("自动养护") {
                            Toggle("开启自动养护", isOn: $draft.autoMode).frame(minHeight: 44)
                                .disabled(!supportsLocalSchedule && !draft.autoMode)
                        }
                    }
                    if allowAuto {
                        Section {
                            if !supportsLocalSchedule {
                                Label("设备固件尚不支持本地时段控制，请先升级至 2.2 或更高版本，并刷新设备状态。", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange).font(.subheadline)
                            }
                            Toggle("限制自动浇水时段", isOn: $draft.schedule.enabled)
                                .disabled(!supportsLocalSchedule)
                            if draft.schedule.enabled {
                                DatePicker("早间开始", selection: scheduleTime(\.morningStartMinute), displayedComponents: .hourAndMinute)
                                DatePicker("早间结束", selection: scheduleTime(\.morningEndMinute), displayedComponents: .hourAndMinute)
                                DatePicker("晚间开始", selection: scheduleTime(\.eveningStartMinute), displayedComponents: .hourAndMinute)
                                DatePicker("晚间结束", selection: scheduleTime(\.eveningEndMinute), displayedComponents: .hourAndMinute)
                            }
                            HStack {
                                Label("设备时区", systemImage: "clock")
                                Spacer()
                                Text(draft.schedule.offsetDescription).foregroundStyle(.secondary)
                            }
                            Button("使用手机当前时区") {
                                draft.schedule.utcOffsetMinutes = TimeZone.current.secondsFromGMT(for: Date()) / 60
                            }
                            .disabled(!(-720...840).contains(TimeZone.current.secondsFromGMT(for: Date()) / 60))
                        } header: {
                            Text("允许自动浇水的时间")
                        } footer: {
                            Text("默认 06:00–10:00、17:00–21:00；正午不自动启动。设备本地执行，跨午夜时间段也有效。若设备断电后无法校时，将暂停自动浇水。夏令时切换后请重新设置时区偏移。手动浇水不受时间段限制。")
                        }
                    }
                    if allowThreshold {
                        Section {
                            LabeledContent("理想湿度", value: idealMoisture.formatted(.number.precision(.fractionLength(0...1))) + "%")
                            Slider(value: $idealMoisture, in: 0...100, step: 0.5)
                                .accessibilityLabel("理想湿度").frame(minHeight: 44)
                            Button {
                                guard canUseCurrentMoisture, let currentMoisture else { return }
                                idealMoisture = (currentMoisture * 2).rounded() / 2
                                updateMoistureBand()
                            } label: {
                                Label("使用当前湿度", systemImage: "scope")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!canUseCurrentMoisture)
                            .accessibilityIdentifier("care.useCurrentMoisture")
                            if !canUseCurrentMoisture {
                                Text("需设备在线、传感器正常、配置已同步且水泵停止。").font(.caption).foregroundStyle(.secondary)
                            }
                            LabeledContent("允许波动", value: "±" + moistureTolerance.formatted(.number.precision(.fractionLength(0...1))) + "%")
                            Slider(value: $moistureTolerance, in: 0.5...50, step: 0.5)
                                .accessibilityLabel("允许波动").frame(minHeight: 44)
                            LabeledContent("开启湿度", value: "≤ \(draft.threshold.formatted())%")
                            LabeledContent("关闭湿度", value: "≥ \((draft.threshold + draft.hysteresis).formatted())%")
                        } header: { Text("湿度养护范围") } footer: {
                            Text("达到下限启动，达到上限停止；区间内保持原状态。为完整保存对称波动范围，理想湿度需位于允许波动值与 100 减去允许波动值之间。")
                        }
                        .onChange(of: idealMoisture) { _, _ in updateMoistureBand() }
                        .onChange(of: moistureTolerance) { _, _ in updateMoistureBand() }
                    }
                    if allowDuration {
                        Section {
                            Stepper("最长运行 \(draft.maxSeconds) 秒", value: $draft.maxSeconds, in: 1...30).frame(minHeight: 44)
                        } header: { Text("水泵保护") } footer: { Text("设备硬性上限为 30 秒；保存配置会停止当前浇水。") }
                    }
                if !draft.valid {
                    Text("参数无效，请检查湿度养护范围、时间段及运行上限。").foregroundStyle(.secondary)
                }
                if versionChanged {
                    Text("配置已改变。关闭后重新打开编辑器。").foregroundStyle(.secondary)
                } else if let result {
                    Text(result == .conflict ? "配置已改变。关闭后重新打开编辑器。" : "未确认保存成功，请先查询设备状态。")
                        .foregroundStyle(.secondary)
                }

            }
            .disabled(saving)
            .navigationTitle("养护设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }.accessibilityLabel("取消").disabled(saving) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        guard canSave else { return }
                        let value = draft
                        saving = true
                        Task {
                            let response = await model.saveConfig(deviceID: deviceID, draft: value)
                            saving = false; result = response
                            if response == .applied || response == .pending || response == .uncertain { dismiss() }
                        }
                    } label: { ToolbarSaveLabel(busy: saving) }
                    .accessibilityLabel("保存")
                    .accessibilityValue(saving ? "正在保存" : "")
                    .disabled(!canSave)
                    .accessibilityIdentifier("config.save")
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }
}
