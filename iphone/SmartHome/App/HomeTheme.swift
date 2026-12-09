import SwiftUI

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

// Animation is isolated from the button and the surrounding device card.
struct WateringStatusIcon: View {
    let running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !running || reduceMotion)) { timeline in
            ZStack(alignment: .leading) {
                Image(systemName: running ? "drop.fill" : "drop")
                    .frame(width: 14, height: 22)
                if running && !reduceMotion {
                    let phase = timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1.2) / 1.2
                    ForEach(0..<2, id: \.self) { index in
                        let position = (phase + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                        Image(systemName: "drop.fill")
                            .font(.system(size: 7))
                            .offset(x: 16, y: CGFloat(position * 15 - 7.5))
                            .opacity(sin(position * .pi))
                    }
                }
            }
            .frame(width: 25, height: 24, alignment: .leading)
            .clipped()
        }
        .accessibilityHidden(true)
    }
}

struct WateringActionLabel: View {
    let title: String
    let symbol: String
    let busy: Bool

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                DeferredRequestSpinner(busy: busy, placeholderSymbol: symbol)
            }
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            Text(title)
        }
        .font(.body.weight(.medium))
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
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
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let active = enabled || waiting
        configuration.label
            .foregroundStyle(filled && active ? Color(uiColor: .systemBackground) : active ? tint : .secondary)
            .padding(.horizontal, 12)
            .background(filled && active ? tint : tint.opacity(active ? 0.10 : 0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(active ? 0.35 : 0.12), lineWidth: 1) }
            .transaction { $0.animation = nil }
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

// Show only meaningful feedback: an idle pump needs no placeholder rows.
struct CompactWateringFeedback: View {
    let reason: String?
    let message: String?
    let reasonColor: Color
    let messageColor: Color
    var reasonID: String

    var body: some View {
        if reason != nil || message != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let reason {
                    Label(reason, systemImage: "lock.shield")
                        .foregroundStyle(reasonColor)
                        .accessibilityIdentifier(reasonID)
                }
                if let message {
                    Text(message).foregroundStyle(messageColor)
                        .accessibilityIdentifier("commandFeedback")
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
        }
    }
}
