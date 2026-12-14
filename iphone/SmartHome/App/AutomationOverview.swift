import SwiftUI
import SmartHomeCore

struct AutomationOverview: View {
    let model: HomeStudioModel
    let palette: HomePalette
    let onOpen: (String) -> Void

    private enum LogFilter: String, CaseIterable {
        case all, success, issues
    }
    private struct Editing: Identifiable {
        let id = UUID()
        let ruleID: String?
        let input: AutomationRuleInput
    }
    @State private var rules: [AutomationRule] = []
    @State private var logs: [AutomationExecutionLog] = []
    @State private var statistics: AutomationStatistics?
    @State private var logFilter: LogFilter = .all
    @State private var loading = false
    @State private var loadedHomeID: String?
    @State private var working = false
    @State private var error: String?
    @State private var message: String?
    @State private var editing: Editing?
    @State private var sceneToRun: AutomationRule?
    @State private var ruleToDelete: AutomationRule?
    @State private var showingLogs = false

    private var service: (any AutomationRepository)? { model.automationRepository }
    private var devices: [Device] { model.visibleCards.map(\.device) }

    private var careDevices: [HomeDeviceCard] {
        model.visibleCards.filter { $0.device.isSoil && $0.device.supports("autoMode") }
    }
    private var scenarios: [AutomationRule] {
        rules.filter { $0.trigger.type == "MANUAL" }.sorted { $0.name < $1.name }
    }
    private var automaticRules: [AutomationRule] {
        rules.filter { $0.trigger.type != "MANUAL" }.sorted { $0.name < $1.name }
    }
    private var executionsToday: Int {
        Set(logs.filter { Calendar.current.isDateInToday($0.createdAt) }.map(\.executionId)).count
    }

    var body: some View {
        List {
            if model.isDemo {
                Section {
                    Label("演示模式不会控制真实设备", systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(palette.secondary)
                        .modifier(StudioRowTheme())
                }
            }
            if service == nil {
                Section {
                    ContentUnavailableView("尚未连接自动化服务", systemImage: "bolt.slash",
                                           description: Text("请先配置服务地址并添加家庭。"))
                        .modifier(StudioRowTheme())
                }
                if !careDevices.isEmpty {
                    Section("设备本地自动养护") {
                        ForEach(careDevices) { card in
                            Button { onOpen(card.id) } label: {
                                Label(card.device.name, systemImage: "drop.circle")
                                    .frame(minHeight: 44)
                            }
                            .modifier(StudioRowTheme())
                        }
                    }
                }
            } else {
                Section {
                    AutomationStatsDashboard(rules: rules, statistics: statistics, palette: palette)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if let message {
                    Section {
                        Label(message, systemImage: "checkmark.circle")
                            .foregroundStyle(.green).font(.subheadline)
                    }
                }
                Section("快捷场景") {
                    if scenarios.isEmpty {
                        Text("添加手动场景，可一次控制多个设备。")
                            .font(.subheadline).foregroundStyle(palette.secondary)
                            .modifier(StudioRowTheme())
                    }
                    ForEach(scenarios) { rule in
                        HStack(spacing: 12) {
                            Image(systemName: "hand.tap")
                                .font(.title3).foregroundStyle(palette.accent)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.name).font(.headline)
                                Text("\(rule.actions.count) 个动作")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                sceneToRun = rule
                            } label: { Label("运行", systemImage: "play.fill") }
                                .buttonStyle(.bordered)
                                .disabled(working || !rule.enabled)
                        }
                        .padding(.vertical, 4)
                        .modifier(StudioRowTheme())
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { ruleToDelete = rule } label: { Image(systemName: "trash") }
                                .tint(.red).accessibilityLabel("删除 " + rule.name)
                            Button { edit(rule) } label: { Image(systemName: "pencil") }
                                .tint(palette.accent).accessibilityLabel("编辑 " + rule.name)
                        }
                    }
                }
                Section("自动化规则") {
                    if automaticRules.isEmpty {
                        ContentUnavailableView("暂无自动化规则", systemImage: "bolt.circle",
                                               description: Text("点击右上角 + 添加定时或条件触发规则。"))
                            .modifier(StudioRowTheme())
                    }
                    ForEach(automaticRules) { rule in
                        HStack(spacing: 12) {
                            Image(systemName: ruleSymbol(rule.trigger.type))
                                .font(.title3).foregroundStyle(palette.accent)
                                .frame(width: 34)
                            Button { edit(rule) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(rule.name).font(.headline).foregroundStyle(.primary)
                                    Text(summary(rule)).font(.subheadline)
                                        .foregroundStyle(.secondary).lineLimit(2)
                                    if let ran = rule.lastTriggeredAt {
                                        Text("上次触发 " + ran.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                            Toggle(rule.name, isOn: Binding(
                                get: { rules.first { $0.id == rule.id }?.enabled ?? rule.enabled },
                                set: { enabled in Task { await toggle(rule, enabled: enabled) } }
                            )).labelsHidden().disabled(working)
                        }
                        .padding(.vertical, 5)
                        .modifier(StudioRowTheme())
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { ruleToDelete = rule } label: { Image(systemName: "trash") }
                                .tint(.red).accessibilityLabel("删除 " + rule.name)
                            Button { edit(rule) } label: { Image(systemName: "pencil") }
                                .tint(palette.accent).accessibilityLabel("编辑 " + rule.name)
                        }
                    }
                }
                Section {
                    if logs.isEmpty {
                        Text("暂无执行记录")
                            .font(.subheadline).foregroundStyle(palette.secondary)
                            .modifier(StudioRowTheme())
                    } else {
                        ForEach(Array(logs.prefix(2))) { log in
                            Button { showingLogs = true } label: {
                                AutomationExecutionRow(log: log, deviceName: deviceName(log.deviceId),
                                                      palette: palette)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
                            .modifier(StudioRowTheme())
                        }
                    }
                } header: {
                    HStack {
                        Text("执行记录")
                        Spacer()
                        Button("查看全部") { showingLogs = true }
                            .font(.caption.weight(.medium))
                    }
                } footer: {
                    Text("自动化在 Go 服务端执行；设备离线或安全锁定时不会强制启动水泵。")
                }
                if !careDevices.isEmpty {
                    Section("设备本地自动养护") {
                        ForEach(careDevices) { card in
                            Button { onOpen(card.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "drop.circle").foregroundStyle(palette.accent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(card.device.name).foregroundStyle(.primary)
                                        Text(careStatus(card)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }.frame(minHeight: 44)
                            }
                            .modifier(StudioRowTheme())
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .modifier(StudioListTheme())
        .overlay {
            if loading && loadedHomeID != model.selectedHomeID && rules.isEmpty {
                ProgressView("正在载入规则").controlSize(.large)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { create() } label: { Image(systemName: "plus") }
                    .accessibilityLabel("新增自动化")
                    .disabled(service == nil || model.selectedHomeID == nil || working)
            }
        }
        .task(id: model.selectedHomeID) { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { item in
            NavigationStack {
                AutomationEditor(devices: devices, input: item.input, editing: item.ruleID != nil) { draft in
                    guard let service, let homeID = model.selectedHomeID else { throw SmartHomeError.unavailable }
                    if let id = item.ruleID {
                        _ = try await service.updateAutomation(id: id, input: draft)
                    } else {
                        _ = try await service.createAutomation(homeID: homeID, input: draft)
                    }
                    await load()
                }
            }
        }
        .sheet(isPresented: $showingLogs) {
            NavigationStack {
                VStack(spacing: 0) {
                    Picker("执行状态", selection: $logFilter) {
                        Text("全部").tag(LogFilter.all)
                        Text("成功").tag(LogFilter.success)
                        Text("异常 / 跳过").tag(LogFilter.issues)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.background)

                    List {
                        if filteredLogs.isEmpty {
                            Label("暂无对应记录", systemImage: "clock")
                                .font(.subheadline)
                                .foregroundStyle(palette.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 8)
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(logGroups, id: \.day) { group in
                                Section {
                                    ForEach(group.records) { log in
                                        AutomationExecutionRow(log: log, deviceName: deviceName(log.deviceId),
                                                              palette: palette)
                                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                            .modifier(StudioRowTheme())
                                    }
                                } header: {
                                    Text(group.day.formatted(.dateTime.year().month().day()))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.secondary)
                                        .textCase(nil)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 3)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .environment(\.defaultMinListRowHeight, 44)
                    .environment(\.defaultMinListHeaderHeight, 24)
                    .modifier(StudioListTheme())
                    .refreshable { await load() }
                }
                .background(palette.background)
                .tint(palette.accent)
                .navigationTitle("执行记录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    SheetToolbarItem(placement: .confirmationAction) {
                        Button { showingLogs = false } label: { SheetActionLabel(title: "关闭", symbol: "xmark") }
                            .accessibilityLabel("关闭")
                    }
                }
            }
        }
        .confirmationDialog("运行手动场景？", isPresented: Binding(
            get: { sceneToRun != nil }, set: { if !$0 { sceneToRun = nil } }
        ), titleVisibility: .visible) {
            if let sceneToRun {
                Button("执行 \(sceneToRun.name)") {
                    let id = sceneToRun.id; self.sceneToRun = nil
                    Task { await run(id) }
                }
            }
            Button("取消", role: .cancel) { sceneToRun = nil }
        } message: { Text("场景中的水泵动作仍受设备冷却和安全保护限制。") }
        .confirmationDialog("删除自动化规则？", isPresented: Binding(
            get: { ruleToDelete != nil }, set: { if !$0 { ruleToDelete = nil } }
        ), titleVisibility: .visible) {
            if let ruleToDelete {
                Button("删除 \(ruleToDelete.name)", role: .destructive) {
                    let id = ruleToDelete.id; self.ruleToDelete = nil
                    Task { await remove(id) }
                }
            }
            Button("取消", role: .cancel) { ruleToDelete = nil }
        }
        .alert("自动化操作失败", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("确定", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var filteredLogs: [AutomationExecutionLog] {
        switch logFilter {
        case .all: return logs
        case .success: return logs.filter { $0.status == "SUCCESS" }
        case .issues: return logs.filter { ["FAILED", "TIMEOUT", "SKIPPED"].contains($0.status) }
        }
    }
    private struct LogGroup {
        let day: Date
        let records: [AutomationExecutionLog]
    }
    private var logGroups: [LogGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredLogs) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { day in
            LogGroup(day: day, records: grouped[day] ?? [])
        }
    }
    private func deviceName(_ id: String?) -> String? {
        guard let id else { return nil }
        return devices.first(where: { $0.id == id })?.name
    }

    private func ruleSymbol(_ type: String) -> String {
        switch type {
        case "TIME": return "clock"
        case "INTERVAL": return "repeat"
        case "STATE": return "sensor.tag.radiowaves.forward"
        case "EVENT": return "cloud"
        default: return "hand.tap"
        }
    }
    private func summary(_ rule: AutomationRule) -> String {
        let tr = rule.trigger
        switch tr.type {
        case "TIME": return "每天 \(tr.at ?? "") · \(rule.actions.count) 个动作"
        case "INTERVAL": return "每隔 \((tr.intervalSeconds ?? 0) / 60) 分钟 · \(rule.actions.count) 个动作"
        case "STATE": return "\(tr.key ?? "状态") \(tr.op ?? "==") · \(rule.actions.count) 个动作"
        case "EVENT": return "外部事件 \(tr.event ?? "")"
        default: return "\(rule.actions.count) 个动作"
        }
    }
    private func careStatus(_ card: HomeDeviceCard) -> String {
        guard card.reading?.isLive == true, let config = card.appliedConfig else { return "状态未确认 · 查看设备" }
        return config.autoMode ? "设备本地自动养护已开启" : "设备本地自动养护已关闭"
    }
    private func logAction(_ log: AutomationExecutionLog) -> String {
        switch log.action {
        case "SET_PUMP": return "水泵控制"
        case "SET_PROPERTY": return "设置设备属性"
        case "REQUEST_STATE": return "读取设备状态"
        case "NOTIFY": return "应用内提醒"
        default: return "自动化条件"
        }
    }
    private func logStatus(_ status: String) -> String {
        switch status {
        case "SUCCESS": return "成功"
        case "FAILED": return "失败"
        case "SKIPPED": return "已跳过"
        case "TIMEOUT": return "超时"
        case "SENT": return "已下发"
        case "ACKNOWLEDGED", "EXECUTING": return "执行中"
        default: return status
        }
    }
    private func create() {
        var input = AutomationRuleInput(name: "新自动化")
        if let device = devices.first {
            input.trigger = AutomationTrigger(type: "STATE", deviceId: device.id,
                                               key: "online", op: "==", value: .bool(true))
            if let soil = devices.first(where: { $0.isSoil && $0.supports("pump", writable: true) }) {
                input.trigger = AutomationTrigger(type: "STATE", deviceId: soil.id,
                                                   key: "soilMoisture", op: "<=", value: .number(25))
                input.actions = [AutomationAction(type: "SET_PUMP", deviceId: soil.id,
                                                    params: ["enabled": .bool(true), "durationSeconds": .number(5)])]
            } else {
                input.actions = [AutomationAction(type: "REQUEST_STATE", deviceId: device.id, params: [:])]
            }
        } else {
            input.trigger = AutomationTrigger(type: "MANUAL")
            input.actions = [AutomationAction(type: "NOTIFY", message: "自动化已触发")]
        }
        editing = Editing(ruleID: nil, input: input)
    }
    private func edit(_ rule: AutomationRule) {
        editing = Editing(ruleID: rule.id, input: AutomationRuleInput(rule: rule))
    }
    private func load() async {
        guard let homeID = model.selectedHomeID, let service else {
            rules = []; logs = []; statistics = nil; loadedHomeID = nil; return
        }
        if loadedHomeID != homeID {
            rules = []; logs = []; statistics = nil; loadedHomeID = nil
        }
        loading = true; defer { loading = false }
        do {
            async let newStatistics = service.automationStatistics(homeID: homeID, timezone: TimeZone.current.identifier)
            async let newRules = service.automationRules(homeID: homeID)
            async let newLogs = service.automationLogs(homeID: homeID)
            let (r, l) = try await (newRules, newLogs)
            let summary = try? await newStatistics
            guard model.selectedHomeID == homeID else { return }
            rules = r; logs = l; statistics = summary; loadedHomeID = homeID
        } catch { self.error = error.localizedDescription }
    }
    private func toggle(_ rule: AutomationRule, enabled: Bool) async {
        guard let service else { return }
        working = true; defer { working = false }
        do {
            var input = AutomationRuleInput(rule: rule); input.enabled = enabled
            _ = try await service.updateAutomation(id: rule.id, input: input)
            await load()
        } catch { self.error = error.localizedDescription; await load() }
    }
    private func remove(_ id: String) async {
        guard let service else { return }
        working = true; defer { working = false }
        do { try await service.deleteAutomation(id: id); await load() }
        catch { self.error = error.localizedDescription }
    }
    private func run(_ id: String) async {
        guard let service else { return }
        working = true; defer { working = false }
        do {
            let results = try await service.executeAutomation(id: id)
            message = results.isEmpty ? "未执行（规则已停用）" : "场景已处理，请查看执行记录"
            await load()
        } catch { self.error = error.localizedDescription }
    }
}
