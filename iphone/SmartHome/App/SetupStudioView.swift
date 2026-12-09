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
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var qrText = ""
    @State private var password = ""
    @State private var scanner = false
    @State private var cameraMessage: String?
    @State private var manualHotspot = false
    @State private var revealHotspotPassword = false
    @State private var hiddenNetwork = false
    @State private var manualSSID = ""
    @State private var manualSecured = true
    @State private var closing = false
    @State private var camera = CameraPermissionModel(service: CameraPermissionAdapter())
    @State private var lanHost = ""
    @Environment(\.scenePhase) private var scenePhase

    init(service: any SetupService, homeID: String, rooms: [Room], isDemo: Bool, onFinish: @escaping () -> Void) {
        _model = State(initialValue: SetupModel(service: service, homeID: homeID, isDemo: isDemo))
        self.rooms = rooms.filter { $0.homeId == homeID }; self.onFinish = onFinish
    }
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    private var steps: [SetupStep] { [.identify, .connect, .network, .password, .registering, .finish] }
    private var stepNumber: Int { min(model.step.rawValue, 6) }

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if dynamicType.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 16) { progress; stageContent }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 20) {
                                stepRail.frame(width: 178)
                                stageContent.frame(minWidth: 320, maxWidth: 560, alignment: .leading)
                            }
                            VStack(alignment: .leading, spacing: 16) { progress; stageContent }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(palette.background)
            .tint(palette.accent)
            .navigationTitle("添加设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ZStack {
                        Color.clear
                        if model.busy { ProgressView().controlSize(.small).accessibilityLabel(busyText) }
                    }.frame(width: 24, height: 24)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.step == .complete ? "完成" : "关闭") {
                        if model.step == .complete { onFinish(); dismiss() }
                        else if model.prepared { closing = true }
                        else { dismiss() }
                    }.disabled(model.busy || camera.requesting)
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
            // Also cover a swipe dismissal from the completed screen.
            // The parent coalesces completion notifications into one refresh on dismiss.
            if step == .complete { onFinish() }
        }
    }
    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.step == .complete ? "设置完成" : "步骤 \(stepNumber) / 6")
                .font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondary)
            ProgressView(value: Double(stepNumber), total: 6).tint(palette.accent)
                .accessibilityLabel("设置步骤").accessibilityValue("\(stepNumber) / 6")
        }
    }
    private var stepRail: some View {
        VStack(alignment: .leading, spacing: 14) {
            progress
            ForEach(steps, id: \.rawValue) { step in
                Label(stepTitle(step), systemImage: model.step.rawValue > step.rawValue ? "checkmark.circle.fill" : model.step == step ? "circle.inset.filled" : "circle")
                    .font(.subheadline.weight(model.step == step ? .semibold : .regular))
                    .foregroundStyle(model.step == step ? palette.accent : palette.secondary)
                    .accessibilityAddTraits(model.step == step ? .isSelected : [])
            }
        }
    }
    private var stageContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if model.isDemo {
                Label("演示模式 · 不连接真实设备", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
            Text(stepTitle(model.step)).font(.largeTitle.bold()).foregroundStyle(palette.primary)
                .accessibilityIdentifier("setup.step")
                .accessibilityAddTraits(.isHeader)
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
        panel {
            Text("扫描设备配对二维码，或输入设备提供的完整配对 JSON。配对码包含敏感信息，请勿分享。")
                .foregroundStyle(palette.secondary)
            Text("摄像头仅用于读取二维码；拒绝权限后仍可手动输入配对码。").font(.caption).foregroundStyle(palette.secondary)
            if scanner {
                PairingQRScanner(onCode: { value in
                    scanner = false
                    Task { await model.identify(value) }
                }, onUnavailable: {
                    scanner = false; cameraMessage = "摄像头不可用，请手动输入配对码。"
                })
                .frame(minHeight: 200, idealHeight: 250)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                Button("停止扫描") { scanner = false }.frame(minHeight: 44)
            } else {
                primary("扫描二维码", symbol: "qrcode.viewfinder") { requestCamera() }
            }
            if let cameraMessage {
                Text(cameraMessage).font(.caption).foregroundStyle(palette.warning)
                if camera.access == .denied {
                    Button("打开 App 设置", action: openAppSettings).frame(minHeight: 44)
                }
            }
            Text("手动配对码").font(.subheadline).foregroundStyle(palette.primary)
            SecureField("完整配对 JSON", text: $qrText)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .accessibilityLabel("手动配对码")
            Button("验证配对码") {
                let value = qrText; qrText = ""; scanner = false
                Task { await model.identify(value) }
            }.buttonStyle(.bordered).frame(minHeight: 44).disabled(qrText.isEmpty)
            if model.isDemo {
                Button("使用演示设备") { scanner = false; Task { await model.demoCode() } }
                    .buttonStyle(.bordered).frame(minHeight: 44)
            }
        }
    }
    private var connect: some View {
        panel {
            Label(model.hotspotName, systemImage: "wifi").font(.headline).foregroundStyle(palette.primary)
            Text("确保设备已通电且处于配网模式。热点开放时间有限。")
                .foregroundStyle(palette.secondary)
            if !model.isDemo {
                Label("连接设备需要局域网访问。系统可能在验证设备时询问；可以拒绝并保留进度，稍后从系统设置恢复。", systemImage: "hand.raised")
                    .font(.subheadline).foregroundStyle(palette.secondary)
            }
            primary("连接设备热点", symbol: "wifi") { Task { await model.connect() } }
            Button("手动连接热点") { manualHotspot.toggle() }.frame(minHeight: 44)
            if model.issue == .pairing && !model.isDemo { localRecovery }
            if manualHotspot || model.issue == .hotspot || model.issue == .pairing {
                Text("打开系统设置 → Wi-Fi，选择上述热点，连接后返回本页。若提示无互联网，请保持连接。")
                    .font(.subheadline).foregroundStyle(palette.secondary)
                Button(revealHotspotPassword ? "隐藏热点密码" : "显示热点密码") {
                    revealHotspotPassword.toggle()
                }.frame(minHeight: 44)
                if revealHotspotPassword {
                    Text(model.hotspotPassword).textSelection(.enabled).font(.body.monospaced()).foregroundStyle(palette.primary)
                }
                Button("已连接，验证设备") {
                    revealHotspotPassword = false
                    Task { await model.connect(manual: true) }
                }.buttonStyle(.bordered).frame(minHeight: 44)
            }
        }
    }
    private var network: some View {
        panel {
            Text("仅显示 ESP8266 扫描到的 2.4GHz 网络；手机不会扫描周围 Wi-Fi。")
                .font(.subheadline).foregroundStyle(palette.secondary)
            if model.networks.isEmpty {
                Label("未发现可用网络", systemImage: "wifi.slash").foregroundStyle(palette.secondary)
            }
            ForEach(model.networks, id: \.ssid) { network in
                Button {
                    model.select(network.ssid, secured: network.secured)
                } label: {
                    HStack(alignment: .center) {
                        Image(systemName: "wifi").foregroundStyle(palette.accent).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(network.ssid).font(.body.weight(.medium)).foregroundStyle(palette.primary)
                            Text("\(network.rssi) dBm · 2.4GHz · \(network.secured ? "加密" : "开放")")
                                .font(.caption).foregroundStyle(palette.secondary)
                        }
                        Spacer(minLength: 4)
                        if network.secured { Image(systemName: "lock").foregroundStyle(palette.secondary).accessibilityHidden(true) }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.secondary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(HomePressStyle()).accessibilityIdentifier("setup.network." + network.ssid)
                Divider()
            }
            Button("重新扫描") { Task { await model.rescan() } }.frame(minHeight: 44)
            Button("手动输入隐藏网络") { hiddenNetwork.toggle() }.frame(minHeight: 44)
            if hiddenNetwork {
                Text("Wi-Fi 名称").font(.subheadline).foregroundStyle(palette.primary)
                TextField("Wi-Fi 名称", text: $manualSSID).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().textFieldStyle(.roundedBorder).frame(minHeight: 44)
                Toggle("网络需要密码", isOn: $manualSecured).frame(minHeight: 44)
                primary("使用此网络", symbol: "arrow.right") {
                    model.select(manualSSID, secured: manualSecured)
                }.disabled(!(1...32).contains(manualSSID.utf8.count))
            }
        }
    }
    private var passwordStep: some View {
        panel {
            Label(model.ssid, systemImage: model.secured ? "lock" : "wifi").font(.headline)
            if model.secured {
                Text("Wi-Fi 密码").font(.subheadline).foregroundStyle(palette.primary)
                SecureField("Wi-Fi 密码", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    .accessibilityLabel("家庭 Wi-Fi 密码")
                Text("请输入 8–63 字节的 Wi-Fi 密码，或 64 位十六进制密钥。").font(.caption).foregroundStyle(palette.secondary)
            } else {
                Text("开放网络不需要密码。请确认这是可信的网络。").foregroundStyle(palette.warning)
            }
            Text("密码仅经设备证书校验后的 HTTPS 发送至 ESP8266，不会上传远端服务。")
                .font(.caption).foregroundStyle(palette.secondary)
            primary("连接 Wi-Fi", symbol: "arrow.right") {
                let value = password; password = ""
                Task { await model.sendWiFi(password: value) }
            }.disabled(!SetupInput.validWiFi(ssid: model.ssid, password: password, secured: model.secured))
            Button("返回选择网络") { password = ""; model.backToNetworks() }.frame(minHeight: 44)
        }
    }
    private var registering: some View {
        panel {
            Label("等待设备联网与远端注册", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline).foregroundStyle(palette.primary)
            Text("热点断开可能表示设备已经连接家庭 Wi-Fi。不要再次发送密码；请先查询注册结果。")
                .foregroundStyle(palette.secondary)
            if !model.leftHotspot {
                Button("查询设备配网状态") { Task { await model.queryLocal() } }.frame(minHeight: 44)
                primary("返回家庭 Wi-Fi", symbol: "wifi") { Task { await model.returnToHomeWiFi() } }
            } else {
                Text("请在系统设置中确认手机已返回家庭 Wi-Fi 或可访问远端服务的网络。")
                    .font(.subheadline).foregroundStyle(palette.secondary)
                primary("已返回，检查注册结果", symbol: "arrow.clockwise") { Task { await model.checkRegistration() } }
                if model.issue == .expired {
                    Button("续期配网会话") { Task { await model.renewClaim() } }.frame(minHeight: 44)
                }
            }
            DisclosureGroup("设备仍在配网模式？") {
                Text("仅重新连接并读取设备状态，不会重新发送 Wi-Fi 密码。")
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
            primary("完成绑定", symbol: "checkmark") { Task { await model.finish() } }
                .disabled(!SetupInput.validName(model.name))
        }
    }
    private var complete: some View {
        panel {
            Label("设备添加成功", systemImage: "checkmark.circle.fill").font(.title2.weight(.semibold)).foregroundStyle(palette.accent)
            Text(model.device?.name ?? "智能设备").font(.headline)
            Text("返回家庭首页查看设备。").foregroundStyle(palette.secondary)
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
            primary("返回家庭", symbol: "house") { onFinish(); dismiss() }
        }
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
    private func primary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 44)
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
