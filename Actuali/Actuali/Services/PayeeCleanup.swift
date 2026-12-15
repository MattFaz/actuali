import Foundation

/// Local suggestions only. A missing target needs explicit review before creation.
struct PayeeCleanup {
    struct Suggestion: Identifiable, Equatable {
        let transaction: Transaction
        let name: String
        let payee: Payee?

        var id: String {
            transaction.id
        }

        var source: String {
            transaction.payeeName ?? transaction.importedPayee ?? ""
        }
    }

    func matching(_ name: String, for transaction: Transaction) -> Payee? {
        let key = name.lowercased()
        guard !transfers.contains(key), let target = canonical[key], target.id != transaction.payeeId,
              byID.values.count(where: { $0.name.lowercased() == key }) == 1 else { return nil }
        return target
    }

    private var byID: [String: Payee] = [:]
    private var canonical: [String: Payee] = [:]
    private var transfers: Set<String> = []

    init(payees: [Payee]) {
        for payee in payees where !payee.tombstone {
            let key = payee.name.lowercased()
            if payee.transferAccountId != nil {
                transfers.insert(key)
                continue
            }
            byID[payee.id] = payee
            // Stable across devices even when two records have identical names.
            if let existing = canonical[key], existing.id < payee.id {
                continue
            }
            canonical[key] = payee
        }
    }

    @concurrent
    static func suggestions(transactions: [Transaction], payees: [Payee]) async throws -> [Suggestion] {
        let cleanup = PayeeCleanup(payees: payees)
        return try transactions.compactMap { transaction in
            try Task.checkCancellation()
            return cleanup.suggestion(for: transaction)
        }.sorted { $0.transaction.date > $1.transaction.date }
    }

    func suggestion(for transaction: Transaction) -> Suggestion? {
        guard !transaction.tombstone, !transaction.reconciled, !transaction.startingBalanceFlag,
              !transaction.isParent, transaction.parentId == nil,
              transaction.transferId == nil, transaction.transferAcct == nil else { return nil }

        // Respect a manual payee over the original bank text. Skip mapped or missing IDs.
        let source: String
        if let id = transaction.payeeId {
            guard let current = byID[id], current.name == transaction.payeeName else { return nil }
            source = current.name
        } else {
            guard transaction.payeeName == nil, let imported = transaction.importedPayee else { return nil }
            source = imported
        }
        let merchant = source.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^(?:POS PURCHASE|DEBIT CARD PURCHASE|VISA PURCHASE)\s+"#,
                                  with: "", options: .regularExpression)
        let name = MerchantNormalizer.normalize(merchant)
        let key = name.lowercased()
        guard name.contains(where: \.isLetter), !transfers.contains(key) else { return nil }
        let target = canonical[key]
        if let id = transaction.payeeId {
            guard target?.id != id else { return nil }
            if target == nil, source.lowercased() == key {
                return nil
            }
        }
        return Suggestion(transaction: transaction, name: target?.name ?? name, payee: target)
    }
}
