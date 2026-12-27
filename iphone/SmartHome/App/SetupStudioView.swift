import SwiftUI
import UIKit
import AVFoundation
import VisionKit
import SmartHomeCore

@MainActor
struct SetupStudioView: View {
    @State private var model: SetupModel
    let rooms: [Room]
    let onFinish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var qrText = ""
    @State private var password = ""
    @State private var scanner = false
    @State private var cameraMessage: String?
    @State private var manualCode = false
    @State private var manualHotspot = false
    @State private var revealHotspotPassword = false
    @State private var hiddenNetwork = false
    @State private var manualSSID = ""
    @State private var manualSecured = true
    @State private var closing = false
    @State private var camera = CameraPermissionModel(service: CameraPermissionAdapter())
    @State private var lanHost = ""
    @Environment(\.scenePhase) private var scenePhase

    init(service: any SetupService, homeID: String, homeName: String, rooms: [Room], isDemo: Bool, onFinish: @escaping () -> Void) {
        _model = State(initialValue: SetupModel(service: service, homeID: homeID, isDemo: isDemo, homeName: homeName,
                                               rooms: rooms.filter { $0.homeId == homeID }))
        self.rooms = rooms.filter { $0.homeId == homeID }; self.onFinish = onFinish
    }
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    private var stepNumber: Int { min(model.step.rawValue, 6) }

    var body: some View {
        NavigationStack {
            ScrollView {
                stageContent
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: 540)
                    .frame(maxWidth: .infinity)
            }
            .id(model.step)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if model.step != .network {
                    VStack(spacing: 0) {
                        if model.step != .identify { Divider() }
                        footer
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .frame(maxWidth: 540)
                            .frame(maxWidth: .infinity)
                    }
                    .background(model.step == .identify ? Color.clear : palette.surface)
                }
            }
            .background(palette.background)
            .tint(palette.accent)
            .navigationTitle("添加设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if model.step == .complete { onFinish(); dismiss() }
                        else if model.prepared { closing = true }
                        else { dismiss() }
                    } label: {
                        SheetActionLabel(title: model.step == .complete ? "完成" : "关闭",
                                         symbol: model.step == .complete ? "checkmark" : "xmark")
                    }
                    .accessibilityLabel(model.step == .complete ? "完成" : "关闭")
                    .disabled(model.busy || camera.requesting)
                }
            }
            .confirmationDialog("退出设备设置？", isPresented: $closing, titleVisibility: .visible) {
                Button(model.isDemo ? "退出演示配网" : "保留进度并退出") {
                    Task {
                        let inventoryMayHaveChanged = model.submitted || model.device != nil
                        if await model.suspend() {
                            if inventoryMayHaveChanged && !model.isDemo { onFinish() }
                            dismiss()
                        }
                    }
                }
                Button("取消未完成绑定", role: .destructive) {
                    Task {
                        let inventoryMayHaveChanged = model.submitted || model.device != nil
                        if await model.cancelSetup() {
                            if inventoryMayHaveChanged && !model.isDemo { onFinish() }
                            dismiss()
                        }
                    }
                }
                Button("继续设置", role: .cancel) {}
            } message: {
                Text(model.isDemo ? "演示配网进度不会保存。退出后可重新体验。" : "保留进度可用同一配对码恢复。取消会撤销未完成的远端注册，设备可能仍需物理重置；不会删除已完成绑定。")
            }
        }
        .interactiveDismissDisabled(model.busy || camera.requesting || (model.prepared && model.step != .complete))
        .onChange(of: scenePhase) { _, value in
            if value == .background { revealHotspotPassword = false; scanner = false; password = ""; qrText = "" }
            if value == .active {
                Task {
                    await camera.refresh()
                    if camera.access == .authorized { cameraMessage = nil }
                }
            }
        }
        .onChange(of: model.step) { _, step in
            scanner = false; password = ""; revealHotspotPassword = false
            manualHotspot = false; hiddenNetwork = false; manualSSID = ""
            // Also cover a swipe dismissal from the completed screen.
            // The parent coalesces completion notifications into one refresh on dismiss.
            if step == .complete { onFinish() }
        }
    }
    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.step == .complete ? "已完成" : "第 \(stepNumber) 步，共 6 步")
                    .font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
                Spacer()
                if model.busy {
                    ProgressView().controlSize(.small).accessibilityLabel(busyText)
                }
            }
            ProgressView(value: Double(stepNumber), total: 6).tint(palette.accent)
                .accessibilityLabel("设置步骤").accessibilityValue("\(stepNumber) / 6")
        }
    }
    private var stageContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            progress
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: stepSymbol).font(.system(size: 32, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .frame(width: 64, height: 64)
                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityHidden(true)
                Text(stepTitle(model.step)).font(.largeTitle.bold()).foregroundStyle(palette.primary)
                    .accessibilityIdentifier("setup.step")
                    .accessibilityAddTraits(.isHeader)
                Text(stepDescription).font(.subheadline).foregroundStyle(palette.secondary)
                if model.isDemo {
                    Label("演示模式 · 不连接真实设备", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(palette.secondary)
                }
            }
            if let issue = model.issue {
                Label(issueText(issue), systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(palette.warning)
                    .accessibilityIdentifier("setupIssue")
                if issue == .pairing, let detail = model.pairingDiagnostic {
                    Text(detail).font(.caption).foregroundStyle(palette.secondary)
                        .textSelection(.enabled).accessibilityIdentifier("setup.pairingDiagnostic")
                }
                if !model.isDemo && model.step != .connect && (issue == .pairing || issue == .scan || issue == .pending || issue == .wifiNetwork) { localRecovery }
            }
             VStack(alignment: .leading, spacing: 16) {
                switch model.step {
                case .identify: identify
                case .connect: connect
                case .network: network
                case .password: passwordStep
                case .registering: registering
                case .finish: finish
                case .complete: complete
                }
            }
            .disabled(model.busy || camera.requesting)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var identify: some View {
        VStack(alignment: .leading, spacing: 14) {
            if scanner {
                PairingQRScanner(onCode: { value in
                    scanner = false
                    Task { await model.identify(value) }
                }, onUnavailable: {
                    scanner = false; manualCode = true
                    cameraMessage = "摄像头不可用，请手动输入配对码。"
                })
                .frame(minHeight: 220, idealHeight: 270)
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else {
                panel {
                    HStack(spacing: 16) {
                        Image(systemName: "qrcode").font(.system(size: 48))
                            .foregroundStyle(palette.primary).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("找到设备配对码").font(.headline)
                            Text("通常位于设备标签、包装或设备配置文件中。")
                                .font(.subheadline).foregroundStyle(palette.secondary)
                        }
                    }
                }
            }
            if let cameraMessage {
                panel {
                    Text(cameraMessage).font(.subheadline).foregroundStyle(palette.warning)
                    if camera.access == .denied {
                        Button("打开 App 设置", action: openAppSettings).frame(minHeight: 44)
                    }
                }
            }
            panel {
                DisclosureGroup(isExpanded: $manualCode) {
                    SecureField("完整配对 JSON", text: $qrText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                        .accessibilityLabel("手动配对码")
                    Button("验证配对码") {
                        let value = qrText; qrText = ""; scanner = false
                        Task { await model.identify(value) }
                    }.buttonStyle(.bordered).frame(minHeight: 44).disabled(qrText.isEmpty)
                } label: {
                    Label("手动输入配对码", systemImage: "keyboard").font(.subheadline.weight(.medium))
                }.accessibilityIdentifier("setup.manualCode")
            }
            if model.isDemo {
                Button("使用演示设备") { scanner = false; Task { await model.demoCode() } }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            Text("配对码包含敏感信息，请勿分享。").font(.caption).foregroundStyle(palette.secondary)
        }
    }
    private var connect: some View {
        VStack(alignment: .leading, spacing: 14) {
            panel {
                Label(model.hotspotName, systemImage: "wifi")
                    .font(.headline).foregroundStyle(palette.primary)
                    .textSelection(.enabled)
                Text("确认设备已通电，并处于配网模式。")
                    .font(.subheadline).foregroundStyle(palette.secondary)
            }
            panel {
                DisclosureGroup(isExpanded: $manualHotspot) {
                    Text("在系统设置 → Wi-Fi 选择上述热点，连接后返回本页。若提示无互联网，请保持连接。")
                        .font(.subheadline).foregroundStyle(palette.secondary)
                    Button(revealHotspotPassword ? "隐藏热点密码" : "显示热点密码") {
                        revealHotspotPassword.toggle()
                    }.frame(minHeight: 44)
                    if revealHotspotPassword {
                        Text(model.hotspotPassword).textSelection(.enabled).font(.body.monospaced())
                    }
                    Button("已连接，验证设备") {
                        revealHotspotPassword = false
                        Task { await model.connect(manual: true) }
                    }.buttonStyle(.bordered).frame(minHeight: 44)
                } label: {
                    Label("手动连接热点", systemImage: "gearshape").font(.subheadline.weight(.medium))
                }
            }
            if model.issue == .pairing && !model.isDemo { localRecovery }
            if !model.isDemo {
                Text("系统可能询问局域网权限。拒绝后仍可保留进度，稍后从系统设置恢复。")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
        }
        .onChange(of: model.issue) { _, issue in
            if issue == .hotspot || issue == .pairing { manualHotspot = true }
        }
    }
    private var network: some View {
        VStack(alignment: .leading, spacing: 14) {
            panel {
                HStack {
                    Text("可用网络").font(.headline)
                    Spacer()
                    Button {
                        Task { await model.rescan() }
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("重新扫描")
                }
                if model.networks.isEmpty {
                    Label(model.busy ? "正在扫描" : "未发现可用网络", systemImage: "wifi.slash")
                        .font(.subheadline).foregroundStyle(palette.secondary)
                }
                ForEach(model.networks, id: \.ssid) { network in
                    Button {
                        model.select(network.ssid, secured: network.secured)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "wifi").foregroundStyle(palette.accent)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(network.ssid).font(.body.weight(.medium)).foregroundStyle(palette.primary)
                                Text("\(network.rssi) dBm · \(network.secured ? "加密" : "开放")")
                                    .font(.caption).foregroundStyle(palette.secondary)
                            }
                            Spacer(minLength: 4)
                            if network.secured { Image(systemName: "lock").foregroundStyle(palette.secondary) }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(HomePressStyle()).accessibilityIdentifier("setup.network." + network.ssid)
                    if network.ssid != model.networks.last?.ssid { Divider() }
                }
            }
            panel {
                DisclosureGroup(isExpanded: $hiddenNetwork) {
                    TextField("Wi-Fi 名称", text: $manualSSID).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    Toggle("网络需要密码", isOn: $manualSecured).frame(minHeight: 44)
                    Button("使用此网络") {
                        model.select(manualSSID, secured: manualSecured)
                    }.buttonStyle(.bordered).frame(minHeight: 44)
                        .disabled(!(1...32).contains(manualSSID.utf8.count))
                } label: {
                    Label("手动输入隐藏网络", systemImage: "keyboard").font(.subheadline.weight(.medium))
                }
            }
            Text("仅列出设备扫描到的 2.4 GHz 网络。").font(.caption).foregroundStyle(palette.secondary)
        }
    }
    private var passwordStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            panel {
                Label(model.ssid, systemImage: model.secured ? "lock" : "wifi")
                    .font(.headline).foregroundStyle(palette.primary)
                if model.secured {
                    SecureField("Wi-Fi 密码", text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                        .accessibilityLabel("家庭 Wi-Fi 密码")
                    Text("8–63 字节的密码，或 64 位十六进制密钥。").font(.caption).foregroundStyle(palette.secondary)
                } else {
                    Text("开放网络无需密码，请确认网络可信。").foregroundStyle(palette.warning)
                }
            }
            Button("返回选择网络") { password = ""; model.backToNetworks() }
                .frame(minHeight: 44)
            Text("密码仅通过设备证书校验后的 HTTPS 发送给设备，不会上传远端服务。")
                .font(.caption).foregroundStyle(palette.secondary)
        }
    }
    private var registering: some View {
        VStack(alignment: .leading, spacing: 14) {
            panel {
                Label(model.leftHotspot ? "等待远端注册" : "等待设备联网",
                      systemImage: model.leftHotspot ? "cloud" : "wifi")
                    .font(.headline).foregroundStyle(palette.primary)
                Text(model.leftHotspot ? "确认手机已连接家庭 Wi-Fi 或可访问远端服务的网络。" : "热点断开可能表示设备已连接家庭 Wi-Fi，请勿重复发送密码。")
                    .font(.subheadline).foregroundStyle(palette.secondary)
                if !model.leftHotspot {
                    Button("查询设备配网状态") { Task { await model.queryLocal() } }.frame(minHeight: 44)
                }
                if model.leftHotspot && model.issue == .expired {
                    Button("续期配网会话") { Task { await model.renewClaim() } }.frame(minHeight: 44)
                }
            }
            panel {
                DisclosureGroup("连接诊断（不含凭证）") {
                    if model.registrationDiagnostics.isEmpty {
                        Text("尚未取得注册查询结果。请先点击底部「返回家庭 Wi-Fi」，连接家庭网络后，再点击「已返回，检查注册结果」。")
                            .font(.caption).foregroundStyle(palette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(model.registrationDiagnostics.indices, id: \.self) { index in
                                Text(model.registrationDiagnostics[index]).font(.caption.monospaced()).foregroundStyle(palette.secondary)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.padding(.top, 6)
                    }
                }
            }
            panel {
                DisclosureGroup("设备仍在配网模式？") {
                    Text("仅重新读取设备状态，不会重复发送 Wi-Fi 密码。")
                        .font(.caption).foregroundStyle(palette.secondary)
                    Button("重新连接热点并查询") { Task { await model.reconnectForStatus() } }.frame(minHeight: 44)
                    Text("手动连接：在系统 Wi-Fi 设置选择 \(model.hotspotName)，然后返回。")
                        .font(.caption).foregroundStyle(palette.secondary)
                    Button(revealHotspotPassword ? "隐藏热点密码" : "显示热点密码") {
                        revealHotspotPassword.toggle()
                    }.frame(minHeight: 44)
                    if revealHotspotPassword {
                        Text(model.hotspotPassword).font(.body.monospaced()).textSelection(.enabled)
                    }
                    Button("已手动连接，查询状态") {
                        revealHotspotPassword = false
                        Task { await model.reconnectForStatus(manual: true) }
                    }.frame(minHeight: 44)
                }
            }
        }
    }
    private var finish: some View {
        panel {
            Label("设备已注册，确认绑定信息", systemImage: "checkmark.circle").foregroundStyle(palette.accent)
            Text("设备名称").font(.subheadline).foregroundStyle(palette.primary)
            TextField("设备名称", text: $model.name).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .accessibilityLabel("设备名称")
            Picker("所属房间", selection: $model.roomID) {
                Text("未分配房间").tag(String?.none)
                ForEach(rooms) { room in Text(room.name).tag(Optional(room.id)) }
            }.frame(minHeight: 44)
        }
    }
    private var complete: some View {
        panel {
            Label("设备添加成功", systemImage: "checkmark.circle.fill").font(.title2.weight(.semibold)).foregroundStyle(palette.accent)
            Text(model.device?.name ?? "智能设备").font(.headline)
            Text("返回家庭首页查看设备。").foregroundStyle(palette.secondary)
            if let device = model.device {
                Label(device.category.title, systemImage: device.category.symbol)
                    .font(.subheadline).foregroundStyle(palette.secondary)
            }
            if !model.isDemo {
                DisclosureGroup("可选：验证局域网地址") {
                    Text("输入路由器分配的设备内网 IP 或 .local 主机名。验证证书和设备 ID 后才启用局域网控制。")
                        .font(.caption).foregroundStyle(palette.secondary)
                    Text("内网 IP 或 .local 主机名").font(.subheadline)
                    TextField("192.168.1.100", text: $lanHost).accessibilityLabel("局域网地址").textInputAutocapitalization(.never)
                        .autocorrectionDisabled().textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    Button("验证局域网地址") { Task { await model.attachLAN(host: lanHost) } }
                        .buttonStyle(.bordered).frame(minHeight: 44)
                        .disabled(SetupInput.lanOrigin(lanHost) == nil)
                    if model.lanAttachedHost == lanHost.trimmingCharacters(in: .whitespacesAndNewlines) {
                        Label("局域网地址已验证", systemImage: "checkmark.circle").foregroundStyle(palette.accent)
                    }
                }
            }
        }
    }
    private var stepSymbol: String {
        switch model.step {
        case .identify: return "qrcode.viewfinder"
        case .connect: return "wifi"
        case .network: return "wifi.circle"
        case .password: return "lock.shield"
        case .registering: return "arrow.clockwise"
        case .finish: return "house"
        case .complete: return "checkmark.circle.fill"
        }
    }
    private var stepDescription: String {
        switch model.step {
        case .identify: return "扫描设备二维码，开始安全配对。"
        case .connect: return "让手机与新设备建立临时连接。"
        case .network: return "选择设备将要加入的家庭网络。"
        case .password: return "确认网络信息并连接设备。"
        case .registering: return "检查设备连接与远端注册结果。"
        case .finish: return "为设备命名，并将它分配到房间。"
        case .complete: return "设备已添加到当前家庭。"
        }
    }
    @ViewBuilder private var footer: some View {
        Group {
            switch model.step {
            case .identify:
                if scanner {
                    scanAction("停止扫描", symbol: "xmark") { scanner = false }
                } else {
                    scanAction("扫描二维码", symbol: "qrcode.viewfinder") { requestCamera() }
                }
            case .connect:
                primary("连接设备热点", symbol: "wifi") { Task { await model.connect() } }
            case .network:
                EmptyView()
            case .password:
                primary("连接 Wi-Fi", symbol: "arrow.right") {
                    let value = password; password = ""
                    Task { await model.sendWiFi(password: value) }
                }.disabled(!SetupInput.validWiFi(ssid: model.ssid, password: password, secured: model.secured))
            case .registering:
                if model.leftHotspot {
                    primary("已返回，检查注册结果", symbol: "arrow.clockwise") { Task { await model.checkRegistration() } }
                } else {
                    primary("返回家庭 Wi-Fi", symbol: "wifi") { Task { await model.returnToHomeWiFi() } }
                }
            case .finish:
                primary("完成绑定", symbol: "checkmark") { Task { await model.finish() } }
                    .disabled(!SetupInput.validName(model.name))
            case .complete:
                primary("返回家庭", symbol: "house") { onFinish(); dismiss() }
            }
        }.disabled(model.busy || camera.requesting)
    }
    private var busyText: String {
        switch model.step {
        case .identify: return "正在验证配对信息"
        case .connect: return "正在连接与验证设备"
        case .network: return "正在扫描 Wi-Fi"
        case .password, .registering: return "正在查询联网和注册状态"
        case .finish: return "正在保存绑定"
        case .complete: return "正在验证局域网地址"
        }
    }
    private var localRecovery: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("无法确认局域网连接。若拒绝过权限，请在系统设置开启「局域网」，返回后重试当前步骤。设备离线或证书错误也可能造成连接失败。")
                .font(.caption).foregroundStyle(palette.secondary)
            Button("打开 App 设置", action: openAppSettings).frame(minHeight: 44)
        }
    }
    private func requestCamera() {
        guard !camera.requesting else { return }
        Task {
            if await camera.scanRequested() {
                cameraMessage = nil; scanner = true
            } else {
                manualCode = true
                switch camera.access {
                case .denied: cameraMessage = "摄像头访问已拒绝。可手动输入，或前往系统设置开启后再扫描。"
                case .restricted: cameraMessage = "摄像头访问受系统限制，请手动输入配对码。"
                case .unavailable: cameraMessage = "此设备暂不支持扫码，请手动输入配对码。"
                default: cameraMessage = "摄像头尚不可用，请手动输入或重试。"
                }
            }
        }
    }
    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(HomeCardSurface(palette: palette))
    }
    // The identification footer is transparent. Let the system supply
    // the glass capsule rather than adding a second background or tint fill.
    @ViewBuilder
    private func scanAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            HStack(spacing: 10) {
                if model.busy || camera.requesting {
                    ProgressView().controlSize(.small).tint(palette.accent)
                } else {
                    Image(systemName: symbol)
                }
                Text(title).fontWeight(.semibold)
            }
            .foregroundStyle(palette.accent)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)

#if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.plain)
        }
#else
        button.buttonStyle(.plain)
#endif
    }

    private func primary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if model.busy || camera.requesting {
                    ProgressView().tint(.white).controlSize(.small)
                } else {
                    Image(systemName: symbol)
                }
                Text(title).fontWeight(.semibold)
            }.frame(maxWidth: .infinity, minHeight: 48)
        }.buttonStyle(.borderedProminent)
    }
    private func stepTitle(_ value: SetupStep) -> String {
        switch value {
        case .identify: return "识别设备"
        case .connect: return "连接设备热点"
        case .network: return "选择 Wi-Fi"
        case .password: return "输入网络密码"
        case .registering: return "连接与注册"
        case .finish: return "设置名称与房间"
        case .complete: return "设置完成"
        }
    }
    private func issueText(_ value: SetupIssue) -> String {
        switch value {
        case .invalidCode: return "配对码或输入不正确，请核对后重试。"
        case .noHome: return "请先创建或选择家庭。"
        case .hotspot: return "无法自动连接热点，请手动连接后验证。"
        case .pairing: return "无法验证设备。请检查热点、局域网权限和配对码，不能跳过证书验证。"
        case .scan: return "扫描失败，请重试或输入隐藏网络。"
        case .invalidWiFi: return "网络名称或密码格式不正确。"
        case .wifiPassword: return "设备报告 Wi-Fi 密码错误，请重新输入。"
        case .wifiMissing: return "设备未找到网络，请重新选择。"
        case .wifiNetwork: return "设备无法连接网络，请查询设备或返回家庭网络检查注册状态。"
        case .expired: return "配网会话已过期，请返回家庭网络后续期。"
        case .proof: return "设备身份验证失败，请核对配对码和预登记信息。"
        case .conflict: return "设备或会话发生冲突。若更换过配对二维码，请退出配网，前往设置 → 设备管理 → 未完成绑定，删除旧记录后再扫码。已绑定设备不可在此删除。"
        case .cloud: return "远端服务不可用，请检查网络后重试当前步骤。"
        case .pending: return "连接结果尚未确认，请查询状态，勿重复发送。"
        case .storage: return "无法安全保存配对信息，请检查设备解锁状态。"
        case .cancelled: return "操作已取消或会话已撤销。"
        case .unknown: return "暂时无法确认操作结果，请检查连接并重试当前步骤。"
        }
    }
}
