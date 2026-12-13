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
    let startWater: (Int) -> Void
    let onPower: (Capability, JSONValue) -> Void
    let powerAllowed: (Capability, JSONValue) -> Bool
    let favorite: Bool
    @State private var confirmingWater = false
    @State private var confirmedSeconds = 5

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
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: card.device.category.symbol)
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
                    if !card.device.isSoil {
                        Text(card.device.category.title).font(.caption).foregroundStyle(palette.secondary)
                        ForEach(card.device.readableProperties.prefix(2), id: \.key) { property in
                            HStack { Text(property.title); Spacer(); Text(property.display(card.reading?.state.properties[property.key])).monospacedDigit() }
                                .font(.subheadline).foregroundStyle(palette.primary)
                        }
                    }
                    if card.device.isSoil && card.device.supports("soilMoisture") {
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
                    if card.device.isSoil && card.device.supports("autoMode") {
                        let auto = card.reading?.state.autoMode
                        Label(auto.map { (card.reading?.isLive == true ? "" : "上次记录：") + ($0 ? "自动养护已开启" : "自动养护已关闭") } ?? "自动养护状态未知", systemImage: auto == true ? "clock.arrow.circlepath" : "hand.raised")
                            .font(.caption).foregroundStyle(palette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HomePressStyle())
            .accessibilityIdentifier((favorite ? "favoriteCard." : "deviceCard.") + card.id)
            .accessibilityLabel(card.device.name)
            .accessibilityValue(card.accessibilitySummary)
            .accessibilityHint("打开设备详情")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let power = card.device.readableProperties.first(where: { $0.key == "power" }),
               let enabled = card.reading?.state.properties[power.key]?.bool,
               card.device.canSet(power, value: .bool(!enabled)) {
                Divider()
                Button { onPower(power, .bool(!enabled)) } label: {
                    HStack {
                        Label(enabled ? "关闭" : "开启", systemImage: "power")
                        Spacer()
                        if busy || feedback == .accepted || feedback == .sending {
                            ProgressView().controlSize(.small)
                        }
                    }.frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(!powerAllowed(power, .bool(!enabled)))
                .accessibilityIdentifier((favorite ? "favoritePower." : "power.") + card.id)
                if feedback == .uncertain || feedback == .rejected {
                    Text(feedback == .uncertain ? "结果未确认，请刷新" : "操作失败").font(.caption).foregroundStyle(palette.warning)
                }
            }
            if card.device.isSoil && card.device.supports("pump", writable: true) {
                Divider()
                let stopping = card.canStop
                let reason = stopping ? nil : wateringBlockedReason
                Button {
                    if startAllowed, let config = card.appliedConfig {
                        confirmedSeconds = ManualWaterDuration.resolved(for: card.id, maximum: config.maxPumpDurationSeconds)
                        confirmingWater = true
                    }
                } label: {
                    WateringActionLabel(title: "开启浇水", running: stopping, busy: busy,
                                        reason: reason, cooldownDeadline: nil,
                                        feedback: feedback, reading: card.reading)
                }
                .buttonStyle(StableWaterButtonStyle(tint: palette.accent, filled: false,
                                                    waiting: busy, running: stopping))
                .disabled(stopping || busy || refreshing || !startAllowed)
                .accessibilityLabel("开启 " + card.device.name + " 浇水")
                .accessibilityIdentifier((favorite ? "favoriteWater." : "water.") + card.id)
                .modifier(WateringConfirmation(isPresented: $confirmingWater, seconds: confirmedSeconds, onConfirm: startWater))
                Button(action: water) {
                    Label("关闭浇水", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(palette.danger)
                .disabled(!stopping || busy || refreshing)
                .accessibilityIdentifier((favorite ? "favoriteStopWater." : "stopWater.") + card.id)
            }
        }
        .padding(16)
        .modifier(HomeCardSurface(palette: palette))
        .transaction { $0.animation = nil }
    }
}
