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

struct WateringActionLabel: View {
    let title: String
    let running: Bool
    let busy: Bool
    let reason: String?
    let cooldownDeadline: Date?
    let feedback: HomeActionFeedback?

    private var symbol: String {
        running ? "stop.circle" : reason != nil ? "lock.shield" : "drop"
    }

    private var normalTitle: String {
        if running { return "浇水中 · 停止" }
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
        // A nil blocking reason means the device can accept a new start;
        // historical receipt feedback must not replace the active button title.
        case .accepted, .confirmed, .uncertain: return title
        case .rejected: return title + " · 上次未执行"
        default: return busy ? "正在处理" : title
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            DeferredRequestSpinner(busy: busy, placeholderSymbol: symbol)
                .frame(width: 24, height: 24)
            // Only the text has a one-second timeline; no polling or layout mutations.
            if !running, let cooldownDeadline, reason?.hasPrefix("安全冷却中") == true {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let remaining = Int(max(0, min(86400, cooldownDeadline.timeIntervalSince(timeline.date).rounded(.up))))
                    Text(remaining > 0 ? "安全冷却 · \(remaining) 秒" : "安全冷却 · 等待确认")
                        .monospacedDigit()
                }
            } else {
                Text(normalTitle)
            }
        }
        .font(.body.weight(.medium))
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

// Draw the entire rain field in a single Canvas. Its intrinsic size is
// supplied by the button background and it cannot intercept touches.
private struct WateringRainField: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0,
                                paused: reduceMotion || scenePhase != .active)) { timeline in
            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let period = max(1, size.height + 24)
                let time = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
                let columns = max(1, min(64, Int(size.width / 13) + 1))
                var near = Path()
                var far = Path()
                for index in 0..<columns {
                    let x = (CGFloat(index) + 0.5) * size.width / CGFloat(columns)
                    let fast = index.isMultiple(of: 2)
                    let speed = fast ? 80.0 : 52.0
                    let seed = CGFloat((index * 37) % 97) / 97 * period
                    let y = (CGFloat(time * speed) + seed).truncatingRemainder(dividingBy: period) - 12
                    let length: CGFloat = fast ? 11 : 6
                    if fast {
                        near.move(to: CGPoint(x: x, y: y))
                        near.addLine(to: CGPoint(x: x - 2, y: y + length))
                    } else {
                        far.move(to: CGPoint(x: x, y: y))
                        far.addLine(to: CGPoint(x: x - 1, y: y + length))
                    }
                }
                context.stroke(far, with: .color(color.opacity(0.12)), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                context.stroke(near, with: .color(color.opacity(0.25)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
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
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let active = enabled || waiting
        let foreground = filled && active ? Color(uiColor: .systemBackground) : active ? tint : .secondary
        configuration.label
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .background {
                ZStack {
                    filled && active ? tint : tint.opacity(active ? 0.10 : 0.04)
                    if running { WateringRainField(color: foreground) }
                }.clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(tint.opacity(active ? 0.35 : 0.12), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

struct ToolbarSaveLabel: View {
    let busy: Bool
    var body: some View {
        Text("保存")
            .fixedSize()
            .padding(.horizontal, 20)
            .overlay(alignment: .leading) {
                DeferredRequestSpinner(busy: busy).frame(width: 16, height: 16)
            }
        .accessibilityLabel("保存")
        .accessibilityValue(busy ? "正在保存" : "")
        .transaction { $0.animation = nil }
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
