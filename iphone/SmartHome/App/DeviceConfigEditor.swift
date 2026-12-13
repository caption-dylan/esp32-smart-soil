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
    @State private var idealMoisture: Double
    @State private var moistureTolerance: Double
    @State private var targetMoisture: Double
    @State private var useDefaultCalibration: Bool
    @State private var initializedReference = false
    @State private var capturedADC: Int?
    @State private var capturedBootID: String?
    @State private var samples: [Int] = []
    @State private var lastSample: DeviceReading?
    @Environment(\.scenePhase) private var scenePhase
    @State private var saving = false
    @State private var result: ConfigSaveResult?

    init(model: HomeStudioModel, deviceID: String, config: DeviceConfig, calibration: Bool,
         allowAuto: Bool, allowThreshold: Bool, allowDuration: Bool) {
        self.model = model; self.deviceID = deviceID; self.original = config; self.calibration = calibration
        self.allowAuto = allowAuto; self.allowThreshold = allowThreshold; self.allowDuration = allowDuration
        _draft = State(initialValue: DeviceConfigDraft(config: config))
        _useDefaultCalibration = State(initialValue: !config.calibrated)
        let current = model.card(deviceID)?.reading?.state.moisture
        _targetMoisture = State(initialValue: current.flatMap { $0.isFinite ? min(100, max(0, $0.rounded())) : nil } ?? 50)
        _initializedReference = State(initialValue: model.card(deviceID)?.reading?.isLive == true && current?.isFinite == true)
        _idealMoisture = State(initialValue: config.moistureThreshold + config.moistureHysteresis / 2)
        _moistureTolerance = State(initialValue: config.moistureHysteresis / 2)
    }
    private var calibratedCandidate: DeviceConfigDraft? {
        guard let capturedADC else { return nil }
        return draft.singlePointCalibrated(raw: capturedADC, moisture: Int(targetMoisture))
    }
    private var candidate: DeviceConfigDraft {
        if calibration {
            if useDefaultCalibration {
                var value = draft
                value.dryRaw = nil
                value.wetRaw = nil
                return value
            }
            return calibratedCandidate ?? draft
        }
        return draft
    }
    private var calibrationInputValid: Bool {
        !calibration || (useDefaultCalibration
            ? (reading?.isLive == true && reading?.state.pumpEnabled == false)
            : (calibratedCandidate != nil && samplingAvailable &&
               capturedBootID == reading?.state.bootId))
    }
    private var reading: DeviceReading? { model.card(deviceID)?.reading }
    private var rawADC: Int? {
        guard let raw = reading?.state.properties["soilRaw"]?.double,
              (0...1023).contains(raw), raw.isFinite else { return nil }
        return Int(raw.rounded())
    }
    private var samplingAvailable: Bool {
        guard scenePhase == .active, let reading, reading.isLive,
              reading.state.properties["sensorHealthy"]?.bool == true,
              reading.state.pumpEnabled == false, rawADC != nil else { return false }
        return true
    }
    private var stable: Bool {
        guard samples.count == 5, let low = samples.min(), let high = samples.max() else { return false }
        return high - low <= 10
    }
    private var captureValue: Int? {
        guard samplingAvailable, stable, let lastSample, let reading,
              lastSample.state.bootId == reading.state.bootId,
              lastSample.state.sequence == reading.state.sequence else { return nil }
        return Int((Double(samples.reduce(0, +)) / Double(samples.count)).rounded())
    }
    private var previewMoisture: Double? {
        let dry = candidate.dryRaw ?? 712
        let wet = candidate.wetRaw ?? 294
        guard dry > wet, let raw = rawADC, reading?.isLive == true else { return nil }
        return max(0, min(100, Double(dry - raw) / Double(dry - wet) * 100))
    }
    private func recordSample(_ next: DeviceReading?) {
        guard samplingAvailable, let next, let raw = rawADC else {
            samples.removeAll()
            return
        }
        if let last = lastSample {
            if last.state.bootId == next.state.bootId {
                guard next.state.sequence > last.state.sequence else { return }
                if next.observedAt.timeIntervalSince(last.observedAt) > 45 {
                    samples.removeAll()
                }
            } else {
                samples.removeAll()
            }
        }
        lastSample = next
        samples.append(raw)
        if samples.count > 5 { samples.removeFirst() }
    }
    private var liveCalibration: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("当前湿度").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text(reading?.state.moisture.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "—")
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit().foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("calibration.current")
                }
                if let moisture = reading?.state.moisture, moisture.isFinite {
                    ProgressView(value: min(100, max(0, moisture)), total: 100)
                }
                HStack {
                    Text("0%")
                    Spacer()
                    Text("100%")
                }.font(.caption).foregroundStyle(.secondary)
                LabeledContent("原始 ADC", value: rawADC.map(String.init) ?? "—")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("calibration.raw")
            }
            if !useDefaultCalibration {
            HStack {
                Label(samplingAvailable ? (stable ? "采样稳定" : "采样中 · \(samples.count)/5") : "暂停采集",
                      systemImage: samplingAvailable ? (stable ? "checkmark.circle.fill" : "waveform.path") : "pause.circle")
                    .foregroundStyle(samplingAvailable && stable ? Color.green : Color.secondary)
                Spacer()
                if let reading {
                    Text(reading.observedAt.formatted(.dateTime.hour().minute().second()))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }.font(.caption)
            if !samplingAvailable {
                Text("需设备在线、传感器正常且水泵停止。当前显示的可能是上次读数，不能用于采集。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if samples.count == 5 && !stable {
                Text("读数波动较大，请保持传感器位置不变。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            } else if reading?.isLive != true {
                Label("显示上次读数，设备状态未更新", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("实时监测") } footer: {
            Text(useDefaultCalibration ? "湿度为设备相对湿度读数，无需再次标定即可使用。" : "最近 5 次独立上报的 ADC 波动不超过 10 时可采集。")
        }
    }
    private var calibrationMode: some View {
        Section {
            Picker("标定方式", selection: $useDefaultCalibration) {
                Text("设备默认").tag(true)
                Text("手动校准").tag(false)
            }.pickerStyle(.segmented)
            .accessibilityIdentifier("calibration.mode")
            if useDefaultCalibration {
                Label("插入花盆即可使用", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.accentColor)
                if let moisture = previewMoisture {
                    LabeledContent("默认标定湿度", value: moisture.formatted(.number.precision(.fractionLength(0))) + "%")
                }
                if original.calibrated {
                    Text("保存后恢复设备默认标定，不修改理想湿度及允许波动范围。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: { Text("标定方式") } footer: {
            Text("只有已知参考湿度时才需要手动校准。理想湿度及允许波动请在养护设置中修改。")
        }
    }
    private var singlePointCalibration: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("参考湿度").font(.headline)
                    Spacer()
                    Text("\(Int(targetMoisture))%")
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .monospacedDigit().foregroundStyle(Color.accentColor)
                }
                Slider(value: $targetMoisture, in: 0...100, step: 1)
                    .accessibilityLabel("参考湿度")
                    .accessibilityValue("\(Int(targetMoisture))%")
                    .accessibilityIdentifier("calibration.target")
                HStack {
                    Text("0%")
                    Spacer()
                    Text("100%")
                }.font(.caption).foregroundStyle(.secondary)
                Stepper("微调参考湿度", value: $targetMoisture, in: 0...100, step: 1)
            }
            Button {
                guard let captureValue, let reading else { return }
                capturedADC = captureValue
                capturedBootID = reading.state.bootId
                samples.removeAll()
            } label: {
                Label(capturedADC == nil ? "采集当前值" : "重新采集", systemImage: "scope")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(captureValue == nil)
            .accessibilityIdentifier("calibration.capture")
            if capturedADC != nil {
                Label("已采集校准点", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.accentColor)
                if calibratedCandidate == nil {
                    Text("当前校准湿度超出传感器可用量程，请调整湿度或重新采集。")
                        .font(.caption).foregroundStyle(.orange)
                } else if let moisture = previewMoisture {
                    LabeledContent("校准后实时湿度",
                                   value: moisture.formatted(.number.precision(.fractionLength(0))) + "%")
                        .accessibilityIdentifier("calibration.preview")
                    ProgressView(value: moisture, total: 100)
                }
            }
        } header: { Text("湿度校准") } footer: {
            Text("将传感器保持在已知湿度的环境中，设置参考湿度并在采样稳定后采集。保存前仅预览，不会修改设备。请勿使用估计湿度。")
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
        let tolerance = max(1, min(50, moistureTolerance))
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
                    liveCalibration
                    calibrationMode
                    if !useDefaultCalibration { singlePointCalibration }
                } else {
                    if allowAuto {
                        Section("自动养护") {
                            Toggle("开启自动养护", isOn: $draft.autoMode).frame(minHeight: 44)
                                .disabled(!supportsLocalSchedule && !draft.autoMode)
                            if !draft.calibrated { Text("使用设备默认标定，可直接养护。").font(.caption).foregroundStyle(.secondary) }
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
                            LabeledContent("允许波动", value: "±" + moistureTolerance.formatted(.number.precision(.fractionLength(0...1))) + "%")
                            Slider(value: $moistureTolerance, in: 1...50, step: 0.5)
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
                }
                if !calibration && !candidate.valid {
                    Text("参数无效，请检查校准、湿度阈值、时间段及运行上限。").foregroundStyle(.secondary)
                }
                if versionChanged {
                    Text("配置已改变。关闭后重新打开编辑器。").foregroundStyle(.secondary)
                } else if let result {
                    Text(result == .conflict ? "配置已改变。关闭后重新打开编辑器。" : "未确认保存成功，请先查询设备状态。")
                        .foregroundStyle(.secondary)
                }

            }
            .onChange(of: reading, initial: true) { _, next in
                if calibration {
                    if !initializedReference, let next, next.isLive, let moisture = next.state.moisture, moisture.isFinite {
                        targetMoisture = min(100, max(0, moisture.rounded()))
                        initializedReference = true
                    }
                    if let capturedBootID, next?.state.bootId != capturedBootID {
                        capturedADC = nil
                        self.capturedBootID = nil
                    }
                    recordSample(next)
                }
            }
            .onChange(of: useDefaultCalibration) { _, _ in
                capturedADC = nil
                capturedBootID = nil
                samples.removeAll()
            }
            .onChange(of: scenePhase) { _, phase in
                if calibration && phase != .active { samples.removeAll() }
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
