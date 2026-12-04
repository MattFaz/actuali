import SwiftUI

/// What a category's Available amount signals in the Budget tab. The app
/// works it out and the widgets draw it with the same system color, so dark
/// mode and Increase Contrast apply there as they do in the app.
enum CategoryBalanceTone: String, Codable {
    /// Below zero.
    case overspent
    /// Below its goal, with goal templates on.
    case warning
    /// Money left, or its goal reached.
    case positive
    /// Exactly zero, with no goal deciding.
    case muted

    /// Neutral when balances are hidden, in the app and on the widgets
    /// alike, so the color can't give away what the mask hides.
    func color(hidden: Bool) -> Color {
        if hidden {
            return .primary
        }
        switch self {
        case .overspent: return .red
        case .warning: return .orange
        case .positive: return .green
        case .muted: return .secondary
        }
    }
}

extension WidgetCategoryBalance {
    /// The Budget tab's color for the amount. The widgets keep no rule of
    /// their own for it, so a snapshot without a tone (written before an
    /// update, until the app's next refresh) shows the amount without color.
    func availableColor(hidden: Bool) -> Color {
        amountTone?.color(hidden: hidden) ?? .primary
    }
}
