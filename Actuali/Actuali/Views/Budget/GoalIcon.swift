import SwiftUI

extension EnvironmentValues {
    /// The symbol for each category that has a target, keyed by category id.
    @Entry var targetSymbols: [String: String] = [:]
}

/// The icon beside a category's balance: how far a saved goal is, or what kind of target it has.
struct GoalBadge {
    let symbol: String
    let label: LocalizedStringResource

    var icon: some View {
        Image(systemName: symbol)
            .accessibilityLabel(Text(label))
    }

    static func make(for category: CategoryBudget, targetSymbol: String?, isMasked: Bool = false) -> GoalBadge? {
        // A saved balance goal shows how far it is funded.
        if !isMasked, category.longGoal, let goal = category.goal {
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
        if let badge = budgetStore.goalBadge(for: category, targetSymbol: targetSymbols[category.categoryId]) {
            badge.icon.font(.caption)
        }
    }
}

extension BudgetStore {
    func goalBadge(for category: CategoryBudget, targetSymbol: String?) -> GoalBadge? {
        guard showGoalIcons, goalTemplatesEnabled else { return nil }
        return GoalBadge.make(for: category, targetSymbol: targetSymbol, isMasked: hideBalances)
    }
}
