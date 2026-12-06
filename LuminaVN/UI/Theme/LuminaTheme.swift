import SwiftUI

enum LuminaTheme {
    static let background = Color(red: 0.06, green: 0.07, blue: 0.11)
    static let surface = Color(red: 0.11, green: 0.13, blue: 0.20)
    static let surfaceElevated = Color(red: 0.15, green: 0.17, blue: 0.26)
    static let accent = Color(red: 0.49, green: 0.52, blue: 0.98)
    static let accentSoft = Color(red: 0.49, green: 0.52, blue: 0.98).opacity(0.18)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.68)
    static let border = Color.white.opacity(0.10)
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            r = (int >> 16) & 0xFF
            g = (int >> 8) & 0xFF
            b = int & 0xFF
        default:
            r = 0; g = 0; b = 0
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }
}
