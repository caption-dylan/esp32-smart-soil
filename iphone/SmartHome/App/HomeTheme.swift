import SwiftUI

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
