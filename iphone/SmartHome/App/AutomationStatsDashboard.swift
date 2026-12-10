import SwiftUI
import SmartHomeCore

// Live seven-day aggregation provided by the Go service; never substitute
// prototype values when the service has not yet been updated.
struct AutomationStatsDashboard: View {
    let rules: [AutomationRule]
    let statistics: AutomationStatistics?
    let palette: HomePalette

    @Environment(\.dynamicTypeSize) private var typeSize

    private var activeCount: Int { rules.filter(\.enabled).count }
    private var weekTotal: String { statistics.map { $0.lastSevenDays.formatted() } ?? "—" }
    private var todayCount: String { statistics.map { $0.today.formatted() } ?? "—" }
    private var successRate: String {
        guard let rate = statistics?.successRate else { return "—" }
        return "\(rate)%"
    }
    private var comparison: String {
        guard let stats = statistics else { return "尚未加载统计" }
        if stats.previousSevenDays == 0 {
            return stats.lastSevenDays == 0 ? "暂无执行" : "上周无记录"
        }
        let percent = Int((Double(stats.lastSevenDays - stats.previousSevenDays) /
                           Double(stats.previousSevenDays) * 100).rounded())
        if percent == 0 { return "与上周持平" }
        return percent > 0 ? "较上周 +\(percent)%" : "较上周 \(percent)%"
    }
    private var daily: [AutomationDailyCount] { statistics?.daily ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运行概览")
                    .font(.headline).foregroundStyle(palette.primary)
                Spacer(minLength: 8)
                Text("最近 7 天")
                    .font(.caption).foregroundStyle(palette.secondary)
            }
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    Text("累计执行次数")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.88))
                    Spacer(minLength: 8)
                    Text(comparison)
                        .font(.caption.weight(.medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                .foregroundStyle(.white)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(weekTotal)
                        .font(.system(size: typeSize.isAccessibilitySize ? 36 : 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("次").font(.subheadline)
                }
                .foregroundStyle(.white)
                Text(statistics == nil ? "需要更新 Go 服务端后获取真实统计" : "今日已执行 \(todayCount) 次")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.82))
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(daily) { item in
                        bar(for: item)
                    }
                    if daily.isEmpty {
                        Text("统计尚不可用")
                            .font(.caption).foregroundStyle(.white.opacity(0.78))
                            .frame(maxWidth: .infinity, minHeight: 74)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(colors: [Color(red: 0.15, green: 0.26, blue: 0.40),
                                        Color(red: 0.20, green: 0.39, blue: 0.54)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22)
            )
            if typeSize.isAccessibilitySize {
                VStack(spacing: 12) { activeCard; successCard }
            } else {
                HStack(alignment: .top, spacing: 12) { activeCard; successCard }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func bar(for item: AutomationDailyCount) -> some View {
        let maxCount = max(1, daily.map(\.count).max() ?? 1)
        let ratio = CGFloat(item.count) / CGFloat(maxCount)
        let isToday = item.date == daily.last?.date
        let weekday: String = {
            guard let date = ISO8601DateFormatter().date(from: item.date + "T12:00:00Z") else { return "·" }
            return date.formatted(Date.FormatStyle().weekday(.narrow).locale(Locale(identifier: "zh_CN")))
        }()
        return VStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 6)
                .fill(isToday ? Color(red: 0.51, green: 0.89, blue: 0.81) : .white.opacity(0.30))
                .frame(height: max(4, 55 * ratio))
                .frame(maxWidth: .infinity, minHeight: 55, alignment: .bottom)
            Text(isToday ? "今" : weekday)
                .font(.caption2)
                .foregroundStyle(isToday ? .white : .white.opacity(0.78))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.date)，执行 \(item.count) 次")
    }

    private var activeCard: some View {
        metricCard(title: "已启用规则", symbol: "bolt.fill",
                   value: "\(activeCount)", suffix: "/ \(rules.count)",
                   detail: rules.isEmpty ? "暂无自动化规则" : "自动化持续运行中",
                   symbolColor: palette.accent)
    }
    private var successCard: some View {
        metricCard(title: "执行成功率", symbol: "checkmark",
                   value: successRate, suffix: "",
                   detail: statistics.map { "最近 7 天 · \($0.successful) 次成功" } ?? "等待统计数据",
                   symbolColor: .green)
    }
    private func metricCard(title: String, symbol: String, value: String, suffix: String,
                            detail: String, symbolColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.caption).foregroundStyle(palette.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Image(systemName: symbol)
                    .font(.subheadline.bold()).foregroundStyle(symbolColor)
                    .frame(width: 30, height: 30)
                    .background(symbolColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.title2.bold()).monospacedDigit().foregroundStyle(palette.primary)
                Text(suffix).font(.caption).foregroundStyle(palette.secondary)
            }
            Text(detail)
                .font(.caption2).foregroundStyle(palette.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

// A single vertically centered row style for both the overview and full log.
struct AutomationExecutionRow: View {
    let log: AutomationExecutionLog
    let deviceName: String?
    let palette: HomePalette

    private var isFailed: Bool { log.status == "FAILED" || log.status == "TIMEOUT" }
    private var isSkipped: Bool { log.status == "SKIPPED" }
    private var statusColor: Color {
        if isFailed { return palette.danger }
        if isSkipped { return palette.warning }
        if log.status == "SUCCESS" { return .green }
        return palette.secondary
    }
    private var iconName: String {
        if isFailed { return "xmark" }
        if isSkipped { return "exclamationmark" }
        if log.status == "SUCCESS" { return "checkmark" }
        return "clock"
    }
    private var title: String {
        switch log.status {
        case "SUCCESS": return "成功"
        case "FAILED": return "失败"
        case "TIMEOUT": return "超时"
        case "SKIPPED": return "已跳过"
        case "SENT": return "已下发"
        case "ACKNOWLEDGED", "EXECUTING": return "执行中"
        default: return log.status
        }
    }
    private var action: String {
        switch log.action {
        case "SET_PUMP": return "水泵控制"
        case "SET_PROPERTY": return "设备属性设置"
        case "REQUEST_STATE": return "设备状态检查"
        case "NOTIFY": return "应用内提醒"
        default: return "自动化条件"
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: iconName)
                .font(.subheadline.bold())
                .foregroundStyle(statusColor)
                .frame(width: 38, height: 38)
                .background(statusColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(log.ruleName)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(palette.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption).foregroundStyle(palette.secondary)
                    .lineLimit(2)
                if let reason = log.reason, !reason.isEmpty {
                    Text(reason).font(.caption2).foregroundStyle(isFailed ? palette.danger : palette.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(statusColor.opacity(0.10), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(minHeight: 66, alignment: .center)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
    private var subtitle: String {
        let device = deviceName.map { " · " + $0 } ?? ""
        return log.createdAt.formatted(date: .omitted, time: .shortened) + device + " · " + action
    }
}
