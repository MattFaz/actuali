import Foundation

/// Pure, synchronous reconciliation engine comparing a parsed statement against
/// an account's existing Actuali transactions.
///
/// Rule: exact amount AND date within `matchDayRadius` days is a 1:1 match.
/// Reconciled transactions stay locked as read-only matches so statement totals
/// still tie out without mutating locked rows.
struct StatementReconcileDraft: Sendable, Equatable {
    struct MatchedPair: Identifiable, Sendable, Equatable {
        let id: String
        var statementLine: StatementLine
        var existing: Transaction
        var dayDifference: Int
        /// Whether this match was created manually by the user (e.g. FX/tip diff).
        var isManual: Bool = false
        /// User controls whether Apply updates this row.
        var isIncluded: Bool = true
    }

    struct StatementOnlyItem: Identifiable, Sendable, Equatable {
        let id: String
        var line: StatementLine
        /// Default true because the statement is the source of truth.
        var shouldAdd: Bool = true
    }

    struct ExistingOnlyItem: Identifiable, Sendable, Equatable {
        enum Action: String, CaseIterable, Sendable {
            case keep
            case delete
        }

        let id: String
        var transaction: Transaction
        var action: Action = .keep
    }

    var statement: StatementDocument
    /// Existing rows in `[periodStart - matchDayRadius, periodEnd + matchDayRadius]` (non-tombstone).
    var existingTransactions: [Transaction]
    /// Map of existing `transaction.id` -> bank `financial_id` when known.
    var existingFinancialIds: [String: String] = [:]

    /// Review buckets populated by `reconcile(...)`.
    var matched: [MatchedPair] = []
    var alreadyReconciled: [MatchedPair] = []
    var missingInActuali: [StatementOnlyItem] = []
    var missingOnStatement: [ExistingOnlyItem] = []

    /// Global toggles applied when committing matched/added rows.
    var lockReconciled: Bool = true
    var useStatementDates: Bool = false

    /// Manual pairings preserved across refreshes: `statementLine.id -> transaction.id`.
    var manualPairs: [String: String] = [:]

    /// The cleared balance Apply would leave, to compare with the statement's
    /// closing balance. `currentClearedCents` must stop at `periodEnd`: later
    /// cleared rows aren't on this statement. Matched rows dated after it are,
    /// so they are added here.
    func projectedClearedBalance(currentClearedCents: Int) -> Int {
        var delta = 0
        for pair in matched where pair.isIncluded && (!pair.existing.cleared || pair.existing.date > statement.periodEnd) {
            delta += pair.existing.amount
        }
        for pair in alreadyReconciled where pair.existing.date > statement.periodEnd {
            delta += pair.existing.amount
        }
        for item in missingInActuali where item.shouldAdd {
            delta += item.line.amountCents
        }
        for item in missingOnStatement where item.action == .delete && item.transaction.cleared {
            delta -= item.transaction.amount
        }
        return currentClearedCents + delta
    }

    mutating func rebuildMatches() {
        // Review choices belong to the user, not to the match pass: carry them
        // across by id so a re-pair, sign flip, or background sync can't undo them.
        let adds = Dictionary(uniqueKeysWithValues: missingInActuali.map { ($0.id, $0.shouldAdd) })
        let actions = Dictionary(uniqueKeysWithValues: missingOnStatement.map { ($0.id, $0.action) })
        let included = Dictionary(uniqueKeysWithValues: matched.map { ($0.id, $0.isIncluded) })

        let rebuilt = StatementReconciler.build(
            statement: statement,
            existing: existingTransactions,
            existingFinancialIds: existingFinancialIds,
            manualPairs: manualPairs
        )
        matched = rebuilt.matched.map {
            var pair = $0
            pair.isIncluded = included[$0.id] ?? true
            return pair
        }
        alreadyReconciled = rebuilt.alreadyReconciled
        missingInActuali = rebuilt.missingInActuali.map {
            var item = $0
            item.shouldAdd = adds[$0.id] ?? true
            return item
        }
        missingOnStatement = rebuilt.missingOnStatement.map {
            var item = $0
            item.action = actions[$0.id] ?? .keep
            return item
        }
    }

    mutating func flipSigns() {
        for index in statement.lines.indices {
            statement.lines[index].amountCents = -statement.lines[index].amountCents
        }
        if let closing = statement.closingBalanceCents {
            statement.closingBalanceCents = -closing
        }
        if let opening = statement.openingBalanceCents {
            statement.openingBalanceCents = -opening
        }
        manualPairs.removeAll()
        rebuildMatches()
    }

    mutating func pairManually(statementLineId: String, transactionId: String) {
        manualPairs = manualPairs.filter { $0.key != statementLineId && $0.value != transactionId }
        manualPairs[statementLineId] = transactionId
        rebuildMatches()
    }

    mutating func unpair(statementLineId: String) {
        manualPairs.removeValue(forKey: statementLineId)
        rebuildMatches()
    }
}

enum StatementReconciler {
    /// Same window the app's bank-sync matcher uses: a charge often posts
    /// to the statement several days after the date Actuali holds.
    static let matchDayRadius = BankSyncReconciler.fuzzyMatchDayRadius

    struct MatchResult: Sendable, Equatable {
        var matched: [StatementReconcileDraft.MatchedPair]
        var alreadyReconciled: [StatementReconcileDraft.MatchedPair]
        var missingInActuali: [StatementReconcileDraft.StatementOnlyItem]
        var missingOnStatement: [StatementReconcileDraft.ExistingOnlyItem]
    }

    static func build(
        statement: StatementDocument,
        existing: [Transaction],
        existingFinancialIds: [String: String] = [:],
        manualPairs: [String: String] = [:]
    ) -> MatchResult {
        let liveExisting = existing
            .filter { !$0.tombstone && $0.parentId == nil }
            .sorted { ($0.date, $0.id) < ($1.date, $1.id) }

        var matchedTxIds = Set<String>()
        var matchedLineIds = Set<String>()
        var matched: [StatementReconcileDraft.MatchedPair] = []
        var alreadyReconciled: [StatementReconcileDraft.MatchedPair] = []

        func recordPair(line: StatementLine, tx: Transaction, manual: Bool) {
            let distance = signedDayDistance(from: tx.date, to: line.date) ?? 0
            let pair = StatementReconcileDraft.MatchedPair(
                id: "\(line.id)|\(tx.id)",
                statementLine: line,
                existing: tx,
                dayDifference: distance,
                isManual: manual
            )
            matchedLineIds.insert(line.id)
            matchedTxIds.insert(tx.id)
            if tx.reconciled {
                alreadyReconciled.append(pair)
            } else {
                matched.append(pair)
            }
        }

        // Pass 0: explicit user manual pairings.
        for line in statement.lines {
            guard let targetTxId = manualPairs[line.id],
                  let tx = liveExisting.first(where: { $0.id == targetTxId && !matchedTxIds.contains($0.id) })
            else { continue }
            recordPair(line: line, tx: tx, manual: true)
        }

        // Pass 1: unique bank reference / financial_id match.
        for line in statement.lines where !matchedLineIds.contains(line.id) {
            guard let ref = line.reference, !ref.isEmpty,
                  let tx = liveExisting.first(where: {
                      !matchedTxIds.contains($0.id)
                          && (existingFinancialIds[$0.id] == ref || $0.financialId == ref)
                          && $0.amount == line.amountCents
                  })
            else { continue }
            recordPair(line: line, tx: tx, manual: false)
        }

        // Pass 2: exact amount within `matchDayRadius` days, greedy nearest-date first.
        // Build all candidate pairs so a closer match always wins across the whole statement.
        struct Candidate {
            var line: StatementLine
            var tx: Transaction
            var absDays: Int
            var payeeMatches: Bool
        }

        var candidates: [Candidate] = []
        for line in statement.lines where !matchedLineIds.contains(line.id) {
            let linePayee = line.payee.lowercased()
            for tx in liveExisting where !matchedTxIds.contains(tx.id) && tx.amount == line.amountCents {
                guard let dist = BankSyncReconciler.dayDistance(tx.date, line.date), dist <= matchDayRadius else { continue }
                let txPayee = (tx.payeeName ?? tx.importedPayee ?? "").lowercased()
                let payeeHit = !linePayee.isEmpty && !txPayee.isEmpty
                    && (txPayee == linePayee || txPayee.contains(linePayee) || linePayee.contains(txPayee))
                candidates.append(Candidate(line: line, tx: tx, absDays: dist, payeeMatches: payeeHit))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.absDays != rhs.absDays {
                return lhs.absDays < rhs.absDays
            }
            if lhs.payeeMatches != rhs.payeeMatches {
                return lhs.payeeMatches
            }
            if lhs.line.id != rhs.line.id {
                return lhs.line.id < rhs.line.id
            }
            return lhs.tx.id < rhs.tx.id
        }

        for candidate in candidates {
            guard !matchedLineIds.contains(candidate.line.id),
                  !matchedTxIds.contains(candidate.tx.id) else { continue }
            recordPair(line: candidate.line, tx: candidate.tx, manual: false)
        }

        // Statement lines still unmatched -> missing in Actuali.
        let missingInActuali = statement.lines
            .filter { !matchedLineIds.contains($0.id) }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
            .map { StatementReconcileDraft.StatementOnlyItem(id: $0.id, line: $0) }

        // Unmatched Actuali rows strictly inside [periodStart, periodEnd] -> missing on statement.
        // Rows from the buffer outside the statement period aren't flagged as missing.
        let missingOnStatement = liveExisting
            .filter {
                !matchedTxIds.contains($0.id)
                    && $0.date >= statement.periodStart
                    && $0.date <= statement.periodEnd
            }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
            .map { StatementReconcileDraft.ExistingOnlyItem(id: $0.id, transaction: $0) }

        matched.sort { ($0.statementLine.date, $0.id) > ($1.statementLine.date, $1.id) }
        alreadyReconciled.sort { ($0.statementLine.date, $0.id) > ($1.statementLine.date, $1.id) }

        return MatchResult(
            matched: matched,
            alreadyReconciled: alreadyReconciled,
            missingInActuali: missingInActuali,
            missingOnStatement: missingOnStatement
        )
    }

    static func signedDayDistance(from a: Int, to b: Int) -> Int? {
        guard let from = DayDate(yyyymmdd: a), let to = DayDate(yyyymmdd: b) else { return nil }
        return from.days(until: to)
    }
}
