import SwiftUI
import UIKit

// MARK: - Hex initializer
extension Color {
    init(hex: UInt, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

// MARK: - Adaptive color helper
extension Color {
    static func adaptive(dark: Color, light: Color) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(dark)
                : UIColor(light)
        })
    }
}

// MARK: - Dark palette (charcoal)
extension Color {
    enum Dark {
        static let surface = Color(hex: 0x18191B) // LaunchBackground has the same colour.
        static let surfaceContainer = Color(hex: 0x26272A)
        static let onPrimary = Color(hex: 0x18191B)
        static let onSurface = Color(hex: 0xE4E5E7)
        static let onSurfaceVariant = Color(hex: 0x9A9CA1)
        static let outlineVariant = Color(hex: 0x37393D)
        static let tertiary = Color(hex: 0xFFB783)
    }
}

// MARK: - Light palette (derived from design system + SwiftUI conventions)
extension Color {
    enum Light {
        static let surface = Color(hex: 0xF5F6FA)
        static let surfaceContainerHigh = Color(hex: 0xE6E7F0)
        static let onPrimary = Color(hex: 0xFFFFFF)
        static let onSurface = Color(hex: 0x1A1C2E)
        static let onSurfaceVariant = Color(hex: 0x5C607A)
        static let outlineVariant = Color(hex: 0xDCDDE8)
        static let tertiary = Color(hex: 0xA64B12)
    }
}

// MARK: - Resolved adaptive tokens (use these in views)
extension Color {
    static var surface: Color { adaptive(dark: Dark.surface, light: Light.surface) }
    /// A soft box on the page. The light theme needs the darker shade to be visible.
    static var panel: Color { adaptive(dark: Dark.surfaceContainer, light: Light.surfaceContainerHigh) }
    static var onSurface: Color { adaptive(dark: Dark.onSurface, light: Light.onSurface) }
    static var onSurfaceVariant: Color { adaptive(dark: Dark.onSurfaceVariant, light: Light.onSurfaceVariant) }
    static var outlineVariant: Color { adaptive(dark: Dark.outlineVariant, light: Light.outlineVariant) }
    static var onAccent: Color { adaptive(dark: Dark.onPrimary, light: Light.onPrimary) }
    static var tertiaryAccent: Color { adaptive(dark: Dark.tertiary, light: Light.tertiary) }
}

// MARK: - Text styles
/// Every text style in the app: one font in three sizes, and a fixed-width one for code.
enum TextStyle {
    case title, heading, body, small, code

    var font: Font {
        switch self {
        case .title: .title3.weight(.semibold)
        case .heading: .body.weight(.semibold)
        case .body: .body
        case .small: .footnote
        case .code: .footnote.monospaced()
        }
    }
}

extension View {
    /// Small text is grey unless a colour is given.
    func textStyle(_ style: TextStyle, _ color: Color? = nil) -> some View {
        font(style.font).foregroundStyle(color ?? (style == .small ? .onSurfaceVariant : .onSurface))
    }
}

// MARK: - Layout constants
enum DesignTokens {
    static let cornerRadius: CGFloat = 16
    static let lineSpacing: CGFloat = 5
    static let sectionSpacing: CGFloat = 24
    static let pagePadding: CGFloat = 24
    static let pageTop: CGFloat = 4 // The header already leaves space below its buttons.
}

// MARK: - Time formatting
extension TimeInterval {
    /// Format as "M:SS" (e.g. "1:30", "12:05")
    var mmss: String {
        let mins = Int(self) / 60
        let secs = Int(self) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// Use the app icon artwork consistently inside the app.
struct PulseMark: View {
    var size: CGFloat = 32

    var body: some View {
        Image("AppLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .accessibilityHidden(true)
    }
}
