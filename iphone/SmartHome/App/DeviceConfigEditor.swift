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
    private var versionChanged: Bool { model.card(deviceID)?.config?.version != draft.expectedVersion }
    private var canSave: Bool {
        calibrationInputValid && candidate.valid && candidate.changes(from: original)?.isEmpty == false &&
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
                                .disabled(!draft.calibrated && !draft.autoMode)
                            if !draft.calibrated { Text("启用前必须校准传感器。").font(.caption) }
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
                    Text("参数无效，请检查校准、湿度阈值及运行上限。").foregroundStyle(.secondary)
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
