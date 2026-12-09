import Foundation

/// The budget's data as the AI features may see it. Each kind here is read
/// only when an `AIContext` is allowed to carry it.
extension BudgetStore: AIBudgetData {
    func aiCategories() -> [AICategory] {
        AICategory.spendable(in: categoryGroups)
    }
}
