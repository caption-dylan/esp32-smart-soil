import SwiftUI
import SmartHomeCore

struct AutomationOverview: View {
    let model: HomeStudioModel
    let palette: HomePalette
    let onOpen: (String) -> Void

    private var careDevices: [HomeDeviceCard] {
        model.visibleCards.filter { $0.device.isSoil && $0.device.supports("autoMode") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let home = model.selectedHome {
                    Label(home.name, systemImage: "house").font(.subheadline).foregroundStyle(palette.secondary)
                }
                if model.isDemo {
                    Label("演示模式 · 不控制真实设备", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(palette.secondary)
                }
                Text("设备自动化").font(.title2.bold()).foregroundStyle(palette.primary)
                if careDevices.isEmpty {
                    ContentUnavailableView("暂无可用的自动养护设备", systemImage: "bolt",
                                           description: Text("添加支持自动养护的设备后，可在这里查看与调整其设置。"))
                } else {
                    VStack(spacing: 0) {
                        ForEach(careDevices) { card in
                            Button { onOpen(card.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: card.device.category.symbol)
                                        .font(.title2).foregroundStyle(palette.accent)
                                        .frame(width: 40)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(card.device.name).font(.headline).foregroundStyle(palette.primary)
                                        Text(careStatus(card)).font(.subheadline).foregroundStyle(palette.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.secondary)
                                }
                                .padding(14).frame(minHeight: 60).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityIdentifier("automation.device." + card.id)
                            if card.id != careDevices.last?.id { Divider().padding(.leading, 66) }
                        }
                    }.modifier(HomeCardSurface(palette: palette))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("家庭场景与联动", systemImage: "bolt.circle").font(.headline)
                    Text("跨设备联动、定时任务和场景尚未开放。现有自动养护仍由设备独立执行。")
                        .font(.subheadline).foregroundStyle(palette.secondary)
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(HomeCardSurface(palette: palette))
            }.padding(16).frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
        }
        .background(palette.background)
        .refreshable { await model.load() }
    }

    private func careStatus(_ card: HomeDeviceCard) -> String {
        guard card.reading?.isLive == true, let config = card.appliedConfig else { return "状态未确认 · 查看设备" }
        return config.autoMode ? "自动养护已开启" : "自动养护已关闭"
    }
}
