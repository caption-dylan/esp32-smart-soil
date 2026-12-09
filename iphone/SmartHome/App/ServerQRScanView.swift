import SwiftUI
import SmartHomeCore

/// Presented only by an explicit tap in Connection settings. Reuses the
/// device scanner and camera permission service without interpreting device QR secrets.
@MainActor
struct ServerQRScanView: View {
    let onCode: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera = CameraPermissionModel(service: CameraPermissionAdapter())
    @State private var scanning = false
    @State private var attempt = 0
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("扫描包含 HTTPS 服务地址的二维码。")
                        .font(.headline)
                    Text("只读取地址，不上传二维码内容，不自动连接或保存。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if scanning {
                        PairingQRScanner(onCode: { value in
                            scanning = false
                            if onCode(value) { dismiss() }
                            else { message = "二维码不是有效的服务地址。请扫描 HTTPS 根地址或 /soil 地址。" }
                        }, onUnavailable: {
                            scanning = false
                            message = "摄像头不可用，请重试或手动输入地址。"
                        })
                        .id(attempt)
                        .frame(minHeight: 260, idealHeight: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .accessibilityLabel("服务地址二维码扫描区域")
                    } else if camera.requesting || message == nil {
                        ProgressView("正在准备摄像头")
                            .frame(maxWidth: .infinity, minHeight: 100)
                    }
                    if let message {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .accessibilityIdentifier("serverQR.feedback")
                        if camera.access == .denied {
                            Button("打开 App 设置", action: openAppSettings)
                                .frame(minHeight: 44)
                        }
                        Button("重新扫描") {
                            message = nil
                            scanning = false
                            attempt += 1
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .disabled(camera.requesting)
                    }
                    Button("手动输入地址") { dismiss() }
                        .frame(minHeight: 44)
                }
                .padding(20)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .navigationTitle("扫描服务二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task(id: attempt) {
                let authorized = await camera.scanRequested()
                guard !Task.isCancelled else { return }
                if authorized {
                    scanning = true
                    message = nil
                } else {
                    switch camera.access {
                    case .denied: message = "摄像头访问已拒绝，可前往系统设置开启，或手动输入地址。"
                    case .restricted: message = "摄像头访问受系统限制，请手动输入地址。"
                    case .unavailable: message = "此设备暂不支持扫码，请手动输入地址。"
                    default: message = "摄像头尚不可用，请重试或手动输入地址。"
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    scanning = false
                    dismiss()
                }
            }
        }
    }
}
