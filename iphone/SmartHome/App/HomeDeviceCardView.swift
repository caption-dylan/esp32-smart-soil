import SwiftUI
import SmartHomeCore

struct HomeDeviceCardView: View {
    let card: HomeDeviceCard
    let palette: HomePalette
    let feedback: HomeActionFeedback?
    let busy: Bool
    let startAllowed: Bool
    let wateringBlockedReason: String?
    let refreshing: Bool
    let selected: Bool
    let open: () -> Void
    let water: () -> Void

    private var status: (String, String, Color) {
        switch card.status {
        case .unknown: return ("状态未知", "questionmark.circle", palette.secondary)
        case .stale: return ("数据未更新", "clock", palette.warning)
        case .offline: return ("离线", "wifi.slash", palette.secondary)
        case .error: return ("传感器或设备异常", "exclamationmark.triangle", palette.danger)
        case .watering: return ("水泵运行中", "drop.fill", palette.accent)
        case .locked: return ("安全保护中", "lock.shield", palette.warning)
        case .dry: return ("湿度偏低", "exclamationmark.circle", palette.warning)
        case .online: return ("在线", "checkmark.circle", palette.accent)
        }
    }
    private var feedbackText: String? {
        switch feedback {
        case .sending: return "正在发送指令"
        case .accepted: return "指令已接收，等待设备确认"
        case .confirmed: return "设备已确认指令"
        case .rejected: return "指令未执行，请检查设备状态"
        case .uncertain: return "执行结果未知，请刷新状态，勿重复启动"
        case nil: return nil
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: card.device.supports("soilMoisture") ? "leaf" : "sensor")
                            .font(.title3.weight(.semibold)).foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.device.name).font(.headline).foregroundStyle(palette.primary)
                            HStack(spacing: 5) {
                                ZStack {
                                    if card.status == .watering { WateringStatusIcon(running: true) }
                                    else { Image(systemName: status.1) }
                                }.frame(width: 25, height: 24).accessibilityHidden(true)
                                Text(status.0)
                            }
                            .font(.subheadline).foregroundStyle(status.2)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
                            .accessibilityHidden(true)
                    }
                    if card.device.supports("soilMoisture") {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(card.reading?.state.moisture.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0...1))) } ?? "—")
                                .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                                .monospacedDigit().foregroundStyle(palette.primary)
                            Text(card.reading?.state.moisture == nil ? "湿度未知" : card.reading?.isLive == true ? "土壤湿度" : "上次记录的湿度")
                                .font(.caption).foregroundStyle(palette.secondary)
                        }
                        CareRangeView(moisture: card.reading?.state.moisture,
                                      threshold: card.appliedConfig?.moistureThreshold,
                                      stopThreshold: card.appliedConfig?.stopThreshold,
                                      palette: palette)
                    }
                    if card.device.supports("autoMode") {
                        let auto = card.reading?.state.autoMode
                        Label(auto.map { (card.reading?.isLive == true ? "" : "上次记录：") + ($0 ? "自动养护已开启" : "自动养护已关闭") } ?? "自动养护状态未知", systemImage: auto == true ? "clock.arrow.circlepath" : "hand.raised")
                            .font(.caption).foregroundStyle(palette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HomePressStyle())
            .accessibilityIdentifier("deviceCard." + card.id)
            .accessibilityLabel(card.device.name)
            .accessibilityValue(card.accessibilitySummary)
            .accessibilityHint("打开设备详情")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if card.device.supports("pump", writable: true) {
                Divider()
                let stopping = card.canStop
                Button(action: water) {
                    WateringActionLabel(title: stopping ? "停止浇水" : "浇水",
                                        symbol: stopping ? "stop.circle" : "drop", busy: busy)
                }
                .buttonStyle(StableWaterButtonStyle(tint: stopping ? palette.danger : palette.accent, filled: false, waiting: busy || (refreshing && (stopping || card.canWater))))
                .disabled(busy || refreshing || !(stopping || startAllowed))
                .accessibilityLabel(stopping ? "停止 \(card.device.name) 浇水" : "为 \(card.device.name) 浇水")
                .accessibilityIdentifier("water." + card.id)
                StableFeedbackText(message: stopping ? nil : wateringBlockedReason,
                                   color: palette.warning, lines: 2)
                    .accessibilityIdentifier("wateringBlocked." + card.id)
                StableFeedbackText(message: feedbackText,
                                   color: feedback == .uncertain || feedback == .rejected ? palette.warning : palette.secondary, lines: 2)
                    .accessibilityIdentifier("commandFeedback")
            }
        }
        .padding(16)
        .modifier(HomeCardSurface(palette: palette))
        .transaction { $0.animation = nil }
    }
}
