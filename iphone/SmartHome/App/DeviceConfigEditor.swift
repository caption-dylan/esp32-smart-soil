import SwiftUI
import SmartHomeCore

struct DeviceConfigEditor: View {
    let model: HomeStudioModel
    let deviceID: String
    let original: DeviceConfig
    let calibration: Bool
    let allowAuto: Bool
    let allowThreshold: Bool
    let allowDuration: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DeviceConfigDraft
    @State private var dryText: String
    @State private var wetText: String
    @State private var saving = false
    @State private var result: ConfigSaveResult?

    init(model: HomeStudioModel, deviceID: String, config: DeviceConfig, calibration: Bool,
         allowAuto: Bool, allowThreshold: Bool, allowDuration: Bool) {
        self.model = model; self.deviceID = deviceID; self.original = config; self.calibration = calibration
        self.allowAuto = allowAuto; self.allowThreshold = allowThreshold; self.allowDuration = allowDuration
        _draft = State(initialValue: DeviceConfigDraft(config: config))
        _dryText = State(initialValue: config.dryRaw.map(String.init) ?? "")
        _wetText = State(initialValue: config.wetRaw.map(String.init) ?? "")
    }
    private var candidate: DeviceConfigDraft {
        var value = draft
        if calibration { value.dryRaw = Int(dryText); value.wetRaw = Int(wetText) }
        return value
    }
    private var calibrationInputValid: Bool {
        !calibration || (Int(dryText) != nil && Int(wetText) != nil)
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
    private var supportsLocalSchedule: Bool {
        if model.isDemo { return true }
        guard let firmware = model.card(deviceID)?.device.firmwareVersion else { return false }
        let parts = firmware.split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return false }
        return major > 2 || (major == 2 && minor >= 2)
    }
    private var versionChanged: Bool { model.card(deviceID)?.config?.version != draft.expectedVersion }
    private var canSave: Bool {
        calibrationInputValid && candidate.valid && candidate.changes(from: original)?.isEmpty == false &&
        (supportsLocalSchedule || (candidate.changes(from: original)?["wateringSchedule"] == nil && !candidate.autoMode)) &&
        model.canEditConfig(deviceID) && !model.refreshing && !saving && result != .conflict && !versionChanged
    }
    var body: some View {
        NavigationStack {
            Form {
                if calibration {
                    Section {
                        Text("干燥 ADC（0–1023）").font(.subheadline)
                        TextField("干燥值 (0–1023)", text: $dryText).keyboardType(.numberPad).frame(minHeight: 44)
                            .accessibilityLabel("干燥 ADC")
                        Text("湿润 ADC（0–1023）").font(.subheadline)
                        TextField("湿润值 (0–1023)", text: $wetText).keyboardType(.numberPad).frame(minHeight: 44)
                            .accessibilityLabel("湿润 ADC")
                    } header: { Text("实测 ADC") } footer: {
                        Text("干燥值须比湿润值至少大 20。请先停泵，分别测量干燥与湿润环境，不要使用估计值。")
                    }
                } else {
                    if allowAuto {
                        Section("自动养护") {
                            Toggle("开启自动养护", isOn: $draft.autoMode).frame(minHeight: 44)
                                .disabled((!draft.calibrated && !draft.autoMode) ||
                                          (!supportsLocalSchedule && !draft.autoMode))
                            if !draft.calibrated { Text("启用前必须校准传感器。").font(.caption) }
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
                            Text("启动阈值 \(draft.threshold.formatted(.number.precision(.fractionLength(0...1))))%")
                            Slider(value: $draft.threshold, in: 0...95, step: 1)
                                .accessibilityLabel("浇水启动湿度").accessibilityValue("\(draft.threshold.formatted())%")
                                .frame(minHeight: 44)
                            Text("回差 \(draft.hysteresis.formatted(.number.precision(.fractionLength(0...1))))%")
                            Slider(value: $draft.hysteresis, in: 1...100, step: 1)
                                .accessibilityLabel("湿度回差").accessibilityValue("\(draft.hysteresis.formatted())%")
                                .frame(minHeight: 44)
                            Text("停止阈值 \((draft.threshold + draft.hysteresis).formatted())%")
                        } header: { Text("湿度阈值") } footer: { Text("启动阈值与回差之和不能超过 100%。") }
                    }
                    if allowDuration {
                        Section {
                            Stepper("最长运行 \(draft.maxSeconds) 秒", value: $draft.maxSeconds, in: 1...30).frame(minHeight: 44)
                        } header: { Text("水泵保护") } footer: { Text("设备硬性上限为 30 秒；保存配置会停止当前浇水。") }
                    }
                }
                if !candidate.valid || !calibrationInputValid {
                    Text("参数无效，请检查校准、湿度阈值、时间段及运行上限。").foregroundStyle(.secondary)
                }
                if versionChanged {
                    Text("配置已改变。关闭后重新打开编辑器。").foregroundStyle(.secondary)
                } else if let result {
                    Text(result == .conflict ? "配置已改变。关闭后重新打开编辑器。" : "未确认保存成功，请先查询设备状态。")
                        .foregroundStyle(.secondary)
                }

            }
            .disabled(saving)
            .navigationTitle(calibration ? "校准传感器" : "养护设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard canSave else { return }
                        let value = candidate
                        saving = true
                        Task {
                            let response = await model.saveConfig(deviceID: deviceID, draft: value)
                            saving = false; result = response
                            if response == .applied || response == .pending || response == .uncertain { dismiss() }
                        }
                    } label: { ToolbarSaveLabel(busy: saving) }
                    .buttonStyle(StableRequestButtonStyle(busy: saving))
                    .disabled(!canSave)
                    .accessibilityIdentifier("config.save")
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }
}
