import SwiftUI
import SmartHomeCore
import Charts

struct DeviceStudioView: View {
    let model: HomeStudioModel
    let deviceID: String
    let palette: HomePalette
    var isFavorite = false
    var onFavorite: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .body) private var chartHeight = 175.0
    @State private var waterSeconds = 5
    @State private var savedWaterSeconds = 5
    @State private var durationSaved = false
    @State private var confirmingWater = false
    @State private var confirmedSeconds = 5
    @State private var editor: EditKind?
    @State private var showingLocationEditor = false
    @State private var historyHours = 24
    @State private var history: [HistoryPoint] = []
    @State private var displayedHistoryHours: Int?
    @State private var historyPhase: HistoryPhase = .loading
    @State private var historyRetry = 0
    @State private var statusRefreshResult: DeviceRefreshResult?
    @State private var statusRefreshAt: Date?
    @State private var requestingStatus = false

    private enum HistoryPhase { case loading, ready, failed }
    private enum EditKind: String, Identifiable {
        case automation
        var id: Self { self }
    }
    var body: some View {
        ScrollView {
            if let card = model.card(deviceID) {
                VStack(alignment: .leading, spacing: 16) {
                    header(card)
                    if !card.device.isSoil { accessoryProperties(card) }
                    if card.device.isSoil && card.device.supports("soilMoisture") { moisture(card) }
                    if card.device.isSoil {
                    if sizeClass == .regular && !dynamicType.isAccessibilitySize {
                        HStack(alignment: .top, spacing: 12) {
                            if card.device.supports("pump", writable: true) { watering(card).frame(maxWidth: .infinity) }
                            if card.device.supports("autoMode") || card.device.supports("moistureThreshold") { automation(card).frame(maxWidth: .infinity) }
                        }
                    } else { controlStack(card) }
                    if card.device.supports("soilMoisture") { historyPanel }
                    }
                    diagnostics(card)
                }
                .padding(16)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            } else {
                ContentUnavailableView("设备不可用", systemImage: "wifi.slash", description: Text("请返回家庭首页刷新设备列表。"))
            }
        }
        .background(palette.background)
        .transaction { $0.animation = nil }
        .navigationTitle("设备详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onFavorite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onFavorite) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel(isFavorite ? "取消常用设备" : "设为常用设备")
                        .accessibilityIdentifier("detail.favorite")
                }
            }
        }
        .refreshable {
            await refreshDeviceStatus()
            historyRetry += 1
        }
        .task(id: deviceID) {
            let saved = ManualWaterDuration.saved(for: deviceID)
            waterSeconds = saved
            savedWaterSeconds = saved
            durationSaved = false
        }
        .task(id: "\(deviceID)-\(historyHours)-\(historyRetry)") { await loadHistory() }
        .sheet(isPresented: $showingLocationEditor) {
            if let device = model.card(deviceID)?.device {
                DeviceLocationEditor(model: model, device: device)
            }
        }
        .sheet(item: $editor) { _ in
            if let card = model.card(deviceID), let config = card.config {
                DeviceConfigEditor(model: model, deviceID: deviceID, config: config,
                                   allowAuto: card.device.supports("autoMode", writable: true),
                                   allowThreshold: card.device.supports("moistureThreshold", writable: true),
                                   allowDuration: card.device.supports("pump", writable: true))
                    .presentationDetents([.large])
            }
        }
    }

    private func accessoryProperties(_ card: HomeDeviceCard) -> some View {
        panel(card.device.category.title) {
            if card.device.readableProperties.isEmpty {
                Text("设备尚未提供可读取的属性").foregroundStyle(palette.secondary)
            }
            ForEach(card.device.readableProperties, id: \.key) { capability in
                let value = card.reading?.state.properties[capability.key]
                HStack {
                    Text(capability.title).foregroundStyle(palette.secondary)
                    Spacer()
                    Text(capability.display(value)).monospacedDigit().foregroundStyle(palette.primary)
                    if let enabled = value?.bool, card.device.canSet(capability, value: .bool(!enabled)) {
                        Button { Task { await model.setProperty(deviceID: deviceID, capability: capability, value: .bool(!enabled)) } } label: {
                            Image(systemName: "power").frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.canSetProperty(deviceID: deviceID, capability: capability, value: .bool(!enabled)))
                        .accessibilityLabel(capability.title + (enabled ? "关闭" : "开启"))
                    } else if let n = value?.double, let step = capability.step, step > 0,
                              card.device.canSet(capability, value: .number(n)) {
                        ForEach([-1.0, 1.0], id: \.self) { direction in
                            let target = JSONValue.number(n + direction * step)
                            Button { Task { await model.setProperty(deviceID: deviceID, capability: capability, value: target) } } label: {
                                Image(systemName: direction < 0 ? "minus" : "plus").frame(minWidth: 44, minHeight: 44)
                            }.buttonStyle(.bordered)
                                .disabled(!model.canSetProperty(deviceID: deviceID, capability: capability, value: target))
                                .accessibilityLabel((direction < 0 ? "降低" : "提高") + capability.title)
                        }
                    }
                }.font(.subheadline)
            }
            if let feedback = model.feedback[deviceID] {
                Text(propertyFeedback(feedback)).font(.caption).foregroundStyle(palette.secondary)
            }
            if card.reading?.isLive != true { Text("显示上次记录，设备离线或状态未更新时不可控制。").font(.caption).foregroundStyle(palette.secondary) }
        }
    }
    private func propertyFeedback(_ feedback: HomeActionFeedback) -> String {
        switch feedback {
        case .sending: return "正在发送"
        case .accepted: return "等待设备上报确认"
        case .confirmed: return "设备状态已确认"
        case .rejected: return "设备操作失败"
        case .uncertain: return "结果未确认，请刷新设备状态"
        }
    }

    private func controlStack(_ card: HomeDeviceCard) -> some View {
        VStack(spacing: 12) {
            if card.device.supports("pump", writable: true) { watering(card) }
            if card.device.supports("autoMode") || card.device.supports("moistureThreshold") { automation(card) }
        }
    }
    private func header(_ card: HomeDeviceCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.isDemo {
                Label("演示模式 · 不控制真实设备", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
            Text(card.device.name).font(.largeTitle.bold()).foregroundStyle(palette.primary)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Label((model.homes.first { $0.id == card.device.homeId }?.name ?? "未知家庭") + " / " +
                      (model.rooms.first { $0.id == card.device.roomId }?.name ?? "未分配房间"), systemImage: "house")
                    .font(.subheadline).foregroundStyle(palette.secondary)
                Spacer()
                Button { showingLocationEditor = true } label: {
                    Label("编辑设备", systemImage: "pencil").font(.subheadline)
                }.disabled(!model.canManageResources)
                    .accessibilityIdentifier("detail.editDevice." + deviceID)
            }
            Label(statusText(card.status), systemImage: statusIcon(card.status))
                .font(.subheadline.weight(.medium)).foregroundStyle(statusColor(card.status))
            if let reading = card.reading {
                Text("数据来源：\(routeText(reading.route)) · \(reading.observedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
        }
    }
    private func moisture(_ card: HomeDeviceCard) -> some View {
        panel("土壤湿度") {
            Text(card.reading?.state.moisture.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0...1))) } ?? "—")
                .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                .monospacedDigit().foregroundStyle(palette.primary)
                .accessibilityLabel("土壤湿度")
                .accessibilityValue(card.reading?.state.moisture.map { "\($0.formatted())%" } ?? "未知")
            Text(card.reading?.isLive == true ? "当前读数" : "非实时数据，请刷新确认")
                .font(.subheadline).foregroundStyle(palette.secondary)
            CareRangeView(moisture: card.reading?.state.moisture,
                          threshold: card.appliedConfig?.moistureThreshold,
                          stopThreshold: card.appliedConfig?.stopThreshold, palette: palette)
        }
    }
    private func watering(_ card: HomeDeviceCard) -> some View {
        let maximum = max(1, min(30, card.appliedConfig?.maxPumpDurationSeconds ?? 1))
        let seconds = min(maximum, max(1, waterSeconds))
        return panel("手动浇水") {
            HStack(spacing: 6) {
                WateringStatusIcon(running: card.canStop)
                Text(card.pumpStatusText)
            }
            .font(.headline).foregroundStyle(card.canStop ? palette.accent : palette.primary)
            let canEditDuration = card.appliedConfig != nil && !model.isBusy(deviceID) && !model.refreshing && card.reading?.state.pumpEnabled != true
            HStack(spacing: 12) {
                Stepper("浇水时长：\(seconds) 秒", value: Binding(get: { seconds }, set: {
                    waterSeconds = $0
                    durationSaved = false
                }), in: 1...maximum)
                .frame(minHeight: 44)
                .disabled(!canEditDuration)
                Button {
                    ManualWaterDuration.save(seconds, for: deviceID)
                    savedWaterSeconds = seconds
                    waterSeconds = seconds
                    durationSaved = true
                } label: {
                    Text(durationSaved ? "已保存" : "保存")
                        .font(.subheadline.weight(.medium))
                        .frame(minWidth: 54, minHeight: 30)
                        .background(palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(canEditDuration && seconds != savedWaterSeconds ? palette.accent : palette.secondary)
                .disabled(!canEditDuration || seconds == savedWaterSeconds)
                .accessibilityIdentifier("detail.saveWaterDuration." + deviceID)
            }
            let stopping = card.canStop
            let reason = stopping ? nil : model.wateringStartBlockedReason(deviceID)
            Button {
                confirmedSeconds = ManualWaterDuration.resolved(for: deviceID, maximum: maximum)
                confirmingWater = true
            } label: {
                WateringActionLabel(title: "开启浇水", running: stopping, busy: model.isBusy(deviceID),
                                    reason: reason, cooldownDeadline: nil,
                                    feedback: model.feedback[deviceID], reading: card.reading,
                                    stopFeedback: model.stopFeedback[deviceID])
            }
            .buttonStyle(StableWaterButtonStyle(tint: palette.accent, filled: true,
                                                waiting: model.isBusy(deviceID), running: stopping,
                                                stopFeedback: model.stopFeedback[deviceID]))
            .disabled(stopping || model.isBusy(deviceID) || model.refreshing || !model.startAllowed(deviceID))
            .accessibilityLabel("开启浇水")
            .accessibilityIdentifier("detailWater." + deviceID)
            .modifier(WateringConfirmation(isPresented: $confirmingWater, seconds: confirmedSeconds) { seconds in
                Task { await model.water(deviceID: deviceID, enabled: true, duration: seconds) }
            })
            StopWateringButton(palette: palette, feedback: model.stopFeedback[deviceID],
                               allowed: model.stopAllowed(deviceID)) {
                Task { await model.water(deviceID: deviceID, enabled: false) }
            }
            .accessibilityIdentifier("detailStopWater." + deviceID)
            Text("手动浇水不受湿度阈值限制；支持连续手动启动的固件无需等待冷却，仍保留限时停止与异常保护。").font(.caption).foregroundStyle(palette.secondary)
        }
    }
    private func automation(_ card: HomeDeviceCard) -> some View {
        panel("自动养护") {
            if let config = card.appliedConfig {
                Label((card.reading?.isLive == true ? "" : "上次记录：") + (config.autoMode ? "自动养护已开启" : "自动养护已关闭"), systemImage: config.autoMode ? "checkmark.circle" : "hand.raised")
                    .font(.headline).foregroundStyle(palette.primary)
                if card.device.supports("moistureThreshold") {
                    Text("理想湿度 \(config.idealMoisture.formatted())% · 允许波动 ±\(config.moistureTolerance.formatted())%")
                        .font(.subheadline).foregroundStyle(palette.secondary)
                }
                let schedule = config.resolvedSchedule
                if schedule.enabled {
                    Text("自动时间：\(WateringSchedule.clockLabel(schedule.morningStartMinute))–\(WateringSchedule.clockLabel(schedule.morningEndMinute))、\(WateringSchedule.clockLabel(schedule.eveningStartMinute))–\(WateringSchedule.clockLabel(schedule.eveningEndMinute))（\(schedule.offsetDescription)）")
                        .font(.caption).foregroundStyle(palette.secondary)
                } else {
                    Text("自动浇水时间限制已关闭").font(.caption).foregroundStyle(palette.warning)
                }
            } else {
                Label("设备应用配置尚未确认", systemImage: "clock").foregroundStyle(palette.warning)
                if let config = card.config {
                    Text("目标配置 v\(config.version)，设备 v\(card.reading?.state.configVersion ?? 0)")
                        .font(.caption).foregroundStyle(palette.secondary)
                }
            }
            if card.device.supports("autoMode", writable: true) || card.device.supports("moistureThreshold", writable: true) {
                Button("编辑养护设置") { editor = .automation }
                    .buttonStyle(.bordered).frame(minHeight: 44)
                    .disabled(!model.canEditConfig(deviceID) || model.refreshing)
            }
            if let feedback = model.configFeedback[deviceID] {
                Text(configText(feedback)).font(.caption).foregroundStyle(feedback == .applied ? palette.accent : palette.warning)
                if feedback == .pending || feedback == .uncertain {
                    Button { Task { await refreshDeviceStatus() } } label: {
                        RequestActionLabel(title: "重新查询应用状态", busy: model.isRefreshingDevice(deviceID))
                    }.buttonStyle(StableRequestButtonStyle(busy: model.isRefreshingDevice(deviceID)))
                        .disabled(model.isRefreshingDevice(deviceID) || model.refreshing || model.isBusy(deviceID))
                }
            }
            if !model.isDemo { Text("配置修改需要远端服务，离线局域网暂不支持。").font(.caption).foregroundStyle(palette.secondary) }
        }
    }
    private var historyPanel: some View {
        panel("湿度历史") {
            if dynamicType.isAccessibilitySize {
                Picker("历史范围", selection: $historyHours) {
                    Text("24 小时").tag(24)
                    Text("7 天").tag(168)
                }.pickerStyle(.inline)
            } else {
                Picker("历史范围", selection: $historyHours) {
                    Text("24 小时").tag(24)
                    Text("7 天").tag(168)
                }.pickerStyle(.segmented).frame(minHeight: 44)
            }
            if model.isDemo { Text("演示样本 · 非真实测量").font(.caption).foregroundStyle(palette.secondary) }
            Button { historyRetry += 1 } label: {
                RequestActionLabel(title: "刷新历史", busy: historyPhase == .loading)
            }.buttonStyle(StableRequestButtonStyle(busy: historyPhase == .loading)).disabled(historyPhase == .loading)
            if let displayedHistoryHours {
                Text("图表范围：\(displayedHistoryHours == 24 ? "24 小时" : "7 天")" +
                     (historyPhase == .failed ? " · 刷新失败，保留上次数据" : historyPhase == .loading ? " · 正在刷新" : ""))
                    .font(.caption).foregroundStyle(historyPhase == .failed ? palette.warning : palette.secondary)
            } else {
                Text(historyPhase == .failed ? "历史加载失败，请重试" : "等待历史数据")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
            if history.isEmpty {
                Text(displayedHistoryHours == nil ? "—" : "暂无湿度记录")
                    .foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, minHeight: min(chartHeight, 360))
            } else {
                    Chart(history) { point in
                        LineMark(x: .value("时间", point.recordedAt), y: .value("湿度", point.value))
                            .foregroundStyle(palette.accent)
                        PointMark(x: .value("时间", point.recordedAt), y: .value("湿度", point.value))
                            .foregroundStyle(palette.accent).symbolSize(10)
                    }
                    .chartYScale(domain: 0.0...100.0)
                    .chartYAxis { AxisMarks(values: [0.0, 25.0, 50.0, 75.0, 100.0]) { AxisGridLine(); AxisValueLabel() } }
                    .frame(height: min(chartHeight, 360))
                    .accessibilityLabel("湿度百分比历史")
                    .accessibilityHint("下方可展开最近数值记录")
                    if let latest = history.last {
                        Text("最新 \(latest.value.formatted(.number.precision(.fractionLength(0...1))))% · \(history.count) 条记录")
                            .font(.caption).foregroundStyle(palette.secondary)
                    }
                    DisclosureGroup("查看数值记录") {
                        ForEach(history.suffix(12).reversed()) { point in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(point.value.formatted(.number.precision(.fractionLength(0...1))))%").font(.body.monospacedDigit())
                                Text(point.recordedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(palette.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                                .accessibilityElement(children: .combine)
                        }
                        Text("最近最多 12 条；图表显示上方标注范围的记录。").font(.caption).foregroundStyle(palette.secondary)
                    }
            }
        }
        .transaction { $0.animation = nil }
    }
    private func diagnostics(_ card: HomeDeviceCard) -> some View {
        panel("设备信息") {
            row("型号", card.device.model)
            row("固件版本", card.device.firmwareVersion)
            if card.device.isSoil, card.reading?.state.properties["otaAvailable"]?.bool == true {
                let version = card.reading?.state.properties["otaVersion"]?.string ?? "新版本"
                VStack(alignment: .leading, spacing: 8) {
                    Label("发现固件更新", systemImage: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("可升级至 \(version)。确认后设备会停止水泵、下载固件并自动重启。")
                        .font(.caption).foregroundStyle(palette.secondary)
                    Button {
                        Task { await model.requestFirmwareUpdate(deviceID: deviceID) }
                    } label: {
                        RequestActionLabel(title: "确认升级", busy: model.isBusy(deviceID))
                    }
                    .buttonStyle(StableRequestButtonStyle(busy: model.isBusy(deviceID)))
                    .disabled(model.isBusy(deviceID) || model.refreshing || card.reading?.isLive != true)
                    .accessibilityIdentifier("detail.firmwareUpdate")
                }
                .padding(12)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            row("协议版本", String(card.device.protocolVersion))
            row("Wi-Fi 信号", card.reading?.state.wifiRssi.map { "\($0) dBm" } ?? "未知")
            if card.device.isSoil, let raw = card.reading?.state.properties["soilRaw"]?.double {
                row("原始 ADC", raw.formatted(.number.precision(.fractionLength(0))))
            }
            if card.device.isSoil { row("设备配置版本", card.reading.map { String($0.state.configVersion) } ?? "未知") }
            row("运行时间", card.reading.map { "\($0.state.uptimeSeconds) 秒" } ?? "未知")
            if let error = card.reading?.state.errorCode { row("异常代码", error) }
            Button { Task { await refreshDeviceStatus() } } label: {
                RequestActionLabel(title: "刷新设备状态", busy: requestingStatus || model.isRefreshingDevice(deviceID))
            }.buttonStyle(StableRequestButtonStyle(busy: requestingStatus || model.isRefreshingDevice(deviceID)))
                .disabled(requestingStatus || model.refreshing || model.isRefreshingDevice(deviceID) || model.isBusy(deviceID))
                .accessibilityIdentifier("detail.refreshStatus")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(statusRefreshMessage)
                    .foregroundStyle(statusRefreshResult == .updated && !requestingStatus ? palette.accent : palette.secondary)
                    .accessibilityIdentifier("detail.refreshResult")
                Spacer(minLength: 4)
                if let statusRefreshAt {
                    Text(statusRefreshAt.formatted(.dateTime.hour().minute().second()))
                        .monospacedDigit().foregroundStyle(palette.secondary)
                }
            }.font(.caption)
        }
    }
    private var statusRefreshMessage: String {
        if requestingStatus { return "正在刷新设备状态" }
        switch statusRefreshResult {
        case .updated: return "刷新成功"
        case .offline: return "已刷新，设备离线"
        case .stale: return "未取得实时状态，显示已有数据"
        case .partial: return "状态已刷新，配置读取失败"
        case .failed: return "刷新失败，请重试"
        case .unavailable: return "本次刷新未完成，请重试"
        case nil: return "尚未手动刷新"
        }
    }
    @MainActor
    private func refreshDeviceStatus() async {
        guard !requestingStatus else { return }
        requestingStatus = true
        defer { requestingStatus = false }
        let result = await model.reconcileConfig(deviceID: deviceID)
        guard !Task.isCancelled else { return }
        statusRefreshResult = result
        statusRefreshAt = Date()
    }
    private func row(_ name: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(name).foregroundStyle(palette.secondary); Spacer(minLength: 8); Text(value).foregroundStyle(palette.primary) }
            VStack(alignment: .leading, spacing: 3) { Text(name).foregroundStyle(palette.secondary); Text(value).foregroundStyle(palette.primary) }
        }.font(.subheadline).accessibilityElement(children: .combine)
    }
    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(palette.primary).accessibilityAddTraits(.isHeader)
            content()
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(HomeCardSurface(palette: palette))
    }
    private func loadHistory() async {
        let requestedHours = historyHours
        historyPhase = .loading
        guard let device = model.card(deviceID)?.device, device.isSoil, device.supports("soilMoisture") else { historyPhase = .ready; return }
        do {
            let result = try await model.moistureHistory(deviceID: deviceID, hours: requestedHours)
            try Task.checkCancellation()
            guard requestedHours == historyHours else { return }
            history = result; displayedHistoryHours = requestedHours; historyPhase = .ready
        } catch {
            if !Task.isCancelled { historyPhase = .failed }
        }
    }
    private func statusText(_ status: HomeDeviceStatus) -> String {
        switch status {
        case .unknown: return "状态未知"
        case .stale: return "数据未更新"
        case .offline: return "离线"
        case .error: return "设备或传感器异常"
        case .watering: return "水泵运行中"
        case .locked: return "安全保护中"
        case .dry: return "湿度偏低"
        case .online: return "在线"
        }
    }
    private func statusIcon(_ status: HomeDeviceStatus) -> String {
        switch status {
        case .unknown: return "questionmark.circle"
        case .stale: return "clock"
        case .offline: return "wifi.slash"
        case .error: return "exclamationmark.triangle"
        case .watering: return "drop.fill"
        case .locked: return "lock.shield"
        case .dry: return "exclamationmark.circle"
        case .online: return "checkmark.circle"
        }
    }
    private func statusColor(_ status: HomeDeviceStatus) -> Color {
        switch status {
        case .error: return palette.danger
        case .dry, .stale, .locked: return palette.warning
        case .watering, .online: return palette.accent
        case .offline, .unknown: return palette.secondary
        }
    }
    private func routeText(_ route: DeviceRoute) -> String {
        switch route { case .local: return "局域网"; case .remote: return "远端"; case .cached: return "缓存"; case .mock: return "演示" }
    }
    private func configText(_ value: ConfigSaveResult) -> String {
        switch value { case .applied: return "设备已应用配置"; case .pending: return "等待设备应用配置"; case .conflict: return "配置版本已变化，请重新编辑"; case .rejected: return "配置未确认成功"; case .uncertain: return "保存结果未知，请查询状态"; case .unavailable: return "当前无法保存" }
    }
}
