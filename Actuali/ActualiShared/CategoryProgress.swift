import SwiftUI

/// A compact, mode-neutral description of where a category stands, as the
/// Budget tab's status dot and progress bar show it. Views translate it into
/// envelope or tracking language as needed. Shared with the widgets, which
/// draw the same bar.
enum CategoryProgressState: String, CaseIterable, Hashable, Codable {
    case unassigned
    case funded
    case spending
    case spent
    case overspent
    /// The goal states are for categories whose bar measures the balance
    /// against a target instead of spending (`CategoryBudget.usesGoalProgress`).
    case goalInProgress
    case goalReached
    case goalOverfunded

    /// The status color when the user hasn't picked their own. The hues are
    /// Actua's on Android, light then dark: red for overspent, gray for
    /// spent and unassigned, green for funded, partly spent and a reached
    /// goal, amber for a goal in progress, blue for one funded past its target.
    var tint: Color {
        switch self {
        case .overspent: Self.red
        case .spent, .unassigned: Self.gray
        case .spending, .funded, .goalReached: Self.green
        case .goalInProgress: Self.amber
        case .goalOverfunded: Self.blue
        }
    }

    private static let red = Color(light: 0xE0201A, dark: 0xEF4444)
    private static let gray = Color(light: 0x6B7280, dark: 0x9CA3AF)
    private static let green = Color(light: 0x16A34A, dark: 0x4ADE80)
    private static let amber = Color(light: 0xD97706, dark: 0xFBBF24)
    private static let blue = Color(light: 0x0284C7, dark: 0x38BDF8)

    /// The status color: the user's pick in the Budget view options, or the
    /// tint. One rule for the Budget tab and the widgets.
    func color(custom: CategoryStatusDotColorComponents?) -> Color {
        custom?.color ?? tint
    }

    /// The bar's track behind a fill in `status`, in the Budget tab and the
    /// widgets alike. Inverted bars empty as money runs out, so the status
    /// color has to live in the track or an overspent row reads as a spent
    /// one. A goal bar fills as the target is funded, so it never inverts and
    /// its track stays neutral.
    func trackColor(status: Color, inverted: Bool) -> Color {
        switch self {
        case .goalInProgress, .goalReached, .goalOverfunded: Color(.systemFill)
        default: inverted || self == .funded ? status.opacity(0.25) : Color(.systemFill)
        }
    }
}

private extension Color {
    /// A color that follows the light or dark appearance, from 0xRRGGBB values.
    init(light: UInt32, dark: UInt32) {
        func ui(_ rgb: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((rgb >> 16) & 0xFF) / 255,
                green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255,
                alpha: 1
            )
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
}

/// A status color picked in the Budget view options. Colors persist as JSON
/// RGBA components in extended sRGB — exactly what `UIColor.getRed` returns
/// for any color a picker can produce, including out-of-sRGB-gamut Display
/// P3 picks (components outside 0...1 are legal).
struct CategoryStatusDotColorComponents: Codable, Equatable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    var isFinite: Bool {
        [red, green, blue, alpha].allSatisfy(\.isFinite)
    }

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

/// One category's Budget tab progress bar, worked out by the app from the
/// same `CategoryBudget` figures, so the widget draws what the row shows.
/// None with balances hidden, where the fill would show what the mask hides.
struct WidgetCategoryProgress: Codable, Equatable {
    /// The bar's fill, 0...1: `progressFraction(inverted:)`, the spent share
    /// or, with Inverse Progress Bars on, the share left.
    let fill: Double
    let state: CategoryProgressState
    /// What VoiceOver reads for the bar, in the app's words and language
    /// (`CategoryBudget.progressAccessibilityLabel`). nil in the gallery
    /// sample, whose bars VoiceOver skips.
    var accessibilityLabel: String?
}

/// What every category bar on a widget shares: the Budget tab's bar options.
struct WidgetProgressBarStyle: Equatable {
    /// Inverse Progress Bars. Each bar's fill already follows it; the track
    /// needs it too.
    var inverted = false
    /// The user's status colors, by CategoryProgressState raw value.
    var customColors: [String: CategoryStatusDotColorComponents] = [:]

    /// The Budget tab's color for `state`: the user's pick, or its tint.
    func color(for state: CategoryProgressState) -> Color {
        state.color(custom: customColors[state.rawValue])
    }
}
