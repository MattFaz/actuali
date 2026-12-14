import SwiftUI

extension EnvironmentValues {
    /// The symbol for each category that has a target, keyed by category id.
    @Entry var targetSymbols: [String: String] = [:]
}

/// The icon beside a category's balance: how far a saved goal is, or what kind of target it has.
struct GoalBadge: Equatable {
    let symbol: String
    let label: LocalizedStringResource

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.symbol == rhs.symbol && lhs.label.key == rhs.label.key
    }

    static func make(for category: CategoryBudget, targetSymbol: String?) -> GoalBadge? {
        // A saved balance goal shows how far it is funded.
        if category.longGoal, let goal = category.goal {
            if category.available >= goal {
                return GoalBadge(symbol: "checkmark.circle", label: "Goal reached")
            }
            if category.available > 0 {
                return GoalBadge(symbol: "circle.lefthalf.filled", label: "Goal in progress")
            }
            return GoalBadge(symbol: "circle", label: "Goal not started")
        }
        if let targetSymbol {
            return GoalBadge(symbol: targetSymbol, label: "Has a target")
        }
        return category.goal == nil ? nil : GoalBadge(symbol: "target", label: "Has a target")
    }
}

struct GoalIcon: View {
    let category: CategoryBudget
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.targetSymbols) private var targetSymbols

    var body: some View {
        if budgetStore.showBalancePills, budgetStore.showGoalIcons, budgetStore.goalTemplatesEnabled,
           let badge = GoalBadge.make(for: category, targetSymbol: targetSymbols[category.categoryId]) {
            Image(systemName: badge.symbol)
                .font(.caption)
                .accessibilityLabel(Text(badge.label))
        }
    }
}
