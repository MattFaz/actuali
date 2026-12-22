// Actuali/Actuali/Services/Sync/SyncClient.swift

import Combine
import CryptoKit
import Foundation
import os

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "SyncClient")

enum SyncError: LocalizedError, Equatable {
    case notConfigured
    case offline
    case outOfSync
    case encodingFailed
    case serverError(String)
    case budgetTableMissing
    case notesTableMissing
    case rulesTableMissing
    case tagAlreadyExists

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            String(localized: "Sync isn't configured. Open a budget first.")
        case .offline:
            String(localized: "You're offline. Sync will resume automatically.")
        case .outOfSync:
            String(localized: "Local data has drifted from the server and couldn't reconcile after several attempts. Tap \"Reset Sync State\" below to recover.")
        case .encodingFailed:
            String(localized: "Failed to encode the sync request.")
        case .serverError(let message):
            String(localized: "Server error: \(message)")
        case .budgetTableMissing:
            String(localized: "This budget file has no budget table to write to.")
        case .notesTableMissing:
            String(localized: "This budget file has no notes table to write to.")
        case .rulesTableMissing:
            String(localized: "This budget file has no rules table to write to.")
        case .tagAlreadyExists:
            // Reuses the existing `error.tagAlreadyExists` catalog entry (7 locales).
            String(localized: "error.tagAlreadyExists")
        }
    }
}

enum SyncState: Equatable {
    case idle
    case syncing
    case offline
    case error(String)
}

/// Main sync orchestrator
actor SyncClient {
    // MARK: - Dependencies

    private let serverClient: ActualServerClient
    private let diagnosticLog: DiagnosticLog
    private let now: @Sendable () -> Date
    private var diagnosticSessionID: DiagnosticLog.SessionID?
    private weak var database: BudgetDatabase?
    private let clock: HybridLogicalClock
    private let messageGenerator: MessageGenerator

    // MARK: - State

    private var merkle: MerkleTree
    private var encoder: SyncEncoder
    private var syncTask: Task<Void, Never>?
    /// Serializes foreground, retry, and write-triggered syncs so only one full
    /// sync owns the diagnostic attempt summary and database at a time.
    private var activeSyncTask: Task<Bool, Never>?
    private var activeSyncID: UUID?
    private var retryDelay: TimeInterval = 5
    private let maxRetryDelay: TimeInterval = 300 // 5 min cap
    /// How long after a successful sync a pull-only `automaticSync()` is
    /// skipped (see `shouldSkipAutomaticSync`). Injectable so tests aren't
    /// racing the wall clock on a slow runner.
    private let rateLimitWindow: TimeInterval

    /// The detached push kicked off by the most recent local write (see
    /// `scheduleAutomaticSync`). Nil when no push is in flight.
    private var pushTask: Task<Void, Never>?
    /// Set when a write lands while `pushTask` is running, so its messages get
    /// a trailing push instead of waiting for the next sync event.
    private var pushNeededAfterCurrent = false

    private var fileId: String?
    private var groupId: String?
    private var encryptKeyId: String?
    private var lastSyncedTimestamp: String?
    private var lastSuccessfulSyncTime: Date?
    /// The server's message high-water mark at budget-load time (max timestamp in
    /// `messages_crdt` when `configure` ran, before any local writes this session).
    /// On a fresh download `lastSyncedTimestamp` is nil, so this is the floor for
    /// deciding which local messages are genuine post-download writes that must be
    /// pushed — without it, the first local write is stranded (actios-4k4).
    private var downloadBaselineTimestamp: String?
    /// Whether the merkle has been re-derived from `messages_crdt` this session.
    /// See the top of `fullSync` for why that must happen before the first
    /// comparison against the server's tree.
    private var hasDerivedMerkleFromLog = false

    // MARK: - Published State (for UI)

    /// This device's HLC node id — the suffix stamped on every message this
    /// client authors. NewTransactionDetector uses it to skip local writes.
    nonisolated var nodeId: String {
        clock.node
    }

    // CurrentValueSubject synchronizes send/subscribe internally, so it's safe to
    // touch from any isolation domain — but it isn't Sendable, so Swift 6 needs the
    // `unsafe` opt-out to let it be nonisolated.
    nonisolated(unsafe) let stateSubject = CurrentValueSubject<SyncState, Never>(.idle)
    nonisolated var statePublisher: AnyPublisher<SyncState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    // MARK: - Initialization

    init(
        serverClient: ActualServerClient,
        nodeId: String? = nil,
        diagnosticLog: DiagnosticLog = .shared,
        rateLimitWindow: TimeInterval = 1,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.serverClient = serverClient
        self.diagnosticLog = diagnosticLog
        self.rateLimitWindow = rateLimitWindow
        self.now = now
        self.diagnosticSessionID = nil
        self.clock = HybridLogicalClock(node: nodeId)
        self.messageGenerator = MessageGenerator(clock: clock)
        self.merkle = MerkleTree()
        self.encoder = SyncEncoder()
    }

    // MARK: - Configuration

    func configure(
        database: BudgetDatabase,
        fileId: String,
        groupId: String,
        encryptionKey: SymmetricKey? = nil,
        keyId: String? = nil
    ) async throws {
        self.database = database
        self.fileId = fileId
        self.groupId = groupId
        self.encryptKeyId = keyId
        self.encoder = SyncEncoder(encryptionKey: encryptionKey)
        diagnosticSessionID = await diagnosticLog.currentSessionID()
        await diagnosticLog.recordSyncConfiguration(sessionID: diagnosticSessionID)

        // Load saved clock state
        if let clockRecord = try database.loadClock() {
            // Restore merkle tree
            merkle = MerkleTree(root: clockRecord.merkle)
            // Only set lastSyncedTimestamp if it's valid (non-empty and not epoch)
            if !clockRecord.timestamp.isEmpty, !clockRecord.timestamp.hasPrefix("1970-") {
                lastSyncedTimestamp = clockRecord.timestamp
            } else {
                // Recover from invalid/legacy state by taking the high-water mark
                // of messages_crdt. The downloaded budget already contains all of
                // the server's messages, so any new local writes will have
                // timestamps strictly greater than this and are the only thing
                // we should be pushing on the next sync.
                let recovered = (try? database.getMaxMessageTimestamp()).flatMap(\.self)
                if let recovered, !recovered.isEmpty, !recovered.hasPrefix("1970-") {
                    lastSyncedTimestamp = recovered
                    logger.notice("Recovered lastSyncedTimestamp from messages_crdt: \(recovered, privacy: .public)")
                } else {
                    // Nothing trustworthy to recover from (empty budget).
                    // Leave nil — fullSync's no-lastSynced path syncs from the
                    // snapshot's floor rather than fabricating a timestamp.
                    lastSyncedTimestamp = nil
                    logger.notice("No recoverable lastSyncedTimestamp - deferring to first sync")
                }
            }
            logger.info("Loaded clock - merkle hash: \(self.merkle.root.hash, privacy: .public), lastSynced: \(self.lastSyncedTimestamp ?? "nil", privacy: .public)")
        }

        // Restore the HLC so it is never behind the persisted sync state or the
        // local message high-water mark (mirrors upstream setClock on budget
        // load). This lets lastSyncedTimestamp be derived from the HLC without
        // regressing to the epoch on a fresh download.
        let maxMessageTimestamp: String?
        do {
            maxMessageTimestamp = try database.getMaxMessageTimestamp()
        } catch {
            logger.warning("Failed to read max message timestamp for HLC restore: \(error, privacy: .public)")
            maxMessageTimestamp = nil
        }
        // Capture the server's state at load as the baseline for the fresh-download
        // sync path (no local writes have happened yet at configure time).
        downloadBaselineTimestamp = maxMessageTimestamp
        for candidate in [lastSyncedTimestamp, maxMessageTimestamp] {
            if let candidate, let parsed = HLCTimestamp.parse(candidate) {
                await clock.advance(to: parsed)
            }
        }
    }

    /// Everything a rules pass needs, fetched once. The import path builds this
    /// before its loop instead of paying for a full categories/payees/accounts
    /// scan per transaction.
    struct PreparedRules {
        let rules: [Rule]
        let context: RuleContext
        let fingerprint: BankSyncRulesFingerprint

        init(rules: [Rule], context: RuleContext, fingerprint: BankSyncRulesFingerprint) {
            self.rules = rules
            self.context = context
            self.fingerprint = fingerprint
        }
    }

    enum TransactionCreateResult: Equatable {
        case inserted(String)
        case duplicate
        case suppressedByRule
    }

    func prepareRules() async throws -> PreparedRules {
        guard let database else {
            return PreparedRules(rules: [], context: .empty, fingerprint: .empty)
        }
        let snapshot = try database.prepareRulesSnapshot()
        return PreparedRules(
            rules: snapshot.rules,
            context: snapshot.context,
            fingerprint: snapshot.fingerprint
        )
    }

    // MARK: - Public API

    /// Create a transaction (optimistic local-first).
    /// `applyRules: false` skips the rules pass — used for split children,
    /// whose every field the caller spelled out explicitly (like `createSplit`).
    /// `resolvePayeeName` resolves `payeeName` (when `payeeId` is nil) before
    /// rules run. A new name gets a provisional id and is created only if the
    /// final transaction still uses it — upstream `resolvePayee` /
    /// `createNewPayees` in loot-core accounts/sync.ts.
    @discardableResult
    func createTransaction(
        _ transaction: Transaction,
        applyRules: Bool = true,
        prepared: PreparedRules? = nil,
        preserveCategory: Bool = false,
        resolvePayeeName: Bool = false
    ) async throws -> TransactionCreateResult {
        var transaction = transaction
        var provisionalPayee: Payee?
        if resolvePayeeName, transaction.payeeId == nil, let name = transaction.payeeName {
            // Rules see a set `payee` either way, so `notOneOf` and
            // `doesNotContain` match a new merchant the way they do upstream.
            var candidates: [Payee] = []
            var candidatesByName: [String: Payee] = [:]
            transaction.payeeId = try await resolvePayee(
                named: name,
                deferCreation: true,
                pendingPayees: &candidates,
                pendingPayeesByName: &candidatesByName
            )
            provisionalPayee = candidates.first
        }
        return try await createTransaction(
            transaction,
            applyRules: applyRules,
            prepared: prepared,
            preserveCategory: preserveCategory,
            financialIdPolicy: .unique,
            resolveOriginalBankPayee: false,
            provisionalPayee: provisionalPayee
        )
    }

    func createBankSyncTransaction(
        _ transaction: Transaction,
        maxLiveFinancialIdOccurrences: Int,
        prepared: PreparedRules,
        expectedLink: ExpectedBankSyncLink
    ) async throws -> TransactionCreateResult {
        precondition(maxLiveFinancialIdOccurrences > 0)
        return try await createTransaction(
            transaction,
            applyRules: true,
            prepared: prepared,
            preserveCategory: false,
            financialIdPolicy: .occurrences(maxLiveFinancialIdOccurrences),
            resolveOriginalBankPayee: true,
            expectedLink: expectedLink
        )
    }

    func prepareBankSyncTransaction(
        _ transaction: Transaction,
        prepared: PreparedRules,
        pendingPayeesByName: [String: Payee] = [:]
    ) async throws -> (transaction: Transaction, messages: [CRDTMessage], pendingPayees: [Payee], pendingPayeesByName: [String: Payee])? {
        guard database != nil else { throw SyncError.notConfigured }
        var finalTransaction = transaction
        var pendingPayees: [Payee] = []
        var pendingPayeesByName = pendingPayeesByName
        let result = RulesEngine.apply(transaction, rules: prepared.rules, context: prepared.context)
        if result.isDeleted {
            return nil
        }
        finalTransaction = result.transaction
        if let name = result.pendingPayeeName {
            finalTransaction.payeeId = try await resolvePayee(
                named: name,
                deferCreation: true,
                pendingPayees: &pendingPayees,
                pendingPayeesByName: &pendingPayeesByName
            )
        } else if !result.changedFields.contains("payee"),
                  !result.changedFields.contains("payee_name"),
                  finalTransaction.payeeId == nil,
                  let originalPayeeName = transaction.payeeName {
            finalTransaction.payeeId = try await resolvePayee(
                named: originalPayeeName,
                deferCreation: true,
                pendingPayees: &pendingPayees,
                pendingPayeesByName: &pendingPayeesByName
            )
        }
        var messages = try await messageGenerator.messagesForInsert(finalTransaction)
        for payee in pendingPayees {
            messages += try await messageGenerator.messagesForInsert(payee)
            messages += try await messageGenerator.messagesForInsert(
                PayeeMapping(id: payee.id, targetId: payee.id)
            )
        }
        return (finalTransaction, messages, pendingPayees, pendingPayeesByName)
    }

    func prepareBankSyncOpeningInsert(
        _ transaction: Transaction,
        payee: Payee,
        expectedInsertedIds: Set<String>
    ) async throws -> BankSyncOpeningInsert {
        var messages = try await messageGenerator.messagesForInsert(payee)
        messages += try await messageGenerator.messagesForInsert(
            PayeeMapping(id: payee.id, targetId: payee.id)
        )
        messages += try await messageGenerator.messagesForInsert(transaction)
        return BankSyncOpeningInsert(
            transaction: transaction,
            payee: payee,
            messages: messages,
            expectedInsertedIds: expectedInsertedIds
        )
    }

    func prepareBankSyncOpeningUpdate(
        _ transaction: Transaction,
        expectedAmount: Int,
        expectedInsertedIds: Set<String>
    ) async throws -> BankSyncOpeningUpdate {
        try await BankSyncOpeningUpdate(
            expectedAmount: expectedAmount,
            transaction: transaction,
            messages: messageGenerator.messagesForUpdate(
                transaction, changedFields: ["amount"]
            ),
            expectedInsertedIds: expectedInsertedIds
        )
    }

    private enum FinancialIdPolicy {
        case unique
        case occurrences(Int)
    }

    private func createTransaction(
        _ transaction: Transaction,
        applyRules: Bool,
        prepared: PreparedRules?,
        preserveCategory: Bool,
        financialIdPolicy: FinancialIdPolicy,
        resolveOriginalBankPayee: Bool,
        provisionalPayee: Payee? = nil,
        expectedLink: ExpectedBankSyncLink? = nil
    ) async throws -> TransactionCreateResult {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createTransaction() - id: \(transaction.id, privacy: .private)")

        // 0. Apply user-defined rules (Actual Budget rules table) before insert.
        //    Skip for transfers — upstream runs rules on the transfer leg, but our
        //    transfer flow already builds both legs explicitly and we don't want
        //    rules rewriting the linked payee/account.
        var finalTransaction = transaction
        var pendingPayees: [Payee] = []
        var pendingPayeesByName: [String: Payee] = [:]
        if applyRules, transaction.transferId == nil {
            let preparedRules: PreparedRules = if let prepared {
                prepared
            } else {
                try await prepareRules()
            }
            let result = RulesEngine.apply(transaction, rules: preparedRules.rules, context: preparedRules.context)

            if result.isDeleted {
                // A `delete-transaction` rule matched. Upstream tombstones the
                // row; for a transaction that doesn't exist yet, not creating it
                // is the same outcome with less to sync.
                logger.notice("Rules deleted the incoming transaction — skipping insert")
                return .suppressedByRule
            }

            finalTransaction = result.transaction
            if preserveCategory {
                finalTransaction.categoryId = transaction.categoryId
            }
            if let name = result.pendingPayeeName {
                finalTransaction.payeeId = try await resolvePayee(
                    named: name,
                    deferCreation: transaction.financialId != nil,
                    pendingPayees: &pendingPayees,
                    pendingPayeesByName: &pendingPayeesByName
                )
            } else if resolveOriginalBankPayee,
                      !result.changedFields.contains("payee"),
                      !result.changedFields.contains("payee_name"),
                      finalTransaction.payeeId == nil,
                      let originalPayeeName = transaction.payeeName {
                finalTransaction.payeeId = try await resolvePayee(
                    named: originalPayeeName,
                    deferCreation: transaction.financialId != nil,
                    pendingPayees: &pendingPayees,
                    pendingPayeesByName: &pendingPayeesByName
                )
            }
            if !result.changedFields.isEmpty {
                logger.info("Rules updated \(result.changedFields.count, privacy: .public) field(s) on new transaction")
            }
        }
        // Only create the provisional payee if it ended up being used (#777).
        if let provisionalPayee, finalTransaction.payeeId == provisionalPayee.id {
            if finalTransaction.financialId != nil {
                pendingPayees.append(provisionalPayee)
            } else {
                try await createPayee(provisionalPayee)
            }
        }

        // A rule that set a transfer payee made this a transfer, so write the
        // partner leg too — upstream transfer.ts `onInsert` → `addTransfer`
        // (#923). A payee pointing back at this account, or an account with no
        // transfer payee, isn't a transfer, so it falls through to a plain
        // insert rather than failing the write.
        // ponytail: financial-id imports (bank sync, Wallet) keep their
        // single-row dedupe write below, so a rule-made transfer on an
        // imported row still lands one-legged. Upgrade path: commit
        // `insertBankSyncTransactionWithMessages` and the partner leg in one
        // SQLite transaction, then drop the `financialId` guard.
        if applyRules, transaction.transferId == nil, !finalTransaction.isParent,
           finalTransaction.financialId == nil,
           let partnerAccountId = try database.transferAccountId(forPayeeId: finalTransaction.payeeId),
           partnerAccountId != finalTransaction.accountId,
           try database.transferPayeeId(forAccountId: finalTransaction.accountId) != nil,
           var transfer = try scheduledTransfer(for: finalTransaction, in: database) {
            let legs = [transfer.source.accountId, partnerAccountId]
            if try !BudgetStore.transferLegTakesCategory(
                leg: transfer.source.accountId,
                partner: partnerAccountId,
                offBudgetAccountIds: Set(legs.filter { try database.isOffBudget(accountId: $0) })
            ) {
                transfer.source.categoryId = nil
            }
            try await createTransfer(source: transfer.source, target: transfer.target)
            return .inserted(transfer.source.id)
        }

        // 1. Generate CRDT messages before persistence so a generation failure
        // cannot leave a financial-id row that looks like a completed import.
        var messages = try await messageGenerator.messagesForInsert(finalTransaction)
        for payee in pendingPayees {
            messages += try await messageGenerator.messagesForInsert(payee)
            messages += try await messageGenerator.messagesForInsert(
                PayeeMapping(id: payee.id, targetId: payee.id)
            )
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Store the row and messages atomically. Financial-id retries can
        // repair a deterministic row that has no messages yet.
        let insertedMessages: [CRDTMessage]
        if finalTransaction.financialId != nil {
            switch financialIdPolicy {
            case .unique:
                insertedMessages = try database.insertTransactionWithMessages(
                    finalTransaction,
                    messages: messages,
                    pendingPayees: pendingPayees
                )
            case .occurrences(let limit):
                guard let expectedLink else {
                    throw BankSyncDatabaseError.bankSyncMaterializationStale
                }
                insertedMessages = try database.insertBankSyncTransactionWithMessages(
                    finalTransaction,
                    messages: messages,
                    maxLiveFinancialIdOccurrences: limit,
                    expectedLink: expectedLink,
                    pendingPayees: pendingPayees
                )
            }
        } else {
            try database.insertTransaction(finalTransaction)
            insertedMessages = try database.insertMessages(messages)
        }
        guard !insertedMessages.isEmpty else { return .duplicate }
        logger.debug("Transaction and messages inserted locally")

        // 3. Update merkle
        for msg in insertedMessages {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background (never blocks the caller)
        scheduleAutomaticSync()
        return .inserted(finalTransaction.id)
    }

    /// Create both legs of a transfer atomically (optimistic local-first).
    /// The two rows and all of their CRDT messages commit in a single SQLite
    /// transaction, so a failure on either leg leaves no orphaned
    /// half-transfer. Rules are skipped, same as transfer legs in
    /// `createTransaction` — the caller builds both legs explicitly.
    func createTransfer(source: Transaction, target: Transaction) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createTransfer() - source: \(source.id, privacy: .private), target: \(target.id, privacy: .private)")

        // 1. Generate CRDT messages for both legs up front
        var messages = try await messageGenerator.messagesForInsert(source)
        messages += try await messageGenerator.messagesForInsert(target)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for transfer")

        // 2. Persist rows + messages in one DB transaction, then update merkle
        for msg in try database.insertTransfer(source: source, target: target, messages: messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Transfer stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 3. Push both legs to the server in the background
        scheduleAutomaticSync()
    }

    /// Turn an existing transaction into one leg of a transfer and create its
    /// partner atomically (optimistic local-first). Like `createTransfer`,
    /// both rows and their CRDT messages commit in one SQLite transaction —
    /// an update that landed without its partner would leave `transferred_id`
    /// dangling, and push that dangling reference to every other device.
    /// Rules are skipped for the same reason as `createTransfer`: the caller
    /// builds both legs explicitly.
    func convertToTransfer(
        leg: Transaction,
        changedFields: Set<String>,
        partner: Transaction
    ) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("convertToTransfer() - leg: \(leg.id, privacy: .private), partner: \(partner.id, privacy: .private)")

        // 1. Generate CRDT messages for both legs up front
        var messages = try await messageGenerator.messagesForUpdate(leg, changedFields: changedFields)
        messages += try await messageGenerator.messagesForInsert(partner)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for conversion")

        // 2. Persist rows + messages in one DB transaction, then update merkle
        for msg in try database.convertToTransfer(leg: leg, partner: partner, messages: messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Conversion stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 3. Push both legs to the server in the background
        scheduleAutomaticSync()
    }

    /// Create a split parent and its children atomically (optimistic
    /// local-first). Like transfers, all rows and their CRDT messages commit
    /// in one SQLite transaction and rules are skipped — the caller builds
    /// every row explicitly.
    func createSplit(
        parent: Transaction,
        children: [Transaction],
        transferPartners: [Transaction] = []
    ) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createSplit() - parent: \(parent.id, privacy: .private), children: \(children.count, privacy: .public)")

        // 1. Generate CRDT messages for every row up front
        var messages = try await messageGenerator.messagesForInsert(parent)
        for child in children {
            messages += try await messageGenerator.messagesForInsert(child)
        }
        for partner in transferPartners {
            messages += try await messageGenerator.messagesForInsert(partner)
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for split")

        // 2. Persist rows + messages in one DB transaction, then update merkle
        for msg in try database.insertSplit(
            parent: parent,
            children: children,
            transferPartners: transferPartners,
            messages: messages
        ) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Split stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 3. Push all rows to the server in the background
        scheduleAutomaticSync()
    }

    /// Update an existing transaction (optimistic local-first)
    /// - Parameters:
    ///   - transaction: The full updated transaction (used for both local UPDATE and CRDT field values)
    ///   - changedFields: The CRDT column names that changed (e.g. "amount", "date", "category")
    func updateTransaction(_ transaction: Transaction, changedFields: Set<String>) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("updateTransaction() - id: \(transaction.id, privacy: .private), fields: \(changedFields.count, privacy: .public)")

        // 1. Generate CRDT messages before persistence. The database commits
        // the row and messages together so a message failure cannot strand a
        // local-only edit.
        guard !changedFields.isEmpty else {
            try database.updateTransaction(transaction)
            logger.debug("No changed fields - updated local-only fields")
            return
        }

        let messages = try await messageGenerator.messagesForUpdate(transaction, changedFields: changedFields)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Store the row and messages atomically, then update merkle.
        for msg in try database.updateTransactionWithMessages(transaction, messages: messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Update many transactions that share one set of changed fields, in a
    /// single pass (optimistic local-first). One merkle/clock save and one
    /// sync for the whole batch — reconciliation locks every cleared row in
    /// an account, and per-row round trips made that visibly slow. Mirrors
    /// upstream's transactions-batch-update.
    func updateTransactions(_ transactions: [Transaction], changedFields: Set<String>) async throws {
        try await updateTransactions(transactions.map { ($0, changedFields) })
    }

    /// Update several transaction rows, each with its own changed fields, as
    /// one atomic write — for edits that touch rows differently, like a merge
    /// that updates one row, re-parents split lines and deletes another.
    func updateTransactions(_ updates: [(transaction: Transaction, changedFields: Set<String>)]) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !updates.isEmpty else { return }

        var prepared: [(transaction: Transaction, messages: [CRDTMessage])] = []
        for update in updates {
            let messages = update.changedFields.isEmpty
                ? []
                : try await messageGenerator.messagesForUpdate(update.transaction, changedFields: update.changedFields)
            prepared.append((transaction: update.transaction, messages: messages))
        }

        for msg in try database.updateTransactionsWithMessages(prepared) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Create a payee (optimistic local-first)
    func createPayee(_ payee: Payee) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createPayee() - id: \(payee.id, privacy: .private), name: \(payee.name, privacy: .private)")

        // 1. Insert locally (optimistic) - includes payee_mapping
        try database.insertPayee(payee)
        logger.debug("Payee inserted locally")

        // 2. Generate CRDT messages for payee
        var messages = try await messageGenerator.messagesForInsert(payee)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for payee")

        // 3. Generate CRDT messages for payee_mapping
        let mapping = PayeeMapping(id: payee.id, targetId: payee.id)
        let mappingMessages = try await messageGenerator.messagesForInsert(mapping)
        messages.append(contentsOf: mappingMessages)
        logger.debug("Generated \(mappingMessages.count, privacy: .public) CRDT messages for payee_mapping")

        // 4. Store messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // Note: Don't schedule sync here - let the transaction sync handle it
    }

    /// Turn a `payee_name` a rule set into a payee id, creating the payee when
    /// it's new — upstream `resolvePayeeNameForRules`.
    private func resolvePayee(
        named name: String,
        deferCreation: Bool = false,
        pendingPayees: inout [Payee],
        pendingPayeesByName: inout [String: Payee]
    ) async throws -> String? {
        guard let database else { throw SyncError.notConfigured }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let key = trimmed.lowercased()
        if let pending = pendingPayeesByName[key] {
            pendingPayees.append(pending)
            return pending.id
        }
        if let existing = try database.payee(named: trimmed) {
            return existing.id
        }

        let payee = Payee(id: UUID().uuidString.lowercased(), name: trimmed, transferAccountId: nil)
        if deferCreation {
            pendingPayeesByName[key] = payee
            pendingPayees.append(payee)
        } else {
            try await createPayee(payee)
        }
        return payee.id
    }

    /// Create a new account, its transfer payee (the empty-named payee every
    /// transfer to or from the account resolves through — created here and
    /// nowhere else, matching the PWA), and, if given, its opening-balance
    /// transaction — atomically, so a failure on any row leaves nothing
    /// orphaned. Rules are skipped, same as `createTransfer`/`createSplit`:
    /// the caller (account creation) builds the transaction explicitly and
    /// it's never user-editable rule input.
    func createAccount(
        _ account: Account,
        transferPayee: Payee,
        startingBalanceTransaction: Transaction?
    ) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createAccount() - id: \(account.id, privacy: .private)")

        // 1. Insert locally (optimistic)
        try database.insertAccount(
            account,
            transferPayee: transferPayee,
            startingBalanceTransaction: startingBalanceTransaction
        )
        logger.debug("Account inserted locally")

        // 2. Generate CRDT messages for the account row
        var messages = try await messageGenerator.messagesForInsert(account)

        // 3. Generate CRDT messages for the transfer payee and its mapping,
        //    same pair `createPayee` emits.
        messages += try await messageGenerator.messagesForInsert(transferPayee)
        messages += try await messageGenerator.messagesForInsert(
            PayeeMapping(id: transferPayee.id, targetId: transferPayee.id)
        )

        // 4. Generate CRDT messages for the opening-balance transaction, if any
        if let startingBalanceTransaction {
            messages += try await messageGenerator.messagesForInsert(startingBalanceTransaction)
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for new account")

        // 5. Store messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 6. Sync to push the new account to the server (rate-limited)
        await automaticSync()
    }

    // MARK: - Bank Sync

    /// Point an account at a provider's account, so later syncs know where to
    /// download its transactions from (optimistic local-first).
    ///
    /// Writes the same three columns the web UI's own link writes —
    /// `account_id`, `account_sync_source`, `bank` — plus the institution row
    /// `bank` points at, reusing an existing row for the institution when
    /// there is one (upstream `findOrCreateBank`). Both clients therefore see
    /// the same link, and either can sync or unlink the account.
    func linkAccount(
        accountId: String,
        externalAccountId: String,
        source: BankSyncSource,
        institutionId: String,
        institutionName: String,
        expectedOldLink: ExpectedBankSyncLink? = nil,
        verifyExpectedOldLink: Bool = false
    ) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("linkAccount() - id: \(accountId, privacy: .private)")

        let proposedBank = Bank(
            id: UUID().uuidString, bankId: institutionId, name: institutionName
        )
        for attempt in 0..<2 {
            let link = try database.proposeBankSyncLink(proposedBank: proposedBank)
            var messages = try await messageGenerator.messages(
                dataset: "accounts",
                row: accountId,
                fields: [
                    ("account_id", externalAccountId),
                    ("account_sync_source", source.rawValue),
                    ("bank", link.bank.id),
                ]
            )
            if link.created {
                messages += try await messageGenerator.messagesForInsert(link.bank)
            } else if link.revived {
                messages += try await messageGenerator.messagesForUpdate(
                    link.bank,
                    changedFields: ["bank_id", "name", "tombstone"]
                )
            }

            do {
                for msg in try database.applyBankSyncLink(
                    accountId: accountId,
                    externalAccountId: externalAccountId,
                    syncSource: source.rawValue,
                    proposal: link,
                    expectedOldLink: expectedOldLink,
                    verifyExpectedOldLink: verifyExpectedOldLink,
                    messages: messages
                ) {
                    merkle = merkle.inserting(msg.timestamp)
                }
                break
            } catch let error as BankSyncDatabaseError where error == .bankSyncLinkChanged && attempt == 0 {
                continue
            }
        }
        merkle = merkle.pruned()
        try saveClock()

        await automaticSync()
    }

    func linkFinanceKitAccount(
        accountId: String,
        externalAccountId: String,
        expectedOldLink: ExpectedBankSyncLink?
    ) async throws {
        guard let database else { throw SyncError.notConfigured }
        var messages: [CRDTMessage] = []
        if let expectedOldLink, expectedOldLink.source != BankSyncSource.financeKit.rawValue {
            messages = try await messageGenerator.messages(
                dataset: "accounts",
                row: accountId,
                fields: [
                    ("account_id", nil),
                    ("account_sync_source", nil),
                    ("bank", nil),
                    ("balance_current", nil),
                    ("balance_available", nil),
                    ("balance_limit", nil),
                    ("bank_sync_status", nil),
                ]
            )
        }
        for msg in try database.applyBankSyncLocalLink(
            ExpectedBankSyncLink(
                accountId: accountId,
                externalAccountId: externalAccountId,
                source: BankSyncSource.financeKit.rawValue
            ),
            expectedOldLink: expectedOldLink,
            messages: messages
        ) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Cut an account loose from its bank feed. The transactions it already
    /// imported stay — only the link goes, matching the web UI's unlink, which
    /// clears the cached balances and the status badge along with the pointer.
    func unlinkAccount(accountId: String, expectedLink: ExpectedBankSyncLink) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("unlinkAccount() - id: \(accountId, privacy: .private)")

        let messages = try await messageGenerator.messages(
            dataset: "accounts",
            row: accountId,
            fields: [
                ("account_id", nil),
                ("account_sync_source", nil),
                ("bank", nil),
                ("balance_current", nil),
                ("balance_available", nil),
                ("balance_limit", nil),
                ("bank_sync_status", nil),
            ]
        )

        for msg in try database.applyBankSyncUnlink(
            accountId: accountId, expectedLink: expectedLink, messages: messages
        ) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        await automaticSync()
    }

    /// Record what a bank sync did on each account it touched — `last_sync`
    /// and `bank_sync_status`, the two columns every Actual client stamps, so
    /// a sync run here reads the same in the web UI. Callers pass `lastSync`
    /// only for completed downloads, following upstream `handleSyncResponse`
    /// and `persistBankSyncError` in
    /// `packages/loot-core/src/server/accounts/app.ts`.
    func recordBankSyncStatus(
        _ statuses: [(accountId: String, lastSync: String?, status: String, expectedLink: ExpectedBankSyncLink)]
    ) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !statuses.isEmpty else { return }

        var entries: [(
            accountId: String,
            lastSync: String?,
            status: String,
            expectedLink: ExpectedBankSyncLink,
            messages: [CRDTMessage]
        )] = []
        for entry in statuses {
            guard entry.accountId == entry.expectedLink.accountId else { continue }
            var fields: [(column: String, value: (any Sendable)?)] = [
                ("bank_sync_status", entry.status),
            ]
            // Only stamp last_sync when there was a sync to stamp — see
            // BudgetDatabase.applyBankSyncStatus.
            if let lastSync = entry.lastSync {
                fields.append(("last_sync", lastSync))
            }
            let messages = try await messageGenerator.messages(
                dataset: "accounts", row: entry.accountId, fields: fields
            )
            entries.append((
                entry.accountId, entry.lastSync, entry.status, entry.expectedLink, messages
            ))
        }

        for msg in try database.applyBankSyncStatus(entries) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Fold a bank download into the transactions it matched (optimistic
    /// local-first). One merkle/clock save and one sync for the whole batch,
    /// like `updateTransactions`.
    func applyBankSyncUpdates(
        _ updates: [BankSyncUpdate],
        expectedLink: ExpectedBankSyncLink
    ) async throws -> Int {
        guard let database else { throw SyncError.notConfigured }
        guard !updates.isEmpty else { return 0 }

        logger.debug("applyBankSyncUpdates() - \(updates.count, privacy: .public) rows")

        var messages: [CRDTMessage] = []
        for update in updates {
            messages += try await messageGenerator.messages(
                dataset: "transactions",
                row: update.existingId,
                fields: [
                    ("financial_id", update.importedId),
                    ("description", update.payeeId),
                    ("imported_description", update.importedPayee),
                    ("notes", update.notes),
                    ("cleared", update.cleared ? 1 : 0),
                ] + (update.amount.map { [("amount", $0)] } ?? [])
            )
        }

        let result = try database.applyBankSyncUpdates(
            updates,
            expectedLink: expectedLink,
            messages: messages
        )
        for msg in result.messages {
            merkle = merkle.inserting(msg.timestamp)
        }
        guard result.updatedCount > 0 else { return 0 }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
        return result.updatedCount
    }

    func materializeBankSync(
        updates: [BankSyncUpdate],
        inserts: [PreparedBankSyncInsert],
        openingInsert: BankSyncOpeningInsert?,
        openingUpdate: BankSyncOpeningUpdate?,
        expectedLink: ExpectedBankSyncLink,
        preparedRulesFingerprint: BankSyncRulesFingerprint
    ) async throws -> (updatedIds: Set<String>, inserted: [Transaction]) {
        guard let database else { throw SyncError.notConfigured }
        var updateMessages: [CRDTMessage] = []
        for update in updates {
            updateMessages += try await messageGenerator.messages(
                dataset: "transactions",
                row: update.existingId,
                fields: [
                    ("financial_id", update.importedId),
                    ("description", update.payeeId),
                    ("imported_description", update.importedPayee),
                    ("notes", update.notes),
                    ("cleared", update.cleared ? 1 : 0),
                ] + (update.amount.map { [("amount", $0)] } ?? [])
            )
        }
        let result = try database.materializeBankSync(
            updates: updates,
            updateMessages: updateMessages,
            inserts: inserts,
            openingInsert: openingInsert,
            openingUpdate: openingUpdate,
            expectedLink: expectedLink,
            rulesFingerprint: preparedRulesFingerprint
        )
        for msg in result.messages {
            merkle = merkle.inserting(msg.timestamp)
        }
        guard !result.messages.isEmpty else {
            return (result.updatedIds, result.inserted)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
        return (result.updatedIds, result.inserted)
    }

    /// Create a category group (optimistic local-first). Placement, the
    /// duplicate-name check and the row itself are the database's job — this
    /// turns what it wrote into CRDT messages.
    func createCategoryGroup(id: String, name: String) async throws -> CategoryGroup {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createCategoryGroup() - id: \(id, privacy: .private)")

        // 1. Insert locally (optimistic)
        let group = try database.insertCategoryGroup(id: id, name: name)

        // 2. Generate CRDT messages for the group row
        let messages = try await messageGenerator.messagesForInsert(group)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for category group")

        // 3. Store messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Sync to push the new group to the server (rate-limited)
        await automaticSync()

        return group
    }

    func createAccountGroup(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        let group = try database.insertAccountGroup(id: id, name: name)
        let messages = try await messageGenerator.messagesForInsert(group)
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func updateAccountGroup(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        try database.renameAccountGroup(id: id, name: name)
        let messages = try await messageGenerator.messages(dataset: "account_groups", row: id, fields: [("name", name)])
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func moveAccountGroup(id: String, before targetId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }
        let move = try database.moveAccountGroup(id: id, before: targetId)
        var messages: [CRDTMessage] = []
        for sibling in move.movedSiblings {
            messages += try await messageGenerator.messages(
                dataset: AccountGroup.datasetName,
                row: sibling.id,
                fields: [("sort_order", sibling.sortOrder)]
            )
        }
        messages += try await messageGenerator.messages(
            dataset: AccountGroup.datasetName,
            row: move.id,
            fields: [("sort_order", move.sortOrder)]
        )
        for message in try database.insertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func deleteAccountGroup(id: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        let accountIds = try database.deleteAccountGroup(id: id)
        let group = AccountGroup(id: id, name: "", sortOrder: 0, tombstone: true)
        var messages = try await [messageGenerator.messageForDelete(group)]
        for accountId in accountIds {
            messages += try await messageGenerator.messages(dataset: "accounts", row: accountId, fields: [("account_group_id", nil)])
        }
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func setAccountGroup(accountId: String, groupId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }
        try database.setAccountGroup(accountId: accountId, groupId: groupId)
        let messages = try await messageGenerator.messages(dataset: "accounts", row: accountId, fields: [("account_group_id", groupId)])
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func setAccountType(accountId: String, type: AccountType) async throws {
        guard let database else { throw SyncError.notConfigured }
        let messages = try await messageGenerator.messages(dataset: "accounts", row: accountId, fields: [("type", type.rawValue)])
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func setAccountClosed(accountId: String, closed: Bool) async throws {
        guard let database else { throw SyncError.notConfigured }
        try database.setAccountClosed(accountId: accountId, closed: closed)
        let messages = try await messageGenerator.messages(dataset: "accounts", row: accountId, fields: [("closed", closed ? 1 : 0)])
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Soft-delete the account row only, like upstream `db.deleteAccount`.
    func deleteAccount(id: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        try database.tombstoneAccount(accountId: id)
        let messages = try await messageGenerator.messages(dataset: "accounts", row: id, fields: [("tombstone", 1)])
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Upstream `closeAccount(forced: true)`: one batch that unlinks each
    /// transfer partner, tombstones the account's transactions, the account
    /// and its transfer payee.
    func forceCloseAccount(id: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        // Upstream throws rather than leave a transfer payee behind.
        guard let payeeId = try database.transferPayeeId(forAccountId: id) else {
            throw BudgetStoreError.transferPayeeMissing
        }
        let targets = try database.forceCloseTargets(accountId: id)

        var messages: [CRDTMessage] = []
        for partnerId in targets.partnerIds {
            messages += try await messageGenerator.messages(
                dataset: "transactions", row: partnerId,
                fields: [("description", nil), ("transferred_id", nil)]
            )
        }
        for transactionId in targets.transactionIds {
            messages += try await messageGenerator.messages(dataset: "transactions", row: transactionId, fields: [("tombstone", 1)])
        }
        messages += try await messageGenerator.messages(dataset: "accounts", row: id, fields: [("tombstone", 1)])
        messages += try await messageGenerator.messages(dataset: "payees", row: payeeId, fields: [("tombstone", 1)])

        for msg in try database.forceCloseAccount(
            accountId: id, targets: targets, transferPayeeId: payeeId, messages: messages
        ) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    func moveAccount(accountId: String, toGroupId: String?, beforeAccountId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }
        let result = try database.moveAccount(
            accountId: accountId,
            toGroupId: toGroupId,
            beforeAccountId: beforeAccountId
        )
        var fields: [(column: String, value: (any Sendable)?)] = [
            ("sort_order", result.sortOrder),
        ]
        // Upstream moveAccount only sends account_group_id when the caller
        // passes one, so a plain reorder stays valid on pre-26.9 servers.
        if result.groupChanged {
            fields.append(("account_group_id", result.groupId))
        }
        var messages = try await messageGenerator.messages(
            dataset: "accounts", row: result.accountId, fields: fields
        )
        for sibling in result.movedSiblings {
            messages += try await messageGenerator.messages(
                dataset: "accounts",
                row: sibling.id,
                fields: [("sort_order", sibling.sortOrder)]
            )
        }
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Create a category in a group (optimistic local-first), together with
    /// the `category_mapping` row upstream pairs with every category and the
    /// sort_order updates its placement shoved onto the group's other
    /// categories.
    /// `categoryGroupId` rather than `groupId` so it can't be confused with
    /// the actor's sync group id.
    func createCategory(id: String, name: String, categoryGroupId: String) async throws -> Category {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createCategory() - id: \(id, privacy: .private)")

        // 1. Insert locally (optimistic) - includes category_mapping
        let insertion = try database.insertCategory(id: id, name: name, groupId: categoryGroupId)

        // 2. Generate CRDT messages for the category and its self-mapping
        var messages = try await messageGenerator.messagesForInsert(insertion.category)
        messages += try await messageGenerator.messagesForInsert(
            CategoryMapping(id: insertion.category.id, targetId: insertion.category.id)
        )

        // 3. Generate a sort_order message per sibling the shove displaced,
        //    matching the `update('categories', ...)` calls upstream makes
        //    inside the same batch as the insert.
        for sibling in insertion.movedSiblings {
            messages += try await messageGenerator.messages(
                dataset: Category.datasetName,
                row: sibling.id,
                fields: [("sort_order", sibling.sortOrder)]
            )
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for new category")

        // 4. Store messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 5. Sync to push the new category to the server (rate-limited)
        await automaticSync()

        return insertion.category
    }

    /// Move a category into a group, before `targetId` (last when nil), the
    /// way upstream's `category/move` does: one batch with a sort_order
    /// message per sibling the shove displaced, then the category's own
    /// `cat_group` and `sort_order`.
    func moveCategory(id: String, categoryGroupId: String, before targetId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }

        // 1. Move locally (optimistic)
        let move = try database.moveCategory(id: id, toGroup: categoryGroupId, before: targetId)

        // 2. One message per changed column: displaced siblings first, as
        //    upstream orders them, then the moved category.
        var messages: [CRDTMessage] = []
        for sibling in move.movedSiblings {
            messages += try await messageGenerator.messages(
                dataset: Category.datasetName,
                row: sibling.id,
                fields: [("sort_order", sibling.sortOrder)]
            )
        }
        messages += try await messageGenerator.messages(
            dataset: Category.datasetName,
            row: move.id,
            fields: [("sort_order", move.sortOrder), ("cat_group", move.groupId)]
        )

        // 3. Store messages and update merkle
        for message in try database.insertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // Push after the local save so an unreachable server cannot hold the drag.
        scheduleAutomaticSync()
    }

    /// Move a category group before `targetId` (last when nil), the way
    /// upstream's `category-group/move` does: a sort_order message per sibling
    /// the shove displaced, then the group's own.
    func moveCategoryGroup(id: String, before targetId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }

        let move = try database.moveCategoryGroup(id: id, before: targetId)

        var messages: [CRDTMessage] = []
        for sibling in move.movedSiblings {
            messages += try await messageGenerator.messages(
                dataset: CategoryGroup.datasetName,
                row: sibling.id,
                fields: [("sort_order", sibling.sortOrder)]
            )
        }
        messages += try await messageGenerator.messages(
            dataset: CategoryGroup.datasetName,
            row: move.id,
            fields: [("sort_order", move.sortOrder)]
        )

        for message in try database.insertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Matches upstream's `api/account-update` / `db.updateAccount`: only the
    /// account's `name` field is sent through Actual's CRDT mutation path.
    func renameAccount(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        try database.validateAccountRename(id: id, name: name)
        try await rename(database: database, dataset: Account.datasetName, id: id, name: name)
    }

    /// Rename a category through the normal CRDT path so the local optimistic
    /// edit and every synced client converge on the same name.
    func renameCategory(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }

        try database.validateCategoryRename(id: id, name: name)
        try await rename(database: database, dataset: Category.datasetName, id: id, name: name)
    }

    /// Rename a category group through the same optimistic CRDT path.
    func renameCategoryGroup(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }

        try database.validateCategoryGroupRename(id: id, name: name)
        try await rename(
            database: database,
            dataset: CategoryGroup.datasetName,
            id: id,
            name: name
        )
    }

    private func rename(
        database: BudgetDatabase,
        dataset: String,
        id: String,
        name: String
    ) async throws {
        let messages = try await messageGenerator.messages(
            dataset: dataset,
            row: id,
            fields: [("name", name)]
        )
        for message in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        await automaticSync()
    }

    func setCategoryHidden(id: String, hidden: Bool) async throws {
        try await setHidden(dataset: Category.datasetName, id: id, hidden: hidden)
    }

    func setCategoryGroupHidden(id: String, hidden: Bool) async throws {
        try await setHidden(dataset: CategoryGroup.datasetName, id: id, hidden: hidden)
    }

    private func setHidden(dataset: String, id: String, hidden: Bool) async throws {
        guard let database else { throw SyncError.notConfigured }

        let messages = try await messageGenerator.messages(
            dataset: dataset,
            row: id,
            fields: [("hidden", hidden ? 1 : 0)]
        )
        for message in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        await automaticSync()
    }

    /// Delete a category, redirecting its transactions and budget balance to
    /// another category when a transfer destination is required or supplied.
    /// Mirrors upstream deleteCategory / deleteCategoryGroup
    /// (loot-core server/budget/app.ts), doTransfer (budget/base.ts) and
    /// db.deleteCategory's category_mapping forwarding (db/index.ts). Unlike
    /// upstream, the source budget cells are zeroed too, because Actuali's
    /// reflect_budgets reads (fetchTrackingBudgetMonths) resolve rows through
    /// category_mapping and would otherwise count the moved amount twice.
    func deleteCategory(id: String, transferToId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }

        let groups = try await database.fetchCategoryGroups()
        let categories = groups.flatMap(\.categories)
        guard let category = categories.first(where: { $0.id == id }) else {
            throw BudgetDatabase.CategoryWriteError.categoryNotFound
        }

        if let transferToId {
            guard transferToId != id else { throw BudgetStoreError.transferCategoriesMatch }
            guard let target = categories.first(where: { $0.id == transferToId }) else {
                throw BudgetDatabase.CategoryWriteError.categoryNotFound
            }
            guard target.isIncome == category.isIncome else {
                throw BudgetDatabase.CategoryWriteError.transferCategoryTypeMismatch
            }
        }

        try await deleteCategories(
            [category],
            group: nil,
            transferToId: transferToId,
            database: database
        )
    }

    /// Delete a category group and transfer all of its categories to one
    /// surviving category, matching Actual's group-delete behavior.
    func deleteCategoryGroup(id: String, transferToId: String?) async throws {
        guard let database else { throw SyncError.notConfigured }

        let groups = try await database.fetchCategoryGroups()
        guard let group = groups.first(where: { $0.id == id }) else {
            throw BudgetDatabase.CategoryWriteError.groupNotFound
        }
        let allCategories = groups.flatMap(\.categories)

        if let transferToId {
            guard !group.categories.contains(where: { $0.id == transferToId }) else {
                throw BudgetStoreError.transferCategoriesMatch
            }
            guard let target = allCategories.first(where: { $0.id == transferToId }) else {
                throw BudgetDatabase.CategoryWriteError.categoryNotFound
            }
            guard target.isIncome == group.isIncome else {
                throw BudgetDatabase.CategoryWriteError.transferCategoryTypeMismatch
            }
        }

        try await deleteCategories(
            group.categories,
            group: group,
            transferToId: transferToId,
            database: database
        )
    }

    private func deleteCategories(
        _ categories: [Category],
        group: CategoryGroup?,
        transferToId: String?,
        database: BudgetDatabase
    ) async throws {
        let sourceIds = categories.map(\.id)
        if transferToId == nil {
            for category in categories {
                if try await database.categoryRequiresTransfer(id: category.id) {
                    throw BudgetStoreError.missingTransferDestination
                }
            }
        }

        // Same read-generate-apply shape as transferBudget: the plan is read
        // once, then the whole batch lands in one atomic apply.
        let plan = try transferToId.map {
            try database.categoryTransferPlan(sourceCategoryIds: sourceIds, toCategoryId: $0)
        }

        var messages: [CRDTMessage] = []
        for write in plan?.budgetWrites ?? [] {
            var fields: [(column: String, value: (any Sendable)?)] = []
            if write.createsRow {
                fields.append(("month", write.monthInt))
                fields.append(("category", write.categoryId))
            }
            fields.append(("amount", write.amount))
            messages += try await messageGenerator.messages(dataset: write.table, row: write.rowId, fields: fields)
        }
        for mapping in plan?.mappings ?? [] {
            messages += try await messageGenerator.messages(
                dataset: CategoryMapping.datasetName,
                row: mapping.id,
                fields: [("transferId", mapping.targetId)]
            )
        }
        for category in categories {
            try await messages.append(messageGenerator.messageForDelete(category))
        }
        if let group {
            messages += try await messageGenerator.messages(
                dataset: CategoryGroup.datasetName,
                row: group.id,
                fields: [("tombstone", 1)]
            )
        }

        for message in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Record a location for a payee (optimistic local-first). Callers are
    /// responsible for the server-version guard and 500 m dedupe — this
    /// method just writes.
    func createPayeeLocation(_ location: PayeeLocation) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("createPayeeLocation() - payee: \(location.payeeId, privacy: .private)")

        // 1. Insert locally (optimistic)
        try database.insertPayeeLocation(location)
        logger.debug("Payee location inserted locally")

        // 2. Generate CRDT messages
        let messages = try await messageGenerator.messagesForInsert(location)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages for payee location")

        // 3. Store messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Tombstone a recorded payee location (optimistic local-first).
    func deletePayeeLocation(_ location: PayeeLocation) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("deletePayeeLocation() - id: \(location.id, privacy: .private)")

        // 1. Tombstone locally (optimistic)
        try database.tombstonePayeeLocation(id: location.id)

        // 2. Generate the tombstone CRDT message
        let message = try await messageGenerator.messageForDelete(location)

        // 3. Store the message and update merkle
        for msg in try database.insertMessages([message]) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Tombstone several recorded payee locations at once ("Clear All
    /// Locations"). One tombstone message per location, but a single sync —
    /// looping `deletePayeeLocation` would kick off a sync per row.
    func deletePayeeLocations(_ locations: [PayeeLocation]) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !locations.isEmpty else { return }

        logger.debug("deletePayeeLocations() - count: \(locations.count, privacy: .public)")

        // 1. Tombstone locally (optimistic)
        for location in locations {
            try database.tombstonePayeeLocation(id: location.id)
        }

        // 2. Generate one tombstone CRDT message per location
        var messages: [CRDTMessage] = []
        for location in locations {
            try await messages.append(messageGenerator.messageForDelete(location))
        }

        // 3. Store the messages and update merkle
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    // MARK: - Synced Preferences

    /// Generic writer for any preference key in Actual's `preferences` table.
    /// Emits CRDT messages, applies locally, updates the Merkle tree, and pushes to server in background.
    /// Passing `value: nil` sets the preference value to null / clears it.
    func setPreference(key: String, value: String?) async throws {
        try await setPreferences([(key, value)])
    }

    /// Writes several `preferences` rows in one transaction, so none lands without the others.
    func setPreferences(_ rows: [(key: String, value: String?)]) async throws {
        guard let database else { throw SyncError.notConfigured }

        var messages: [CRDTMessage] = []
        for (key, value) in rows {
            logger.debug("setPreferences() - key: \(key, privacy: .public)")
            let fields: [(column: String, value: (any Sendable)?)] = [("value", value)]
            messages += try await messageGenerator.messages(dataset: "preferences", row: key, fields: fields)
        }

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Persist the currency code to the budget's `preferences` table (Actual's
    /// `defaultCurrencyCode`), so the choice survives a relaunch and syncs to
    /// other clients (GH #59).
    ///
    /// Upstream compatibility: Actual's web/desktop Settings view
    /// (`packages/desktop-client/src/components/settings/index.tsx`) treats
    /// currency support as an experimental feature and resets `defaultCurrencyCode`
    /// to empty if `flags.currency` is not enabled. Persisting `flags.currency = "true"`
    /// alongside a non-empty currency code prevents upstream from wiping the
    /// preference on the user's next visit to Settings (GH #668).
    func updateCurrencyCode(_ code: String) async throws {
        try await setPreference(key: "defaultCurrencyCode", value: code)
        if !code.isEmpty {
            try await setPreference(key: "flags.currency", value: "true")
        }
    }

    /// Persists or clears a credit card account configuration in the budget's `preferences` table
    /// under `actuali:credit_card:<accountId>`, so it syncs across all devices.
    ///
    /// Upstream compatibility: Actual's `preferences` table (`packages/loot-core/src/server/preferences/app.ts`)
    /// is a key-value store (`id TEXT PRIMARY KEY, value TEXT`) that treats unknown preference keys as passthrough
    /// synced items without schema constraints or client-side side-effects.
    func setCreditCardConfig(accountId: String, config: CreditCardConfig?) async throws {
        try await setEncodedPreference(key: BudgetDatabase.creditCardPreferenceKey(for: accountId), config: config)
    }

    /// Persists or clears a loan account configuration in the budget's `preferences`
    /// table under `actuali:loan:<accountId>`, so it syncs across all devices.
    /// Same passthrough guarantee as `setCreditCardConfig` above.
    func setLoanConfig(accountId: String, config: LoanConfig?) async throws {
        try await setEncodedPreference(key: BudgetDatabase.loanPreferenceKey(for: accountId), config: config)
    }

    /// Persists or clears a deposit account configuration in the budget's
    /// `preferences` table under `actuali:deposit:<accountId>`, so it syncs
    /// across all devices. Same passthrough guarantee as the two above.
    func setDepositConfig(accountId: String, config: DepositConfig?) async throws {
        try await setEncodedPreference(key: BudgetDatabase.depositPreferenceKey(for: accountId), config: config)
    }

    /// Stores `config` as the JSON value of `key`, or clears the key when nil.
    private func setEncodedPreference(key: String, config: (some Encodable)?) async throws {
        let jsonString = try config.map { try String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
        try await setPreference(key: key, value: jsonString)
    }

    /// Persists changed card-to-account mappings one per preference row, so concurrent
    /// edits to different keywords converge instead of replacing the whole dictionary.
    func setCardAccountMappings(
        _ mappings: [String: String],
        replacing previous: [String: String]
    ) async throws {
        guard let database else { throw SyncError.notConfigured }
        let changedKeywords = Set(mappings.keys)
            .union(previous.keys)
            .filter { mappings[$0] != previous[$0] }
            .sorted()
        guard !changedKeywords.isEmpty else { return }

        var messages: [CRDTMessage] = []
        for keyword in changedKeywords {
            let fields: [(column: String, value: (any Sendable)?)] = [("value", mappings[keyword])]
            messages += try await messageGenerator.messages(
                dataset: "preferences",
                row: BudgetDatabase.cardMappingPreferenceKey(for: keyword),
                fields: fields
            )
        }
        for message in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Set the budgeted amount for a category in a month (optimistic
    /// local-first). Mirrors upstream setBudget: update the existing
    /// (month, category) row's amount, or create the row with the
    /// {YYYYMM}-{categoryId} id and its month/category columns.
    func setBudgetAmount(month: String, categoryId: String, amount: Int) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("setBudgetAmount() - month: \(month, privacy: .public), category: \(categoryId, privacy: .private), amount: \(amount, privacy: .private)")

        guard let cell = try database.budgetCell(month: month, categoryId: categoryId) else {
            throw SyncError.budgetTableMissing
        }

        // 1. Generate CRDT messages (before any DB write, so an HLC failure
        //    leaves nothing stranded)
        var fields: [(column: String, value: (any Sendable)?)] = []
        if !cell.exists {
            fields.append(("month", cell.monthInt))
            fields.append(("category", categoryId))
        }
        fields.append(("amount", amount))
        let messages = try await messageGenerator.messages(dataset: cell.table, row: cell.rowId, fields: fields)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving
        //    from another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Write Actual's synced manual next-month buffer. This mirrors
    /// `packages/loot-core/src/server/budget/actions.ts:setBuffer`, which
    /// updates or inserts `zero_budget_months` and lets the CRDT log carry
    /// the row to other clients.
    func setBudgetBuffer(month: String, amount: Int) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard amount >= 0 else {
            throw SyncError.serverError(String(localized: "error.invalidAmount"))
        }
        guard try database.zeroBudgetMonthsTableExists() else { throw SyncError.budgetTableMissing }
        let messages = try await messageGenerator.messages(
            dataset: "zero_budget_months", row: month, fields: [("buffered", amount)]
        )
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Move budgeted funds between two categories in a month, or between a
    /// category and "To Budget" (nil side), optimistic local-first. Mirrors
    /// upstream transferCategory / coverOverspending / transferAvailable
    /// (loot-core budget/actions.ts): the source cell's amount shrinks, the
    /// destination cell's grows, and the To Budget figure — being derived —
    /// needs no write at all. Both cells go out in one message batch so a
    /// failure can't strand half the transfer.
    func transferBudget(month: String, fromCategoryId: String?, toCategoryId: String?, amount: Int) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("transferBudget() - month: \(month, privacy: .public), from: \(fromCategoryId ?? "to-budget", privacy: .private), to: \(toCategoryId ?? "to-budget", privacy: .private), amount: \(amount, privacy: .private)")

        // 1. Generate CRDT messages for both cells (before any DB write, so
        //    an HLC failure leaves nothing stranded)
        var messages: [CRDTMessage] = []
        for (categoryId, delta) in [(fromCategoryId, -amount), (toCategoryId, amount)] {
            guard let categoryId else { continue } // To Budget side is derived
            guard let cell = try database.budgetCell(month: month, categoryId: categoryId) else {
                throw SyncError.budgetTableMissing
            }
            var fields: [(column: String, value: (any Sendable)?)] = []
            if !cell.exists {
                fields.append(("month", cell.monthInt))
                fields.append(("category", categoryId))
            }
            fields.append(("amount", cell.amount + delta))
            messages += try await messageGenerator.messages(dataset: cell.table, row: cell.rowId, fields: fields)
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving
        //    from another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Set categories' carryover ("rollover overspending") flags on every
    /// month in `months`, optimistic local-first. Mirrors upstream
    /// setCategoryCarryover / setCarryover (loot-core budget/actions.ts):
    /// each month reuses its existing (month, category) row or creates the
    /// {YYYYMM}-{categoryId} one, and the flag lands as 1/0. All months go
    /// out in one message batch, like upstream's batchMessages.
    func setBudgetCarryover(months: [String], categoryIds: [String], flag: Bool) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !months.isEmpty, !categoryIds.isEmpty else { return }

        logger.debug("setBudgetCarryover() - months: \(months.count, privacy: .public), categories: \(categoryIds.count, privacy: .public), flag: \(flag, privacy: .public)")

        // 1. Generate CRDT messages for every month (before any DB write, so
        //    an HLC failure leaves nothing stranded)
        var messages: [CRDTMessage] = []
        for month in months {
            for categoryId in categoryIds {
                guard let cell = try database.budgetCell(month: month, categoryId: categoryId) else {
                    throw SyncError.budgetTableMissing
                }
                var fields: [(column: String, value: (any Sendable)?)] = []
                if !cell.exists {
                    fields.append(("month", cell.monthInt))
                    fields.append(("category", categoryId))
                }
                fields.append(("carryover", flag ? 1 : 0))
                messages += try await messageGenerator.messages(dataset: cell.table, row: cell.rowId, fields: fields)
            }
        }
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving
        //    from another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    func resetIncomeCarryover(month: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        try await setBudgetCarryover(
            months: [month],
            categoryIds: database.incomeCategoryIds(),
            flag: false
        )
    }

    /// Store parsed goal templates into `categories.goal_def` (optimistic
    /// local-first). Mirrors upstream `storeTemplates` (goal-template.ts): the
    /// JSON template array plus a `template_settings` source marker, batched
    /// into one message set. nil goalDef clears the column (a UI-managed
    /// category being handed back to notes).
    func storeGoalDefs(_ updates: [(categoryId: String, goalDef: String?, source: String)]) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !updates.isEmpty else { return }

        logger.debug("storeGoalDefs() - categories: \(updates.count, privacy: .public)")

        var messages: [CRDTMessage] = []
        for update in updates {
            let fields: [(column: String, value: (any Sendable)?)] = [
                ("goal_def", update.goalDef),
                ("template_settings", "{\"source\": \"\(update.source)\"}"),
            ]
            messages += try await messageGenerator.messages(
                dataset: "categories", row: update.categoryId, fields: fields
            )
        }

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Store cleanup definitions parsed from notes without disturbing goal
    /// definitions or the category's automation source marker.
    func storeCleanupDefs(_ updates: [(categoryId: String, cleanupDef: String?)]) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !updates.isEmpty else { return }

        var messages: [CRDTMessage] = []
        for update in updates {
            messages += try await messageGenerator.messages(
                dataset: "categories", row: update.categoryId,
                fields: [("cleanup_def", update.cleanupDef)]
            )
        }
        for message in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(message.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        scheduleAutomaticSync()
    }

    /// Store one category's automations from the editor UI — goal_def,
    /// cleanup_def and the template_settings source marker in one message
    /// batch (upstream `budget/set-category-automations`). nil defs clear
    /// the columns.
    func storeCategoryAutomations(
        categoryId: String,
        goalDef: String?,
        cleanupDef: String?,
        source: String
    ) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("storeCategoryAutomations() - source: \(source, privacy: .public)")

        let fields: [(column: String, value: (any Sendable)?)] = [
            ("goal_def", goalDef),
            ("cleanup_def", cleanupDef),
            ("template_settings", "{\"source\": \"\(source)\"}"),
        ]
        let messages = try await messageGenerator.messages(
            dataset: "categories", row: categoryId, fields: fields
        )

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Create (or revive) a cleanup pool row — upstream `resolveCleanupGroup`
    /// writes the row through the sync engine so other clients see the pool.
    func upsertCleanupGroup(id: String, name: String) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("upsertCleanupGroup() - name: \(name, privacy: .private)")

        let fields: [(column: String, value: (any Sendable)?)] = [
            ("name", name),
            ("tombstone", 0),
        ]
        let messages = try await messageGenerator.messages(
            dataset: "cleanup_groups", row: id, fields: fields
        )

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Write the budget amounts and goal columns a template run produced, all
    /// in one message batch (upstream's setBudgets + setGoals under a single
    /// batchMessages). Both write the same (month, category) row, so the two
    /// lists are merged per category before generating messages — creating
    /// the row once with its month/category identity when it doesn't exist.
    func applyGoalTemplateWrites(
        month: String,
        budgets: [GoalTemplateEngine.BudgetWrite],
        goals: [GoalTemplateEngine.GoalWrite],
        writeFalseLongGoalsAsZero: Bool = false
    ) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard !budgets.isEmpty || !goals.isEmpty else { return }

        logger.debug("applyGoalTemplateWrites() - month: \(month, privacy: .public), budgets: \(budgets.count, privacy: .public), goals: \(goals.count, privacy: .public)")

        let budgetsByCategory = Dictionary(uniqueKeysWithValues: budgets.map { ($0.category, $0) })
        let goalsByCategory = Dictionary(uniqueKeysWithValues: goals.map { ($0.category, $0) })

        var messages: [CRDTMessage] = []
        for categoryId in Set(budgetsByCategory.keys).union(goalsByCategory.keys).sorted() {
            guard let cell = try database.budgetCell(month: month, categoryId: categoryId) else {
                throw SyncError.budgetTableMissing
            }
            var fields: [(column: String, value: (any Sendable)?)] = []
            if !cell.exists {
                fields.append(("month", cell.monthInt))
                fields.append(("category", categoryId))
            }
            if let budget = budgetsByCategory[categoryId] {
                fields.append(("amount", budget.amount))
            }
            if let goal = goalsByCategory[categoryId] {
                fields.append(("goal", goal.goal))
                // Goal templates store false as null; cleanup explicitly
                // writes 0 when it resets a drained source's goal.
                fields.append((
                    "long_goal",
                    goal.longGoal ? 1 : (writeFalseLongGoalsAsZero ? 0 : nil)
                ))
            }
            messages += try await messageGenerator.messages(
                dataset: cell.table, row: cell.rowId, fields: fields
            )
        }

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Write one synced preference (the `preferences` table), e.g. the
    /// `flags.goalTemplatesEnabled` feature flag — same shape as
    /// `updateCurrencyCode`, which predates this generic path.
    func setPreference(id: String, value: String) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("setPreference() - id: \(id, privacy: .public)")

        let messages = try await messageGenerator.messages(
            dataset: "preferences", row: id, fields: [("value", value)]
        )

        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Save the note attached to a row — a category, for now (GH #131) —
    /// optimistic local-first. Mirrors upstream notes-save (loot-core
    /// server/notes/app.ts): a single `note` cell on the `notes` table, keyed
    /// by the annotated row's own id. No row is created up front: the CRDT
    /// apply upserts, so a category that has never been annotated gets its row
    /// from this write.
    ///
    /// Clearing a note saves an empty string rather than tombstoning the row,
    /// again matching upstream — a tombstone would leave other clients showing
    /// the stale note, since they read the note column, not the tombstone.
    ///
    /// Requires the `notes` table: without it `applyMessages` would skip the
    /// local apply as unknown schema and the write would look like it worked
    /// while changing nothing on screen.
    func setNote(id: String, note: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard try database.notesTableExists() else { throw SyncError.notesTableMissing }

        logger.debug("setNote() - row: \(id, privacy: .private), length: \(note.count, privacy: .public)")

        // 1. Generate CRDT messages (before any DB write, so an HLC failure
        //    leaves nothing stranded)
        let messages = try await messageGenerator.messages(
            dataset: "notes", row: id, fields: [("note", note)]
        )

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving from
        //    another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push in the background — the Save button awaits this write, and
        //    an unreachable server must not hold the sheet open (issue #125).
        scheduleAutomaticSync()
    }

    /// Create or update a rule (optimistic local-first). Mirrors upstream
    /// `rule-add` / `rule-update` (loot-core server/rules/app.ts): the whole row
    /// is written every time — stage, conditionsOp, conditions and actions — so
    /// a rule edited on two devices converges on one client's complete rule
    /// rather than an interleaving of both, which is what upstream's `db.update`
    /// of the same four columns produces.
    ///
    /// Requires the `rules` table: without it `applyMessages` would skip the
    /// local apply as unknown schema and the save would look like it worked.
    func saveRule(_ rule: Rule) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard try database.rulesTableExists() else { throw SyncError.rulesTableMissing }

        logger.debug("saveRule() - id: \(rule.id, privacy: .private), conditions: \(rule.conditions.count, privacy: .public), actions: \(rule.actions.count, privacy: .public)")

        // 1. Generate CRDT messages (before any DB write, so an HLC failure
        //    leaves nothing stranded)
        let messages = try await messageGenerator.messagesForInsert(rule)

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving from
        //    another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Tombstone a rule (optimistic local-first), upstream `rule-delete`.
    /// The caller is responsible for refusing to delete a schedule's rule —
    /// see `BudgetStore.deleteRule`.
    func deleteRule(_ rule: Rule) async throws {
        guard let database else { throw SyncError.notConfigured }
        guard try database.rulesTableExists() else { throw SyncError.rulesTableMissing }

        logger.debug("deleteRule() - id: \(rule.id, privacy: .private)")

        let message = try await messageGenerator.messageForDelete(rule)
        for msg in try database.applyMessagesAndInsertMessages([message]) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    /// Advance a schedule's next date after posting (optimistic local-first).
    /// Mirrors loot-core setNextDate (non-reset branch): `local_next_date`
    /// moves, and `local_next_date_ts` copies the CURRENT `base_next_date_ts`
    /// so the local override stays valid (per the v_schedules CASE rule) until
    /// another client resets the base. `base_next_date`/`base_next_date_ts`
    /// are never touched.
    func advanceScheduleNextDate(nextDateRowId: String, newNextDate: Int, baseNextDateTs: Int64?) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("advanceScheduleNextDate() - row: \(nextDateRowId, privacy: .private), newDate: \(newNextDate, privacy: .public)")

        // 1. Generate CRDT messages (before any DB write, so an HLC failure
        //    leaves nothing stranded)
        // .map flattens Int64? into Any? so a NULL base ts serializes through
        // CRDTValue's nil case ("0:"), the null loot-core's setNextDate writes.
        let fields: [(column: String, value: (any Sendable)?)] = [
            ("local_next_date", newNextDate),
            ("local_next_date_ts", baseNextDateTs.map { $0 as any Sendable }),
        ]
        let messages = try await messageGenerator.messages(dataset: "schedules_next_date", row: nextDateRowId, fields: fields)
        logger.debug("Generated \(messages.count, privacy: .public) CRDT messages")

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local advance and the identical advance
        //    arriving from another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()
        logger.debug("Messages stored, merkle updated (hash: \(self.merkle.root.hash, privacy: .public))")

        // 4. Push to the server in the background
        scheduleAutomaticSync()
    }

    /// Skip the current occurrence. Port of loot-core `skipNextDate`: search
    /// for the next occurrence starting the day AFTER the current one, and
    /// move only the local override.
    func skipScheduleNextDate(_ schedule: ScheduleSummary) async throws {
        guard let currentNextDate = schedule.nextDate,
              case .recurring(let config)? = schedule.dateCondition
        else { throw ScheduleWriteError.notRecurring }

        guard let next = ScheduleRecurrence.nextOccurrence(
            config: config,
            onOrAfter: ScheduleRecurrence.skipSearchStart(from: currentNextDate, config: config)
        ),
            next != currentNextDate
        else { return }

        try await setScheduleNextDate(schedule, to: next, reset: false)
    }

    /// Post a transaction for a schedule now. Port of loot-core
    /// `postTransactionForSchedule`.
    ///
    /// Deliberately does NOT advance the next date — upstream leaves that to
    /// the advance service, which will see the posted transaction through the
    /// same dedup guard the auto-poster uses and move the schedule on.
    func postScheduleTransaction(_ schedule: ScheduleSummary, today: Bool) async throws {
        guard let accountId = schedule.accountId else { throw ScheduleWriteError.noAccount }
        guard let database else { throw SyncError.notConfigured }
        let date = today ? DayDate.today() : (schedule.nextDate ?? DayDate.today())

        var transaction = Transaction(
            id: UUID().uuidString.lowercased(),
            accountId: accountId,
            date: date.yyyymmdd,
            amount: schedule.postAmount,
            payeeId: schedule.payeeId,
            payeeName: nil,
            categoryId: schedule.categoryId,
            categoryName: nil,
            notes: nil,
            cleared: false,
            reconciled: false,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )
        transaction.schedule = schedule.id
        // Apply the linked rule's actions directly (loot-core parity).
        // RulesEngine.apply skips schedule rules when transaction.schedule is
        // already set, so actions fire once here and won't double-apply during
        // createTransaction's general rules pass.
        let actionResult = RulesEngine.apply(
            actions: ScheduleConditions.actions(from: schedule.actionsJSON),
            to: transaction,
            ruleId: schedule.id
        )
        guard !actionResult.isDeleted else { return }
        transaction = actionResult.transaction
        transaction.schedule = schedule.id
        if try database.transferAccountId(forPayeeId: transaction.payeeId) != nil {
            if let transfer = try scheduledTransfer(for: transaction, in: database) {
                try await createTransfer(source: transfer.source, target: transfer.target)
            } else {
                try await createTransaction(transaction, applyRules: true)
            }
        } else {
            try await createTransaction(transaction, applyRules: true)
        }
    }

    /// Mark a schedule finished, or restart it. Restarting also resets the
    /// next date, matching the web's "restart" menu item
    /// (`resetNextDate: true`) — a schedule resumed without that would still
    /// be sitting on a date in the past.
    func setScheduleCompleted(
        _ schedule: ScheduleSummary,
        completed: Bool,
        today: DayDate = .today()
    ) async throws {
        try await updateScheduleColumns(
            scheduleId: schedule.id,
            fields: [("completed", completed ? 1 : 0)]
        )

        guard !completed,
              let date = schedule.dateCondition,
              let next = ScheduleConditions.nextDate(for: date, from: today)
        else { return }
        try await setScheduleNextDate(schedule, to: next, reset: true)
    }

    /// Apply one schedule write plan: local rows, CRDT messages, JSON-path
    /// cache, push.
    ///
    /// All of a plan's rows go out in a single message batch, so a failure
    /// can't leave a schedule with a rule but no next date — the state that
    /// makes a schedule invisible to the web.
    private func commit(_ plan: ScheduleWritePlan) async throws {
        guard let database else { throw SyncError.notConfigured }

        // 1. Generate every message first, before any DB write, so an HLC
        //    failure leaves nothing stranded.
        var messages: [CRDTMessage] = []
        for write in plan.writes {
            messages += try await messageGenerator.messages(
                dataset: write.dataset, row: write.row, fields: write.fields
            )
        }

        // 2. Apply locally (optimistic) through the same LWW upsert incoming
        //    messages use, so a local edit and the identical edit arriving
        //    from another device converge byte-for-byte.
        // 3. Apply and store messages atomically, then update merkle
        for msg in try database.applyMessagesAndInsertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        // 4. Local-only derived cache; never synced (see BudgetDatabase).
        if let conditions = plan.conditions {
            try database.writeScheduleJSONPaths(
                scheduleId: plan.scheduleId, conditions: conditions
            )
        }

        // 5. Push in the background — the save button awaits this write, and
        //    an unreachable server must not hold the editor open (issue #125).
        scheduleAutomaticSync()
    }

    private func schedulePlan(
        fields: ScheduleFormFields,
        existing: ScheduleSummary?,
        today: DayDate,
        resetNextDate: Bool = false
    ) throws -> ScheduleWritePlan {
        guard let database else { throw SyncError.notConfigured }

        if let name = fields.normalizedName,
           try database.scheduleNameExists(name, excluding: existing?.id) {
            throw ScheduleWriteError.duplicateName(name)
        }

        if let existing {
            return try ScheduleWriteBuilder.updatePlan(
                schedule: existing, fields: fields, now: Self.nowMilliseconds(),
                today: today, resetRequested: resetNextDate
            )
        }
        return try ScheduleWriteBuilder.createPlan(
            fields: fields,
            scheduleId: UUID().uuidString.lowercased(),
            ruleId: UUID().uuidString.lowercased(),
            nextDateRowId: UUID().uuidString.lowercased(),
            now: Self.nowMilliseconds(),
            today: today
        )
    }

    /// The preference and its auto-posting schedule must succeed or fail together.
    func saveCreditCard(
        accountId: String,
        config: CreditCardConfig?,
        existing: ScheduleSummary?,
        fields: ScheduleFormFields?
    ) async throws -> CreditCardConfig? {
        var config = config
        var plan: ScheduleWritePlan
        if let fields {
            plan = try schedulePlan(fields: fields, existing: existing, today: .today())
            config?.annualFeeScheduleId = plan.scheduleId
        } else if let existing {
            plan = ScheduleWriteBuilder.deletePlan(schedule: existing)
        } else {
            try await setCreditCardConfig(accountId: accountId, config: config)
            return config
        }
        let value = try config.map { try String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
        plan.writes.append(.init(
            dataset: "preferences", row: BudgetDatabase.creditCardPreferenceKey(for: accountId),
            fields: [("value", value)]
        ))
        try await commit(plan)
        return config
    }

    /// Create a schedule and its linked rule (optimistic local-first).
    /// Mirrors loot-core `createSchedule`.
    @discardableResult
    func createSchedule(fields: ScheduleFormFields, today: DayDate = .today()) async throws -> String {
        let plan = try schedulePlan(fields: fields, existing: nil, today: today)
        logger.debug("createSchedule() - id: \(plan.scheduleId, privacy: .private)")
        try await commit(plan)
        return plan.scheduleId
    }

    /// Update a schedule's fields, merging into its existing rule.
    /// Mirrors loot-core `updateSchedule`.
    func updateSchedule(
        _ schedule: ScheduleSummary,
        fields: ScheduleFormFields,
        resetNextDate: Bool = false,
        today: DayDate = .today()
    ) async throws {
        let plan = try schedulePlan(fields: fields, existing: schedule, today: today, resetNextDate: resetNextDate)
        logger.debug("updateSchedule() - id: \(schedule.id, privacy: .private)")
        try await commit(plan)
    }

    /// Tombstone a schedule and its rule. Mirrors loot-core `deleteSchedule`.
    func deleteSchedule(_ schedule: ScheduleSummary) async throws {
        logger.debug("deleteSchedule() - id: \(schedule.id, privacy: .private)")
        try await commit(ScheduleWriteBuilder.deletePlan(schedule: schedule))
    }

    /// Move a schedule's next date. `reset` bumps the canonical base; the
    /// non-reset branch moves only the local override.
    func setScheduleNextDate(
        _ schedule: ScheduleSummary,
        to newNextDate: DayDate,
        reset: Bool
    ) async throws {
        guard let plan = ScheduleWriteBuilder.nextDatePlan(
            schedule: schedule,
            newNextDate: newNextDate,
            reset: reset,
            now: Self.nowMilliseconds()
        )
        else { return }
        try await commit(plan)
    }

    /// Write plain columns on the schedule row (complete, restart).
    func updateScheduleColumns(
        scheduleId: String,
        fields: [(column: String, value: (any Sendable)?)]
    ) async throws {
        try await commit(ScheduleWriteBuilder.scheduleColumnsPlan(
            scheduleId: scheduleId, fields: fields
        ))
    }

    /// Millisecond epoch, the unit `schedules_next_date` timestamps use.
    private static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// Force immediate sync (pull-to-refresh)
    @discardableResult
    func syncNow() async -> Bool {
        logger.info("syncNow() called - forcing immediate sync")
        let retryTask = syncTask
        syncTask = nil
        retryTask?.cancel()
        await retryTask?.value
        return await performSync()
    }

    /// Recover from a stuck out-of-sync state by discarding the last-synced
    /// marker, then running a sync: the next pass re-requests everything after
    /// the local message log's high-water mark rather than after the last
    /// successful sync. The Merkle tree is deliberately left alone — it is
    /// re-derived from the message log on the next sync anyway, and blanking it
    /// used to hand `fullSync` an excuse to adopt the server's tree and declare
    /// parity it hadn't earned (#99, #121).
    func resetSyncState() async {
        logger.notice("resetSyncState() - clearing lastSyncedTimestamp")
        let retryTask = syncTask
        syncTask = nil
        retryTask?.cancel()
        await retryTask?.value
        _ = await activeSyncTask?.value
        await diagnosticLog.recordResyncTriggered(
            reason: .manualReset,
            sessionID: diagnosticSessionID
        )
        lastSyncedTimestamp = nil
        retryDelay = 5
        try? saveClock()
        await performSync()
    }

    /// Automatic sync with rate limiting (for foreground events, after transaction creation, etc.)
    /// Skips sync if last successful sync was less than `rateLimitWindow` ago
    /// - Returns: whether the data is freshly synced — true when this call's
    ///   sync succeeded, and also on the rate-limited skip, which by
    ///   construction only fires when a sync SUCCEEDED within the window
    ///   (`shouldSkipAutomaticSync` reads `lastSuccessfulSyncTime`).
    @discardableResult
    func automaticSync() async -> Bool {
        if shouldSkipAutomaticSync() {
            logger.debug("automaticSync() skipped - rate limited (last sync inside the window, nothing new locally)")
            return true
        }
        logger.debug("automaticSync() proceeding with sync")
        return await performSync()
    }

    /// Start `automaticSync()` in the background and return immediately.
    ///
    /// Every write path commits its rows and CRDT messages *before* calling
    /// this, so pushing them is catch-up work the writer must not wait on.
    /// Awaiting it here made adding a transaction hang for the whole
    /// URLSession timeout (30s per request) whenever the server was
    /// unreachable, because the UI awaits the write all the way down from the
    /// save button (issue #125). Failures still reach `stateSubject` and the
    /// retry ladder exactly as before.
    ///
    /// Writes that arrive while a push is in flight coalesce onto a single
    /// trailing push: a burst (split save, Wallet import) doesn't stampede the
    /// server, and messages written mid-push still go out.
    private func scheduleAutomaticSync() {
        guard pushTask == nil else {
            logger.debug("scheduleAutomaticSync() - push in flight, coalescing onto a trailing sync")
            pushNeededAfterCurrent = true
            return
        }
        startPushTask(rateLimited: true)
    }

    /// Callers that may be suspended right after writing (App Intents run
    /// headless and can be frozen as soon as they return their result) await
    /// this so the deferred push still gets its chance. Drains trailing pushes
    /// too — `finishPushTask` has already swapped `pushTask` by the time a
    /// task's `value` returns.
    func flushPendingSync() async {
        while let pushTask {
            await pushTask.value
        }
    }

    /// Cancel deferred work when the owning budget is being torn down. The
    /// push task must be awaited so it cannot continue using the old database.
    func cancelPendingSync() async {
        let retryTask = syncTask
        let pushTask = self.pushTask
        let activeSyncTask = self.activeSyncTask

        syncTask = nil
        self.pushTask = nil
        self.activeSyncTask = nil
        activeSyncID = nil
        pushNeededAfterCurrent = false

        retryTask?.cancel()
        pushTask?.cancel()
        activeSyncTask?.cancel()

        await retryTask?.value
        await pushTask?.value
        _ = await activeSyncTask?.value
    }

    /// Whether local writes are still waiting to reach the server. Call after
    /// `flushPendingSync()` to find out whether the push actually landed —
    /// pushes are detached, so a write path can't return that answer itself
    /// (issue #139).
    func hasPendingLocalWrites() -> Bool {
        hasUnsyncedLocalMessages()
    }

    /// Whether this row still has a message newer than the sync watermark.
    /// Unrelated pending rows do not affect this transaction's outcome.
    func hasPendingLocalWrites(dataset: String, row: String) -> Bool {
        guard let database,
              let timestamps = try? database.messageTimestamps(dataset: dataset, row: row),
              !timestamps.isEmpty else { return false }
        let watermark = lastSyncedTimestamp ?? downloadBaselineTimestamp
        guard let watermark, !watermark.isEmpty else { return true }
        return timestamps.contains { $0 > watermark }
    }

    private func startPushTask(rateLimited: Bool) {
        pushNeededAfterCurrent = false
        // Assigned synchronously on the actor, so the body can't observe a
        // stale `pushTask` before this returns.
        pushTask = Task {
            if rateLimited {
                await automaticSync()
            } else {
                // This push exists *because* new local messages landed during
                // the previous one, so the 1s rate limiter must not swallow it.
                await performSync()
            }
            finishPushTask()
        }
    }

    private func finishPushTask() {
        pushTask = nil
        if pushNeededAfterCurrent {
            logger.debug("finishPushTask() - running the coalesced trailing sync")
            startPushTask(rateLimited: false)
        }
    }

    // MARK: - Sync Logic

    /// Returns true if automatic sync should be skipped due to rate limiting.
    ///
    /// The window only ever suppresses a redundant *pull* — several foreground
    /// triggers landing at once. It must never suppress a *push*: a skipped
    /// sync drops the local write until something else syncs, and in the
    /// headless Shortcuts/App Intent path nothing else does before the process
    /// is suspended. `LogTransactionIntent` awaits `ensureBudgetReady()`, which
    /// ends in the launch `syncOnForeground()`, so the Wallet write always
    /// landed inside the window and only reached the server the next time the
    /// app was opened (issue #139).
    private func shouldSkipAutomaticSync() -> Bool {
        guard let lastSync = lastSuccessfulSyncTime else {
            return false // No previous sync, allow it
        }
        guard now().timeIntervalSince(lastSync) < rateLimitWindow else {
            return false // Outside the window
        }
        return !hasUnsyncedLocalMessages()
    }

    /// True when messages_crdt holds a message the last successful sync didn't
    /// cover. HLC timestamps are fixed-width and sort lexicographically, so the
    /// high-water mark comparison is exact.
    private func hasUnsyncedLocalMessages() -> Bool {
        guard let database else { return false }
        guard let maxTimestamp = try? database.getMaxMessageTimestamp(), !maxTimestamp.isEmpty else {
            return false // Nothing recorded locally, nothing to push
        }
        guard let lastSynced = lastSyncedTimestamp, !lastSynced.isEmpty else {
            return true // Never reconciled — assume there's something to send
        }
        return maxTimestamp > lastSynced
    }

    /// - Returns: true iff the sync completed successfully.
    @discardableResult
    private func performSync() async -> Bool {
        // A caller may have committed messages after the running pass read
        // its batch. Wait for it, then give this caller a fresh pass.
        while let inFlight = activeSyncTask {
            let id = activeSyncID
            _ = await inFlight.value
            if activeSyncID == id {
                activeSyncTask = nil
                activeSyncID = nil
            }
        }
        guard !Task.isCancelled else { return false }

        let id = UUID()
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.runSync()
        }
        activeSyncTask = task
        activeSyncID = id
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if activeSyncID == id {
            activeSyncTask = nil
            activeSyncID = nil
        }
        return result
    }

    @discardableResult
    private func runSync() async -> Bool {
        logger.info("performSync() starting...")
        await diagnosticLog.recordSyncStarted(sessionID: diagnosticSessionID)
        stateSubject.send(.syncing)

        do {
            try Task.checkCancellation()
            try await fullSync(since: nil, attemptCount: 0)
            try Task.checkCancellation()
            logger.info("performSync() completed successfully")
            await diagnosticLog.recordSyncFinished(.success, sessionID: diagnosticSessionID)
            stateSubject.send(.idle)
            retryDelay = 5 // reset on success
            lastSuccessfulSyncTime = now()
            return true
        } catch SyncError.offline {
            guard !Task.isCancelled else {
                await diagnosticLog.recordSyncFinished(.cancelled, sessionID: diagnosticSessionID)
                return false
            }
            logger.notice("performSync() failed - offline")
            await diagnosticLog.recordSyncFinished(.offline, sessionID: diagnosticSessionID)
            stateSubject.send(.offline)
            scheduleRetry()
            return false
        } catch {
            guard !Task.isCancelled else {
                await diagnosticLog.recordSyncFinished(.cancelled, sessionID: diagnosticSessionID)
                return false
            }
            logger.error("performSync() failed: \(error.localizedDescription, privacy: .public)")
            await diagnosticLog.recordSyncFinished(.failed, sessionID: diagnosticSessionID)
            stateSubject.send(.error(error.localizedDescription))
            scheduleRetry()
            return false
        }
    }

    private func fullSync(since: String?, attemptCount: Int) async throws {
        guard let database, let fileId, let groupId else {
            logger.error("fullSync() - not configured!")
            throw SyncError.notConfigured
        }

        logger.debug("fullSync() attempt #\(attemptCount, privacy: .public), since: \(since ?? "nil", privacy: .public), lastSynced: \(self.lastSyncedTimestamp ?? "nil", privacy: .public)")

        // The merkle must describe our own message log and nothing else: a
        // mismatch with the server's tree is the ONLY signal that we're missing
        // messages, so a tree claiming more than we hold makes the missing
        // window unreachable. Two ways the persisted tree drifts from the log:
        //
        //  - an older build overwrote it with the server's tree whenever the
        //    first sync had no lastSyncedTimestamp, recording parity for
        //    messages sync had skipped (#99). The lie is self-consistent — both
        //    sides then fold in the same new messages — so every later diff
        //    matched and the gap survived re-syncs and app updates, leaving
        //    balances stuck at stale, usually higher, amounts (#121).
        //  - `receiveMessages` commits to messages_crdt but the tree is only
        //    persisted at the end of a successful pass, so being killed in
        //    between drops timestamps from the tree that the log kept.
        //
        // Re-deriving from the log before the first comparison of a session
        // repairs both, and the diff recursion below then heals the data. One
        // pass over the log per session, one trie walk per active minute.
        if !hasDerivedMerkleFromLog {
            hasDerivedMerkleFromLog = true
            do {
                let derived = try database.deriveMerkleFromMessageLog()
                if derived.root.hash != merkle.root.hash {
                    logger.notice("Merkle disagreed with the message log (persisted \(self.merkle.root.hash, privacy: .public), derived \(derived.root.hash, privacy: .public)) - re-deriving")
                    merkle = derived
                }
            } catch {
                // Keep the persisted tree: a sync with a possibly stale merkle
                // still beats no sync at all.
                logger.warning("Could not derive merkle from message log: \(error, privacy: .public)")
            }
        }

        // Determine sync starting point
        // Use provided 'since', then lastSyncedTimestamp (if non-empty), then fallback
        let effectiveLastSynced = lastSyncedTimestamp.flatMap { $0.isEmpty ? nil : $0 }
        let sinceTimestamp: String
        if let since {
            sinceTimestamp = since
        } else if let lastSynced = effectiveLastSynced {
            sinceTimestamp = lastSynced
        } else if let baseline = downloadBaselineTimestamp, !baseline.isEmpty {
            // No valid lastSynced (fresh download, or reset sync state). The
            // downloaded snapshot's message high-water mark is the true sync
            // floor: everything the server has after it is missing locally no
            // matter how old. A fabricated recent window here (formerly 24h)
            // silently skipped every message between an older file snapshot
            // and yesterday (issue #99).
            logger.notice("No valid lastSyncedTimestamp, using snapshot high-water mark")
            sinceTimestamp = baseline
        } else {
            // No local messages at all — ask for the server's entire message
            // log, which only spans back to the file's last upload/reset.
            logger.notice("No valid lastSyncedTimestamp and empty message log, requesting full server log")
            sinceTimestamp = HLCTimestamp.zero.toString()
        }

        logger.debug("Using sinceTimestamp: \(sinceTimestamp, privacy: .public)")

        // Get local messages to send. On recursion this starts from the merkle
        // diff point, so the server also receives local messages older than
        // lastSyncedTimestamp that it turned out to be missing (matches
        // upstream fullSync, which sends getMessagesSince(since)).
        let localMessages: [CRDTMessage]
        if since != nil || effectiveLastSynced != nil {
            localMessages = try database.getMessagesSince(sinceTimestamp)
        } else {
            // Fresh download / no valid lastSynced, so there's no last-synced
            // window to send from. Send everything newer than the download
            // baseline (the server's high-water mark captured at load); those
            // are genuine local writes made after download, and a write made
            // before the first sync completes would otherwise sit unsent until
            // something else changed it (actios-4k4). The baseline keeps us from
            // re-pushing the entire downloaded history.
            let baseline = downloadBaselineTimestamp ?? ""
            localMessages = try database.getMessagesSince(baseline)
            logger.debug("No valid lastSynced - sending \(localMessages.count, privacy: .public) local message(s) since download baseline")
        }
        logger.debug("Found \(localMessages.count, privacy: .public) local messages to send")

        // Encode request
        let requestData = try encoder.encode(
            messages: localMessages,
            fileId: fileId,
            groupId: groupId,
            keyId: encryptKeyId,
            since: sinceTimestamp
        )
        logger.debug("Encoded request: \(requestData.count, privacy: .public) bytes")

        // POST to server
        await diagnosticLog.recordSyncRequestMessageCount(localMessages.count, sessionID: diagnosticSessionID)
        logger.debug("Posting sync request to server...")
        let responseData = try await serverClient.postSync(requestData)
        logger.debug("Received response: \(responseData.count, privacy: .public) bytes")

        // Decode response
        let (remoteMessages, remoteMerkle) = try encoder.decode(responseData)
        await diagnosticLog.recordSyncResponseMessageCount(remoteMessages.count, sessionID: diagnosticSessionID)
        logger.debug("Decoded \(remoteMessages.count, privacy: .public) remote messages, merkle hash: \(remoteMerkle.hash, privacy: .public)")

        // Apply remote messages
        if !remoteMessages.isEmpty {
            logger.debug("Applying \(remoteMessages.count, privacy: .public) remote messages...")
            try await receiveMessages(remoteMessages)
        }

        // Check if in sync
        let remoteMerkleTree = MerkleTree(root: remoteMerkle)
        logger.debug("Local merkle hash: \(self.merkle.root.hash, privacy: .public), remote: \(remoteMerkle.hash, privacy: .public)")

        if let diffTime = merkle.diff(with: remoteMerkleTree) {
            // Not in sync - recurse from divergence point. This is the only way
            // a missing window is ever recovered, so it runs no matter how the
            // sync state got here: an older build short-circuited it whenever
            // lastSyncedTimestamp was nil and adopted the server's tree
            // instead, which recorded parity we hadn't earned and made the gap
            // permanent (#99, #121). The merkle is derived from our own message
            // log above, so the divergence point is real and each pass narrows
            // it; `attemptCount` still bounds a pathological case.
            logger.debug("Merkle diff found at time: \(diffTime, privacy: .public), recursing...")
            await diagnosticLog.recordMerkleMismatch(sessionID: diagnosticSessionID)

            guard attemptCount < 10 else {
                logger.error("Too many sync attempts, giving up")
                throw SyncError.outOfSync
            }
            let diffTimestamp = HLCTimestamp(millis: diffTime, counter: 0, node: "0").toString()
            await diagnosticLog.recordResyncTriggered(
                reason: .merkleMismatch,
                sessionID: diagnosticSessionID
            )
            try await fullSync(since: diffTimestamp, attemptCount: attemptCount + 1)
        } else {
            // Fully synced — persist the HLC as the high-water mark (matches
            // upstream, which stores getClock().timestamp). The HLC was seeded
            // from persisted state in configure, so even on a fresh download it
            // can't regress to the epoch and re-push the entire CRDT history.
            //
            // Reentrancy: the assignment and saveClock below run synchronously
            // after the clock read, so a local write can only interleave during
            // `await clock.current`. If its message lands before the read, its
            // timestamp is in the local merkle (and the server's isn't), so the
            // next sync's diff recursion re-sends it; if it lands after, its
            // timestamp is strictly greater than lastSyncedTimestamp and the
            // next sync's since-window sends it. Either way nothing is dropped.
            logger.info("Merkle trees match - fully synced!")
            let current = await clock.current
            lastSyncedTimestamp = current.toString()
            try saveClock()
        }
    }

    private func receiveMessages(_ messages: [CRDTMessage]) async throws {
        guard let database else { throw SyncError.notConfigured }

        logger.debug("receiveMessages() - processing \(messages.count, privacy: .public) messages")

        // Update clock for each received message
        for msg in messages {
            try await clock.receive(msg.timestamp)
        }

        // Filter out already-applied messages
        let newMessages = try database.filterNewMessages(messages)
        logger.debug("After filtering: \(newMessages.count, privacy: .public) new messages to apply")

        // Apply new messages and persist all received messages atomically.
        // The merkle hash is XOR-based, so re-inserting an existing timestamp
        // (server echo, multi-pass recursion, retry) would cancel it out of the
        // trie and force a permanent divergence from the server.
        let insertedMessages = try database.applyMessagesAndInsertMessages(messages, applying: newMessages)
        for msg in insertedMessages {
            merkle = merkle.inserting(msg.timestamp)
        }
        if !insertedMessages.isEmpty {
            merkle = merkle.pruned()
        }
        logger.debug("Inserted \(insertedMessages.count, privacy: .public)/\(messages.count, privacy: .public) messages, merkle hash: \(self.merkle.root.hash, privacy: .public)")
    }

    // MARK: - Retry Logic

    private func scheduleRetry() {
        syncTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }

            // Exponential backoff: 5s, 10s, 20s, 40s, 80s, 160s, 300s cap
            retryDelay = min(retryDelay * 2, maxRetryDelay)

            await performSync()
        }
    }

    /// Synchronous on purpose: callers must be able to persist
    /// lastSyncedTimestamp in the same actor-isolated section that computed it,
    /// with no suspension point a local write could interleave into.
    private func saveClock() throws {
        guard let database else { return }

        // Persist the sync high-water mark, not the local HLC. clock.current is
        // the last logical event we generated/received, which on a fresh
        // download is the epoch and would poison the next sync.
        let clockRecord = BudgetDatabase.ClockRecord(
            timestamp: lastSyncedTimestamp ?? "",
            merkle: merkle.root
        )
        try database.saveClock(clockRecord)
    }

    // MARK: - Tags

    func createTag(
        name: String,
        color: String? = nil,
        description: String? = nil
    ) async throws -> Tag {
        guard let database else { throw SyncError.notConfigured }
        let normalized = Tag.normalizeTagName(name)

        // Upstream tags-create parity: a name already held by a row —
        // tombstoned included — reactivates that row instead of inserting a
        // duplicate, which the server's UNIQUE(tags.tag) would reject.
        if var existing = try await database.allTags().first(where: { $0.tag == normalized }) {
            existing.color = color
            existing.description = description
            existing.tombstone = false
            try database.updateTag(existing)

            let messages = try await messageGenerator.messagesForUpdate(
                existing,
                changedFields: ["tag", "color", "description", "tombstone"]
            )
            for msg in try database.insertMessages(messages) {
                merkle = merkle.inserting(msg.timestamp)
            }
            merkle = merkle.pruned()
            try saveClock()

            scheduleAutomaticSync()
            return existing
        }

        let tag = Tag(
            tag: normalized,
            color: color,
            description: description
        )

        try database.insertTag(tag)

        let messages = try await messageGenerator.messagesForInsert(tag)
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
        return tag
    }

    func updateTag(_ tag: Tag) async throws {
        guard let database else { throw SyncError.notConfigured }

        // Upstream emits only the fields actually passed; diff against the
        // stored row so no-op updates don't produce same-value messages.
        var changed = ["tag", "color", "description", "hidden"]
        if let prev = try await database.allTags().first(where: { $0.id == tag.id }) {
            changed = changed.filter { field in
                switch field {
                case "tag": prev.tag != tag.tag
                case "color": prev.color != tag.color
                case "description": prev.description != tag.description
                default: prev.hidden != tag.hidden
                }
            }
        }
        guard !changed.isEmpty else { return }

        try database.updateTag(tag)

        let messages = try await messageGenerator.messagesForUpdate(
            tag,
            changedFields: Set(changed)
        )
        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    func deleteTag(id: String) async throws {
        guard let database else { throw SyncError.notConfigured }

        try database.deleteTag(id: id)

        let tag = Tag(id: id, tag: "", tombstone: true)
        let message = try await messageGenerator.messageForDelete(tag)
        for msg in try database.insertMessages([message]) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    func renameTag(id: String, oldName: String, newName: String) async throws {
        guard let database else { throw SyncError.notConfigured }
        let normalizedNew = Tag.normalizeTagName(newName)

        // Upstream renameTag checks getAllTags(), tombstones included — the
        // server's UNIQUE(tags.tag) spans tombstoned rows, so a rename onto a
        // deleted tag's name would fail server-side.
        let everyTag = try await database.allTags()
        if everyTag.contains(where: { $0.id != id && $0.tag == normalizedNew }) {
            throw SyncError.tagAlreadyExists
        }

        let updatedTxs = try database.renameTag(id: id, oldName: oldName, newName: normalizedNew)

        var messages = try await messageGenerator.messages(
            dataset: Tag.datasetName,
            row: id,
            fields: [("tag", normalizedNew)]
        )

        for (txId, newNotes) in updatedTxs {
            messages += try await messageGenerator.messages(
                dataset: Transaction.datasetName,
                row: txId,
                fields: [("notes", newNotes)]
            )
        }

        for msg in try database.insertMessages(messages) {
            merkle = merkle.inserting(msg.timestamp)
        }
        merkle = merkle.pruned()
        try saveClock()

        scheduleAutomaticSync()
    }

    func importDiscoveredTags() async throws -> [Tag] {
        guard let database else { throw SyncError.notConfigured }
        let discovered = try await database.discoverTags()
        guard !discovered.isEmpty else { return [] }

        // One createTag per name (upstream discoverTags does the same), so a
        // discovered name matching a tombstoned tag reactivates it instead of
        // inserting a duplicate the server's UNIQUE(tags.tag) would reject.
        var created: [Tag] = []
        for name in discovered {
            try await created.append(createTag(name: name))
        }
        return created
    }
}

// MARK: - SchedulePostingActions

extension SyncClient: SchedulePostingActions {
    /// Protocol witness — the default argument on
    /// `createTransaction(_:applyRules:)` can't satisfy the requirement, so
    /// forward explicitly. Scheduled posts go through the rules pass, same as
    /// loot-core's post-transaction path. `advanceScheduleNextDate` already
    /// matches the protocol signature directly.
    func createTransaction(_ transaction: Transaction) async throws {
        try await createTransaction(transaction, applyRules: true)
    }
}
