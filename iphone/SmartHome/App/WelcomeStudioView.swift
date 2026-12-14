import SwiftUI
import UIKit
import SmartHomeCore

struct WelcomeGuideCard: View {
    let palette: HomePalette
    let isDemo: Bool
    let onDismiss: () -> Void
    let onHelp: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("开始你的智能家庭", systemImage: "leaf")
                .font(.title2.weight(.semibold)).foregroundStyle(palette.primary)
                .accessibilityAddTraits(.isHeader)
            Text(isDemo ? "先体验设备卡片和养护状态。准备好后，使用添加设备入口体验配网。" : "创建家庭、添加设备，再按房间管理。无需传统账号登录。")
                .foregroundStyle(palette.secondary)
            Text("扫码与局域网访问只在使用对应功能时申请权限。")
                .font(.subheadline).foregroundStyle(palette.secondary)
            if dynamicType.isAccessibilitySize {
                VStack(alignment: .leading) { actions }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(HomeCardSurface(palette: palette))
    }
    @ViewBuilder private var actions: some View {
        Button("使用帮助", action: onHelp).buttonStyle(.bordered).frame(minHeight: 44)
        Button("知道了", action: onDismiss).frame(minHeight: 44)
    }
}

@MainActor
struct WelcomePermissionView: View {
    let model: LANPermissionModel
    let isDemo: Bool
    let onRouteChanged: () -> Void
    @State private var lastObservation: LANAccessObservation = .unchecked
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("按需访问").font(.largeTitle.bold()).foregroundStyle(palette.primary)
                        .accessibilityAddTraits(.isHeader)
                    Text("你可以先使用家庭功能，遇到对应操作时再决定是否授权。")
                        .foregroundStyle(palette.secondary)
                    panel("局域网", icon: "wifi") {
                        Text("用于配网、检查家庭网络及在同一网络直接控制设备。若远端服务可通过互联网访问，拒绝局域网权限后仍可远程控制已绑定设备。配网需要局域网访问。")
                            .foregroundStyle(palette.secondary)
                        if isDemo {
                            Text("演示模式不进行真实网络检查。").font(.caption).foregroundStyle(palette.secondary)
                        } else {
                            switch lastObservation {
                            case .unchecked, .checking: Text("尚未检查局域网访问").foregroundStyle(palette.secondary)
                            case .reachable:
                                Label("局域网浏览可用，可尝试直接连接设备", systemImage: "checkmark.circle").foregroundStyle(palette.accent)
                            case .blocked:
                                Label("系统限制了本次浏览，或仍在等待授权", systemImage: "exclamationmark.triangle").foregroundStyle(palette.warning)
                                Text("若已拒绝，请在系统设置开启局域网访问后，再回来检查。").font(.subheadline)
                                Button("打开 App 设置", action: openAppSettings).frame(minHeight: 44)
                            case .inconclusive:
                                Label("无法确认局域网访问", systemImage: "info.circle").foregroundStyle(palette.warning)
                                Text("检查 Wi-Fi、系统设置及网络状态后重试。未发现设备不等于拒绝授权。").font(.subheadline)
                                Button("打开 App 设置", action: openAppSettings).frame(minHeight: 44)
                            }
                            Button {
                                Task { await model.check(); onRouteChanged() }
                            } label: {
                                RequestActionLabel(title: "检查局域网访问", busy: model.observation == .checking)
                            }.buttonStyle(StableRequestButtonStyle(busy: model.observation == .checking, color: palette.accent))
                                .disabled(model.observation == .checking)
                            Button("仅尝试远端连接") {
                                Task { await model.useRemoteOnly(); onRouteChanged() }
                            }.frame(minHeight: 44).disabled(model.observation == .checking)
                        }
                    }
                    panel("摄像头", icon: "qrcode.viewfinder") {
                        Text("仅用于读取设备配对二维码。选择扫描时才申请；也可以手动输入配对信息，不需要摄像头。")
                            .foregroundStyle(palette.secondary)
                    }
                    panel("其他权限", icon: "hand.raised") {
                        Text("当前无需位置、蓝牙或通知权限。热点连接由系统确认，失败可手动连接。")
                            .foregroundStyle(palette.secondary)
                    }
                }.padding(20).frame(maxWidth: 560, alignment: .leading).frame(maxWidth: .infinity)
            }
            .background(palette.background)
            .tint(palette.accent)
            .navigationTitle("使用帮助")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SheetToolbarItem(placement: .confirmationAction) { Button { dismiss() } label: { SheetActionLabel(title: "完成", symbol: "checkmark") }.accessibilityLabel("完成").disabled(model.observation == .checking) } }
        }.interactiveDismissDisabled(model.observation == .checking)
            .onAppear { if model.observation != .checking { lastObservation = model.observation } }
            .onChange(of: model.observation) { _, value in
                if value != .checking { lastObservation = value }
            }
    }
    private func panel<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(palette.primary)
                .accessibilityAddTraits(.isHeader)
            content()
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).modifier(HomeCardSurface(palette: palette))
    }
}

@MainActor
func openAppSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
}
