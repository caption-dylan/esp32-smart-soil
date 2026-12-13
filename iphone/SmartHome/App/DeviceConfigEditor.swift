import SwiftUI
import Charts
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
        _dryText = State(initialValue: config.dryRaw.map(String.init) ?? "")
        _wetText = State(initialValue: config.wetRaw.map(String.init) ?? "")
    }
    private var candidate: DeviceConfigDraft {
        var value = draft
        if calibration { value.dryRaw = Int(dryText); value.wetRaw = Int(wetText) }
        return value
    }
    private var calibrationInputValid: Bool {
        !calibration || candidate.calibrated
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
        guard candidate.calibrated, let dry = candidate.dryRaw, let wet = candidate.wetRaw,
              let raw = rawADC else { return nil }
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
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("原始 ADC").font(.caption).foregroundStyle(.secondary)
                    Text(rawADC.map(String.init) ?? "—")
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("calibration.raw")
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    Text("校准后湿度").font(.caption).foregroundStyle(.secondary)
                    Text(previewMoisture.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "—")
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit().foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("calibration.preview")
                }
            }
            if let moisture = previewMoisture {
                ProgressView(value: moisture, total: 100)
                HStack {
                    Text("干燥 0%")
                    Spacer()
                    Text("湿润 100%")
                }.font(.caption).foregroundStyle(.secondary)
            }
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
        } header: { Text("实时监测") } footer: {
            Text("使用设备状态上报，更新速度取决于设备实际采样与连接。预览不会修改设备配置。")
        }
    }
    private func calibrationField(_ title: String, hint: String, symbol: String,
                                  value: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack {
                    calibrationInput(title, value: value, identifier: identifier)
                    captureButton(value)
                }
                VStack(alignment: .leading) {
                    calibrationInput(title, value: value, identifier: identifier)
                    captureButton(value)
                }
            }
        }.padding(.vertical, 4)
    }
    private func calibrationInput(_ title: String, value: Binding<String>, identifier: String) -> some View {
        TextField("0–1023", text: value).keyboardType(.numberPad)
            .monospacedDigit().frame(minHeight: 44)
            .accessibilityLabel(title + " ADC").accessibilityIdentifier(identifier)
    }
    private func captureButton(_ value: Binding<String>) -> some View {
        Button {
            guard let captureValue else { return }
            value.wrappedValue = String(captureValue)
            samples.removeAll()
        } label: {
            Label("采集当前值", systemImage: "scope").font(.subheadline)
        }.buttonStyle(.bordered).disabled(captureValue == nil)
        .frame(minHeight: 44)
    }
    @ViewBuilder private var calibrationChart: some View {
        if candidate.calibrated, let wet = candidate.wetRaw, let dry = candidate.dryRaw {
            Section("校准效果") {
                Chart {
                    ForEach(Array(Set([0, wet, dry, 1023])).sorted(), id: \.self) { adc in
                        LineMark(x: .value("ADC", adc),
                                 y: .value("湿度", adc <= wet ? 100.0 : 0.0))
                            .foregroundStyle(Color.accentColor)
                    }
                    if let raw = rawADC, let moisture = previewMoisture {
                        PointMark(x: .value("ADC", raw), y: .value("湿度", moisture))
                            .foregroundStyle(Color.accentColor).symbolSize(65)
                    }
                }
                .chartXScale(domain: 0...1023)
                .chartYScale(domain: 0.0...100.0)
                .chartYAxisLabel("湿度 %")
                .chartXAxisLabel("ADC")
                .frame(height: 130)
                LabeledContent("校准区间", value: "\(wet) – \(dry)")
            }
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
                    Section {
                        calibrationField("干燥", hint: "将传感器置于空气中，待读数稳定后采集。",
                                         symbol: "sun.max", value: $dryText, identifier: "calibration.dry")
                        calibrationField("湿润", hint: "将传感器置于充分湿润的土壤中，待读数稳定后采集。",
                                         symbol: "drop", value: $wetText, identifier: "calibration.wet")
                    } header: { Text("校准参数") } footer: {
                        Text("请先停泵。干燥值须比湿润值至少大 20；采集取最近 5 次不同上报的平均值，波动不超过 10。也可手动输入实测值。")
                    }
                    calibrationChart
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
            .onChange(of: reading, initial: true) { _, next in
                if calibration { recordSample(next) }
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
