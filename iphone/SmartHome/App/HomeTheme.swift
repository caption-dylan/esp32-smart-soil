import SwiftUI
import SmartHomeCore

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let storageKey = "appAppearance.v1"
    var id: Self { self }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct HomePalette {
    let background: Color
    let surface: Color
    let primary: Color
    let secondary: Color
    let accent: Color
    let warning: Color
    let danger: Color
    let border: Color
    let track: Color

    init(scheme: ColorScheme, contrast: ColorSchemeContrast) {
        let dark = scheme == .dark
        let high = contrast == .increased
        background = Color(hex: dark ? 0x121713 : 0xEDEFE9)
        surface = Color(hex: dark ? 0x202822 : 0xFFFFFF)
        primary = Color(hex: dark ? 0xF0F4EF : 0x19251F)
        secondary = high ? primary : Color(hex: dark ? 0xACB9AF : 0x55615A)
        accent = Color(hex: dark ? 0x93CFAB : 0x27634D)
        warning = Color(hex: dark ? 0xE7BC80 : 0x87541C)
        danger = Color(hex: dark ? 0xF6A0A3 : 0xA32C32)
        border = high ? secondary : Color(hex: dark ? 0x526057 : 0xD0D9D0)
        track = high ? primary : Color(hex: dark ? 0x748477 : 0x808D83)
    }
}
private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}
struct HomeCardSurface: ViewModifier {
    let palette: HomePalette
    func body(content: Content) -> some View {
        content
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(palette.border, lineWidth: 1).allowsHitTesting(false) }
    }
}
struct HomePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .transaction { $0.animation = nil }
    }
}

// Status text stays static. The rain is rendered only inside the pump button.
struct WateringStatusIcon: View {
    let running: Bool
    var body: some View {
        Image(systemName: running ? "drop.fill" : "drop")
            .frame(width: 25, height: 24)
            .accessibilityHidden(true)
    }
}

// Manual duration is a local per-device preference, not the hardware safety limit.
// Anchor the same native confirmation to the watering button on every screen.
struct WateringConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let seconds: Int
    let onConfirm: (Int) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("开始浇水？", isPresented: $isPresented, titleVisibility: .visible) {
            Button("浇水 \(seconds) 秒") { onConfirm(seconds) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅发送一次限时指令，以设备上报的状态为准。")
        }
    }
}

enum ManualWaterDuration {
    private static func key(for id: String) -> String { "manualWaterDuration.v1." + id }

    static func saved(for id: String) -> Int {
        let value = UserDefaults.standard.integer(forKey: key(for: id))
        return value > 0 ? min(30, value) : 5
    }

    static func resolved(for id: String, maximum: Int) -> Int {
        min(saved(for: id), max(1, min(30, maximum)))
    }

    static func save(_ seconds: Int, for id: String) {
        UserDefaults.standard.set(max(1, min(30, seconds)), forKey: key(for: id))
    }
}

struct WateringActionLabel: View {
    let title: String
    let running: Bool
    let busy: Bool
    let reason: String?
    let cooldownDeadline: Date?
    let feedback: HomeActionFeedback?
    var reading: DeviceReading? = nil
    var stopFeedback: StopWateringFeedback? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var normalTitle: String {
        if running { return "浇水中" }
        if let reason {
            if reason.hasPrefix("安全冷却中") { return "安全冷却 · 等待确认" }
            switch reason {
            case "设备状态未更新，请刷新": return "状态未更新"
            case "上次指令结果待确认，请勿重复启动": return "指令待确认"
            case "配置结果待确认，请等待最新状态": return "配置待确认"
            case "设备异常，请检查设备": return "设备异常"
            case "安全状态未知，请刷新": return "安全状态未知"
            default: return reason
            }
        }
        switch feedback {
        case .accepted, .confirmed, .uncertain: return title
        case .rejected: return title + " · 上次未执行"
        default: return busy ? "正在处理" : title
        }
    }

    private var subtitle: String {
        if running { return "水泵正在运行" }
        if busy { return "等待设备确认" }
        if reason != nil { return "等待设备状态确认" }
        return "点击启动水泵"
    }

    private func clock(at date: Date) -> String {
        if running, let reading {
            let elapsed = max(0, date.timeIntervalSince(reading.observedAt))
            if let remaining = reading.state.properties["pumpRemainingSeconds"]?.double,
               remaining.isFinite, (0...30).contains(remaining) {
                return String(format: "%02ds", Int(max(0, remaining - elapsed).rounded(.up)))
            }
            if let seconds = reading.state.properties["pumpRunningSeconds"]?.double,
               seconds.isFinite, (0...86400).contains(seconds) {
                return String(format: "+%02ds", Int(min(86400, seconds + elapsed)))
            }
            return "—"
        }
        if let cooldownDeadline, reason?.hasPrefix("安全冷却中") == true {
            let remaining = Int(max(0, min(86400, cooldownDeadline.timeIntervalSince(date).rounded(.up))))
            return remaining > 0 ? "\(remaining)s" : "—"
        }
        return "›"
    }

    var body: some View {
        HStack(spacing: 12) {
            if running {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                        paused: reduceMotion || scenePhase != .active)) { timeline in
                    WateringImpeller(angle: reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1.05) / 1.05 * 360)
                }
                .frame(width: 38, height: 38)
            } else {
                DeferredRequestSpinner(busy: busy, placeholderSymbol: reason == nil ? "drop" : "lock.shield")
                    .font(.system(size: 30, weight: .regular))
                    .frame(width: 38, height: 38)
                    .overlay {
                        StopCompletionTail(feedback: stopFeedback) { progress, startedAt in
                            // Integrate a linearly decelerating angular velocity.
                            let base = startedAt.timeIntervalSinceReferenceDate
                                .truncatingRemainder(dividingBy: 1.05) / 1.05 * 360
                            let angle = base + (360 / 1.05) * 0.35 * (progress - progress * progress / 2)
                            WateringImpeller(angle: angle)
                                .foregroundStyle(.white)
                                .opacity(1 - progress)
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(normalTitle).font(.system(size: 16, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).opacity(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            if running || cooldownDeadline != nil && reason?.hasPrefix("安全冷却中") == true {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text(clock(at: timeline.date))
                        .font(.system(size: 23)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
            } else {
                Text("›").font(.system(size: 23))
            }
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity)
        .frame(height: 94)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

// V3.0 four-blade impeller, using the same normalized SVG geometry.
private struct WateringImpeller: View {
    let angle: Double
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 48
            var ctx = context
            ctx.scaleBy(x: scale, y: scale)
            let center = CGPoint(x: 24, y: 24)
            ctx.stroke(Path(ellipseIn: CGRect(x: 3, y: 3, width: 42, height: 42)),
                       with: .color(.white.opacity(0.5)), lineWidth: 1.4)
            ctx.stroke(Path(ellipseIn: CGRect(x: 6, y: 6, width: 36, height: 36)),
                       with: .color(.white.opacity(0.2)), lineWidth: 1)
            var blade = Path()
            blade.move(to: CGPoint(x: 24, y: 20))
            blade.addCurve(to: CGPoint(x: 26, y: 6), control1: CGPoint(x: 19, y: 15), control2: CGPoint(x: 21, y: 7))
            blade.addCurve(to: CGPoint(x: 29, y: 19), control1: CGPoint(x: 32, y: 5), control2: CGPoint(x: 34, y: 13))
            blade.addLine(to: CGPoint(x: 26, y: 23))
            blade.closeSubpath()
            for index in 0..<4 {
                var rotor = ctx
                rotor.translateBy(x: center.x, y: center.y)
                rotor.rotate(by: .degrees(angle + Double(index) * 90))
                rotor.translateBy(x: -center.x, y: -center.y)
                rotor.fill(blade, with: .color(.white))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: 19.5, y: 19.5, width: 9, height: 9)), with: .color(.white))
        }
        .accessibilityHidden(true)
    }
}

// V3.0: full-button rain, independently moving liquid layers and surface ripples.
private struct WateringRainField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private struct Drop {
        let x: Double
        let length: Double
        let duration: Double
        let phase: Double
    }
    private static let rain: [Drop] = makeRain()

    private static func makeRain() -> [Drop] {
        var drops: [Drop] = []
        drops.reserveCapacity(34)
        for i in 0..<34 {
            let index: Double = Double(i)
            let offset: Double = index * 37.1
            let x: Double = offset.truncatingRemainder(dividingBy: 105.0) / 100.0
            let length: Double = Double(8 + (i * 7) % 17)
            let duration: Double = 0.55 + Double(i % 7) * 0.12
            let phaseOffset: Double = index * 0.173
            let phase: Double = phaseOffset.truncatingRemainder(dividingBy: 1.5)
            drops.append(Drop(x: x, length: length, duration: duration, phase: phase))
        }
        return drops
    }

    private func wave(_ x: CGFloat, _ size: CGSize, _ t: Double, _ k: Int) -> CGFloat {
        let normalized = Double(x / size.width)
        let speed: Double = k == 1 ? 2.1 : -1.65
        let amplitude: Double = k == 1 ? 7.0 : 9.0
        let baseHeight: CGFloat = k == 1 ? 19 : 27
        let phase: Double = Double(k)
        let a: Double = sin(normalized * 7.5 + t * speed + phase) * amplitude
        let b: Double = sin(normalized * 15.0 - t * 1.8 + phase * 2.0) * 3.5
        let c: Double = sin(t * 1.4 + phase) * 3.0
        return size.height - baseHeight + CGFloat(a + b + c)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: reduceMotion || scenePhase != .active)) { timeline in
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                for d in Self.rain {
                    let p = (t + d.phase).truncatingRemainder(dividingBy: d.duration) / d.duration
                    let x = CGFloat(d.x) * size.width - CGFloat(22 * p)
                    let y = CGFloat(-d.length + p * (Double(size.height) + d.length))
                    let start = CGPoint(x: x, y: y)
                    let end = CGPoint(x: x - 4, y: y + CGFloat(d.length))
                    let opacity = min(1, min(p * 7, (1 - p) * 7)) * 0.72
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: end)
                    context.stroke(line, with: .linearGradient(
                        Gradient(colors: [.clear, Color(hex: 0xDBFFFF).opacity(opacity)]),
                        startPoint: start, endPoint: end), lineWidth: 1.3)
                }
                for k in 0..<2 {
                    var surface = Path()
                    surface.move(to: CGPoint(x: 0, y: wave(0, size, t, k)))
                    for x in stride(from: CGFloat(3), to: size.width, by: 3) {
                        surface.addLine(to: CGPoint(x: x, y: wave(x, size, t, k)))
                    }
                    surface.addLine(to: CGPoint(x: size.width, y: wave(size.width, size, t, k)))
                    var body = surface
                    body.addLine(to: CGPoint(x: size.width, y: size.height))
                    body.addLine(to: CGPoint(x: 0, y: size.height))
                    body.closeSubpath()
                    let colors = k == 1
                        ? [Color(hex: 0xB5F9FF).opacity(96.0 / 255), Color(hex: 0x45A8C0).opacity(120.0 / 255)]
                        : [Color(hex: 0x8EE3F0).opacity(82.0 / 255), Color(hex: 0x4CBACF).opacity(69.0 / 255)]
                    context.fill(body, with: .linearGradient(Gradient(colors: colors),
                        startPoint: CGPoint(x: 0, y: size.height - 42), endPoint: CGPoint(x: 0, y: size.height)))
                    context.stroke(surface, with: .color(k == 1
                        ? Color(hex: 0xD9FFFF).opacity(176.0 / 255)
                        : Color(hex: 0xB5F9FF).opacity(117.0 / 255)), lineWidth: 1.1)
                }
                for j in 0..<3 {
                    let p = (t * 0.8 + Double(j) * 0.37).truncatingRemainder(dividingBy: 1)
                    let x = size.width * CGFloat(0.21 + Double(j) * 0.29)
                    let y = wave(x, size, t, 1) + 3
                    let rx = CGFloat(2 + p * 19), ry = CGFloat(1 + p * 4)
                    context.stroke(Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)),
                                   with: .color(Color(hex: 0xE2FFFF).opacity((1 - p) * 0.45)), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Reserve the same trailing space in idle and running states. Never insert a
// separate progress row in a Form/List merely because a request is in flight.
struct RequestActionLabel: View {
    let title: String
    let busy: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            DeferredRequestSpinner(busy: busy)
                .frame(width: 22, height: 22)
            .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityValue(busy ? "正在处理" : "")
        .transaction { $0.animation = nil }
    }
}

// Suppress transient spinners on very fast requests without delaying completion.
struct DeferredRequestSpinner: View {
    let busy: Bool
    var placeholderSymbol: String? = nil
    @State private var visible = false
    var body: some View {
        ZStack {
            Color.clear
            if busy && visible { ProgressView().controlSize(.small) }
            else if let placeholderSymbol { Image(systemName: placeholderSymbol) }
        }
        .task(id: busy) {
            visible = false
            guard busy else { return }
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            if !Task.isCancelled { visible = true }
        }
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }
}

// Form actions keep their text color while waiting and avoid native row-selection flashes.
// Actual invalid/unavailable actions remain visibly disabled.
struct StableRequestButtonStyle: ButtonStyle {
    var busy = false
    var color: Color? = nil
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle((enabled || busy) ? (color ?? (configuration.role == .destructive ? .red : .accentColor)) : Color.secondary)
            .contentShape(Rectangle())
            .transaction { $0.animation = nil }
    }
}

struct StableWaterButtonStyle: ButtonStyle {
    let tint: Color
    let filled: Bool
    let waiting: Bool
    let running: Bool
    var stopFeedback: StopWateringFeedback? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled || waiting
        let shape = RoundedRectangle(cornerRadius: 22)
        let idleColors = scheme == .dark
            ? [Color(hex: 0x294B3D), Color(hex: 0x203B31)]
            : [Color(hex: 0xE4EFE8), Color(hex: 0xC6DFD1)]
        let colors = running
            ? [Color(hex: 0x298994), Color(hex: 0x176778), Color(hex: 0x22576B)]
            : active ? idleColors : [Color.secondary.opacity(0.13), Color.secondary.opacity(0.07)]
        let foreground: Color = running ? .white : active
            ? (scheme == .dark ? Color(hex: 0xC6DFD1) : Color(hex: 0x376751)) : .secondary
        return configuration.label
            .foregroundStyle(foreground)
            .background {
                ZStack {
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    if running {
                        RadialGradient(colors: [Color(hex: 0x93E3E4).opacity(79.0 / 255), .clear],
                                       center: UnitPoint(x: 0.18, y: 0), startRadius: 0, endRadius: 180)
                        WateringRainField()
                    } else {
                        StopCompletionTail(feedback: stopFeedback) { progress, _ in
                            ZStack {
                                LinearGradient(colors: [Color(hex: 0x298994), Color(hex: 0x176778), Color(hex: 0x22576B)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                WateringRainField()
                            }
                            .opacity(1 - progress)
                        }
                    }
                }
                .clipShape(shape)
                .shadow(color: running ? Color(hex: 0x22677C).opacity(0.19) : Color(hex: 0x35664E).opacity(0.09),
                        radius: running ? 7 : 5, x: 0, y: 3)
            }
            .overlay {
                shape.strokeBorder(.white.opacity(running ? 0.14 : 0.10), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

// Stop Motion 1.0. Read-only, timestamp-based animations; no animation
// completion callback is allowed to send a command or change device state.
private struct StopCompletionTail<Content: View>: View {
    let feedback: StopWateringFeedback?
    @ViewBuilder let content: (Double, Date) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var expired: Date?
    private let duration = 0.35

    var body: some View {
        Group {
            if !reduceMotion, scenePhase == .active,
               let feedback, feedback.phase == .confirmed, expired != feedback.changedAt,
               Date().timeIntervalSince(feedback.changedAt) < duration {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let progress = min(1, max(0, timeline.date.timeIntervalSince(feedback.changedAt) / duration))
                    content(progress, feedback.changedAt)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: feedback) {
            guard let feedback, feedback.phase == .confirmed else { return }
            let remaining = max(0, duration - Date().timeIntervalSince(feedback.changedAt))
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            expired = feedback.changedAt
        }
    }
}

struct StopWateringButton: View {
    let palette: HomePalette
    let feedback: StopWateringFeedback?
    let allowed: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var expiredCompletion: Date?

    private var phase: StopWateringPhase? {
        guard let feedback else { return nil }
        if feedback.phase == .confirmed,
           (expiredCompletion == feedback.changedAt ||
            Date().timeIntervalSince(feedback.changedAt) >= 1.2) { return nil }
        return feedback.phase
    }

    private var title: String {
        switch phase {
        case .stopping: return "正在停止…"
        case .confirmed: return "已停止"
        case .rejected: return allowed ? "停止失败 · 重试" : "停止失败"
        case .uncertain: return "停止结果待确认"
        case nil: return "关闭浇水"
        }
    }

    private var tint: Color {
        switch phase {
        case .confirmed: return palette.accent
        case .uncertain: return palette.warning
        case .stopping, .rejected: return palette.danger
        case nil: return allowed ? palette.danger : palette.secondary
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                if phase == .stopping || phase == .confirmed {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                            paused: reduceMotion || scenePhase != .active)) { timeline in
                        let elapsed = max(0, timeline.date.timeIntervalSince(feedback?.changedAt ?? timeline.date))
                        motionLabel(elapsed: reduceMotion ? 0.35 : elapsed)
                    }
                } else {
                    motionLabel(elapsed: 0)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!allowed || phase == .stopping || phase == .confirmed)
        .accessibilityLabel(title)
        .transaction { $0.animation = nil }
        .task(id: feedback) {
            guard let feedback, feedback.phase == .confirmed else { return }
            let remaining = max(0, 1.2 - Date().timeIntervalSince(feedback.changedAt))
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            expiredCompletion = feedback.changedAt
        }
    }

    private func motionLabel(elapsed: Double) -> some View {
        let waiting = phase == .stopping
        let confirmed = phase == .confirmed
        let travel = elapsed.truncatingRemainder(dividingBy: 1.1) / 1.1
        let press = waiting && !reduceMotion && elapsed < 0.18
            ? 1 - 0.12 * sin(Double.pi * elapsed / 0.18) : 1
        let success = reduceMotion ? 1 : min(1, elapsed / 0.30)
        return HStack(spacing: 8) {
            ZStack {
                if waiting {
                    Circle().stroke(tint.opacity(0.18), lineWidth: 1.7)
                    Circle().trim(from: 0, to: 0.70)
                        .stroke(tint, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                        .rotationEffect(.degrees(reduceMotion ? -90 : travel * 360 - 90))
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(tint)
                        .frame(width: 8, height: 8)
                        .scaleEffect(press)
                } else if confirmed {
                    Circle().stroke(tint, lineWidth: 1.7)
                    Path { path in
                        path.move(to: CGPoint(x: 5, y: 10))
                        path.addLine(to: CGPoint(x: 9, y: 14))
                        path.addLine(to: CGPoint(x: 16, y: 6))
                    }
                    .trimmedPath(from: 0, to: success)
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                } else {
                    Image(systemName: phase == .uncertain ? "exclamationmark.circle" :
                          phase == .rejected ? "arrow.clockwise" : "stop.circle")
                        .font(.system(size: 19, weight: .medium))
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background {
            ZStack {
                // Keep the control geometry stable and animate only its contents.
                RoundedRectangle(cornerRadius: 12)
                    .fill(tint.opacity(allowed || phase != nil ? 0.11 : 0.06))
                if waiting && !reduceMotion {
                    LinearGradient(colors: [.clear, tint.opacity(0.13), .clear],
                                   startPoint: UnitPoint(x: travel - 0.6, y: 0),
                                   endPoint: UnitPoint(x: travel + 0.6, y: 1))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

// Match the management toolbar's plus button: the system determines its
// shape, size, material and hit target. Do not add a second circular surface.
struct SheetActionLabel: View {
    let title: String
    let symbol: String
    var busy = false

    @ViewBuilder var body: some View {
        if busy {
            ProgressView().controlSize(.small)
                .accessibilityLabel(title)
                .accessibilityValue("正在处理")
        } else {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        }
    }
}

struct ToolbarSaveLabel: View {
    let busy: Bool
    var body: some View {
        SheetActionLabel(title: "保存", symbol: "checkmark", busy: busy)
            .accessibilityValue(busy ? "正在保存" : "")
    }
}



// Use the same surfaces for native lists/forms and the home cards.
// Keep List's native swipe gestures instead of overlaying custom drag gestures.
struct StudioListTheme: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let palette = HomePalette(scheme: scheme, contrast: contrast)
        content
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .tint(palette.accent)
    }
}

struct StudioRowTheme: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let palette = HomePalette(scheme: scheme, contrast: contrast)
        content
            .listRowBackground(palette.surface)
            .listRowSeparatorTint(palette.border)
    }
}

struct StudioCompactSheet: ViewModifier {
    let height: CGFloat?
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let initial: PresentationDetent = height.map { .height($0) } ?? .medium
        content
            .presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [initial, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(HomePalette(scheme: scheme, contrast: contrast).background)
    }
}
