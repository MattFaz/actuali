import Foundation

struct SmartInboxItem: Identifiable, Equatable {
    enum Suggestion: Equatable {
        case category(Category)
        case payee(Payee)
        case duplicate(Transaction)
        case priceRise(Transaction)
        case rule(Category)
    }

    let transaction: Transaction
    let suggestion: Suggestion
    var suggestedRule: Rule?

    var mergeCandidate: Transaction? {
        guard case .duplicate(let other) = suggestion,
              !transaction.reconciled, !other.reconciled,
              !transaction.isParent, !other.isParent,
              TransactionBulkEdit.canMerge(transaction, other) else { return nil }
        return other
    }

    var id: String {
        switch suggestion {
        case .category(let category): "category:\(transaction.id):\(category.id)"
        case .payee(let payee): "payee:\(transaction.id):\(payee.id)"
        case .duplicate(let other): "duplicate:" + [transaction.id, other.id].sorted().joined(separator: ":")
        case .priceRise(let previous): "rise:\(transaction.id):\(previous.id)"
        case .rule(let category): "rule:\(transaction.payeeId ?? ""):\(category.id)"
        }
    }

    static func dismissed(in budgetId: String, defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: "smartInbox.dismissed." + budgetId) ?? [])
    }

    func dismiss(in budgetId: String, defaults: UserDefaults = .standard) {
        let ids = Self.dismissed(in: budgetId, defaults: defaults).union([id])
        defaults.set(Array(ids), forKey: "smartInbox.dismissed." + budgetId)
    }

    var ruleDraft: Rule? {
        guard case .rule(let category) = suggestion else { return nil }
        if let suggestedRule {
            return suggestedRule
        }
        guard let payee = transaction.payeeId else { return nil }
        var rule = Rule.empty()
        rule.conditions = [.init(op: "is", field: "payee", value: .string(payee), options: nil)]
        rule.actions = [.init(op: "set", field: "category", value: .string(category.id), options: nil)]
        return rule
    }

    private struct Charge: Hashable {
        let account: String
        let payee: String
        let date: Int
        let amount: Int
    }

    static func suggestions(
        transactions: [Transaction], payees: [Payee], categories: [Category], rules: [Rule]?
    ) -> [Self] {
        let rows = transactions.filter {
            !$0.tombstone && !$0.isParent && $0.parentId == nil && $0.transferId == nil &&
                $0.transferAcct == nil && !$0.startingBalanceFlag && $0.amount < 0 && $0.amount != Int.min
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        let merchants = payees.filter { !$0.tombstone && $0.transferAccountId == nil }
        let names = Dictionary(grouping: merchants) { $0.name.lowercased() }
        let active = Set(merchants.map(\.id))
        var items: [Self] = []
        var charges: [Charge: Transaction] = [:]
        var history: [String: [Transaction]] = [:]
        var schedules: [String: [Transaction]] = [:]

        for row in rows {
            // Bank imports can create a payee named exactly like the raw description.
            if !row.reconciled, let raw = row.importedPayee,
               row.payeeId == nil || row.payeeName == raw,
               let matches = names[MerchantNormalizer.normalize(raw).lowercased()],
               matches.count == 1, let match = matches.first, !match.name.isEmpty,
               match.id != row.payeeId {
                items.append(Self(transaction: row, suggestion: .payee(match)))
                continue
            }
            guard let payee = row.payeeId, active.contains(payee) else { continue }
            let key = Charge(account: row.accountId, payee: payee, date: row.date, amount: row.amount)
            if let other = charges[key] {
                if !row.reconciled, !other.reconciled, TransactionBulkEdit.canMerge(row, other) {
                    items.append(Self(transaction: row, suggestion: .duplicate(other)))
                }
                continue
            }
            charges[key] = row
            history[payee, default: []].append(row)
            if let schedule = row.schedule {
                schedules[schedule, default: []].append(row)
            }
        }

        for (payee, purchases) in history {
            let categorized = purchases.filter { $0.categoryId != nil }
            guard categorized.count >= 2, let latest = categorized.first,
                  categorized.allSatisfy({ $0.categoryId == latest.categoryId }),
                  let category = categories.first(where: { $0.id == latest.categoryId && !$0.hidden && !$0.isIncome }) else { continue }
            for row in purchases where row.categoryId == nil && !row.reconciled {
                items.append(Self(transaction: row, suggestion: .category(category)))
            }
            if categorized.count >= 3, let rules, !rules.contains(where: { rule in
                rule.conditions.contains { $0.field == "payee" && $0.value == .string(payee) }
            }) {
                items.append(Self(transaction: latest, suggestion: .rule(category)))
            }
        }

        for payments in schedules.values where payments.count >= 3 {
            let current = payments[0], previous = payments[1], earlier = payments[2]
            if !current.reconciled, current.payeeId == previous.payeeId, previous.payeeId == earlier.payeeId,
               current.date > previous.date, previous.date > earlier.date,
               current.amount < previous.amount, previous.amount == earlier.amount {
                items.append(Self(transaction: current, suggestion: .priceRise(previous)))
            }
        }
        return items.sorted { ($0.transaction.date, $0.id) > ($1.transaction.date, $1.id) }
    }
}
