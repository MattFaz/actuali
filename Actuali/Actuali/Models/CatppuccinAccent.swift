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
        case .rosewater: (0xdc8a78, 0xf5e0dc)
        case .flamingo: (0xdd7878, 0xf2cdcd)
        case .pink: (0xea76cb, 0xf5c2e7)
        case .mauve: (0x8839ef, 0xcba6f7)
        case .red: (0xd20f39, 0xf38ba8)
        case .maroon: (0xe64553, 0xeba0ac)
        case .peach: (0xfe640b, 0xfab387)
        case .yellow: (0xdf8e1d, 0xf9e2af)
        case .green: (0x40a02b, 0xa6e3a1)
        case .teal: (0x179299, 0x94e2d5)
        case .sky: (0x04a5e5, 0x89dceb)
        case .sapphire: (0x209fb5, 0x74c7ec)
        case .blue: (0x1e66f5, 0x89b4fa)
        case .lavender: (0x7287fd, 0xb4befe)
        }
    }

    private static func ui(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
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

    /// Only these three Latte fills reach 4.5:1 contrast with white.
    var onAccentUIColor: UIColor {
        UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return Self.ui(0x1e1e2e)
            }
            switch self {
            case .mauve, .red, .blue: return .white
            default: return .black
            }
        }
    }

    /// Text on a filled accent, for whichever accent is in use: white for the
    /// app's own.
    static var onPersistedAccent: Color {
        Color(uiColor: persisted?.onAccentUIColor ?? .white)
    }

    /// Catppuccin's Green or Red for a balance's sign, as Actua's Catppuccin
    /// themes do on Android: they match the theme and still read as money in
    /// and money out, whichever accent is chosen.
    static func balanceTint(negative: Bool) -> Color {
        (negative ? red : green).color
    }

    /// The same Green and Red for the budget statuses that mean on track or
    /// overspent; nil keeps a state's own hue (gray, amber, blue).
    static func statusTint(for state: CategoryProgressState) -> Color? {
        switch state {
        case .overspent: red.color
        case .funded, .spending, .goalReached: green.color
        case .unassigned, .spent, .goalInProgress, .goalOverfunded: nil
        }
    }

    /// The saved choice, for UIKit views (the amount keypad) that are built
    /// outside SwiftUI's tint; nil keeps the app's own accent.
    static var persisted: CatppuccinAccent? {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(CatppuccinAccent.init(rawValue:))
    }
}
