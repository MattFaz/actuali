import Foundation

/// The budget's data as the AI features may see it. Each kind here is read
/// only when an `AIContext` is allowed to carry it.
extension BudgetStore: AIBudgetData {
    func aiCategories() -> [AICategory] {
        AICategory.spendable(in: categoryGroups)
    }

    func aiAccounts() -> [AINamedItem] {
        accounts.filter { !$0.closed }.map { AINamedItem(id: $0.id, name: $0.name) }
    }

    func aiPayees(for description: String) -> [String] {
        // Limit the prompt to likely merchants in large budgets.
        let names = payees.filter { !$0.tombstone && $0.transferAccountId == nil }.map(\.name)
        guard names.count > 30 else { return names }
        let words = description.lowercased().split { !$0.isLetter }.filter { $0.count >= 3 }
        return Array(names.lazy.filter { name in
            words.contains { name.localizedStandardContains(String($0.prefix(3))) }
        }.prefix(30))
    }
}
