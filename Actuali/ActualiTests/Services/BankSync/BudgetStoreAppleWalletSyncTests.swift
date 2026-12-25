import Foundation
import GRDB
import Synchronization
import Testing
@testable import Actuali

/// Holds a bank-link mutation at the migration await so a budget switch can
/// be tested deterministically.
private actor BankSyncMigrationGate {
    private var hasStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var resumeContinuation: CheckedContinuation<Void, Never>?

    func pause() async {
        hasStarted = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        await withCheckedContinuation { resumeContinuation = $0 }
    }

    func waitUntilStarted() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func resume() {
        resumeContinuation?.resume()
        resumeContinuation = nil
    }
}

/// Counts how often a sync asks Wallet for its accounts.
private final class CountingWalletStore: AppleWalletReading {
    let base: StubWalletStore
    private let calls = Mutex(0)

    init(base: StubWalletStore) {
        self.base = base
    }

    var accountCalls: Int {
        calls.withLock { $0 }
    }

    func availability() async -> AppleWalletAvailability {
        await base.availability()
    }

    func requestAccess() async throws -> Bool {
        try await base.requestAccess()
    }

    func accounts() async throws -> [AppleWalletAccount] {
        calls.withLock { $0 += 1 }
        return try await base.accounts()
    }

    func transactions(accountId: String, sinceDay: Int) async throws -> [AppleWalletTransaction] {
        try await base.transactions(accountId: accountId, sinceDay: sinceDay)
    }

    func setBackgroundDelivery(enabled: Bool) -> Bool {
        base.setBackgroundDelivery(enabled: enabled)
    }
}

@MainActor
struct BudgetStoreAppleWalletSyncTests {
    private static let accountId = "acct-card"
    /// FinanceKit account UUID, lowercased, the way linking stores it.
    private static let externalAccountId = "22222222-2222-2222-2222-222222222222"

    private static func daysAgo(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -days, to: Date())!
    }

    private static func expectedDay(_ days: Int) -> Int {
        Transaction.yyyymmdd(from: daysAgo(days))
    }

    /// An Apple Card with a booked purchase and a pending one, owing $500.
    private func appleCard() -> StubWalletStore {
        StubWalletStore(
            accountsValue: [AppleWalletAccount(
                id: Self.externalAccountId, name: "Apple Card",
                institutionName: "Apple", balanceCents: -50000
            )],
            transactionsByAccount: [Self.externalAccountId: [
                AppleWalletTransaction(
                    id: "11111111-1111-1111-1111-111111111111",
                    amount: Decimal(string: "33.45")!, isCredit: false,
                    merchantName: "Blue Bottle", description: "BLUE BOTTLE COFFEE",
                    status: .booked, date: Self.daysAgo(5)
                ),
                AppleWalletTransaction(
                    id: "33333333-3333-3333-3333-333333333333",
                    amount: Decimal(string: "12.00")!, isCredit: false,
                    merchantName: nil, description: "Corner Store",
                    status: .pending, date: Self.daysAgo(1)
                ),
            ]]
        )
    }

    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.core + [TestSchema.preferences, """
        INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
        VALUES ('\(Self.accountId)', 'Apple Card', 'credit', 0, 0, 0, 1)
        """])
    }

    /// One defaults suite per budget file, so Wallet links never leak between
    /// tests and `cleanup` removes them along with the file.
    private static func defaultsSuite(for url: URL) -> String {
        "BudgetStoreAppleWalletSyncTests-\(url.lastPathComponent)"
    }

    private func walletDefaults(for url: URL) throws -> UserDefaults {
        try #require(UserDefaults(suiteName: Self.defaultsSuite(for: url)))
    }

    private func makeStore(
        database: BudgetDatabase,
        walletStore: any AppleWalletReading,
        linked: Bool = true
    ) async throws -> BudgetStore {
        let store = try await makeTestStore(database: database)
        let defaults = try walletDefaults(for: URL(fileURLWithPath: database.dbQueueForTesting.path))
        store.configureAppleWalletLinksForTesting(
            defaults: defaults,
            budgetId: "wallet-tests",
            cloudFileId: "wallet-cloud-tests"
        )
        store.setAppleWalletStoreForTesting(walletStore)
        if linked {
            let remote = AppleWalletAccount(
                id: Self.externalAccountId,
                name: "Apple Card",
                institutionName: "Apple",
                balanceCents: nil
            ).remoteAccount
            try await store.linkBankAccount(accountId: Self.accountId, to: remote)
        } else {
            await store.loadBankSyncAccounts()
        }
        return store
    }

    private func rows(path: URL, where clause: String = "1=1") throws -> [Row] {
        let queue = try DatabaseQueue(path: path.path)
        return try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions WHERE \(clause) ORDER BY date, amount")
        }
    }

    /// Fetches a single row synchronously so the non-Sendable `Row` never
    /// crosses an async boundary (see AGENTS.md on GRDB `Row` isolation).
    private func row(path: URL, sql: String, arguments: StatementArguments = StatementArguments()) throws -> Row? {
        let queue = try DatabaseQueue(path: path.path)
        return try queue.read { db in
            try Row.fetchOne(db, sql: sql, arguments: arguments)
        }
    }

    /// What the account is worth: every live row, opening balance included.
    /// A bank-linked account reconciles when this equals what the bank says.
    private func accountBalance(path: URL) throws -> Int {
        let queue = try DatabaseQueue(path: path.path)
        return try queue.read { db in
            try Int.fetchOne(db, sql: """
            SELECT COALESCE(SUM(amount), 0) FROM transactions
            WHERE acct = ? AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: [Self.accountId]) ?? 0
        }
    }

    private func cleanup(_ url: URL) {
        UserDefaults(suiteName: Self.defaultsSuite(for: url))?
            .removePersistentDomain(forName: Self.defaultsSuite(for: url))
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Tests

    /// Budget load, foregrounding and pull-to-refresh import Wallet feeds
    /// without a button press — and without popping the sync summary alert.
    @Test func autoSyncImportsQuietly() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        await store.autoSyncAppleWalletAccounts()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
        #expect(store.bankSyncSummary == nil)
    }

    /// A pending purchase that settles for more (a tip) takes the new amount
    /// on the next sync, so the account keeps matching the card.
    @Test func aPendingPurchaseThatSettlesForMoreTakesTheNewAmount() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet)
        _ = try await store.syncBankAccounts()
        let before = try accountBalance(path: url)

        wallet.transactionsByAccount[Self.externalAccountId]![1] = AppleWalletTransaction(
            id: "33333333-3333-3333-3333-333333333333",
            amount: Decimal(string: "14.40")!, isCredit: false,
            merchantName: nil, description: "Corner Store",
            status: .booked, date: Self.daysAgo(1)
        )
        store.setAppleWalletStoreForTesting(wallet)
        _ = try await store.syncBankAccounts()

        let row = try #require(try rows(path: url, where: "financial_id = '33333333-3333-3333-3333-333333333333'").first)
        #expect(row["amount"] == -1440)
        #expect(row["cleared"] == 1)
        #expect(try accountBalance(path: url) == before - 240)
        // The new amount also goes to the server and other devices: a second
        // amount message after the one the import wrote.
        let rowId: String = row["id"]
        let amountMessages = try self.row(path: url, sql: """
        SELECT COUNT(*) AS n FROM messages_crdt WHERE row = ? AND column = 'amount'
        """, arguments: [rowId])?["n"] as Int?
        #expect(amountMessages == 2)
    }

    /// A linked, authorized Wallet turns on FinanceKit background delivery,
    /// whose extension asks iOS for this same sync. Once it's on, later syncs
    /// leave FinanceKit alone.
    @Test func autoSyncTurnsOnWalletBackgroundDeliveryOnce() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet)

        await store.autoSyncAppleWalletAccounts()
        await store.autoSyncAppleWalletAccounts()

        #expect(wallet.deliveryLog.requests.withLock { $0 } == [true])
        #expect(try walletDefaults(for: url).bool(forKey: BudgetStore.walletBackgroundDeliveryKey))
    }

    /// With no Wallet account left to sync, delivery that was on is turned off
    /// so the extension stops waking the app for nothing.
    @Test func autoSyncTurnsOffWalletBackgroundDeliveryWithoutWalletAccounts() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet, linked: false)
        let defaults = try walletDefaults(for: url)
        defaults.set(true, forKey: BudgetStore.walletBackgroundDeliveryKey)

        await store.autoSyncAppleWalletAccounts()

        #expect(wallet.deliveryLog.requests.withLock { $0 } == [false])
        #expect(!defaults.bool(forKey: BudgetStore.walletBackgroundDeliveryKey))
    }

    /// Revoked Wallet access turns delivery off as well.
    @Test func autoSyncTurnsOffWalletBackgroundDeliveryWhenAccessIsRevoked() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.availabilityValue = .denied
        let store = try await makeStore(database: database, walletStore: wallet)
        let defaults = try walletDefaults(for: url)
        defaults.set(true, forKey: BudgetStore.walletBackgroundDeliveryKey)

        await store.autoSyncAppleWalletAccounts()

        #expect(wallet.deliveryLog.requests.withLock { $0 } == [false])
        #expect(!defaults.bool(forKey: BudgetStore.walletBackgroundDeliveryKey))
    }

    /// Disconnecting leaves no budget whose sync could turn delivery off, so
    /// closing the budget does it; otherwise FinanceKit keeps waking the
    /// extension for a refresh with nothing to do.
    @Test func logoutTurnsOffWalletBackgroundDelivery() async throws {
        let saved = UserDefaults.standard.string(forKey: "currentBudgetId")
        defer { UserDefaults.standard.set(saved, forKey: "currentBudgetId") }
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet)
        await store.autoSyncAppleWalletAccounts()

        // Keeps budget files: this suite shares the Budgets directory.
        await store.logout(clearLocalData: false)

        #expect(wallet.deliveryLog.requests.withLock { $0 } == [true, false])
        #expect(try !walletDefaults(for: url).bool(forKey: BudgetStore.walletBackgroundDeliveryKey))
    }

    /// Where delivery isn't supported (before iOS 26) nothing is recorded as
    /// on, so a later sync on a supported OS still turns it on.
    @Test func unsupportedWalletBackgroundDeliveryIsNotRecordedAsOn() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.backgroundDeliverySupported = false
        let store = try await makeStore(database: database, walletStore: wallet)

        await store.autoSyncAppleWalletAccounts()

        #expect(try !walletDefaults(for: url).bool(forKey: BudgetStore.walletBackgroundDeliveryKey))
    }

    @Test func pullToRefreshImportsWalletTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        await store.sync()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
    }

    @Test func foregroundSyncImportsWalletTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        await store.syncOnForeground()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
    }

    @Test func backgroundSyncImportsWalletTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        #expect(await store.syncInBackground())

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
    }

    // MARK: - Import start day

    /// With no chosen day, imports reach back to the day the budget file
    /// began — the day of its earliest CRDT message, which travels with the
    /// file to every device.
    @Test func importStartDefaultsToTheDayTheBudgetBegan() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value)
            VALUES ('2024-03-05T12:00:00.000Z-0000-abcdef1234567890',
                    'accounts', 'acct-card', 'name', X'00')
            """)
        }
        let store = try await makeStore(
            database: database, walletStore: appleCard(), linked: false
        )

        #expect(await store.resolvedBankSyncImportStartDay() == 20_240_305)
    }

    /// A budget with no messages yet falls back to the shared 90-day lookback.
    @Test func importStartFallsBackToTheLookbackWindow() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(
            database: database, walletStore: appleCard(), linked: false
        )

        let resolved = await store.resolvedBankSyncImportStartDay()
        #expect(resolved == DayDate.today().adding(days: -89).yyyymmdd)
    }

    /// The chosen day bounds the first import: anything older stays out, and
    /// what it did to the balance lands in the opening balance instead.
    @Test func aChosenDayLimitsTheFirstImport() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))

        let result = try await store.syncBankAccounts()

        // Only the day-1 pending purchase is in the window; the day-5 booked
        // one stays out.
        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 1)
        #expect(imported[0]["financial_id"] == "33333333-3333-3333-3333-333333333333")
        #expect(result.accountsSynced == 1)
        // What stayed out is still in the balance, via the opening.
        #expect(try accountBalance(path: url) == -51200)
    }

    /// Moving the day earlier reaches past the account's existing history and
    /// pulls the older transactions in — on the next ordinary sync, with no
    /// special "backfill" call.
    @Test func movingTheDayEarlierReachesPastExistingHistory() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 1)

        store.setBankSyncImportStartDay(Self.expectedDay(30))
        let backfill = try await store.syncBankAccounts()

        #expect(backfill.added == 1)
        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 2)
        #expect(imported[0]["financial_id"] == "11111111-1111-1111-1111-111111111111")
    }

    /// A backfill adds detail, not money. The opening balance already stood in
    /// for everything before the account's first imported day, so giving those
    /// rows their own lines must leave the account reconciling exactly as it
    /// did — otherwise it drifts from the card by the backfilled amount.
    @Test func aBackfillLeavesTheAccountBalanceAlone() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        #expect(try accountBalance(path: url) == -51200)

        store.setBankSyncImportStartDay(Self.expectedDay(30))
        _ = try await store.syncBankAccounts()

        #expect(try accountBalance(path: url) == -51200)
        // The opening gave back exactly what the backfilled row carries…
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == -46655)
        // …and stayed in its own month. It carries income for an on-budget
        // account, so moving it would rewrite a past budget month.
        #expect(opening[0]["date"] == Self.expectedDay(1))
    }

    /// The reach is derived from the chosen day and the account's history, so
    /// no single run has to be the one that lands it. A tap whose sync never
    /// happens — dropped because another was in flight, failed, or killed —
    /// leaves the next sync reaching just as far, whichever path kicks it.
    @Test func theReachSurvivesARunThatNeverHappens() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 1)

        // Choose an earlier day and run nothing at all. The automatic Wallet
        // pass syncs by account id, which is the path a debt would miss.
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        await store.autoSyncAppleWalletAccounts()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
        #expect(try accountBalance(path: url) == -51200)
    }

    /// An account whose first sync got no balance has no opening balance, so
    /// nothing ever stood in for its older rows. Backfilling them is money the
    /// account never counted, and the balance is right to move — inventing an
    /// opening to hold it still would push a made-up row to every device.
    @Test func aBackfillMovesAnAccountThatHasNoOpeningBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.accountsValue = [AppleWalletAccount(
            id: Self.externalAccountId, name: "Apple Card",
            institutionName: "Apple", balanceCents: nil
        )]
        let store = try await makeStore(database: database, walletStore: wallet)
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        #expect(try rows(path: url, where: "starting_balance_flag = 1").isEmpty)
        #expect(try accountBalance(path: url) == -1200)

        store.setBankSyncImportStartDay(Self.expectedDay(30))
        _ = try await store.syncBankAccounts()

        #expect(try rows(path: url, where: "starting_balance_flag = 1").isEmpty)
        #expect(try accountBalance(path: url) == -4545)
    }

    /// A backfill's rows and its opening adjustment land together or not at
    /// all, so a failed run leaves nothing half-applied for the retry.
    @Test func aBackfillRollsBackWithItsOpeningAdjustment() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        let backfilled = "financial_id = '11111111-1111-1111-1111-111111111111'"
        let opening = "SELECT amount FROM transactions WHERE starting_balance_flag = 1"
        let payees = "SELECT COUNT(*) AS count FROM payees WHERE name = 'Blue Bottle'"
        let mappings = "SELECT COUNT(*) AS count FROM payee_mapping WHERE id IN (SELECT id FROM payees WHERE name = 'Blue Bottle')"
        let messages = "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset IN ('transactions', 'payees', 'payee_mapping')"
        let openingBefore = try #require(try row(path: url, sql: opening))["amount"] as Int
        let messagesBefore = try row(path: url, sql: messages)?["count"] as Int? ?? 0
        let queue = database.dbQueueForTesting
        try await queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_bank_opening_update
            BEFORE UPDATE OF amount ON transactions
            WHEN OLD.starting_balance_flag = 1
            BEGIN
                SELECT RAISE(ABORT, 'blocked opening adjustment');
            END
            """)
        }
        store.setBankSyncImportStartDay(Self.expectedDay(30))

        let failed = try await store.syncBankAccounts()
        #expect(failed.accountsSynced == 0)
        #expect(failed.problems.contains { $0.contains("blocked opening adjustment") })
        #expect(try rows(path: url, where: backfilled).isEmpty)
        #expect(try row(path: url, sql: payees)?["count"] as Int? == 0)
        #expect(try row(path: url, sql: mappings)?["count"] as Int? == 0)
        #expect(try row(path: url, sql: messages)?["count"] as Int? == messagesBefore)
        #expect(try row(path: url, sql: opening)?["amount"] as Int? == openingBefore)

        try await queue.write { db in
            try db.execute(sql: "DROP TRIGGER reject_bank_opening_update")
        }
        let retried = try await store.syncBankAccounts()
        #expect(retried.accountsSynced == 1)
        #expect(try rows(path: url, where: backfilled).count == 1)
        #expect(try row(path: url, sql: opening)?["amount"] as Int? == openingBefore + 3345)
        #expect(try row(path: url, sql: payees)?["count"] as Int? == 1)
        #expect(try row(path: url, sql: mappings)?["count"] as Int? == 1)
        let messagesAfterRetry = try row(path: url, sql: messages)?["count"] as Int? ?? 0

        let second = try await store.syncBankAccounts()
        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try rows(path: url, where: backfilled).count == 1)
        #expect(try row(path: url, sql: opening)?["amount"] as Int? == openingBefore + 3345)
        #expect(try row(path: url, sql: messages)?["count"] as Int? == messagesAfterRetry)
    }

    @Test(arguments: ["notes = 'Concurrent user edit'", "amount = 22000",
                      "tombstone = 1", "acct = 'other-account'", "reconciled = 1"])
    func aBackfillPreservesAConcurrentOpeningEdit(change: String) async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        store.bankSyncBeforeMaterializationHook = {
            try! database.dbQueueForTesting.write { db in
                try db.execute(sql: "UPDATE transactions SET \(change) WHERE starting_balance_flag = 1")
            }
        }

        let result = try await store.syncBankAccounts()

        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM transactions WHERE starting_balance_flag = 1 AND \(change)")?["count"] as Int? == 1)
        if change.hasPrefix("notes") {
            #expect(result.problems.isEmpty)
            #expect(result.accountsSynced == 1)
        } else {
            #expect(!result.problems.isEmpty)
            #expect(result.accountsSynced == 0)
            #expect(try rows(path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111'").isEmpty)
        }
    }

    /// Once the reach has landed, ordinary syncs stop asking for it — and
    /// nothing is imported or removed twice.
    @Test func aPaidBackfillDoesNotRepeat() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        _ = try await store.syncBankAccounts()

        let again = try await store.syncBankAccounts()

        #expect(again.added == 0)
        #expect(again.updated == 0)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").count == 1)
    }

    /// Moving the day later removes nothing — the footer promises it.
    @Test func movingTheDayLaterKeepsWhatWasImported() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        _ = try await store.syncBankAccounts()
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)

        store.setBankSyncImportStartDay(Self.expectedDay(2))
        _ = try await store.syncBankAccounts()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
        #expect(try accountBalance(path: url) == -51200)
    }

    /// What a run inserts comes back on the result, so the automatic sync
    /// can post the new-transaction notification — the detector path only
    /// sees rows authored by other devices, which these are not. The opening
    /// balance stays out; nobody needs a banner for it.
    @Test func theResultCarriesInsertedRowsForNotification() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        let result = try await store.syncBankAccounts()
        #expect(result.importedTransactions.count == 2)
        #expect(result.importedTransactions.allSatisfy { $0.accountId == Self.accountId })

        let second = try await store.syncBankAccounts()
        #expect(second.importedTransactions.isEmpty)
    }

    // MARK: - Deleted transactions

    /// Deleting an imported Wallet transaction has to stick. The web UI never
    /// offers its reimport toggle for a device-local link, so an unset
    /// preference must not fall back to Actual's reimport-everything default
    /// the way a SimpleFIN account's does (GH #435).
    @Test func aDeletedWalletTransactionStaysDeletedOnTheNextSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let first = try await store.syncBankAccounts()
        let coffee = try #require(first.importedTransactions.first {
            $0.amount == -3345
        })

        await store.deleteTransaction(coffee)
        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(second.updated == 0)
        let deleted = try rows(path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111'")
        #expect(deleted.count == 1)
        #expect(deleted[0]["tombstone"] == 1)
        // The other imported row is untouched, so the deletion is all the
        // balance moved by.
        #expect(try rows(path: url, where: "financial_id IS NOT NULL AND tombstone = 0").count == 1)
        #expect(try accountBalance(path: url) == -51200 + 3345)
    }

    /// The synced preference still has the last word when someone did set it.
    @Test func anExplicitReimportPreferenceStillReimportsDeletedWalletTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO preferences (id, value) VALUES (?, 'true')",
                arguments: ["sync-reimport-deleted-\(accountId)"]
            )
        }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let first = try await store.syncBankAccounts()
        let coffee = try #require(first.importedTransactions.first {
            $0.amount == -3345
        })

        await store.deleteTransaction(coffee)
        let second = try await store.syncBankAccounts()

        #expect(second.added == 1)
        #expect(try rows(path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111'").count == 2)
        #expect(try rows(path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111' AND tombstone = 0").count == 1)
    }

    /// Early builds wrote financeKit links into the synced columns. Loading
    /// adopts them into the device-local store and clears the columns like an
    /// unlink would — the link itself must survive the move.
    @Test func strayColumnLinksMigrateToTheDeviceLocalStore() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        let externalId = Self.externalAccountId
        try await queue.write { db in
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = ?, account_sync_source = 'financeKit', bank = 'bank-1'
            WHERE id = ?
            """, arguments: [externalId, accountId])
        }
        let store = try await makeStore(
            database: database, walletStore: appleCard(), linked: false
        )

        // The link survives, served from the device-local store…
        let link = try #require(store.bankSyncAccount(forAccountId: accountId))
        #expect(link.source == .financeKit)
        #expect(link.externalAccountId == externalId)

        // …the synced columns are cleared the way any unlink clears them…
        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [accountId])
        )
        let source: String? = account["account_sync_source"]
        let externalColumn: String? = account["account_id"]
        let bank: String? = account["bank"]
        #expect(source == nil)
        #expect(externalColumn == nil)
        #expect(bank == nil)

        // …and the account still syncs.
        let result = try await store.syncBankAccounts()
        #expect(result.accountsSynced == 1)
    }

    @Test func explicitlyUnlinkedLegacyFinanceKitColumnsAreNotAdopted() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        let defaults = try walletDefaults(for: url)
        store.configureAppleWalletLinksForTesting(
            defaults: defaults,
            budgetId: "wallet-tests",
            cloudFileId: "wallet-cloud-tests"
        )

        let accountId = Self.accountId
        let externalAccountId = Self.externalAccountId
        let expectedLink = ExpectedBankSyncLink(
            accountId: accountId,
            externalAccountId: externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                UPDATE accounts
                SET account_id = ?, account_sync_source = 'financeKit', bank = 'bank-1'
                WHERE id = ?
            """, arguments: [externalAccountId, accountId])
        }
        let markerData = try JSONEncoder().encode([
            DeviceBankSyncLink(budgetFileId: "wallet-cloud-tests", link: expectedLink),
        ])
        defaults.set(markerData, forKey: "deviceBankSyncUnlinks_wallet-cloud-tests")

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)
        #expect(defaults.data(forKey: "deviceBankSyncUnlinks_wallet-cloud-tests") != nil)
    }

    @Test func failedLegacyUnlinkCleanupDoesNotResurfaceFinanceKitLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let accountId = Self.accountId
        let externalAccountId = Self.externalAccountId
        let expectedLink = ExpectedBankSyncLink(
            accountId: accountId,
            externalAccountId: externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )

        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                UPDATE accounts
                SET account_id = ?, account_sync_source = 'financeKit', bank = 'Apple'
                WHERE id = ?
            """, arguments: [externalAccountId, accountId])
            try db.execute(sql: """
                CREATE TRIGGER fail_legacy_finance_kit_unlink
                BEFORE UPDATE OF account_id ON accounts
                WHEN OLD.id = '\(accountId)'
                BEGIN
                    SELECT RAISE(ABORT, 'forced FinanceKit unlink failure');
                END
            """)
        }
        let markerData = try JSONEncoder().encode([
            DeviceBankSyncLink(budgetFileId: "wallet-cloud-tests", link: expectedLink),
        ])
        defaults.set(markerData, forKey: "deviceBankSyncUnlinks_wallet-cloud-tests")

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: accountId) == nil)
        let account = try #require(
            try row(path: url, sql: "SELECT account_id FROM accounts WHERE id = ?", arguments: [accountId])
        )
        #expect(account["account_id"] as String? == externalAccountId)
    }

    @Test func failedLegacyColumnMigrationPreservesSyncedIdentityAndSkipsCleanup() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        let externalAccountId = Self.externalAccountId
        let accountId = Self.accountId
        try await queue.write { db in
            try db.execute(sql: """
                UPDATE accounts
                SET account_id = ?, account_sync_source = 'financeKit', bank = 'bank-1'
                WHERE id = ?
            """, arguments: [externalAccountId, accountId])
            try db.execute(sql: """
            CREATE TRIGGER fail_legacy_wallet_adoption
            BEFORE INSERT ON bank_sync_local_links
            BEGIN
                SELECT RAISE(ABORT, 'forced legacy adoption failure');
            END
            """)
        }
        let store = try await makeStore(
            database: database, walletStore: appleCard(), linked: false
        )

        let account = try #require(
            try row(path: url, sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["account_id"] as String? == Self.externalAccountId)
        #expect(account["account_sync_source"] as String? == BankSyncSource.financeKit.rawValue)
        #expect(account["bank"] as String? == "bank-1")
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == Self.externalAccountId)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    /// Access denied in-app is granted in Settings, outside it — the setup
    /// screen re-asks on return, and that refresh must pick the grant up (GH #555).
    @Test func refreshPicksUpAccessGrantedInSettings() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.availabilityValue = .denied
        let store = try await makeStore(database: database, walletStore: wallet)

        #expect(try await store.connectAppleWallet() == false)
        #expect(store.appleWalletAvailability == .denied)

        wallet.availabilityValue = .authorized
        store.setAppleWalletStoreForTesting(wallet)
        await store.refreshAppleWalletAvailability()

        #expect(store.appleWalletAvailability == .authorized)
    }

    /// A device that can't serve the feed skips the automatic pass entirely —
    /// no import, and no alert nobody asked for.
    @Test func autoSyncStaysQuietWhenWalletCantAnswer() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.availabilityValue = .denied
        let store = try await makeStore(database: database, walletStore: wallet)

        await store.autoSyncAppleWalletAccounts()

        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        #expect(store.bankSyncSummary == nil)
    }

    /// FinanceKit descriptions use the same per-account notes preference
    /// as bank feeds, without losing the merchant/payee fallback.
    @Test func disabledTransactionNotesPreferenceOmitsWalletNotesButKeepsPayee() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                arguments: ["sync-import-notes-\(accountId)"]
            )
        }

        let result = try await store.syncBankAccounts()

        #expect(result.problems.isEmpty)
        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 2)
        #expect(imported[0]["notes"] as String? == nil)
        #expect(imported[0]["imported_description"] as String? == "Blue Bottle")
        #expect(imported[1]["notes"] as String? == nil)
        #expect(imported[1]["imported_description"] as String? == "Corner Store")
    }

    @Test func firstSyncImportsTransactionsAndACreditCardOpeningBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        let result = try await store.syncBankAccounts()

        // Two downloads plus the opening balance, which counts as an import
        // too (upstream folds its id into `added`).
        #expect(result.added == 3)
        #expect(result.updated == 0)
        #expect(result.accountsSynced == 1)
        #expect(result.problems.isEmpty)

        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 2)
        #expect(imported[0]["financial_id"] == "11111111-1111-1111-1111-111111111111")
        #expect(imported[0]["amount"] == -3345)
        #expect(imported[0]["date"] == Self.expectedDay(5))
        #expect(imported[0]["cleared"] == 1)
        #expect(imported[0]["imported_description"] == "Blue Bottle")
        #expect(imported[0]["notes"] == "BLUE BOTTLE COFFEE")
        // Pending transactions import uncleared, dated when they happened.
        #expect(imported[1]["cleared"] == 0)
        #expect(imported[1]["date"] == Self.expectedDay(1))
        #expect(imported[1]["imported_description"] == "Corner Store")

        // The booked balance excludes the pending $12, so the current balance
        // is -51200 and the opening balance is -51200 - -4545.
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == -46655)

        // The same status columns a SimpleFIN sync stamps for the web UI.
        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["bank_sync_status"] == "ok")
    }

    @Test func emptyFinanceKitFirstSyncCreatesOpeningBalanceOnImportStartDay() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let wallet = StubWalletStore(
            accountsValue: [AppleWalletAccount(
                id: Self.externalAccountId, name: "Apple Card",
                institutionName: "Apple", balanceCents: -50000
            )]
        )
        let store = try await makeStore(database: database, walletStore: wallet)
        let importStart = 20_240_115
        store.setBankSyncImportStartDay(importStart)

        let first = try await store.syncBankAccounts()

        #expect(first.added == 1)
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == -50000)
        #expect(opening[0]["date"] == importStart)
        #expect(try row(path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [Self.accountId])?["bank_sync_status"] as String? == "ok")

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").count == 1)
    }

    /// The fixture's pending Corner Store purchase, as Wallet reports it once
    /// the hold is voided.
    private static let rejectedHold = AppleWalletTransaction(
        id: "33333333-3333-3333-3333-333333333333",
        amount: Decimal(string: "12.00")!, isCredit: false,
        merchantName: nil, description: "Corner Store",
        status: .rejected, date: daysAgo(1)
    )

    /// A pending hold that Wallet later rejects is removed on the next sync,
    /// so the account stops counting money that never moved — even when the
    /// rejection is all that sync brings.
    @Test func aRejectedPendingHoldIsRemovedOnTheNextSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.transactionsByAccount[Self.externalAccountId]![0] = AppleWalletTransaction(
            id: "11111111-1111-1111-1111-111111111111",
            amount: Decimal(string: "33.45")!, isCredit: false,
            merchantName: "Blue Bottle", description: "BLUE BOTTLE COFFEE",
            status: .booked, date: Self.daysAgo(40)
        )
        let store = try await makeStore(database: database, walletStore: wallet)
        _ = try await store.syncBankAccounts()
        let before = try accountBalance(path: url)

        wallet.transactionsByAccount[Self.externalAccountId] = [Self.rejectedHold]
        store.setAppleWalletStoreForTesting(wallet)
        _ = try await store.syncBankAccounts()

        let hold = try #require(try rows(path: url, where: "financial_id = '\(Self.rejectedHold.id)'").first)
        #expect(hold["tombstone"] == 1)
        #expect(try accountBalance(path: url) == before + 1200)
    }

    /// A merchant that voids a hold and charges again for the same amount: the
    /// new charge takes over the pending row, which then must not be deleted.
    @Test func aReissuedChargeKeepsTheRowItTookOver() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet)
        _ = try await store.syncBankAccounts()
        let before = try accountBalance(path: url)

        wallet.transactionsByAccount[Self.externalAccountId]![1] = Self.rejectedHold
        wallet.transactionsByAccount[Self.externalAccountId]!.append(AppleWalletTransaction(
            id: "44444444-4444-4444-4444-444444444444",
            amount: Decimal(string: "12.00")!, isCredit: false,
            merchantName: nil, description: "Corner Store",
            status: .booked, date: Self.daysAgo(1)
        ))
        store.setAppleWalletStoreForTesting(wallet)
        _ = try await store.syncBankAccounts()

        let live = try rows(path: url, where: "amount = -1200 AND tombstone = 0")
        #expect(live.count == 1)
        #expect(live.first?["financial_id"] == "44444444-4444-4444-4444-444444444444")
        #expect(try accountBalance(path: url) == before)
    }

    /// A row the person already marked cleared is theirs: a later rejection
    /// leaves it alone.
    @Test func aRejectedChargeThePersonClearedStays() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        let store = try await makeStore(database: database, walletStore: wallet)
        _ = try await store.syncBankAccounts()
        let holdId = Self.rejectedHold.id
        try await DatabaseQueue(path: url.path).write { db in
            try db.execute(sql: "UPDATE transactions SET cleared = 1 WHERE financial_id = ?", arguments: [holdId])
        }

        wallet.transactionsByAccount[Self.externalAccountId]![1] = Self.rejectedHold
        store.setAppleWalletStoreForTesting(wallet)
        _ = try await store.syncBankAccounts()

        let row = try #require(try rows(path: url, where: "financial_id = '\(Self.rejectedHold.id)'").first)
        #expect(row["tombstone"] == 0)
    }

    @Test func syncingAgainImportsNothingTwice() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())

        let first = try await store.syncBankAccounts()
        let second = try await store.syncBankAccounts()

        #expect(first.added == 3)
        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
    }

    @Test func duplicateStableWalletIdImportsOneRowAndSubtractsItOnce() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let duplicateId = "44444444-4444-4444-4444-444444444444"
        let wallet = StubWalletStore(
            accountsValue: [AppleWalletAccount(
                id: Self.externalAccountId, name: "Apple Card",
                institutionName: "Apple", balanceCents: -50000
            )],
            transactionsByAccount: [Self.externalAccountId: [
                AppleWalletTransaction(
                    id: duplicateId, amount: Decimal(string: "10.00")!, isCredit: false,
                    merchantName: "Coffee", description: "Coffee", status: .booked,
                    date: Self.daysAgo(2)
                ),
                AppleWalletTransaction(
                    id: duplicateId, amount: Decimal(string: "10.00")!, isCredit: false,
                    merchantName: "Coffee", description: "Coffee", status: .booked,
                    date: Self.daysAgo(2)
                ),
            ]]
        )
        let store = try await makeStore(database: database, walletStore: wallet)

        let first = try await store.syncBankAccounts()
        #expect(first.added == 2)
        #expect(try rows(path: url, where: "financial_id = '\(duplicateId)' AND tombstone = 0").count == 1)
        #expect(try row(path: url, sql: "SELECT amount FROM transactions WHERE starting_balance_flag = 1")?["amount"] as Int? == -49000)

        let second = try await store.syncBankAccounts()
        #expect(second.added == 0)
        #expect(try rows(path: url, where: "financial_id = '\(duplicateId)' AND tombstone = 0").count == 1)
    }

    @Test func linkingStaysDeviceLocal() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let remote = try #require(try await store.fetchAppleWalletAccounts().first)

        try await store.linkBankAccount(accountId: Self.accountId, to: remote.remoteAccount)

        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        let externalId: String? = account["account_id"]
        let source: String? = account["account_sync_source"]
        let bankRowId: String? = account["bank"]
        #expect(externalId == nil)
        #expect(source == nil)
        #expect(bankRowId == nil)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.source == .financeKit)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == Self.externalAccountId)
    }

    @Test func legacyWalletDefaultsMigrateOnceAndAreRemoved() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        defaults.set(
            [Self.accountId: Self.externalAccountId],
            forKey: "appleWalletLinks_wallet-tests"
        )

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == Self.externalAccountId)
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        let savedData = try #require(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests"))
        #expect(try JSONDecoder().decode([DeviceBankSyncLink].self, from: savedData) == [
            DeviceBankSyncLink(
                budgetFileId: "wallet-cloud-tests",
                link: ExpectedBankSyncLink(
                    accountId: Self.accountId,
                    externalAccountId: Self.externalAccountId,
                    source: BankSyncSource.financeKit.rawValue
                )
            ),
        ])
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )])
    }

    @Test func legacyWalletDefaultsMigrateLiveLinksAndPreserveMissingAccounts() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let tombstonedAccountId = "acct-tombstoned"
        let missingAccountId = "acct-missing"
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
            VALUES (?, 'Deleted Card', 'credit', 0, 0, 1, 2)
            """, arguments: [tombstonedAccountId])
        }
        let originalDefaults = [
            Self.accountId: Self.externalAccountId,
            tombstonedAccountId: "tombstoned-wallet-id",
            missingAccountId: "missing-wallet-id",
        ]
        defaults.set(originalDefaults, forKey: "appleWalletLinks_wallet-tests")

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == Self.externalAccountId)
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )])
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        let durableData = try #require(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests"))
        let durableLinks = try JSONDecoder().decode([DeviceBankSyncLink].self, from: durableData)
        #expect(Set(durableLinks.map(\.accountId)) == [Self.accountId, missingAccountId])
        #expect(!durableLinks.contains { $0.accountId == tombstonedAccountId })

        // The account can arrive in CRDT catch-up after the legacy migration.
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
                VALUES (?, 'Restored Card', 'credit', 0, 0, 0, 3)
            """, arguments: [missingAccountId])
        }
        await store.loadBankSyncAccounts()

        #expect(try await database.fetchBankSyncLocalLinks().contains {
            $0.accountId == missingAccountId && $0.externalAccountId == "missing-wallet-id"
        })
        #expect(store.bankSyncAccount(forAccountId: missingAccountId)?.externalAccountId == "missing-wallet-id")
    }

    @Test func missingAccountKeepsExistingSQLiteWalletIdentityOverLegacyDefault() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let missingAccountId = "acct-missing"
        let sqliteLink = ExpectedBankSyncLink(
            accountId: missingAccountId,
            externalAccountId: "sqlite-wallet-id",
            source: BankSyncSource.financeKit.rawValue
        )

        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
                VALUES (?, 'Card', 'credit', 0, 0, 0, 2)
            """, arguments: [missingAccountId])
        }
        try database.setBankSyncLocalLink(sqliteLink)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "DELETE FROM accounts WHERE id = ?", arguments: [missingAccountId])
        }
        defaults.set(
            [missingAccountId: "legacy-wallet-id"],
            forKey: "appleWalletLinks_wallet-tests"
        )

        await store.loadBankSyncAccounts()

        #expect(try await database.fetchBankSyncLocalLinks() == [sqliteLink])
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        let saved = try #require(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests"))
        let durable = try JSONDecoder().decode([DeviceBankSyncLink].self, from: saved)
        #expect(durable.map(\.expectedLink) == [sqliteLink])
    }

    @Test func tombstonedAccountDropsItsSavedWalletLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let defaults = try walletDefaults(for: url)
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") != nil)

        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?",
                arguments: [Self.accountId]
            )
            try db.execute(
                sql: "DELETE FROM bank_sync_local_links WHERE account_id = ?",
                arguments: [Self.accountId]
            )
        }

        await store.loadBankSyncAccounts()

        #expect(try await database.isBankSyncAccountTombstoned(accountId: Self.accountId))
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
    }

    @Test func staleLegacyWalletDefaultsDoNotBlockUnlinkingAValidLocalLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let defaults = try walletDefaults(for: url)
        defaults.set(
            ["acct-missing": "missing-wallet-id"],
            forKey: "appleWalletLinks_wallet-tests"
        )

        try await store.unlinkBankAccount(accountId: Self.accountId)

        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
    }

    @Test func failedLegacyWalletDefaultsMigrationPreservesDefaultsAndLocalLinks() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let originalDefaults = [
            Self.accountId: Self.externalAccountId,
            "acct-missing": "missing-wallet-id",
        ]
        defaults.set(originalDefaults, forKey: "appleWalletLinks_wallet-tests")
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            CREATE TRIGGER fail_legacy_defaults_migration
            BEFORE INSERT ON bank_sync_local_links
            BEGIN
                SELECT RAISE(ABORT, 'forced legacy defaults migration failure');
            END
            """)
        }

        await store.loadBankSyncAccounts()

        #expect(defaults.dictionary(forKey: "appleWalletLinks_wallet-tests") as? [String: String]
            == originalDefaults)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
    }

    @Test func legacyWalletDefaultsAdoptOverStaleFinanceKitColumns() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let localExternalId = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let externalAccountId = Self.externalAccountId
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                UPDATE accounts
                SET account_id = ?, account_sync_source = 'financeKit', bank = 'bank-1'
                WHERE id = ?
            """, arguments: [externalAccountId, accountId])
        }
        defaults.set(
            [Self.accountId: localExternalId],
            forKey: "appleWalletLinks_wallet-tests"
        )

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == localExternalId)
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: localExternalId,
            source: BankSyncSource.financeKit.rawValue
        )])
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        let account = try #require(
            try row(path: url, sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["account_id"] as String? == nil)
        #expect(account["account_sync_source"] as String? == nil)
        #expect(account["bank"] as String? == nil)
    }

    @Test func failedFinanceKitRelinkKeepsUnlinkMarkerUntilLinkSucceeds() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let accountId = Self.accountId
        let externalAccountId = Self.externalAccountId
        let previousLink = ExpectedBankSyncLink(
            accountId: accountId,
            externalAccountId: externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
                UPDATE accounts
                SET account_id = ?, account_sync_source = 'financeKit', bank = 'Apple'
                WHERE id = ?
            """, arguments: [externalAccountId, accountId])
        }
        let unlinkMarker = try JSONEncoder().encode([
            DeviceBankSyncLink(budgetFileId: "wallet-cloud-tests", link: previousLink),
        ])
        defaults.set(unlinkMarker, forKey: "deviceBankSyncUnlinks_wallet-cloud-tests")

        let attemptedLink = AppleWalletAccount(
            id: "77777777-7777-7777-7777-777777777777",
            name: "New Apple Card",
            institutionName: "Apple",
            balanceCents: nil
        ).remoteAccount
        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.linkBankAccount(accountId: Self.accountId, to: attemptedLink)
        }

        #expect(defaults.data(forKey: "deviceBankSyncUnlinks_wallet-cloud-tests") != nil)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        let account = try #require(
            try row(
                path: url,
                sql: "SELECT account_id FROM accounts WHERE id = ?",
                arguments: [Self.accountId]
            )
        )
        #expect(account["account_id"] as String? == nil)
    }

    @Test func newerSQLiteWalletRelinkWinsOverStaleDefaults() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let newerExternalId = "99999999-9999-9999-9999-999999999999"
        let newer = BankSyncRemoteAccount(
            id: newerExternalId, name: "New Card", institutionId: "Apple",
            institutionName: "Apple", balanceCents: nil, source: .financeKit
        )
        try await store.linkBankAccount(accountId: Self.accountId, to: newer)
        let defaults = try walletDefaults(for: url)
        defaults.set(
            [Self.accountId: Self.externalAccountId],
            forKey: "appleWalletLinks_wallet-tests"
        )

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == newerExternalId)
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: newerExternalId,
            source: BankSyncSource.financeKit.rawValue
        )])
    }

    @Test func unlinkIsCancelledWhenBudgetSwitchesDuringMigration() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let defaults = try walletDefaults(for: url)
        let gate = BankSyncMigrationGate()
        store.bankSyncMigrationForTesting = { await gate.pause() }

        let unlink = Task {
            try await store.unlinkBankAccount(accountId: Self.accountId)
        }
        await gate.waitUntilStarted()
        store.openBudgetIdForTesting("another-budget")
        await gate.resume()

        await #expect(throws: CancellationError.self) {
            try await unlink.value
        }
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )])
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") != nil)
    }

    @Test func linkIsCancelledWhenBudgetSwitchesDuringMigration() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let defaults = try walletDefaults(for: url)
        let gate = BankSyncMigrationGate()
        store.bankSyncMigrationForTesting = { await gate.pause() }
        let remote = AppleWalletAccount(
            id: Self.externalAccountId,
            name: "Apple Card",
            institutionName: "Apple",
            balanceCents: nil
        ).remoteAccount

        let link = Task {
            try await store.linkBankAccount(accountId: Self.accountId, to: remote)
        }
        await gate.waitUntilStarted()
        store.openBudgetIdForTesting("another-budget")
        await gate.resume()

        await #expect(throws: CancellationError.self) {
            try await link.value
        }
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)
    }

    @Test func interruptedFinanceKitUnlinkIsFinishedAfterRestart() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let defaults = try walletDefaults(for: url)
        let gate = BankSyncMigrationGate()
        store.bankSyncUnlinkMarkerWrittenForTesting = { await gate.pause() }

        let unlink = Task {
            try await store.unlinkBankAccount(accountId: Self.accountId)
        }
        await gate.waitUntilStarted()

        // A fresh store models launch after the unlink marker landed but before
        // the SQLite mirror could be deleted.
        let recoveredStore = try await makeTestStore(database: database)
        recoveredStore.configureAppleWalletLinksForTesting(
            defaults: defaults,
            budgetId: "wallet-tests",
            cloudFileId: "wallet-cloud-tests"
        )
        await recoveredStore.loadBankSyncAccounts()

        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(recoveredStore.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)

        await gate.resume()
        try await unlink.value
        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(defaults.data(forKey: "deviceBankSyncUnlinks_wallet-cloud-tests") != nil)

        let remote = AppleWalletAccount(
            id: Self.externalAccountId,
            name: "Apple Card",
            institutionName: "Apple",
            balanceCents: nil
        ).remoteAccount
        try await recoveredStore.linkBankAccount(accountId: Self.accountId, to: remote)
        #expect(defaults.data(forKey: "deviceBankSyncUnlinks_wallet-cloud-tests") == nil)
        #expect(try await database.fetchBankSyncLocalLinks() == [ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )])
    }

    @Test func removingLocalBudgetClearsPersistentWalletLinks() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        store.closeDatabaseForTesting()
        let defaults = try walletDefaults(for: url)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = BudgetFileManager(rootDirectoryForTesting: root)
        let budgetId = "wallet-tests"
        try FileManager.default.createDirectory(
            at: manager.budgetDirectory(for: budgetId),
            withIntermediateDirectories: true
        )
        let metadata = BudgetMetadata(
            id: budgetId,
            budgetName: "Wallet test budget",
            cloudFileId: "wallet-cloud-tests",
            groupId: "wallet-group-tests",
            resetClock: nil,
            lastUploaded: nil,
            encryptKeyId: nil
        )
        try JSONEncoder().encode(metadata).write(to: manager.metadataPath(for: budgetId))
        store.setFileManagerForTesting(manager)
        store.configureAppleWalletLinksForTesting(defaults: defaults, budgetId: "another-budget")

        let expectedLink = ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.financeKit.rawValue
        )
        let savedLinkData = try JSONEncoder().encode([
            DeviceBankSyncLink(budgetFileId: "wallet-cloud-tests", link: expectedLink),
        ])
        defaults.set(savedLinkData, forKey: "deviceBankSyncLinks_wallet-cloud-tests")

        await store.removeLocalBudget(cloudFileId: "wallet-cloud-tests")

        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)
        #expect(manager.listLocalBudgets().isEmpty)
    }

    @Test func unlinkingRemovesTheDeviceLocalLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let defaults = try walletDefaults(for: url)

        try await store.unlinkBankAccount(accountId: Self.accountId)

        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(defaults.data(forKey: "deviceBankSyncLinks_wallet-cloud-tests") == nil)
    }

    @Test(arguments: [
        "22222222-2222-2222-2222-222222222222",
        "99999999-9999-9999-9999-999999999999",
    ])
    func unlinkingFinanceKitCleansUpArrivedLegacyFinanceKitColumns(
        synchronizedExternalId: String
    ) async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = ?, account_sync_source = 'financeKit', bank = 'bank-1'
            WHERE id = ?
            """, arguments: [synchronizedExternalId, accountId])
        }

        try await store.unlinkBankAccount(accountId: Self.accountId)
        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        let account = try #require(
            try row(path: url, sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["account_id"] as String? == nil)
        #expect(account["account_sync_source"] as String? == nil)
        #expect(account["bank"] as String? == nil)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts'")?["count"] as Int? == 7)
    }

    @Test func synchronizedSimpleFINWinsAndReconcilesHiddenFinanceKitLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = 'simplefin-account', account_sync_source = 'simpleFin', bank = 'bank-1'
            WHERE id = ?
            """, arguments: [accountId])
        }

        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.unlinkBankAccount(accountId: Self.accountId)
        }

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId == "simplefin-account")
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(try row(path: url, sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?", arguments: [Self.accountId])?["account_id"] as String? == "simplefin-account")
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func relinkingFinanceKitAfterSynchronizedProviderArrivalPreservesProvider() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = 'simplefin-account', account_sync_source = 'simpleFin', bank = 'bank-1'
            WHERE id = ?
            """, arguments: [accountId])
        }

        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.linkBankAccount(
                accountId: Self.accountId,
                to: AppleWalletAccount(
                    id: "33333333-3333-3333-3333-333333333333",
                    name: "New Apple Card", institutionName: "Apple", balanceCents: nil
                ).remoteAccount
            )
        }

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId == "simplefin-account")
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(try row(path: url, sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?", arguments: [Self.accountId])?["account_id"] as String? == "simplefin-account")
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func loadingSynchronizedSimpleFINRemovesHiddenFinanceKitLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = 'simplefin-account', account_sync_source = 'simpleFin', bank = 'bank-1'
            WHERE id = ?
            """, arguments: [accountId])
        }

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.source == .simpleFin)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId == "simplefin-account")
        #expect(try await database.fetchBankSyncLocalLinks().isEmpty)
        #expect(try row(path: url, sql: "SELECT account_id FROM accounts WHERE id = ?", arguments: [Self.accountId])?["account_id"] as String? == "simplefin-account")
    }

    @Test func unlinkThenReloadCannotResurrectLegacyWalletLink() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        try await store.unlinkBankAccount(accountId: Self.accountId)

        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
        let defaults = try walletDefaults(for: url)
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
    }

    @Test func staleFinanceKitUnlinkPreservesRelinkedIdentity() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard())
        let newer = ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: "99999999-9999-9999-9999-999999999999",
            source: BankSyncSource.financeKit.rawValue
        )
        try database.setBankSyncLocalLink(newer)

        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.unlinkBankAccount(accountId: Self.accountId)
        }
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == newer.externalAccountId)
        #expect(try await database.fetchBankSyncLocalLinks() == [newer])
    }

    @Test func replacingSimpleFINWithFinanceKitLeavesOnlyLocalAuthority() async throws {
        let (database, path) = try await makeDatabase()
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        try await store.linkBankAccount(
            accountId: Self.accountId,
            to: BankSyncRemoteAccount(
                id: "simplefin-account",
                name: "Checking",
                institutionId: "simplefin-bank",
                institutionName: "SimpleFIN",
                balanceCents: nil,
                source: .simpleFin
            )
        )
        await store.loadBankSyncAccounts()
        let before = try row(
            path: path,
            sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        )
        let beforeMessageCount = try row(
            path: path,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt"
        )!["count"] as Int

        try await store.linkBankAccount(
            accountId: Self.accountId,
            to: AppleWalletAccount(
                id: Self.externalAccountId,
                name: "Apple Card",
                institutionName: "Apple",
                balanceCents: nil
            ).remoteAccount
        )

        let account = try row(
            path: path,
            sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        )
        let local = try row(
            path: path,
            sql: "SELECT external_account_id, source FROM bank_sync_local_links WHERE account_id = ?",
            arguments: [Self.accountId]
        )
        let afterMessageCount = try row(
            path: path,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt"
        )!["count"] as Int

        #expect(before?["account_id"] as String? == "simplefin-account")
        #expect(account?["account_id"] as String? == nil)
        #expect(account?["account_sync_source"] as String? == nil)
        #expect(local?["external_account_id"] as String? == Self.externalAccountId)
        #expect(local?["source"] as String? == BankSyncSource.financeKit.rawValue)
        #expect(afterMessageCount > beforeMessageCount)
    }

    @Test func replacingFinanceKitWithSimpleFINRemovesLocalAuthorityAfterReload() async throws {
        let (database, path) = try await makeDatabase()
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        try await store.linkBankAccount(
            accountId: Self.accountId,
            to: AppleWalletAccount(
                id: Self.externalAccountId,
                name: "Apple Card",
                institutionName: "Apple",
                balanceCents: nil
            ).remoteAccount
        )
        await store.loadBankSyncAccounts()

        try await store.linkBankAccount(
            accountId: Self.accountId,
            to: BankSyncRemoteAccount(
                id: "simplefin-account",
                name: "Checking",
                institutionId: "simplefin-bank",
                institutionName: "SimpleFIN",
                balanceCents: nil,
                source: .simpleFin
            )
        )
        await store.loadBankSyncAccounts()
        try await store.unlinkBankAccount(accountId: Self.accountId)
        await store.loadBankSyncAccounts()

        let localCount = try row(
            path: path,
            sql: "SELECT COUNT(*) AS count FROM bank_sync_local_links WHERE account_id = ?",
            arguments: [Self.accountId]
        )!["count"] as Int
        let account = try row(
            path: path,
            sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        )
        #expect(localCount == 0)
        #expect(account?["account_id"] as String? == nil)
        #expect(store.bankSyncAccount(forAccountId: Self.accountId) == nil)
    }

    @Test func walletWritesAfterAccountTombstoneMaterializeNothing() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let wallet = CountingWalletStore(base: appleCard())
        let store = try await makeStore(database: database, walletStore: wallet)
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
        }

        let result = try await store.syncBankAccounts()

        #expect(wallet.accountCalls == 1)
        #expect(result.problems.count == 1)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [accountId])?["bank_sync_status"] as String? == nil)
    }

    @Test func linkingFinanceKitAfterAccountTombstoneIsRejected() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, walletStore: appleCard(), linked: false)
        let remote = try #require(try await store.fetchAppleWalletAccounts().first).remoteAccount
        let accountId = Self.accountId
        let defaults = try walletDefaults(for: url)
        defaults.set(
            [accountId: Self.externalAccountId],
            forKey: "appleWalletLinks_wallet-tests"
        )
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
        }

        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.linkBankAccount(accountId: accountId, to: remote)
        }

        #expect(try row(path: url, sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?", arguments: [accountId])?["account_id"] as String? == nil)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM bank_sync_local_links")?["count"] as Int? == 0)
        #expect(defaults.object(forKey: "appleWalletLinks_wallet-tests") == nil)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    /// A device without FinanceKit can't service its local Wallet link. That
    /// is a quiet skip, not an error on every sync.
    @Test func anUnsupportedDeviceSkipsWalletAccountsQuietly() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.availabilityValue = .unsupported
        let store = try await makeStore(database: database, walletStore: wallet)

        let result = try await store.syncBankAccounts()

        #expect(result == BudgetStore.BankSyncResult())
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
    }

    /// Access someone turned off is theirs to turn back on — say so.
    @Test func deniedWalletAccessIsReported() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.availabilityValue = .denied
        let store = try await makeStore(database: database, walletStore: wallet)

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 0)
        #expect(result.problems.count == 1)
        #expect(result.problems[0].contains("Wallet access"))
    }

    @Test func anAccountThisWalletDoesntHaveIsSkippedQuietly() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        var wallet = appleCard()
        wallet.accountsValue = []
        let store = try await makeStore(database: database, walletStore: wallet)

        let result = try await store.syncBankAccounts()

        #expect(result == BudgetStore.BankSyncResult())

        // Missing-from-Wallet is device-local state, so it must not stamp a
        // failure into the budget's synced status columns.
        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        let status: String? = account["bank_sync_status"]
        #expect(status == nil)
    }
}
