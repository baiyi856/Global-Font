import SwiftUI

enum FontTheme {
    static let background = adaptive(light: 0xF4F0E9, dark: 0x171513)
    static let surface = adaptive(light: 0xFCFAF6, dark: 0x211E1B)
    static let ink = adaptive(light: 0x292622, dark: 0xF3EEE7)
    static let secondaryInk = adaptive(light: 0x6F6961, dark: 0xBDB5AB)
    static let tertiaryInk = adaptive(light: 0x999087, dark: 0x8C847B)
    static let accent = adaptive(light: 0xA45F47, dark: 0xD28A70)
    static let accentSoft = adaptive(light: 0xEEE0D8, dark: 0x3B2922)
    static let success = adaptive(light: 0x52705D, dark: 0x8FB29B)
    static let successSoft = adaptive(light: 0xE5ECE6, dark: 0x243229)
    static let danger = adaptive(light: 0xA34D48, dark: 0xE08A83)
    static let border = adaptive(light: 0xDDD6CD, dark: 0x3B3631)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

struct PressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
