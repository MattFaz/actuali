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
        Self.entryPayees(payees, for: description)
    }

    nonisolated static func entryPayees(_ payees: [Payee], for description: String) -> [String] {
        let names = payees.filter { !$0.tombstone && $0.transferAccountId == nil && !$0.name.isEmpty }.map(\.name)
        guard names.count > 30 else { return names }
        // ponytail: cap at 30 names and use three-letter prefixes for typos.
        // Add a search index if scanning the payee list becomes expensive.
        let words = Set<Substring>(description.lowercased().split { !$0.isLetter }.filter { $0.count >= 3 })
        let prefixes = Set(words.map { $0.prefix(3) })
        let ranked = names.compactMap { name -> (name: String, score: Int)? in
            if description.localizedStandardContains(name) {
                return (name, 10000 + name.count)
            }
            let parts = Set<Substring>(name.lowercased().split { !$0.isLetter })
            let exact = parts.intersection(words).count
            let partial = parts.contains { prefixes.contains($0.prefix(3)) }
            guard exact > 0 || partial else { return nil }
            return (name, exact)
        }
        return ranked.sorted { $0.score > $1.score }.prefix(30).map(\.name)
    }
}
