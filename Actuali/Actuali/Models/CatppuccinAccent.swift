import SwiftUI
import UIKit

/// The 14 Catppuccin accents, as Actua on Android offers them: Latte in light
/// mode, Mocha in dark mode (the pastel Mocha tones don't read on white).
enum CatppuccinAccent: String, CaseIterable, Identifiable {
    case rosewater, flamingo, pink, mauve, red, maroon, peach, yellow, green, teal, sky, sapphire, blue, lavender

    static let defaultsKey = "accentColor"

    var id: String {
        rawValue
    }

    /// Catppuccin's own name for the color, a proper noun that stays untranslated.
    var name: String {
        rawValue.capitalized
    }

    private var hex: (latte: UInt32, mocha: UInt32) {
        switch self {
        case .rosewater: (0xDC8A78, 0xF5E0DC)
        case .flamingo: (0xDD7878, 0xF2CDCD)
        case .pink: (0xEA76CB, 0xF5C2E7)
        case .mauve: (0x8839EF, 0xCBA6F7)
        case .red: (0xD20F39, 0xF38BA8)
        case .maroon: (0xE64553, 0xEBA0AC)
        case .peach: (0xFE640B, 0xFAB387)
        case .yellow: (0xDF8E1D, 0xF9E2AF)
        case .green: (0x40A02B, 0xA6E3A1)
        case .teal: (0x179299, 0x94E2D5)
        case .sky: (0x04A5E5, 0x89DCEB)
        case .sapphire: (0x209FB5, 0x74C7EC)
        case .blue: (0x1E66F5, 0x89B4FA)
        case .lavender: (0x7287FD, 0xB4BEFE)
        }
    }

    private static func ui(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }

    /// Follows light and dark mode, including the app's own Appearance setting.
    var uiColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? Self.ui(hex.mocha) : Self.ui(hex.latte) }
    }

    var color: Color {
        Color(uiColor: uiColor)
    }

    /// Text on a filled accent: white on the saturated Latte tones, Mocha's
    /// base on its pastel ones.
    var onAccentUIColor: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? Self.ui(0x1E1E2E) : .white }
    }

    /// The saved choice, for UIKit views (the amount keypad) that are built
    /// outside SwiftUI's tint; nil keeps the app's own accent.
    static var persisted: CatppuccinAccent? {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(CatppuccinAccent.init(rawValue:))
    }
}
