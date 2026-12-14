import SwiftUI
import SmartHomeCore

/// Reads only a service URL; the parent retains the explicit test/save flow.
@MainActor
struct ServerQRScanView: View {
    let onCode: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera = CameraPermissionModel(service: CameraPermissionAdapter())
    @State private var scanning = false
    @State private var message: String?

    init(onCode: @escaping (String) -> Bool) {
        self.onCode = onCode
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(20)
                    .frame(maxWidth: 540)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle("扫描服务二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }.accessibilityLabel("取消")
                }
            }
        }
        .task { await prepareCamera() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                scanning = false
                dismiss()
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("扫描包含 HTTPS 服务地址的二维码。")
                .font(.headline)
            Text("只读取地址，不上传二维码内容，不自动连接或保存。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            preview
            feedback
            Button("手动输入地址") { dismiss() }
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder private var preview: some View {
        if scanning {
            PairingQRScanner(onCode: receiveCode, onUnavailable: scannerUnavailable)
                .frame(minHeight: 260, idealHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("服务地址二维码扫描区域")
        } else if camera.requesting || message == nil {
            ProgressView("正在准备摄像头")
                .frame(maxWidth: .infinity)
                .frame(minHeight: 100)
        }
    }

    @ViewBuilder private var feedback: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .accessibilityIdentifier("serverQR.feedback")
            if camera.access == .denied {
                Button("打开 App 设置", action: openAppSettings)
                    .frame(minHeight: 44)
            }
            Button("重新扫描") {
                Task { await prepareCamera() }
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
            .disabled(camera.requesting)
        }
    }

    private func receiveCode(_ value: String) {
        scanning = false
        if onCode(value) {
            dismiss()
        } else {
            message = "二维码不是有效的服务地址。请扫描 HTTPS 根地址或 /soil 地址。"
        }
    }

    private func scannerUnavailable() {
        scanning = false
        message = "摄像头不可用，请重试或手动输入地址。"
    }

    private func prepareCamera() async {
        guard !camera.requesting else { return }
        message = nil
        scanning = false
        let authorized = await camera.scanRequested()
        guard !Task.isCancelled else { return }
        if authorized {
            scanning = true
            return
        }
        switch camera.access {
        case .denied:
            message = "摄像头访问已拒绝，可前往系统设置开启，或手动输入地址。"
        case .restricted:
            message = "摄像头访问受系统限制，请手动输入地址。"
        case .unavailable:
            message = "此设备暂不支持扫码，请手动输入地址。"
        default:
            message = "摄像头尚不可用，请重试或手动输入地址。"
        }
    }
}
