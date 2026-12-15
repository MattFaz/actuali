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

    func aiPayees(for description: String, feature: AIFeature) -> [String] {
        Self.entryPayees(payees, for: description, feature: feature)
    }

    nonisolated static func entryPayees(_ payees: [Payee], for description: String, feature: AIFeature = .transactionEntry) -> [String] {
        let names = payees.filter { !$0.tombstone && $0.transferAccountId == nil && !$0.name.isEmpty }.map(\.name)
        let cleanup = feature == .payeeCleanup
        let eligible = cleanup ? names.filter { $0.count <= 100 && $0.caseInsensitiveCompare(description) != .orderedSame } : names
        guard eligible.count > 30 else { return eligible }
        // ponytail: cap at 30 names and use three-letter prefixes for typos.
        // Add a search index if scanning the payee list becomes expensive.
        let words = Set<Substring>(description.lowercased().split { !$0.isLetter }.filter { $0.count >= 3 })
        let prefixes = Set(words.map { $0.prefix(3) })
        // Bank labels often drop vowels (AMZN). Keep unrelated names as a last
        // resort for the model when the label shares no recognizable words.
        func consonants(_ word: Substring) -> String {
            String(word.filter { !"aeiou".contains($0) })
        }
        let abbreviations = cleanup ? Set(words.map(consonants).filter { $0.count >= 3 }) : []
        let ranked = eligible.compactMap { name -> (name: String, score: Int)? in
            if description.localizedStandardContains(name) {
                return (name, 10000 + name.count)
            }
            let parts = Set<Substring>(name.lowercased().split { !$0.isLetter })
            let exact = parts.intersection(words).count
            let partial = parts.contains { prefixes.contains($0.prefix(3)) }
            if cleanup, exact == 0 {
                if parts.contains(where: { abbreviations.contains(consonants($0)) }) {
                    return (name, 1)
                }
                return (name, partial ? 0 : -1)
            }
            guard exact > 0 || partial else { return nil }
            return (name, exact)
        }
        return ranked.sorted { $0.score > $1.score }.prefix(30).map(\.name)
    }
}
