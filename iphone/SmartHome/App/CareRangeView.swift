import SwiftUI
import SmartHomeCore

struct CareRangeView: View {
    let moisture: Double?
    let threshold: Double?
    let stopThreshold: Double?
    let palette: HomePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    private var band: ClosedRange<Double>? {
        guard let threshold, let stopThreshold,
              (0...100).contains(threshold), (threshold...100).contains(stopThreshold) else { return nil }
        return threshold...stopThreshold
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Care Range · 养护状态").font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.border).frame(height: 7)
                    if let band {
                        Capsule().fill(palette.accent.opacity(0.28))
                            .frame(width: max(1, width * CGFloat((band.upperBound - band.lowerBound) / 100)), height: 11)
                            .offset(x: width * CGFloat(band.lowerBound / 100))
                        ForEach([band.lowerBound, band.upperBound], id: \.self) { edge in
                            Rectangle().fill(palette.accent)
                                .frame(width: 2, height: 15)
                                .offset(x: min(max(0, width * CGFloat(edge / 100) - 1), max(0, width - 2)))
                        }
                    }
                    if let moisture, (0...100).contains(moisture) {
                        Circle().fill(palette.surface)
                            .overlay { Circle().strokeBorder(palette.primary, lineWidth: 3) }
                            .frame(width: 16, height: 16)
                            .offset(x: max(0, width - 16) * CGFloat(moisture / 100))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: moisture)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1, y: 1)
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            if let band {
                Text("启动 ≤ \(band.lowerBound.formatted(.number.precision(.fractionLength(0...1))))% · 停止 ≥ \(band.upperBound.formatted(.number.precision(.fractionLength(0...1))))%")
                    .font(.caption).foregroundStyle(palette.secondary)
            } else {
                Text("阈值尚未同步").font(.caption).foregroundStyle(palette.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("养护状态")
        .accessibilityValue(accessibleValue)
    }
    private var accessibleValue: String {
        let current = moisture.map { "当前湿度 \($0.formatted(.number.precision(.fractionLength(0...1))))%" } ?? "当前湿度未知"
        guard let band else { return current + "，阈值尚未同步" }
        return current + "，启动阈值 \(band.lowerBound)%，停止阈值 \(band.upperBound)%"
    }
}
