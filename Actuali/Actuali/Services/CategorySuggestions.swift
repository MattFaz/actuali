import Foundation

/// Read-only suggestions keyed by uncategorized transaction ID. No provider or prompt.
enum CategorySuggestions {
    private struct Match: Hashable {
        let merchant: String
        let outflow: Bool
        /// Empty groups all purchases. A repeated note can distinguish uses of a mixed merchant.
        var notes = ""

        init?(_ transaction: Transaction) {
            let name = transaction.payeeName ?? transaction.importedPayee ?? ""
            merchant = MerchantNormalizer.normalize(name).lowercased()
            guard !merchant.isEmpty else { return nil }
            outflow = transaction.isOutflow
        }
    }

    private struct Evidence {
        var firstPurchase: String?
        var repeated = false
        var category: String?

        mutating func record(_ id: String, purchase: String) {
            if firstPurchase == nil {
                firstPurchase = purchase
                category = id
            }
            if category != id {
                category = nil
            }
            if purchase != firstPurchase {
                repeated = true
            }
        }

        var suggestion: String? {
            repeated ? category : nil
        }
    }

    private static func notes(_ row: Transaction) -> String {
        guard let notes = row.notes else { return "" }
        return PurchaseNote(notes).userText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    @concurrent
    static func suggest(
        for transactions: [Transaction], history: [Transaction], groups: [CategoryGroup],
        accountIds: Set<String>, rules: [Rule], context: RuleContext
    ) async -> [String: Category] {
        let categories = groups.filter { !$0.hidden }.flatMap(\.categories).filter { !$0.hidden }
        let visible = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        func eligible(_ row: Transaction) -> Bool {
            accountIds.contains(row.accountId) && !context.offBudgetAccountIds.contains(row.accountId)
                && !row.tombstone && !row.isParent
                && row.transferId == nil && row.transferAcct == nil && row.amount != 0
        }

        let targets = transactions.filter { $0.categoryId == nil && eligible($0) }
        let merchants = Set(targets.compactMap(Match.init))
        var evidence: [Match: Evidence] = [:]
        for row in history where eligible(row) {
            guard let id = row.categoryId, var key = Match(row), merchants.contains(key) else { continue }
            evidence[key, default: Evidence()].record(id, purchase: row.parentId ?? row.id)
            key.notes = notes(row)
            if !key.notes.isEmpty {
                evidence[key, default: Evidence()].record(id, purchase: row.parentId ?? row.id)
            }
        }

        var results: [String: Category] = [:]
        for row in targets {
            let result = RulesEngine.apply(row, rules: rules, context: context)
            guard !result.isDeleted else { continue }
            if result.matchedCategoryAction {
                results[row.id] = result.transaction.categoryId.flatMap { visible[$0] }
                continue
            }
            guard result.pendingPayeeName == nil, result.transaction.payeeId == row.payeeId,
                  var key = Match(row) else { continue }
            let merchant = evidence[key]?.suggestion
            key.notes = notes(row)
            if let id = evidence[key]?.suggestion ?? merchant {
                results[row.id] = visible[id]
            }
        }
        return results
    }
}
