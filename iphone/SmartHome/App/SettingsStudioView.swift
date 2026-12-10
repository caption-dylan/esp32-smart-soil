import SwiftUI
import SmartHomeCore

enum SettingsCategory: String, CaseIterable, Identifiable {
    case homes, rooms, devices, connection, identity, permissions, appearance, about
    var id: Self { self }
    var title: String {
        switch self {
        case .homes: return "家庭管理"
        case .rooms: return "房间管理"
        case .devices: return "设备管理"
        case .connection: return "连接与诊断"
        case .identity: return "身份管理"
        case .permissions: return "权限与隐私"
        case .appearance: return "外观"
        case .about: return "关于"
        }
    }
    var symbol: String {
        switch self {
        case .homes: return "house"
        case .rooms: return "square.grid.2x2"
        case .devices: return "sensor"
        case .connection: return "wifi"
        case .identity: return "person.crop.circle.badge.checkmark"
        case .permissions: return "hand.raised"
        case .appearance: return "circle.lefthalf.filled"
        case .about: return "info.circle"
        }
    }
}

struct SettingsMenu: View {
    let selected: SettingsCategory?
    let onSelect: (SettingsCategory) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    var body: some View {
        List {
            Section("家庭") { rows([.homes, .rooms, .devices]) }
            Section("连接与安全") { rows([.connection, .identity, .permissions]) }
            Section("应用") { rows([.appearance, .about]) }
        }
        .listStyle(.insetGrouped)
        .modifier(StudioListTheme())
        .navigationTitle("设置")
    }
    private func rows(_ categories: [SettingsCategory]) -> some View {
        ForEach(categories) { category in
            Button { onSelect(category) } label: {
                HStack(spacing: 10) {
                    Image(systemName: category.symbol)
                        .font(.body)
                        .foregroundStyle(palette.accent)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text(category.title).foregroundStyle(palette.primary)
                    Spacer(minLength: 8)
                    Image(systemName: selected == category ? "checkmark" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
                .alignmentGuide(.listRowSeparatorLeading) { _ in 34 }
            }.buttonStyle(.plain)
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("settings.category." + category.rawValue).accessibilityAddTraits(selected == category ? .isSelected : [])
        }
    }
}

@MainActor
struct SettingsDetail: View {
    let category: SettingsCategory
    let model: HomeStudioModel
    let diagnostics: (any SettingsDiagnostics)?
    let activeOrigin: String?
    let started: Bool
    let onHelp: () -> Void
    let onAdd: () -> Void
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage("serverOrigin.v1") private var savedOrigin = ""
    @AppStorage("serverOriginConfigured.v1") private var configured = false
    @State private var server = ServerSettingsModel()
    @State private var editor: ResourceEditor?
    @State private var pendingDelete: DeleteTarget?
    @State private var confirmServer = false
    @State private var scanningServer = false
    @State private var confirmDisconnect = false
    @State private var status: String?
    @State private var identity: IdentitySummary?
    private enum DiagnosticAction { case remote, localIdentity, verifyIdentity, lan }
    @State private var diagnosticAction: DiagnosticAction?
    private var diagnosticBusy: Bool { diagnosticAction != nil }
    @State private var lanDevice: String?
    @State private var lanHost = ""
    @State private var pendingSetups = PendingSetupListState()
    private var isManagement: Bool { [.homes, .rooms, .devices].contains(category) }

    private enum ResourceEditor: Identifiable {
        case home(Home?), room(String, Room?), device(Device)
        var id: String {
            switch self {
            case .home(let value): return "home." + (value?.id ?? "new")
            case .room(let home, let value): return "room." + home + "." + (value?.id ?? "new")
            case .device(let value): return "device." + value.id
            }
        }
    }
    private struct DeleteTarget: Identifiable {
        let id: String
        let name: String
        let kind: Int
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    // Do not dim/recolor all list rows when a pull-to-refresh starts and ends.
    // The action itself still requires the stricter writable check.
    private var rowsAvailable: Bool { started && model.phase == .ready && !model.refreshFailed }
    private var writable: Bool { started && model.canManageResources }
    var body: some View {
        content
        .refreshable {
            guard started, isManagement else { return }
            await model.load()
            if category == .devices { await pendingSetups.reload(using: diagnostics) }
        }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                managementAddButton
            }
        }
        .onAppear {
            if category == .connection && server.draft.isEmpty { server.draft = configured ? savedOrigin : activeOrigin ?? "" }
        }
        .sheet(isPresented: $scanningServer) {
            ServerQRScanView { value in
                guard server.applyScannedAddress(value) else { return false }
                status = "已识别服务地址，请测试连接后保存。"
                return true
            }
        }
        .sheet(item: $editor) { item in
            switch item {
            case .home(let value):
                SettingsNameEditor(title: value == nil ? "新增家庭" : "重命名家庭", name: value?.name ?? "", rooms: [], roomID: nil, showsRoom: false) { name, _ in
                    await model.manage(value.map { .renameHome($0.id, name) } ?? .createHome(name))
                }
                .modifier(StudioCompactSheet(height: 250))
            case .room(let home, let value):
                SettingsNameEditor(title: value == nil ? "新增房间" : "重命名房间", name: value?.name ?? "", rooms: [], roomID: nil, showsRoom: false) { name, _ in
                    await model.manage(value.map { .renameRoom($0.id, name) } ?? .createRoom(home, name))
                }
                .modifier(StudioCompactSheet(height: 250))
            case .device(let value):
                DeviceLocationEditor(model: model, device: value)
            }
        }
        .sheet(item: $pendingDelete) { target in
            SettingsDeleteView(name: target.name, device: target.kind == 2) {
                let result: SettingsResult
                switch target.kind {
                case 0: result = await model.manage(.deleteHome(target.id))
                case 1: result = await model.manage(.deleteRoom(target.id))
                default: result = await model.manage(.unbind(target.id, disconnected: true))
                }
                return result
            }
            .modifier(StudioCompactSheet(height: target.kind == 2 ? nil : 280))
        }
        .confirmationDialog("保存服务地址？", isPresented: $confirmServer, titleVisibility: .visible) {
            Button("保存，下次启动生效") {
                guard server.canSave, let url = server.verified else { return }
                savedOrigin = url.absoluteString; configured = true
                status = "已保存。重新打开 App 后自动连接新服务，无需手动连接。旧服务身份和设备不会被删除。"
            }
            Button("取消", role: .cancel) {}
        } message: { Text("不同服务使用独立身份。不会把现有 Token、设备或家庭迁移至新服务。") }
        .confirmationDialog("清除服务地址？", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("保存，下次启动生效") {
                savedOrigin = ""; configured = true; status = "已清除服务地址，下次启动生效。真实服务身份仍保留。"
            }
            Button("取消", role: .cancel) {}
        } message: { Text("不会删除远端家庭、设备或身份。") }
    }
    @ViewBuilder private var content: some View {
        if isManagement {
            // Native List provides trailing swipe actions and accessibility support.
            List {
                switch category {
                case .homes: homes
                case .rooms: rooms
                case .devices: devices
                default: EmptyView()
                }
            }
            .listStyle(.insetGrouped)
            .modifier(StudioListTheme())
        } else {
            Form {
                // Keep feedback in a permanent row; request progress belongs to its button.
                if category == .identity || category == .connection {
                    Section {
                        Label(status ?? "操作结果将在此显示", systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settingsFeedback")
                        .modifier(StudioRowTheme())
                    }
                }
                switch category {
                case .connection: connection
                case .identity: identitySection
                case .permissions: permissions
                case .appearance: AppearanceOptionsView(selection: $appearance)
                case .about: about
                default: EmptyView()
                }
            }
            .modifier(StudioListTheme())
            .transaction { $0.animation = nil }
        }
    }

    @ViewBuilder private var managementAddButton: some View {
        switch category {
        case .homes:
            Button { editor = .home(nil) } label: {
                Label("新增家庭", systemImage: "plus").labelStyle(.iconOnly)
            }
            .accessibilityLabel("新增家庭").accessibilityIdentifier("settings.addHome")
            .disabled(!writable)
        case .rooms:
            if model.homes.count > 1 {
                Menu {
                    ForEach(model.homes) { home in
                        Button(home.name) { editor = .room(home.id, nil) }
                    }
                } label: {
                    Label("新增房间", systemImage: "plus").labelStyle(.iconOnly)
                }
                .accessibilityLabel("新增房间").accessibilityIdentifier("settings.addRoom")
                .disabled(!writable)
            } else {
                Button {
                    if let home = model.homes.first { editor = .room(home.id, nil) }
                } label: {
                    Label("新增房间", systemImage: "plus").labelStyle(.iconOnly)
                }
                .accessibilityLabel("新增房间").accessibilityIdentifier("settings.addRoom")
                .disabled(!writable || model.homes.isEmpty)
            }
        case .devices:
            Button(action: onAdd) {
                Label("添加设备", systemImage: "plus").labelStyle(.iconOnly)
            }
            .accessibilityLabel("添加设备").accessibilityIdentifier("settings.addDevice")
            .disabled(!writable || model.selectedHome == nil)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var loadNotice: some View {
        if !started { Section { Text("请先在连接与诊断中配置服务地址。").foregroundStyle(palette.secondary) }.modifier(StudioRowTheme()) }
        else if model.refreshFailed || model.phase != .ready {
            Section { Text(model.refreshFailed ? "刷新失败，保留上次记录。请下拉重试。" : "下拉刷新家庭数据").foregroundStyle(palette.secondary) }
                .modifier(StudioRowTheme())
        }
    }
    @ViewBuilder private var homes: some View {
        loadNotice
        Section {
            if model.homes.isEmpty { Text("暂无家庭").foregroundStyle(palette.secondary).modifier(StudioRowTheme()) }
            ForEach(model.homes) { home in
                Button { if writable { editor = .home(home) } } label: {
                    HStack(spacing: 12) {
                        Label(home.name, systemImage: model.selectedHomeID == home.id ? "checkmark.circle.fill" : "house")
                        Spacer(minLength: 8)
                        if model.selectedHomeID == home.id {
                            Text("当前家庭").font(.caption).foregroundStyle(palette.secondary).contentTransition(.identity)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.primary)
                .disabled(!rowsAvailable)
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("settings.editHome." + home.id)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // A red action opens confirmation; it must not optimistically remove the row.
                    Button {
                        guard writable, !model.rooms.contains(where: { $0.homeId == home.id }),
                              !model.cards.contains(where: { $0.device.homeId == home.id }) else { return }
                        pendingDelete = DeleteTarget(id: home.id, name: home.name, kind: 0)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .tint(.red)
                    .disabled(!writable || model.rooms.contains { $0.homeId == home.id } || model.cards.contains { $0.device.homeId == home.id })
                    .accessibilityLabel("删除家庭 " + home.name)
                    if model.selectedHomeID != home.id {
                        Button {
                            guard writable else { return }
                            model.selectHome(home.id)
                        } label: {
                            Image(systemName: "checkmark.circle")
                        }
                        .tint(.accentColor).disabled(!writable)
                        .accessibilityLabel("将 " + home.name + " 设为当前家庭")
                    }
                }
            }
        } header: { Text("所有家庭") } footer: { Text("点击家庭可编辑，向左滑动可切换当前家庭或删除。只能删除不含房间及设备的家庭。") }
    }
    @ViewBuilder private var rooms: some View {
        loadNotice
        ForEach(model.homes) { home in
            Section(home.name) {
                ForEach(model.rooms.filter { $0.homeId == home.id }) { room in
                    Button { if writable { editor = .room(home.id, room) } } label: {
                        HStack {
                            Label(room.name, systemImage: "square.grid.2x2")
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.primary)
                    .disabled(!rowsAvailable)
                    .modifier(StudioRowTheme())
                    .accessibilityIdentifier("settings.editRoom." + room.id)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            guard writable, !model.cards.contains(where: { $0.device.roomId == room.id }) else { return }
                            pendingDelete = DeleteTarget(id: room.id, name: room.name, kind: 1)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .tint(.red)
                        .disabled(!writable || model.cards.contains { $0.device.roomId == room.id })
                        .accessibilityLabel("删除房间 " + room.name)
                    }
                }
                if !model.rooms.contains(where: { $0.homeId == home.id }) {
                    Text("暂无房间").foregroundStyle(palette.secondary).modifier(StudioRowTheme())
                }
            }
        }
        if model.homes.isEmpty { Section { Text("请先创建家庭。") } }
    }
    @ViewBuilder private var devices: some View {
        loadNotice
        PendingSetupSection(diagnostics: diagnostics, started: started, homes: model.homes, list: pendingSetups) {
            await model.load()
        }
        ForEach(model.homes) { home in
            Section(home.name) {
                ForEach(model.cards.filter { $0.device.homeId == home.id }) { card in
                    Button { if writable { editor = .device(card.device) } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(card.device.name).foregroundStyle(palette.primary)
                                Text(model.rooms.first { $0.id == card.device.roomId }?.name ?? "未分配房间").font(.caption).foregroundStyle(palette.secondary)
                            }.frame(minHeight: 44)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.primary)
                    .disabled(!rowsAvailable)
                    .modifier(StudioRowTheme())
                    .accessibilityIdentifier("settings.editDevice." + card.id)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            guard writable else { return }
                            pendingDelete = DeleteTarget(id: card.id, name: card.device.name, kind: 2)
                        } label: {
                            Image(systemName: "link")
                        }
                        .tint(.red).disabled(!writable)
                        .accessibilityLabel("解除绑定 " + card.device.name)
                    }
                }
                if !model.cards.contains(where: { $0.device.homeId == home.id }) {
                    Text("暂无设备").foregroundStyle(palette.secondary).modifier(StudioRowTheme())
                }
            }
        }
        if model.homes.isEmpty && started { Section { Text("请先创建家庭。").foregroundStyle(.secondary) } }
    }
    private var serverCheckMessage: String {
        switch server.state {
        case .idle: return "尚未测试连接"
        case .checking: return "正在检查 HTTPS 服务"
        case .reachable: return "健康检查通过"
        case .failed: return "连接失败，请检查地址、网络及证书"
        }
    }
    @ViewBuilder private var connection: some View {
        Section("当前连接") {
            LabeledContent("模式", value: model.isDemo ? "测试演示" : activeOrigin == nil ? "未配置" : "真实服务")
            if let activeOrigin { Text(activeOrigin).font(.subheadline).textSelection(.enabled) }
            if configured && savedOrigin != (activeOrigin ?? "") { Text("存在下次启动生效的配置").foregroundStyle(.secondary) }
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.remote, refreshIfNeeded: true) {
                    try await diagnostics.checkRemote()
                    return "验证成功"
                }
            } label: {
                RequestActionLabel(title: "验证当前远端服务", busy: diagnosticAction == .remote)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .remote)).disabled(diagnostics == nil || !started || diagnosticBusy)
            Text("仅检查身份认证和家庭读取，不发送设备控制指令。").font(.caption).foregroundStyle(.secondary)
        }
        .modifier(StudioRowTheme())
        Section {
            Text("HTTPS 服务地址").font(.subheadline)
            TextField("https://公网IP/soil", text: $server.draft)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().frame(minHeight: 44)
                .accessibilityLabel("HTTPS 服务地址")
                .disabled(server.checking)
            Button { scanningServer = true } label: {
                Label("扫描服务二维码", systemImage: "qrcode.viewfinder").frame(minHeight: 44)
            }
            .accessibilityIdentifier("settings.scanServerQR")
            .disabled(server.checking)
            Button { Task { await server.test() } } label: {
                RequestActionLabel(title: "测试连接", busy: server.checking)
            }.buttonStyle(StableRequestButtonStyle(busy: server.checking)).disabled(server.candidate == nil || server.checking)
            Text(serverCheckMessage).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.serverCheckResult")
            Text("仅检查 /healthz，不发送现有身份或 Token。局域网服务可能触发系统访问提示。")
                .font(.caption).foregroundStyle(.secondary)
            Button("保存服务地址") { confirmServer = true }.frame(minHeight: 44).disabled(!server.canSave)
            if activeOrigin != nil || !savedOrigin.isEmpty {
                Button("清除服务地址") { confirmDisconnect = true }.frame(minHeight: 44).disabled(server.checking)
            }
        } header: { Text("远端服务配置") } footer: { Text("可手动输入或扫描包含 HTTPS 地址的二维码，支持根地址及 /soil。测试连接并保存后，下次启动自动连接。") }
        .modifier(StudioRowTheme())
        Section("局域网") {
            Button("权限检查与连接模式", action: onHelp).frame(minHeight: 44)
            if diagnostics != nil && started {
                Picker("设备", selection: $lanDevice) {
                    Text("选择设备").tag(String?.none)
                    ForEach(model.cards) { card in Text(card.device.name).tag(Optional(card.id)) }
                }.frame(minHeight: 44).disabled(diagnosticBusy)
                Text("内网 IP 或 .local 主机名").font(.subheadline)
                TextField("192.168.1.100", text: $lanHost)
                    .accessibilityLabel("局域网地址")
                    .textInputAutocapitalization(.never).autocorrectionDisabled().frame(minHeight: 44).disabled(diagnosticBusy)
                Button {
                    guard let id = lanDevice, let diagnostics else { return }
                    let host = lanHost
                    runDiagnostic(.lan, refreshIfNeeded: true) {
                        try await diagnostics.attachLAN(deviceID: id, host: host)
                        return "局域网地址已验证并保存"
                    }
                } label: {
                    RequestActionLabel(title: "验证并保存局域网地址", busy: diagnosticAction == .lan)
                }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .lan)).disabled(lanDevice == nil || SetupInput.lanOrigin(lanHost) == nil || diagnosticBusy || !writable)
                Text("校验证书指纹及设备 ID 后才保存。此操作可能触发系统局域网授权提示。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .modifier(StudioRowTheme())
    }
    @ViewBuilder private var identitySection: some View {
        Section("安装实例身份") {
            Text("使用此设备 Keychain 保存的签名身份，无需传统账号登录。私钥与 Token 不展示、不导出。")
            Text("公钥 SHA-256 指纹").font(.caption)
            ZStack(alignment: .leading) {
                // Reserve the space for the complete fingerprint before the first read.
                Text(String(repeating: "0", count: 64)).hidden().accessibilityHidden(true)
                Text(identity?.fingerprint ?? "尚未读取").textSelection(.enabled)
            }.font(.footnote.monospaced())
            LabeledContent("本地会话记录", value: identity.map { $0.sessionStored ? "已保存（不代表有效）" : "无" } ?? "尚未读取")
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.localIdentity, failure: "无法读取 Keychain 身份") {
                    identity = try await diagnostics.identity()
                    return identity == nil ? "尚未生成身份" : "已读取本地身份"
                }
            } label: {
                RequestActionLabel(title: "查看本地身份", busy: diagnosticAction == .localIdentity)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .localIdentity)).disabled(diagnostics == nil || diagnosticBusy)
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.verifyIdentity, failure: "身份验证失败，请检查网络或服务") {
                    identity = try await diagnostics.verifyIdentity()
                    return "身份验证及远端读取成功"
                }
            } label: {
                RequestActionLabel(title: "验证当前身份", busy: diagnosticAction == .verifyIdentity)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .verifyIdentity)).disabled(diagnostics == nil || !started || diagnosticBusy)
        }
        .modifier(StudioRowTheme())
        Section("身份恢复") {
            Text("当前协议尚未提供身份迁移、备份或恢复机制。不要删除 App 的 Keychain 身份；丢失身份可能无法访问原家庭。").foregroundStyle(.secondary)
        }
        .modifier(StudioRowTheme())
    }
    private var permissions: some View {
        Section("按需授权") {
            Button("局域网与摄像头帮助", action: onHelp).frame(minHeight: 44)
            Button("打开系统 App 设置", action: openAppSettings).frame(minHeight: 44)
            Text("摄像头仅在扫码时申请；局域网用于实际连接设备。无需位置、蓝牙或通知权限。").font(.caption).foregroundStyle(.secondary)
        }
        .modifier(StudioRowTheme())
    }
    private var about: some View {
        Section("Smart Home") {
            LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            LabeledContent("外观", value: appearance.title)
            LabeledContent("最低系统", value: "iOS / iPadOS 17")
            Text("智能浇水设备 · Smart Home Studio 1.0").foregroundStyle(.secondary)
            Button("使用帮助", action: onHelp).frame(minHeight: 44)
        }
        .modifier(StudioRowTheme())
    }
    private func runDiagnostic(_ action: DiagnosticAction, refreshIfNeeded: Bool = false,
                               failure: String = "未能确认验证结果，请检查网络、权限及设备身份后重试。",
                               _ work: @escaping @MainActor () async throws -> String) {
        guard !diagnosticBusy else { return }
        diagnosticAction = action
        Task {
            defer { diagnosticAction = nil }
            do {
                status = try await work()
                // Read-only diagnostics do not reload the entire home list unless recovery is needed.
                if refreshIfNeeded && started && (model.phase != .ready || model.refreshFailed) { await model.load() }
            } catch { status = failure }
        }
    }
}

// A local preference only: no network requests, model reloads or navigation resets.
private struct AppearanceOptionsView: View {
    @Binding var selection: AppAppearance
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Section {
            ForEach(AppAppearance.allCases) { option in
                Button {
                    selection = option
                } label: {
                    HStack {
                        Label(option.title, systemImage: option.symbol)
                        Spacer(minLength: 8)
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .opacity(selection == option ? 1 : 0)
                            .accessibilityHidden(true)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("appearance." + option.rawValue)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        } header: {
            Text("显示模式")
        } footer: {
            Text("选择后立即生效，并自动保存。跟随系统会使用设备当前的外观设置。")
        }
        Section {
            LabeledContent("当前外观", value: scheme == .dark ? "深色" : "浅色")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("当前外观")
                .accessibilityValue(scheme == .dark ? "深色" : "浅色")
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("appearance.effective")
        }
    }
}

// Shared by device management and the device detail page.
struct DeviceLocationEditor: View {
    let model: HomeStudioModel
    let device: Device
    @State private var name: String
    @State private var homeID: String
    @State private var roomID: String?
    @State private var busy = false
    @State private var result: SettingsResult?
    @Environment(\.dismiss) private var dismiss

    init(model: HomeStudioModel, device: Device) {
        self.model = model; self.device = device
        _name = State(initialValue: device.name)
        _homeID = State(initialValue: device.homeId)
        _roomID = State(initialValue: device.roomId)
    }

    private var availableRooms: [Room] {
        model.rooms.filter { $0.homeId == homeID }.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }
    private var canSave: Bool {
        !busy && result != .uncertain && model.canManageResources && SetupInput.validName(name) &&
        model.homes.contains { $0.id == homeID } &&
        (roomID == nil || availableRooms.contains { $0.id == roomID })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("设备名称", text: $name).frame(minHeight: 44)
                    Picker("所属家庭", selection: $homeID) {
                        ForEach(model.homes) { Text($0.name).tag($0.id) }
                    }.frame(minHeight: 44).accessibilityIdentifier("deviceLocation.home")
                    .onChange(of: homeID) { _, _ in roomID = nil }
                    Picker("所属房间", selection: $roomID) {
                        Text("未分配房间").tag(String?.none)
                        ForEach(availableRooms) { Text($0.name).tag(Optional($0.id)) }
                    }.frame(minHeight: 44).accessibilityIdentifier("deviceLocation.room")
                    if availableRooms.isEmpty { Text("该家庭暂无房间，可暂不分配。").font(.caption).foregroundStyle(.secondary) }
                } header: { Text("设备信息") } footer: {
                    Text("仅调整设备名称与所属位置，保留原绑定、历史数据和养护配置。")
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle("编辑设备").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            busy = true
                            Task {
                                let value = await model.manage(.moveDevice(device.id, name, homeID, roomID))
                                busy = false; result = value
                                if value == .saved { dismiss() }
                            }
                        } label: {
                            ToolbarSaveLabel(busy: busy)
                        }.buttonStyle(StableRequestButtonStyle(busy: busy)).disabled(!canSave)
                    }
                }
        }.interactiveDismissDisabled(busy)
            .modifier(StudioCompactSheet(height: nil))
    }
}

private struct SettingsNameEditor: View {
    let title: String
    @State var name: String
    let rooms: [Room]
    @State var roomID: String?
    let showsRoom: Bool
    let save: (String, String?) async -> SettingsResult
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var result: SettingsResult?
    var body: some View {
        NavigationStack {
            Form {
                Text("名称").font(.subheadline)
                TextField("名称", text: $name).frame(minHeight: 44)
                if showsRoom {
                    Picker("房间", selection: $roomID) {
                        Text("未分配房间").tag(String?.none)
                        ForEach(rooms) { Text($0.name).tag(Optional($0.id)) }
                    }.frame(minHeight: 44)
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            busy = true
                            Task {
                                let value = await save(name, roomID)
                                busy = false; result = value
                                if value == .saved { dismiss() }
                            }
                        } label: {
                            ToolbarSaveLabel(busy: busy)
                        }.buttonStyle(StableRequestButtonStyle(busy: busy)).disabled(busy || !SetupInput.validName(name) || result == .uncertain)
                    }
                }
        }.interactiveDismissDisabled(busy)
    }
}
private struct SettingsDeleteView: View {
    let name: String
    let device: Bool
    let execute: () async -> SettingsResult
    @Environment(\.dismiss) private var dismiss
    @State private var disconnected = false
    @State private var busy = false
    @State private var result: SettingsResult?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(name).font(.headline)
                    if device {
                        Text("解除绑定会移除服务端设备记录及历史，不能保证设备停止运行，也不会恢复出厂设置。请先物理断开水泵及设备电源。")
                        Toggle("已断开设备及水泵电源", isOn: $disconnected).frame(minHeight: 44)
                    } else { Text("仅允许删除空家庭或空房间。此操作不可撤销。") }
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
                Button(role: .destructive) {
                    busy = true
                    Task {
                        let value = await execute()
                        busy = false; result = value
                        if value == .saved { dismiss() }
                    }
                } label: {
                    RequestActionLabel(title: device ? "确认解除绑定" : "确认删除", busy: busy)
                }.buttonStyle(StableRequestButtonStyle(busy: busy)).disabled(busy || (device && !disconnected) || result == .uncertain)
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle(device ? "解除绑定" : "删除确认").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
        }.interactiveDismissDisabled(busy)
    }
}
private func settingsResultText(_ result: SettingsResult) -> String {
    switch result {
    case .saved: return "操作已确认"
    case .invalid: return "输入无效或服务拒绝操作"
    case .conflict: return "存在关联数据或资源冲突，请刷新后处理"
    case .unavailable: return "当前无法操作，请等待刷新完成或重新连接"
    case .uncertain: return "结果尚未确认，请关闭并刷新列表；不要直接重复提交"
    }
}
