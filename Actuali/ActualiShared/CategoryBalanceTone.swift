import SwiftUI

/// What a category's Available amount signals in the Budget tab. The app
/// works it out and the widgets draw it with the same status color, so dark
/// mode and Increase Contrast apply there as they do in the app.
enum CategoryBalanceTone: String, Codable {
    /// Below zero.
    case overspent
    /// Below its goal, with goal templates on.
    case warning
    /// Funded past its goal.
    case overfunded
    /// Money left, or its goal reached.
    case positive
    /// Exactly zero, with no goal deciding.
    case muted

    /// The tone from the amount alone: the Budget tab's rule for a category
    /// without a goal. The app's `balanceTone` ends in it, and the widgets
    /// fall back to it when a snapshot carries no tone.
    init(available: Int) {
        self = available < 0 ? .overspent : available == 0 ? .muted : .positive
    }

    /// Neutral when balances are hidden, in the app and on the widgets
    /// alike, so the color can't give away what the mask hides.
    func color(hidden: Bool, custom: CategoryStatusDotColorComponents? = nil) -> Color {
        if hidden {
            return .primary
        }
        switch self {
        case .overspent: return CategoryProgressState.overspent.color(custom: custom)
        case .warning: return CategoryProgressState.goalInProgress.color(custom: custom)
        case .overfunded: return CategoryProgressState.goalOverfunded.color(custom: custom)
        case .positive: return CategoryProgressState.funded.color(custom: custom)
        case .muted: return .secondary
        }
    }
}

extension WidgetCategoryBalance {
    /// The Budget tab's color for the amount, from the tone the app sends. A
    /// snapshot without one (written before an update, until the app's next
    /// refresh, which can take days with Background App Refresh off) and the
    /// gallery samples and previews use the no-goal rule, so an overspent
    /// amount stays red in the meantime.
    func availableColor(hidden: Bool) -> Color {
        (amountTone ?? CategoryBalanceTone(available: available)).color(hidden: hidden, custom: amountColor)
    }
}
