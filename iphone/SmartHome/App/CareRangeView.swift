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
            Text("Care Range · 养护状态尺").font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                let trackWidth = max(0, width - 16)
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.track).frame(height: 7).padding(.horizontal, 8)
                    if let band {
                        Capsule().fill(palette.accent.opacity(0.28))
                            .frame(width: max(1, trackWidth * CGFloat((band.upperBound - band.lowerBound) / 100)), height: 11)
                            .offset(x: 8 + trackWidth * CGFloat(band.lowerBound / 100))
                        ForEach(0..<2, id: \.self) { index in
                            let edge = index == 0 ? band.lowerBound : band.upperBound
                            Rectangle().fill(palette.accent)
                                .frame(width: 2, height: 15)
                                .offset(x: min(max(0, 7 + trackWidth * CGFloat(edge / 100)), max(0, width - 2)))
                        }
                    }
                    if let moisture, (0...100).contains(moisture) {
                        Circle().fill(palette.surface)
                            .overlay { Circle().strokeBorder(palette.primary, lineWidth: 3) }
                            .frame(width: 16, height: 16)
                            .offset(x: trackWidth * CGFloat(moisture / 100))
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
        return current + "，启动阈值 \(band.lowerBound.formatted(.number.precision(.fractionLength(0...1))))%，停止阈值 \(band.upperBound.formatted(.number.precision(.fractionLength(0...1))))%"
    }
}
