import Foundation
import GRDB
import Synchronization
import Testing
import UIKit
@testable import Actuali

/// The URLs one stubbed session was asked for.
private final class RequestLog: Sendable {
    let urls = Mutex<[URL]>([])

    var paths: [String] {
        urls.withLock { $0.map(\.path) }
    }
}

/// Serves one canned SimpleFIN account set to every request.
private func bridgeSession(body: String, log: RequestLog? = nil) -> URLSession {
    StubTransport.session { request in
        log?.urls.withLock { $0.append(request.url!) }
        return StubTransport.Response(body: Data(body.utf8))
    }
}

@MainActor
struct BudgetStoreBankSyncTests {
    private static let accountId = "acct-1"
    private static let externalAccountId = "sf-acct-1"
    private let appBundle = Bundle(identifier: "com.mfazz.ActualiOS")!

    @Test func bankSyncSummaryUsesRequestedLocaleAndPreservesProblems() {
        let one = BudgetStore.BankSyncResult(added: 1, problems: ["Bridge said: retry later"])
        let many = BudgetStore.BankSyncResult(added: 2)
        let updatedOne = BudgetStore.BankSyncResult(updated: 1)
        let updatedMany = BudgetStore.BankSyncResult(updated: 2)

        #expect(one.summary(locale: Locale(identifier: "fr_FR"), bundle: appBundle)
            == "1 transaction importée.\n\nBridge said: retry later")
        #expect(many.summary(locale: Locale(identifier: "fr_FR"), bundle: appBundle)
            == "2 transactions importées.")
        #expect(updatedOne.summary(locale: Locale(identifier: "en_US"), bundle: appBundle)
            == "Matched 1 transaction you already had.")
        #expect(updatedMany.summary(locale: Locale(identifier: "en_US"), bundle: appBundle)
            == "Matched 2 transactions you already had.")
    }

    /// The message choice for linked accounts this app can't refresh: only
    /// kick in when nothing supported is linked, name GoCardless when it's
    /// the sole source, and stay generic for anything else upstream writes
    /// (pluggyai, akahu, or a source from the future).
    @Test func unsupportedSourceMessageExplainsOnlyUnrefreshableProviders() {
        func account(source: String) -> BankSyncAccount {
            BankSyncAccount(
                id: "acct-1",
                name: "Checking",
                externalAccountId: "ext-1",
                syncSource: source,
                offBudget: false,
                closed: false
            )
        }

        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [account(source: "goCardless"), account(source: "simpleFin")],
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == nil)
        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [],
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == nil)
        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [account(source: "goCardless")],
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == "Actuali can't refresh GoCardless accounts yet. Refresh them from the Actual web app.")
        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [account(source: "pluggyai")],
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == "Actuali can't refresh accounts from this bank provider yet. Refresh them from the Actual web app.")
        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [account(source: "goCardless"), account(source: "futureProvider")],
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == "Actuali can't refresh accounts from this bank provider yet. Refresh them from the Actual web app.")
    }

    @Test func syncingOnlyGoCardlessAccountsExplainsInsteadOfNothingLinked() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE accounts SET account_sync_source = 'goCardless' WHERE id = ?",
                arguments: [accountId]
            )
        }
        await store.loadBankSyncAccounts()

        let result = try await store.syncBankAccounts()
        #expect(result.accountsSynced == 0)
        // Expected built through the same helper the sync uses, so the
        // assertion tracks the catalog rather than a hard-coded string.
        let goCardlessAccount = BankSyncAccount(
            id: "acct-1",
            name: "Checking",
            externalAccountId: "ext-1",
            syncSource: "goCardless",
            offBudget: false,
            closed: false
        )
        let expectedMessage = BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [goCardlessAccount],
            locale: .autoupdatingCurrent, bundle: appBundle
        )
        #expect(result.problems == [expectedMessage])
        // A non-English locale proves the catalog entry really resolves.
        #expect(BudgetStore.BankSyncResult.unsupportedSourceMessage(
            for: [goCardlessAccount],
            locale: Locale(identifier: "fr_FR"), bundle: appBundle
        ) == "Actuali ne peut pas encore actualiser les comptes GoCardless. Actualisez-les depuis l'application web Actual.")
    }

    /// Timestamps relative to now, so the download always lands inside the
    /// 90-day sync window however long this test lives.
    private static func daysAgo(_ days: Int) -> Int {
        Int(Date().timeIntervalSince1970) - days * 86400
    }

    private static func expectedDay(_ days: Int) -> Int {
        SimpleFINAmount.day(fromTimestamp: daysAgo(days))
    }

    private func accountSet(
        balance: String = "100.00",
        transactions: String
    ) -> String {
        """
        {"errors": [], "accounts": [{
          "org": {"domain": "mybank.com", "name": "My Bank"},
          "id": "\(Self.externalAccountId)",
          "name": "Checking",
          "currency": "USD",
          "balance": "\(balance)",
          "balance-date": \(Self.daysAgo(0)),
          "transactions": [\(transactions)]
        }]}
        """
    }

    private static let walletAccountId = "acct-wallet"
    private static let walletExternalAccountId = "22222222-2222-2222-2222-222222222222"

    private static func dateDaysAgo(_ days: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -days, to: Date())!
    }

    /// An Apple Card with one booked purchase, for the mixed-source tests.
    private func appleCardStub() -> StubWalletStore {
        StubWalletStore(
            accountsValue: [AppleWalletAccount(
                id: Self.walletExternalAccountId, name: "Apple Card",
                institutionName: "Apple", balanceCents: -50000
            )],
            transactionsByAccount: [Self.walletExternalAccountId: [
                AppleWalletTransaction(
                    id: "11111111-1111-1111-1111-111111111111",
                    amount: Decimal(string: "12.00")!, isCredit: false,
                    merchantName: "Corner Store", description: "CORNER STORE",
                    status: .booked, date: Self.dateDaysAgo(3)
                ),
            ]]
        )
    }

    private func makeDatabase(
        seedTransactions: Bool = false,
        accountId: String = Self.accountId
    ) async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.core + [TestSchema.preferences, TestSchema.rules, """
        INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order,
                              account_id, account_sync_source)
        VALUES ('\(accountId)', 'Checking', 'checking', 0, 0, 0, 1, '\(Self.externalAccountId)', 'simpleFin')
        """, seedTransactions ? """
        INSERT INTO transactions (id, acct, date, amount, cleared, tombstone, sort_order)
        VALUES ('tx-manual', '\(accountId)', \(Self.expectedDay(6)), -3345, 0, 0, 1)
        """ : ""])
    }

    private func seedDeletedTransaction(
        at url: URL,
        importedId: String = "sf-deleted",
        daysAgo: Int = 5,
        disableReimport: Bool = true
    ) async throws {
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        let date = Self.expectedDay(daysAgo)
        try await queue.write { db in
            try db.execute(sql: """
            INSERT INTO transactions
                (id, acct, date, amount, imported_description, financial_id,
                 tombstone, cleared, sort_order)
            VALUES ('tx-deleted', ?, ?, -3345, 'Deleted Merchant', ?, 1, 1, 1)
            """, arguments: [accountId, date, importedId])
            if disableReimport {
                try db.execute(
                    sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                    arguments: ["sync-reimport-deleted-\(accountId)"]
                )
            }
        }
    }

    /// Upstream's synced per-account preference behind the web UI's
    /// "Investment Account" checkbox. Absent means true.
    private func disableTransactionImports(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                arguments: ["sync-import-transactions-\(accountId)"]
            )
        }
    }

    /// Upstream's synced per-account "Import transaction notes" preference.
    private func disableTransactionNotes(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                arguments: ["sync-import-notes-\(accountId)"]
            )
        }
    }

    /// One defaults suite per budget file, so Wallet links never leak between
    /// tests and `cleanup` removes them along with the file.
    private static func defaultsSuite(for url: URL) -> String {
        "BudgetStoreBankSyncTests-\(url.lastPathComponent)"
    }

    private func walletDefaults(for url: URL) throws -> UserDefaults {
        try #require(UserDefaults(suiteName: Self.defaultsSuite(for: url)))
    }

    private func makeStore(
        database: BudgetDatabase,
        responseBody: String,
        walletStore: (any AppleWalletReading)? = nil,
        hasAccessKey: Bool = true,
        bridgeLog: RequestLog? = nil
    ) async throws -> BudgetStore {
        let store = try await makeTestStore(database: database)
        let defaults = try walletDefaults(for: URL(fileURLWithPath: database.dbQueueForTesting.path))
        store.configureAppleWalletLinksForTesting(defaults: defaults, budgetId: "bank-sync-tests")
        store.setSimpleFINClientForTesting(
            SimpleFINClient(session: bridgeSession(body: responseBody, log: bridgeLog))
        )
        try store.setSimpleFINAccessKeyForTesting(hasAccessKey
            ? SimpleFINAccessKey.parse("https://demo:demo@bridge.example.com/simplefin")
            : nil)
        if let walletStore {
            store.setAppleWalletStoreForTesting(walletStore)
        }
        await store.loadBankSyncAccounts()
        if walletStore != nil {
            let remote = AppleWalletAccount(
                id: Self.walletExternalAccountId,
                name: "Apple Card",
                institutionName: "Apple",
                balanceCents: nil
            ).remoteAccount
            try await store.linkBankAccount(accountId: Self.walletAccountId, to: remote)
        }
        return store
    }

    /// Adds the account that the mixed-source tests link to Wallet locally.
    private func seedWalletAccount(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.walletAccountId
        try queue.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
            VALUES (?, 'Apple Card', 'credit', 0, 0, 0, 2)
            """, arguments: [accountId])
        }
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

    private func cleanup(_ url: URL) {
        UserDefaults(suiteName: Self.defaultsSuite(for: url))?
            .removePersistentDomain(forName: Self.defaultsSuite(for: url))
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Tests

    @Test func linkedAccountsAreDiscoveredFromTheBudgetFile() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))

        #expect(store.bankSyncAccounts.count == 1)
        let linked = try #require(store.bankSyncAccounts.first)
        #expect(linked.id == Self.accountId)
        #expect(linked.externalAccountId == Self.externalAccountId)
        #expect(linked.source == .simpleFin)
    }

    @Test func staleBankSyncLoadCannotPublishOrDeleteTheCurrentBudgetsLinks() async throws {
        let (oldDatabase, oldURL) = try await makeDatabase(accountId: "shared-account")
        let (newDatabase, newURL) = try await makeDatabase(accountId: "new-account")
        defer {
            cleanup(oldURL)
            cleanup(newURL)
        }

        try await newDatabase.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET account_id = NULL, account_sync_source = NULL"
            )
        }

        let store = try await makeStore(
            database: oldDatabase,
            responseBody: accountSet(transactions: "")
        )
        let defaults = try walletDefaults(for: oldURL)
        store.configureAppleWalletLinksForTesting(defaults: defaults, budgetId: "old-budget")
        defaults.set(
            ["shared-account": "old-wallet-account"],
            forKey: "appleWalletLinks_old-budget"
        )

        var releaseOldLoad: CheckedContinuation<Void, Never>?
        var pauseNextLoad = true
        let oldLoadEntered = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.bankSyncAccountsFetchedForTesting = {
                    guard pauseNextLoad else { return }
                    pauseNextLoad = false
                    continuation.resume()
                    await withCheckedContinuation { releaseOldLoad = $0 }
                }
            }
        }
        let oldLoad = Task { @MainActor in
            await store.loadBankSyncAccounts()
        }
        await oldLoadEntered.value

        let newSyncClient = SyncClient(
            serverClient: ActualServerClient(),
            nodeId: "89e0e8e90b203f9"
        )
        try await newSyncClient.configure(database: newDatabase, fileId: "new-file", groupId: "new-group")
        store.configureForTesting(database: newDatabase, syncClient: newSyncClient)
        store.configureAppleWalletLinksForTesting(defaults: defaults, budgetId: "new-budget")
        defaults.set(
            ["shared-account": "new-wallet-account"],
            forKey: "appleWalletLinks_new-budget"
        )
        await store.loadBankSyncAccounts()

        #expect(store.bankSyncAccounts.isEmpty)
        #expect(defaults.dictionary(forKey: "appleWalletLinks_new-budget") == nil)

        releaseOldLoad?.resume()
        await oldLoad.value

        #expect(store.bankSyncAccounts.isEmpty)
        #expect(defaults.dictionary(forKey: "appleWalletLinks_new-budget") == nil)
    }

    @Test func unknownSynchronizedSourceRemainsUnsupportedButCanBeUnlinked() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE accounts SET account_sync_source = 'futureProvider' WHERE id = ?",
                arguments: [accountId]
            )
        }
        await store.loadBankSyncAccounts()

        let linked = try #require(store.bankSyncAccount(forAccountId: Self.accountId))
        #expect(linked.source == nil)
        try await store.unlinkBankAccount(accountId: Self.accountId)

        let account = try #require(try row(
            path: url,
            sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        #expect(account["account_id"] as String? == nil)
        #expect(account["account_sync_source"] as String? == nil)
    }

    @Test func firstSyncImportsTransactionsAndAnOpeningBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45",
         "payee": "Blue Bottle", "description": "BLUE BOTTLE COFFEE"},
        {"id": "sf-2", "posted": 0, "pending": true, "transacted_at": \(Self.daysAgo(1)),
         "amount": "-12.00", "description": "Corner Store"}
        """))

        let result = try await store.syncBankAccounts()

        // Two downloads plus the opening balance, which counts as an import
        // too (upstream folds its id into `added`).
        #expect(result.added == 3)
        #expect(result.updated == 0)
        #expect(result.accountsSynced == 1)
        #expect(result.problems.isEmpty)

        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 2)
        #expect(imported[0]["financial_id"] == "sf-1")
        #expect(imported[1]["financial_id"] == "sf-2")
        #expect(imported[0]["amount"] == -3345)
        #expect(imported[0]["date"] == Self.expectedDay(5))
        #expect(imported[0]["cleared"] == 1)
        #expect(imported[0]["imported_description"] == "Blue Bottle")
        #expect(imported[0]["notes"] == "BLUE BOTTLE COFFEE")
        // Pending transactions import uncleared, dated when they happened.
        #expect(imported[1]["cleared"] == 0)
        #expect(imported[1]["date"] == Self.expectedDay(1))
        // With no payee of its own, the description names the payee.
        #expect(imported[1]["imported_description"] == "Corner Store")

        // The balance SimpleFIN reports is current, so what the account opened
        // with is that balance less everything just imported: 10000 - -4545.
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == 14545)
        #expect(opening[0]["date"] == Self.expectedDay(5))
    }

    @Test func disabledTransactionNotesPreferenceOmitsNotesButKeepsPayeeFallback() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-notes-off", "posted": \(Self.daysAgo(5)), "amount": "-12.00",
         "description": "CORNER STORE"}
        """))
        try disableTransactionNotes(at: url)

        let result = try await store.syncBankAccounts()

        #expect(result.problems.isEmpty)
        let imported = try #require(try row(
            path: url,
            sql: "SELECT imported_description, notes FROM transactions WHERE financial_id = 'sf-notes-off'"
        ))
        #expect(imported["notes"] as String? == nil)
        // The bank description can still supply the payee when no payee is provided.
        #expect(imported["imported_description"] as String? == "CORNER STORE")
    }

    /// #893: upstream rules lowercase a transaction's payee before comparing it
    /// with the id a rule stores, so an uppercase payee id never matches.
    @Test func firstSyncCreatesPayeesWithLowercaseIds() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45",
         "payee": "Blue Bottle", "description": "BLUE BOTTLE COFFEE"}
        """))

        _ = try await store.syncBankAccounts()

        let queue = try DatabaseQueue(path: url.path)
        let ids = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM payees WHERE name IN ('Blue Bottle', 'Starting Balance')")
        }
        #expect(ids.count == 2)
        #expect(ids == ids.map { $0.lowercased() })
    }

    @Test func disabledImportPendingSkipsPendingUntilTheyPost() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO preferences (id, value) VALUES (?, 'false')",
                arguments: ["sync-import-pending-\(accountId)"]
            )
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"},
        {"id": "sf-2", "posted": 0, "pending": true, "transacted_at": \(Self.daysAgo(1)),
         "amount": "-12.00", "description": "Corner Store"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 2)
        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 1)
        #expect(imported[0]["financial_id"] == "sf-1")
        // The reported balance still carries the skipped pending charge, so
        // the opening leaves it out too; otherwise the account would count
        // it twice once it posts: 10000 - -3345 - -1200.
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == 14545)
    }

    /// The web UI's "Investment Account" checkbox writes this synced
    /// preference. Upstream reads it in `processBankSyncDownload` and imports
    /// no transactions when it is off — the balance alone syncs. An account
    /// that already has history must come out of a sync untouched, even
    /// though the download would fuzzy-match one of its rows (GH #734).
    @Test func investmentAccountImportsNoTransactions() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        try disableTransactionImports(at: url)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45",
         "payee": "Blue Bottle", "description": "BLUE BOTTLE COFFEE"},
        {"id": "sf-2", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Corner Store"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 1)
        #expect(result.added == 0)
        #expect(result.updated == 0)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        // The manual row the download would have matched keeps everything.
        let manual = try #require(try rows(path: url, where: "id = 'tx-manual'").first)
        #expect(manual["imported_description"] == nil)
        #expect(manual["notes"] == nil)
        #expect(manual["cleared"] == 0)
    }

    /// A first sync still seeds the starting balance, the setting's remaining
    /// job. Upstream's initial sync ignores the preference and imports the
    /// download too; this follows the setting instead (GH #734).
    @Test func investmentAccountFirstSyncSeedsOnlyItsBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try disableTransactionImports(at: url)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"},
        {"id": "sf-2", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Corner Store"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 1)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        // The reported balance, with nothing to subtract from it.
        #expect(opening[0]["amount"] == 10000)
        // Today's balance, dated today: not from the budget's start day or the
        // download's oldest row, either of which books it in a past month.
        #expect(opening[0]["date"] == DayDate.today().yyyymmdd)
    }

    /// An empty download, common for an investment feed, still dates the
    /// opening today rather than falling back to the budget's first day.
    @Test func investmentAccountFirstSyncWithAnEmptyDownloadDatesItsBalanceToday() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try disableTransactionImports(at: url)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))

        _ = try await store.syncBankAccounts()

        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == 10000)
        #expect(opening[0]["date"] == DayDate.today().yyyymmdd)
    }

    /// Rows held before the checkbox went on can never import, so the next
    /// sync clears them instead of leaving an approval that does nothing.
    @Test func investmentAccountDropsTransactionsHeldForApproval() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        #expect(store.stagedBankTransactions.count == 1)

        try disableTransactionImports(at: url)
        _ = try await store.syncBankAccounts(stageNew: true)

        #expect(store.stagedBankTransactions.isEmpty)
        #expect(try importedRows(url).isEmpty)
    }

    @Test func bankSyncHookDoesNotLeakFromAnEarlyReturn() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        var hookCalls = 0
        store.bankSyncBeforeMaterializationHook = { hookCalls += 1 }

        _ = try await store.syncBankAccounts(accountIds: ["missing-account"])
        #expect(hookCalls == 0)

        store.setSimpleFINClientForTesting(
            SimpleFINClient(session: bridgeSession(body: accountSet(transactions: """
            {"id": "sf-hook-leak", "posted": \(Self.daysAgo(1)), "amount": "-10.00", "payee": "Hook Leak"}
            """)))
        )
        _ = try await store.syncBankAccounts()
        #expect(hookCalls == 0)
    }

    @Test func bankSyncRetriesOnceWithRulesChangedDuringPreparation() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO rules (id, conditions, actions, tombstone, conditions_op)
            VALUES ('import-rule', '[{"op":"contains","field":"imported_description","value":"Rule Retry Merchant"}]', '[{"op":"set","field":"category","value":"cat-old"}]', 0, 'and')
            """)
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-rule-retry", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Rule Retry Merchant"}
        """))
        store.bankSyncBeforeMaterializationHook = {
            try! database.dbQueueForTesting.write { db in
                try db.execute(
                    sql: "UPDATE rules SET actions = ? WHERE id = 'import-rule'",
                    arguments: ["[{\"op\":\"set\",\"field\":\"category\",\"value\":\"cat-new\"}]"]
                )
            }
        }

        let result = try await store.syncBankAccounts()

        #expect(result.problems.isEmpty)
        #expect(result.accountsSynced == 1)
        #expect(result.importedTransactions.count == 1)
        #expect(result.added == 2)
        let imported = try #require(try row(
            path: url,
            sql: "SELECT category FROM transactions WHERE financial_id = 'sf-rule-retry'"
        ))
        #expect(imported["category"] as String? == "cat-new")
        #expect(try rows(path: url, where: "financial_id = 'sf-rule-retry'").count == 1)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'transactions' AND column = 'financial_id'"
        )?["count"] as Int? == 1)
    }

    @Test func firstSyncReusesOnePendingPayeeAcrossSameNameTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let body = accountSet(transactions: """
        {"id": "sf-shared-payee-1", "posted": \(Self.daysAgo(5)), "amount": "-10.00", "payee": "New Merchant"},
        {"id": "sf-shared-payee-2", "posted": \(Self.daysAgo(4)), "amount": "-12.00", "payee": "NEW MERCHANT"}
        """)
        let store = try await makeStore(database: database, responseBody: body)

        let first = try await store.syncBankAccounts()

        #expect(first.problems.isEmpty)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM payees WHERE lower(name) = 'new merchant'"
        )?["count"] as Int? == 1)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM payee_mapping WHERE lower(id) IN (SELECT lower(id) FROM payees WHERE lower(name) = 'new merchant')"
        )?["count"] as Int? == 1)
        let payeeIds = try #require(try row(
            path: url,
            sql: "SELECT id FROM payees WHERE lower(name) = 'new merchant'"
        ))["id"] as String
        let imported = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(imported.count == 2)
        #expect(imported.allSatisfy { ($0["description"] as String?) == payeeIds })

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM payees WHERE lower(name) = 'new merchant'"
        )?["count"] as Int? == 1)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 2)
    }

    @Test func emptySimpleFINFirstSyncCreatesOpeningBalanceOnImportStartDay() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let importStart = 20_240_115
        store.setBankSyncImportStartDay(importStart)

        let first = try await store.syncBankAccounts()

        #expect(first.added == 1)
        let opening = try rows(path: url, where: "starting_balance_flag = 1")
        #expect(opening.count == 1)
        #expect(opening[0]["amount"] == 10000)
        #expect(opening[0]["date"] == importStart)
        #expect(try row(path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [Self.accountId])?["bank_sync_status"] as String? == "ok")

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").count == 1)
    }

    @Test func emptySimpleFINFirstSyncSuppressesZeroOpeningBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(balance: "0.00", transactions: ""))
        store.setBankSyncImportStartDay(20_240_115)

        let result = try await store.syncBankAccounts()

        #expect(result.added == 0)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").isEmpty)
    }

    @Test func firstBankSyncRollsBackTransactionsPayeesOpeningAndMessagesTogether() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let body = accountSet(transactions: """
        {"id": "sf-atomic-first", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Deferred Merchant"}
        """)
        let store = try await makeStore(database: database, responseBody: body)
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        let queue = database.dbQueueForTesting
        try await queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_bank_opening_insert
            BEFORE INSERT ON transactions
            WHEN NEW.starting_balance_flag = 1
            BEGIN
                SELECT RAISE(ABORT, 'blocked opening balance');
            END
            """)
        }

        let failed = try await store.syncBankAccounts()
        #expect(failed.accountsSynced == 0)
        #expect(failed.problems.contains { $0.contains("blocked opening balance") })
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM payees WHERE name = 'Deferred Merchant'")?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM payee_mapping WHERE id IN (SELECT id FROM payees WHERE name = 'Deferred Merchant')")?["count"] as Int? == 0)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset IN ('transactions', 'payees', 'payee_mapping')")?["count"] as Int? == 0)

        try await queue.write { db in
            try db.execute(sql: "DROP TRIGGER reject_bank_opening_insert")
        }
        let retried = try await store.syncBankAccounts()
        #expect(retried.accountsSynced == 1)
        let importedAfterRetry = try rows(path: url, where: "financial_id IS NOT NULL")
        #expect(importedAfterRetry.count == 1)
        let deferredPayeesAfterRetry = try row(path: url, sql: "SELECT COUNT(*) AS count FROM payees WHERE name = 'Deferred Merchant'")?["count"] as Int? ?? 0
        #expect(deferredPayeesAfterRetry == 1)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM payee_mapping WHERE id IN (SELECT id FROM payees WHERE name = 'Deferred Merchant')")?["count"] as Int? == 1)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").count == 1)
        let payeeCountAfterRetry = try row(path: url, sql: "SELECT COUNT(*) AS count FROM payees WHERE name = 'Deferred Merchant'")?["count"] as Int? ?? 0
        let mappingCountAfterRetry = try row(path: url, sql: "SELECT COUNT(*) AS count FROM payee_mapping WHERE id IN (SELECT id FROM payees WHERE name = 'Deferred Merchant')")?["count"] as Int? ?? 0
        let messageCountAfterRetry = try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset IN ('transactions', 'payees', 'payee_mapping')")?["count"] as Int? ?? 0
        #expect(payeeCountAfterRetry == 1)
        #expect(mappingCountAfterRetry == 1)
        #expect(messageCountAfterRetry > 0)

        let second = try await store.syncBankAccounts()
        #expect(second.added == 0)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").count == 1)
        #expect(try rows(path: url, where: "starting_balance_flag = 1").count == 1)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM payees WHERE name = 'Deferred Merchant'")?["count"] as Int? == payeeCountAfterRetry)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM payee_mapping WHERE id IN (SELECT id FROM payees WHERE name = 'Deferred Merchant')")?["count"] as Int? == mappingCountAfterRetry)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset IN ('transactions', 'payees', 'payee_mapping')")?["count"] as Int? == messageCountAfterRetry)
    }

    @Test func identicalProviderIdsImportTwiceAndStayIdempotent() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let body = accountSet(transactions: """
        {"id": "sf-identical", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"},
        {"id": "sf-identical", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """)
        let store = try await makeStore(database: database, responseBody: body)

        let first = try await store.syncBankAccounts()

        #expect(first.added == 3)
        #expect(first.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-identical' AND tombstone = 0").count == 2)
        #expect(try row(
            path: url,
            sql: "SELECT amount FROM transactions WHERE starting_balance_flag = 1"
        )?["amount"] as Int? == 16690)

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-identical' AND tombstone = 0").count == 2)
    }

    @Test func conflictingProviderIdsAreReportedAndNotClaimedAsUpToDate() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-conflict", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"},
        {"id": "sf-conflict", "posted": \(Self.daysAgo(5)), "amount": "-34.45", "payee": "Blue Bottle"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 1) // the opening balance, but no conflict
        #expect(result.updated == 0)
        #expect(result.accountsSynced == 1)
        let localizedConflictProblem = BudgetStore.BankSyncResult.conflictProblem(
            accountName: "Checking", count: 1,
            locale: .autoupdatingCurrent, bundle: appBundle
        )
        let actualConflictProblem = try #require(result.problems.first)
        #expect(result.problems == [localizedConflictProblem])
        #expect(result.summary(locale: Locale(identifier: "en_US"), bundle: appBundle) == "Imported 1 transaction.\n\n\(actualConflictProblem)")
        #expect(BudgetStore.BankSyncResult.conflictProblem(
            accountName: "Checking", count: 1,
            locale: Locale(identifier: "en_US"), bundle: appBundle
        ) == "Checking: Skipped 1 transaction because the bank returned conflicting details for the same transaction.")
        #expect(BudgetStore.BankSyncResult.conflictProblem(
            accountName: "Checking", count: 2,
            locale: Locale(identifier: "fr_FR"), bundle: appBundle
        ) == "Checking : 2 transactions ignorées, car la banque a renvoyé des détails contradictoires pour la même transaction.")
        #expect(BudgetStore.BankSyncResult.conflictProblem(
            accountName: "Checking", count: 2,
            locale: Locale(identifier: "pt_BR"), bundle: appBundle
        ) == "Checking: 2 transações ignoradas porque o banco retornou detalhes conflitantes para a mesma transação.")
        #expect(try rows(path: url, where: "financial_id = 'sf-conflict'").isEmpty)
    }

    @Test func syncingAgainImportsNothingTwice() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let body = accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """)
        let store = try await makeStore(database: database, responseBody: body)

        let first = try await store.syncBankAccounts()
        let second = try await store.syncBankAccounts()

        #expect(first.added == 2) // the download and the opening balance
        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
    }

    @Test func disabledReimportDeletedTransactionsKeepsDeletedRowsDeleted() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-deleted", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"}
        """))

        let result = try await store.syncBankAccounts()

        // The opening balance is still created for a new account, but the
        // deleted bank transaction must not be inserted again.
        #expect(result.added == 1)
        #expect(result.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted'").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted' AND tombstone = 0").isEmpty)
        #expect(try row(
            path: url,
            sql: "SELECT tombstone FROM transactions WHERE financial_id = 'sf-deleted'"
        )?["tombstone"] as Int? == 1)
        #expect(try row(
            path: url,
            sql: "SELECT amount FROM transactions WHERE starting_balance_flag = 1"
        )?["amount"] as Int? == 10000)
    }

    /// Ongoing syncs use upstream's window, not the chosen import day, so a
    /// transaction the person deleted isn't downloaded again — even when the
    /// bank now sends it under a new id, which no tombstone could match.
    @Test func ongoingSyncDoesNotReachPastHistoryToTheImportStartDay() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-live", "posted": \(Self.daysAgo(5)), "amount": "-10.00", "payee": "Base Merchant"}
        """))
        store.setBankSyncImportStartDay(Self.expectedDay(30))
        _ = try await store.syncBankAccounts()
        try await seedDeletedTransaction(at: url, importedId: "sf-old-id", daysAgo: 20)
        store.setSimpleFINClientForTesting(
            SimpleFINClient(session: bridgeSession(body: accountSet(transactions: """
            {"id": "sf-new-id", "posted": \(Self.daysAgo(20)), "amount": "-33.45", "payee": "Deleted Merchant"},
            {"id": "sf-live", "posted": \(Self.daysAgo(5)), "amount": "-10.00", "payee": "Base Merchant"}
            """)))
        )

        let result = try await store.syncBankAccounts()

        #expect(result.added == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-new-id'").isEmpty)
    }

    /// An emptied account has only deleted rows left. It isn't a first
    /// import, so it mustn't reach back to the chosen day either.
    @Test func emptiedAccountDoesNotReachBackToTheImportStartDay() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url, importedId: "sf-old-id", daysAgo: 120)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-new-id", "posted": \(Self.daysAgo(120)), "amount": "-33.45", "payee": "Deleted Merchant"}
        """))
        store.setBankSyncImportStartDay(Self.expectedDay(200))

        _ = try await store.syncBankAccounts()

        #expect(try rows(path: url, where: "financial_id = 'sf-new-id'").isEmpty)
    }

    /// A future-dated row isn't history: it mustn't start the window after
    /// today, where every download would be dropped.
    @Test func futureDatedRowDoesNotPushTheWindowPastToday() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let future = Self.expectedDay(-7)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO transactions (id, acct, date, amount, cleared, tombstone, sort_order)
            VALUES ('tx-bill', 'acct-1', ?, -9900, 0, 0, 1)
            """, arguments: [future])
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))
        store.setBankSyncImportStartDay(Self.expectedDay(30))

        _ = try await store.syncBankAccounts()

        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
    }

    @Test func disabledReimportKeepsRepeatedSimpleFINRecordsAbsentAcrossSyncs() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url, importedId: "sf-duplicate")
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-duplicate", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"},
        {"id": "sf-duplicate", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"}
        """))

        let first = try await store.syncBankAccounts()

        #expect(first.added == 1)
        #expect(first.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-duplicate'").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-duplicate' AND tombstone = 0").isEmpty)

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(second.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-duplicate'").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-duplicate' AND tombstone = 0").isEmpty)
    }

    @Test func defaultReimportSettingStillReimportsDeletedTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url, disableReimport: false)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-deleted", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"}
        """))

        let result = try await store.syncBankAccounts()

        // An unset preference defaults to Actual's backwards-compatible
        // behavior: the deleted row is ignored and a new one is imported.
        #expect(result.added == 2)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted'").count == 2)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted' AND tombstone = 0").count == 1)
    }

    @Test func disabledReimportDoesNotFuzzyMatchADeletedTransactionWithANewBankId() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url, importedId: "sf-old-id")
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-new-id", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"}
        """))

        let result = try await store.syncBankAccounts()

        // A changed provider id is not proof that this is the deleted
        // transaction. The tombstone must be excluded from fuzzy matching, so
        // this download is imported as a new visible transaction.
        #expect(result.added == 2)
        #expect(result.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-old-id'").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-new-id' AND tombstone = 0").count == 1)
    }

    @Test func disabledReimportDoesNotLetDeletedRowsStealNearbyNewTransactions() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-new-charge", "posted": \(Self.daysAgo(8)),
         "amount": "-33.45", "payee": "New Merchant"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 2)
        #expect(result.updated == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-new-charge' AND tombstone = 0").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted' AND tombstone = 1").count == 1)
    }

    @Test func disabledReimportMatchesExactIdOutsideTheFuzzyWindow() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await seedDeletedTransaction(at: url, daysAgo: 13)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-deleted", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Deleted Merchant"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 1) // opening balance only
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted'").count == 1)
        #expect(try rows(path: url, where: "financial_id = 'sf-deleted' AND tombstone = 0").isEmpty)
    }

    /// A transaction entered by hand before the bank posted it should be
    /// adopted, not duplicated.
    @Test func aMatchingLocalTransactionIsAdoptedRatherThanDuplicated() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 0)
        #expect(result.updated == 1)

        let all = try rows(path: url, where: "acct = '\(Self.accountId)' AND starting_balance_flag = 0")
        #expect(all.count == 1)
        #expect(all[0]["id"] == "tx-manual")
        #expect(all[0]["financial_id"] == "sf-1")
        #expect(all[0]["cleared"] == 1)

        // An account that already had history takes no opening balance.
        #expect(try rows(path: url, where: "starting_balance_flag = 1").isEmpty)
    }

    /// Payee names resolve case-insensitively, the same way payees resolve
    /// everywhere else — a bank that shouts "BLUE BOTTLE" still claims the row
    /// filed under "Blue Bottle", even when a vaguer row sits closer in time.
    @Test func payeeMatchingIgnoresCase() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        let accountId = Self.accountId
        let payeeDay = Self.expectedDay(7)
        let decoyDay = Self.expectedDay(5)
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO payees (id, name) VALUES ('payee-blue', 'Blue Bottle')")
            // The decoy sits on the candidate's own date; only the payee pass
            // reaches past it to the row two days away.
            try db.execute(sql: """
            INSERT INTO transactions (id, acct, date, amount, description, cleared, sort_order)
            VALUES ('tx-payee', ?, ?, -3345, 'payee-blue', 0, 1),
                   ('tx-decoy', ?, ?, -3345, NULL, 0, 2)
            """, arguments: [accountId, payeeDay, accountId, decoyDay])
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "BLUE BOTTLE"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 0)
        #expect(result.updated == 1)
        let matched = try rows(path: url, where: "financial_id = 'sf-1'")
        #expect(matched.count == 1)
        #expect(matched[0]["id"] == "tx-payee")
    }

    @Test func importedTransactionsGenerateCRDTMessages() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))

        _ = try await store.syncBankAccounts()

        let queue = try DatabaseQueue(path: url.path)
        let financialIdMessages = try await queue.read { db in
            try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM messages_crdt
            WHERE dataset = 'transactions' AND column = 'financial_id'
            """) ?? 0
        }
        #expect(financialIdMessages == 1)
    }

    @Test func automaticBankSyncRuleSuppressionIsNeitherAddedNorImported() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO rules (id, conditions, actions, tombstone, conditions_op)
            VALUES ('suppress-coffee',
                '[{"op":"contains","field":"imported_description","value":"Coffee"}]',
                '[{"op":"delete-transaction","value":null}]', 0, 'and')
            """)
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-suppressed", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Coffee"}
        """))

        let result = try await store.syncBankAccounts()

        #expect(result.added == 1) // opening balance only
        #expect(result.updated == 0)
        #expect(result.importedTransactions.isEmpty)
        #expect(try rows(path: url, where: "financial_id = 'sf-suppressed'").isEmpty)
        #expect(try row(path: url, sql: "SELECT id FROM payees WHERE name = 'Coffee'") == nil)
        #expect(try row(path: url, sql: """
        SELECT COALESCE(SUM(amount), 0) AS balance
        FROM transactions
        WHERE acct = ? AND (tombstone = 0 OR tombstone IS NULL)
        """, arguments: [Self.accountId])?["balance"] as Int? == 10000)
    }

    @Test func automaticBankSyncReturnsPersistedRuleMutatedTransaction() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO rules (id, conditions, actions, tombstone, conditions_op)
            VALUES ('set-rule-note',
                '[{"op":"contains","field":"imported_description","value":"Coffee"}]',
                '[{"op":"set","field":"notes","value":"Rule note"},{"op":"set","field":"amount","value":5000}]', 0, 'and')
            """)
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-rule-mutated", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Coffee"}
        """))

        let result = try await store.syncBankAccounts()

        let imported = try #require(result.importedTransactions.first)
        #expect(imported.notes == "Rule note")
        #expect(imported.amount == 5000)
        let persistedRow = try #require(try rows(path: url, where: "financial_id = 'sf-rule-mutated'").first)
        #expect(persistedRow["notes"] as String? == imported.notes)
        #expect(persistedRow["amount"] as Int? == 5000)
        #expect(try row(path: url, sql: "SELECT amount FROM transactions WHERE starting_balance_flag = 1")?["amount"] as Int? == 5000)
        #expect(try row(path: url, sql: """
        SELECT value FROM messages_crdt
        WHERE dataset = 'transactions' AND row = ? AND column = 'notes'
        """, arguments: [imported.id])?["value"] as String? == "S:Rule note")
    }

    @Test func ruleMovingImportedTransactionDoesNotAffectSourceOpeningBalance() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let movedAccountId = "acct-2"
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
            VALUES (?, 'Savings', 'checking', 0, 0, 0, 2)
            """, arguments: [movedAccountId])
            try db.execute(sql: """
            INSERT INTO rules (id, conditions, actions, tombstone, conditions_op)
            VALUES ('move-imported-transaction',
                '[{"op":"contains","field":"imported_description","value":"Coffee"}]',
                '[{"op":"set","field":"acct","value":"acct-2"}]', 0, 'and')
            """)
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-moved", "posted": \(Self.daysAgo(5)),
         "amount": "-33.45", "payee": "Coffee"}
        """))

        let first = try await store.syncBankAccounts()

        let imported = try #require(first.importedTransactions.first)
        #expect(first.added == 2)
        #expect(imported.accountId == movedAccountId)
        #expect(try row(path: url, sql: """
        SELECT acct FROM transactions WHERE financial_id = 'sf-moved'
        """)?["acct"] as String? == movedAccountId)
        #expect(try row(path: url, sql: """
        SELECT amount FROM transactions
        WHERE acct = ? AND starting_balance_flag = 1
        """, arguments: [Self.accountId])?["amount"] as Int? == 10000)

        let second = try await store.syncBankAccounts()

        #expect(second.added == 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-moved' AND tombstone = 0").count == 1)
    }

    @Test func syncingWithoutAnAccessKeyIsRefused() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ?, bank_sync_status = 'ok' WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))

        store.setSimpleFINAccessKeyForTesting(nil)
        await #expect(throws: BudgetStoreError.bankSyncNotConfigured) {
            _ = try await store.syncBankAccounts()
        }
        let account = try #require(try row(
            path: url,
            sql: "SELECT last_sync, bank_sync_status FROM accounts WHERE id = ?",
            arguments: [accountId]
        ))
        #expect(account["last_sync"] == "1600000000000")
        #expect(account["bank_sync_status"] == "ok")
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'bank_sync_status'",
            arguments: [accountId]
        )?["count"] as Int? == 0)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'last_sync'",
            arguments: [accountId]
        )?["count"] as Int? == 0)
    }

    @Test func operationalProviderFailurePreservesLastSyncAndRecordsFailure() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ?, bank_sync_status = 'ok' WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let store = try await makeStore(database: database, responseBody: "not json")

        await #expect(throws: SimpleFINError.invalidResponse) {
            _ = try await store.syncBankAccounts()
        }

        let account = try #require(try row(
            path: url,
            sql: "SELECT last_sync, bank_sync_status FROM accounts WHERE id = ?",
            arguments: [accountId]
        ))
        #expect(account["last_sync"] == "1600000000000")
        #expect(account["bank_sync_status"] == "failed")
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'bank_sync_status'",
            arguments: [accountId]
        )?["count"] as Int? == 1)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'last_sync'",
            arguments: [accountId]
        )?["count"] as Int? == 0)
    }

    @Test func anAccountTheBridgeDoesntReturnIsReportedNotSilentlySkipped() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(
            database: database, responseBody: #"{"errors": [], "accounts": []}"#
        )

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 0)
        #expect(result.problems.count == 1)
        #expect(result.problems[0].contains("Checking"))
    }

    @Test func bridgeErrorsAreCarriedIntoTheResult() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ? WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let body = """
        {"errors": ["Connection to My Bank may need attention"], "accounts": [{
          "org": {"domain": "mybank.com", "name": "My Bank"},
          "id": "\(Self.externalAccountId)", "name": "Checking",
          "balance": "0.00", "transactions": []
        }]}
        """
        let store = try await makeStore(database: database, responseBody: body)

        let result = try await store.syncBankAccounts()

        // The bridge's errors aren't keyed by account, so they're paired up by
        // the institution they name — which is what lets the account carry the
        // status the web UI reads.
        #expect(result.problems == ["Checking: Connection to My Bank may need attention"])
        #expect(result.summary.contains("Connection to My Bank may need attention"))

        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["bank_sync_status"] == "attention-required")
        #expect(account["last_sync"] != "1600000000000")
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'last_sync'",
            arguments: [Self.accountId]
        )?["count"] as Int? == 1)
    }

    // MARK: - Linking

    @Test func linkingWritesTheColumnsTheWebUIReads() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let remote = try JSONDecoder().decode(SimpleFINAccount.self, from: Data("""
        {"org": {"domain": "mybank.com", "name": "My Bank"}, "id": "sf-acct-9",
         "name": "Savings", "balance": "0.00"}
        """.utf8))

        try await store.linkBankAccount(accountId: Self.accountId, to: remote.remoteAccount)

        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["account_id"] == "sf-acct-9")
        #expect(account["account_sync_source"] == "simpleFin")
        let bankRowId: String? = account["bank"]
        #expect(bankRowId != nil)

        let bank = try #require(
            try row(path: url, sql: "SELECT * FROM banks WHERE id = ?", arguments: [bankRowId])
        )
        #expect(bank["bank_id"] == "mybank.com")
        #expect(bank["name"] == "My Bank")
    }

    @Test func unlinkingClearsTheColumnsAndLeavesTransactionsBehind() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))

        try await store.unlinkBankAccount(accountId: Self.accountId)

        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        let externalId: String? = account["account_id"]
        let source: String? = account["account_sync_source"]
        let bank: String? = account["bank"]
        let status: String? = account["bank_sync_status"]
        let cachedBalance: Int? = account["balance_current"]
        #expect(externalId == nil)
        #expect(source == nil)
        #expect(bank == nil)
        // A left-behind status would keep showing an error badge in the web UI
        // for an account that no longer syncs at all.
        #expect(status == nil)
        #expect(cachedBalance == nil)
        #expect(try rows(path: url).count == 1)
    }

    @Test func staleSimpleFINUnlinkPreservesRelinkedIdentityAndMessages() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let newer = ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: "sf-acct-new",
            source: BankSyncSource.simpleFin.rawValue
        )
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            UPDATE accounts SET account_id = ?, account_sync_source = ? WHERE id = ?
            """, arguments: [newer.externalAccountId, newer.source, accountId])
        }
        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.unlinkBankAccount(accountId: Self.accountId)
        }
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.externalAccountId
            == newer.externalAccountId)
        #expect(try row(path: url, sql: "SELECT account_id FROM accounts WHERE id = ?", arguments: [Self.accountId])?["account_id"] as String? == newer.externalAccountId)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func simpleFINWritesAfterAccountTombstoneMaterializeNothing() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let bridgeLog = RequestLog()
        let store = try await makeStore(
            database: database,
            responseBody: accountSet(transactions: """
            {"id": "sf-tombstoned", "posted": \(Self.daysAgo(1)),
             "amount": "-10.00", "payee": "Tombstoned Merchant"}
            """),
            bridgeLog: bridgeLog
        )
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
        }

        let result = try await store.syncBankAccounts()

        #expect(!bridgeLog.urls.withLock { $0.isEmpty })
        #expect(result.problems.count == 1)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [Self.accountId])?["bank_sync_status"] as String? == nil)
    }

    @Test func linkingSimpleFINAfterAccountTombstoneIsRejected() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        let remote = try JSONDecoder().decode(SimpleFINAccount.self, from: Data("""
        {"org": {"domain": "otherbank.com", "name": "Other Bank"},
         "id": "sf-acct-new", "name": "Savings", "balance": "0.00"}
        """.utf8))
        let accountId = Self.accountId
        let existingExternalAccountId = Self.externalAccountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
        }

        await #expect(throws: BankSyncDatabaseError.bankSyncMaterializationStale) {
            try await store.linkBankAccount(accountId: accountId, to: remote.remoteAccount)
        }

        #expect(try row(path: url, sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?", arguments: [accountId])?["account_id"] as String? == existingExternalAccountId)
        #expect(try rows(path: url).isEmpty)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM banks")?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func aSyncStampsLastSyncAndStatusForTheWebUI() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))

        _ = try await store.syncBankAccounts()

        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["bank_sync_status"] == "ok")
        let lastSync: String? = account["last_sync"]
        // Milliseconds since the epoch as a string, the way every other client
        // writes it.
        #expect((Int64(lastSync ?? "") ?? 0) > 1_700_000_000_000)
    }

    @Test func aSyncShowsItsStampOnTheLinkedAccount() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        #expect(store.bankSyncAccount(forAccountId: Self.accountId)?.lastSync == nil)

        let before = Date()
        _ = try await store.syncBankAccounts()

        let linked = try #require(store.bankSyncAccount(forAccountId: Self.accountId))
        // The stamp is whole milliseconds, so allow for the truncation.
        #expect(try #require(linked.lastSync) >= before.addingTimeInterval(-1))
        #expect(linked.status == "ok")
        #expect(!linked.needsAttention)
        #expect(linked.attentionMessage == nil)
    }

    @Test func aFailedStatusMarksTheLinkedAccountWithoutLosingItsLastSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ?, bank_sync_status = 'failed' WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))

        let linked = try #require(store.bankSyncAccount(forAccountId: accountId))
        #expect(linked.lastSync == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(linked.needsAttention)
        #expect(linked.attentionMessage != nil)
    }

    @Test func importedTransactionsStayUnreviewedUntilMarkedReviewed() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-unreviewed", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Unreviewed"}
        """))
        // The marks persist per budget, so start from a known state.
        store.markAllReviewed()

        let result = try await store.syncBankAccounts()

        let imported = try #require(result.importedTransactions.first)
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 1)
        #expect(store.unreviewedTransactions[imported.id] == Self.accountId)

        // A second sync matches the same row instead of importing it again.
        _ = try await store.syncBankAccounts()
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 1)

        // The account screen's Mark All Reviewed clears that account only.
        store.markAccountReviewed("some-other-account")
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 1)
        store.markAccountReviewed(Self.accountId)
        #expect(store.unreviewedTransactions[imported.id] == nil)
    }

    @Test func aLaterSyncAddsToTheMarksStillWaiting() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let first = """
        {"id": "sf-first", "posted": \(Self.daysAgo(3)), "amount": "-12.00", "payee": "First"}
        """
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: first))
        store.markAllReviewed()
        let firstId = try #require(try await store.syncBankAccounts().importedTransactions.first?.id)

        // The bank now sends the old row and a new one; nothing was marked reviewed in between.
        store.setSimpleFINClientForTesting(SimpleFINClient(session: bridgeSession(body: accountSet(transactions: """
        \(first),
        {"id": "sf-second", "posted": \(Self.daysAgo(1)), "amount": "-7.50", "payee": "Second"}
        """), log: nil)))
        let secondId = try #require(try await store.syncBankAccounts().importedTransactions.first?.id)

        #expect(Set(store.unreviewedTransactions.keys) == [firstId, secondId])
        #expect(await Set(store.fetchUnreviewedTransactions().map(\.id)) == [firstId, secondId])

        // Marking one reviewed leaves the other waiting.
        store.markReviewed(firstId)
        #expect(Set(store.unreviewedTransactions.keys) == [secondId])
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 1)
    }

    @Test func aTransactionSyncedFromAnotherDeviceIsNotMarkedNew() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        store.markAllReviewed()
        // The first pass only sets the watermark.
        _ = await store.detectNewTransactionsForNotification()
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT INTO transactions (id, acct, amount, date) VALUES ('from-desktop', ?, -1250, 20260707)",
                arguments: [accountId]
            )
            try db.execute(sql: """
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value)
            VALUES ('2026-07-07T00:00:00.000Z-0000-bbbbbbbbbbbbbbbb', 'transactions', 'from-desktop', 'acct', x'00')
            """)
        }

        await store.notifyAboutSyncedTransactions()

        // Read past the watermark, so the detector did see it.
        let again = await store.detectNewTransactionsForNotification()
        #expect(again.isEmpty)
        #expect(store.unreviewedTransactions.isEmpty)
    }

    /// An account's first download is its history, so nothing in it is marked.
    /// Tests about marks start from an account that has synced before.
    private func markAlreadySynced(_ database: BudgetDatabase) async throws {
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET last_sync = '1600000000000' WHERE id = ?", arguments: [accountId])
        }
    }

    @Test func aMatchedTransactionIsMarkedApartFromNewOnes() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        // The first matches the hand-entered tx-manual; the second is new.
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-match", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"},
        {"id": "sf-new", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "New"}
        """))
        store.markAllReviewed()

        let result = try await store.syncBankAccounts()

        #expect(result.updated == 1)
        #expect(result.matchedTransactions == ["tx-manual": Self.accountId])
        #expect(store.matchedTransactionIds == ["tx-manual"])
        #expect(store.unreviewedTransactions["tx-manual"] == Self.accountId)
        let created = try #require(result.importedTransactions.first)
        #expect(store.unreviewedTransactions[created.id] == Self.accountId)
        #expect(!store.matchedTransactionIds.contains(created.id))

        // Marking reviewed clears the match note along with the mark.
        store.markAllReviewed()
        #expect(store.matchedTransactionIds.isEmpty)

        // Already matched, so the same download changes and marks nothing.
        let again = try await store.syncBankAccounts()
        #expect(again.matchedTransactions.isEmpty)
        #expect(store.unreviewedTransactions.isEmpty)
    }

    @Test func switchingBudgetsKeepsEachBudgetsMatchNotes() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-match", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))
        let previousBudgetId = store.currentBudgetId
        let budgetId = "matched-\(UUID().uuidString)"
        let otherBudgetId = "matched-\(UUID().uuidString)"
        // The other budget has a match note of its own waiting.
        UserDefaults.standard.set(["tx-other": "acct-other"], forKey: "unreviewedTransactions.\(otherBudgetId)")
        UserDefaults.standard.set(["tx-other"], forKey: "matchedTransactions.\(otherBudgetId)")
        store.openBudgetIdForTesting(budgetId)
        defer {
            store.currentBudgetId = previousBudgetId
            for id in [budgetId, otherBudgetId] {
                UserDefaults.standard.removeObject(forKey: "unreviewedTransactions.\(id)")
                UserDefaults.standard.removeObject(forKey: "matchedTransactions.\(id)")
            }
        }
        store.markAllReviewed()
        _ = try await store.syncBankAccounts()
        #expect(store.matchedTransactionIds == ["tx-manual"])

        store.currentBudgetId = otherBudgetId
        #expect(store.matchedTransactionIds == ["tx-other"])
        store.currentBudgetId = budgetId
        #expect(store.matchedTransactionIds == ["tx-manual"])
    }

    @Test func matchesOnAnAccountsFirstDownloadAreNotMarked() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-match", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
        """))
        store.markAllReviewed()

        let result = try await store.syncBankAccounts()

        #expect(result.updated == 1)
        #expect(store.matchedTransactionIds.isEmpty)
        #expect(store.unreviewedTransactions.isEmpty)
    }

    // MARK: - Automatic sync

    private func oneDownload() -> String {
        accountSet(transactions: """
        {"id": "sf-1", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Corner Store"}
        """)
    }

    /// Straight into the table, as another client's sync would land it.
    /// `setBankSyncIntervalMinutes` would also log a CRDT message dated
    /// today, making today the day the budget began, and so the default
    /// import start: the download would then predate it and be skipped.
    private func storeInterval(_ value: String, in database: BudgetDatabase) async throws {
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO preferences (id, value) VALUES ('bank-sync-interval', ?)",
                arguments: [value]
            )
        }
    }

    /// The interval is upstream's synced preference, so the web app and every
    /// device read the same value.
    @Test func automaticSyncIntervalIsUpstreamsSyncedPreference() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())

        #expect(await store.bankSyncIntervalMinutes() == 0)
        try await store.setBankSyncIntervalMinutes(90)

        #expect(await store.bankSyncIntervalMinutes() == 90)
        let stored = try row(path: url, sql: "SELECT value FROM preferences WHERE id = 'bank-sync-interval'")
        #expect(stored?["value"] as String? == "90")
    }

    @Test func bankSyncImportNotesPreferenceReadsActualAndWritesBackToTheBudget() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())
        let accountId = Self.accountId

        // An unset preference matches Actual's default; a change from Actual
        // arrives in this same synced row.
        #expect(try await store.bankSyncImportNotesEnabled(for: accountId))
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO preferences (id, value) VALUES (?, 'false')",
                arguments: ["sync-import-notes-\(accountId)"]
            )
        }
        #expect(try await store.bankSyncImportNotesEnabled(for: accountId) == false)

        // Changing it in Actuali writes that same key through the CRDT sync path.
        try await store.setBankSyncImportNotesEnabled(true, for: accountId)
        #expect(try await store.bankSyncImportNotesEnabled(for: accountId))
        #expect(try row(
            path: url,
            sql: "SELECT value FROM preferences WHERE id = 'sync-import-notes-\(accountId)'"
        )?["value"] as String? == "true")
        #expect(try row(
            path: url,
            sql: """
            SELECT COUNT(*) AS count FROM messages_crdt
            WHERE dataset = 'preferences' AND row = 'sync-import-notes-\(accountId)'
            """
        )?["count"] as Int? == 1)
    }

    /// Every write is a change synced to all devices. Steps held on the
    /// stepper wait to be replaced, so a run of them, and a quick choice made
    /// after, write once: the value it ends on.
    /// The hold outlasts the time limit, so the test never waits on a clock:
    /// a held step that isn't replaced fails it by timing out.
    @Test(.timeLimit(.minutes(5)))
    func heldIntervalWritesAreReplacedByNewerOnes() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())

        let steps = [15, 30, 45].map { minutes in
            Task { try await store.setBankSyncIntervalMinutes(minutes, after: .seconds(600)) }
        }
        for _ in 0..<10 {
            await Task.yield()
        }
        try await store.setBankSyncIntervalMinutes(720)
        for step in steps {
            try await step.value
        }

        #expect(await store.bankSyncIntervalMinutes() == 720)
        #expect(try intervalWrites(url) == 1)
    }

    /// A write still held when another budget opens belongs to the budget it
    /// was made in, so it's dropped rather than written into the new one.
    @Test func aHeldIntervalIsDroppedWhenAnotherBudgetOpens() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())
        let budgetId = store.currentBudgetId
        defer { store.currentBudgetId = budgetId }

        // Queued on the main actor, the write's task runs after the switch.
        let held = Task { try await store.setBankSyncIntervalMinutes(720) }
        await Task.yield()
        store.currentBudgetId = "other-bank-sync-tests"
        try await held.value

        #expect(try intervalWrites(url) == 0)
    }

    private func intervalWrites(_ url: URL) throws -> Int? {
        try row(path: url, sql: """
        SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'preferences' AND row = 'bank-sync-interval'
        """)?["count"]
    }

    /// Another client wrote it, so nonsense must read as off, not crash.
    @Test func anUnusableAutomaticSyncIntervalReadsAsOff() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())

        for value in ["not a number", "-60", "99999999999999"] {
            try await storeInterval(value, in: database)
            #expect(await store.bankSyncIntervalMinutes() == 0)
        }
    }

    @Test func automaticSyncDownloadsOnceDueAndNotAgainWithinTheInterval() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        try await storeInterval("720", in: database)

        await store.autoSyncBanksIfDue(in: "bank-sync-tests")
        let requests = bridgeLog.paths.count
        await store.autoSyncBanksIfDue(in: "bank-sync-tests")

        #expect(requests > 0)
        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
        #expect(bridgeLog.paths.count == requests)
    }

    /// A sync client whose server accepts every budget sync, so the refresh
    /// paths reach the automatic bank sync as they do in the app.
    /// - Parameter hold: holds the budget sync until `release` is signalled;
    ///   `held` opens once its first request arrives.
    private func budgetSyncingClient(
        database: BudgetDatabase, hold: (held: Gate, release: DispatchSemaphore)? = nil
    ) async throws -> SyncClient {
        let session = StubTransport.session { _ in
            if let hold {
                hold.held.open()
                hold.release.wait()
                // Passed on, so the sync's later requests go straight through.
                hold.release.signal()
            }
            var response = SyncResponse()
            response.merkle = #"{"hash":0}"#
            return try StubTransport.Response(
                contentType: "application/actual-sync", body: response.serializedData()
            )
        }
        let serverClient = ActualServerClient(session: session)
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("test-token")
        let client = SyncClient(serverClient: serverClient, nodeId: "89e0e8e90b203f9e")
        try await client.configure(database: database, fileId: "test-file", groupId: "test-group")
        return client
    }

    /// Holds every download at the bridge until `release` is signalled;
    /// `held` opens once one arrives.
    private func holdDownloads(of store: BudgetStore) -> (held: Gate, release: DispatchSemaphore) {
        let held = Gate()
        let release = DispatchSemaphore(value: 0)
        let body = oneDownload()
        store.setSimpleFINClientForTesting(SimpleFINClient(session: StubTransport.session { _ in
            held.open()
            release.wait()
            return StubTransport.Response(body: Data(body.utf8))
        }))
        return (held, release)
    }

    /// Pull-to-refresh and coming to the foreground both start a due sync
    /// once their budget sync has succeeded, but don't wait for it: a bank
    /// download can take a minute. A refresh that waited would hang here on
    /// the held download.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func refreshesStartADueSyncWithoutWaitingForIt(foreground: Bool) async throws {
        let (database, url) = try await makeDatabase()
        defer {
            cleanup(url)
            // The foreground path posts due schedules after a successful
            // sync, which stamps their once-a-day gate.
            UserDefaults.standard.removeObject(forKey: "lastScheduleRun-bank-sync-tests")
        }
        let store = try await makeStore(database: database, responseBody: oneDownload())
        try await store.configureForTesting(database: database, syncClient: budgetSyncingClient(database: database))
        try await storeInterval("720", in: database)
        store.applicationStateForTesting = .active
        let (held, release) = holdDownloads(of: store)
        defer { release.signal() }

        if foreground {
            await store.syncOnForeground()
        } else {
            await store.sync()
        }
        await held.wait()
        release.signal()
        await store.automaticBankSync?.value

        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
    }

    /// iOS also launches the app for background refresh and Shortcuts, and
    /// those launches end in the same refresh as opening it. Nobody is using
    /// the phone then, so the download waits for the next time someone is.
    /// iOS can also freeze such a refresh and resume it once someone opens
    /// the app; its budget sync is out of date by then, so it doesn't count.
    /// Nor does a refresh someone leaves before it ends.
    /// - Parameter background: the app state while the budget syncs, then
    ///   at the end of the refresh.
    @Test(arguments: [false, true], [(true, true), (true, false), (false, true), (false, false)])
    func aRefreshStartsTheBankSyncOnlyWithTheAppInUse(
        foreground: Bool, background: (duringSync: Bool, atEnd: Bool)
    ) async throws {
        let (database, url) = try await makeDatabase()
        defer {
            cleanup(url)
            UserDefaults.standard.removeObject(forKey: "lastScheduleRun-bank-sync-tests")
        }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        try await store.configureForTesting(database: database, syncClient: budgetSyncingClient(database: database))
        try await storeInterval("720", in: database)
        store.applicationStateForTesting = background.duringSync ? .background : .active
        // Reached in the refresh's data reload, after its budget sync.
        store.bankSyncAccountsFetchedForTesting = {
            store.applicationStateForTesting = background.atEnd ? .background : .active
        }

        if foreground {
            await store.syncOnForeground()
        } else {
            await store.sync()
        }
        await store.automaticBankSync?.value

        let inUse = !background.duringSync && !background.atEnd
        #expect(bridgeLog.paths.isEmpty != inUse)
        #expect(
            try (walletDefaults(for: url).object(forKey: "bankSyncLastAutomaticRun_bank-sync-tests") != nil) == inUse
        )
    }

    /// A budget opened while the last one synced hasn't synced itself, so
    /// that refresh mustn't start the new budget's bank download.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aRefreshThatEndsInAnotherBudgetLeavesTheBanksAlone(foreground: Bool) async throws {
        let (database, url) = try await makeDatabase()
        let otherBudgetId = "other-bank-sync-tests"
        defer {
            cleanup(url)
            for budgetId in ["bank-sync-tests", otherBudgetId] {
                UserDefaults.standard.removeObject(forKey: "lastScheduleRun-\(budgetId)")
            }
        }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        let hold = (held: Gate(), release: DispatchSemaphore(value: 0))
        defer { hold.release.signal() }
        try await store.configureForTesting(
            database: database, syncClient: budgetSyncingClient(database: database, hold: hold)
        )
        try await storeInterval("720", in: database)
        store.applicationStateForTesting = .active
        let budgetId = store.currentBudgetId
        defer { store.currentBudgetId = budgetId }

        let refresh = Task {
            if foreground {
                await store.syncOnForeground()
            } else {
                await store.sync()
            }
        }
        await hold.held.wait()
        store.openBudgetIdForTesting(otherBudgetId)
        hold.release.signal()
        await refresh.value
        await store.automaticBankSync?.value

        #expect(bridgeLog.paths.isEmpty)
    }

    /// The download belongs to the budget that synced. One opened after the
    /// refresh, before the download starts, gets neither the download nor
    /// the attempt.
    @Test func aBudgetOpenedBeforeTheDownloadStartsLeavesTheBanksAlone() async throws {
        let (database, url) = try await makeDatabase()
        let otherBudgetId = "other-bank-sync-tests"
        defer {
            cleanup(url)
            UserDefaults.standard.removeObject(forKey: "lastScheduleRun-bank-sync-tests")
        }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        try await store.configureForTesting(database: database, syncClient: budgetSyncingClient(database: database))
        try await storeInterval("720", in: database)
        store.applicationStateForTesting = .active
        let budgetId = store.currentBudgetId
        defer { store.currentBudgetId = budgetId }

        // Returns with the download's task made but not yet run.
        await store.syncOnForeground()
        #expect(store.automaticBankSync != nil)
        store.openBudgetIdForTesting(otherBudgetId)
        await store.automaticBankSync?.value

        #expect(bridgeLog.paths.isEmpty)
        #expect(try walletDefaults(for: url).object(forKey: "bankSyncLastAutomaticRun_\(otherBudgetId)") as? Date == nil)
    }

    @Test func aRefusedAutomaticSyncDoesNotUseUpTheInterval() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        try await storeInterval("720", in: database)
        let budgetId = "switch-\(UUID().uuidString)"
        let original = store.currentBudgetId
        defer { store.currentBudgetId = original }
        store.currentBudgetId = budgetId

        await store.autoSyncBanksIfDue(in: budgetId)
        #expect(bridgeLog.paths.isEmpty)
        #expect(try walletDefaults(for: url).object(forKey: "bankSyncLastAutomaticRun_\(budgetId)") == nil)

        store.openBudgetIdForTesting(budgetId)
        await store.autoSyncBanksIfDue(in: budgetId)
        #expect(!bridgeLog.paths.isEmpty)
    }

    @Test func aFailedClockLoadReportsAnErrorForSyncAndApproval() async throws {
        let (store, manager, root) = makeFileBackedStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let original = store.currentBudgetId
        defer { store.currentBudgetId = original }
        try seedBudget(id: id, in: manager, sql: TestSchema.upstream + """
        DROP TABLE messages_clock;
        CREATE TABLE messages_clock (bad TEXT);
        """)
        store.currentBudgetId = id
        await store.loadLocalBudget(id)
        #expect(store.isBudgetLoaded)
        #expect(store.error != nil)
        store.error = nil

        await store.runBankSync()
        #expect(store.bankSyncSummary == BudgetStoreError.syncNotConfigured.localizedDescription)
        let item = StagedBankTransaction(accountId: Self.accountId, candidate: BankSyncCandidate(
            importedId: "held", date: 20_250_101, amount: -100, payeeName: "Held", notes: nil, cleared: true
        ))
        await #expect(throws: BudgetStoreError.syncNotConfigured) {
            try await store.approveStagedBankTransactions([item])
        }
        await store.closeBudgetConnectionsForTesting()
    }

    @Test func automaticSyncIsOffUntilAnIntervalIsChosen() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)

        await store.autoSyncBanksIfDue(in: "bank-sync-tests")
        #expect(bridgeLog.paths.isEmpty)
    }

    /// Imports must reconcile against what other devices already imported,
    /// so nothing downloads until the budget has synced, and being offline
    /// doesn't use up the interval.
    @Test func automaticSyncWaitsForTheBudgetToSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let bridgeLog = RequestLog()
        let store = try await makeStore(database: database, responseBody: oneDownload(), bridgeLog: bridgeLog)
        try await storeInterval("720", in: database)
        store.applicationStateForTesting = .active

        // The test sync client has no server, so this refresh's budget sync fails.
        await store.sync()
        await store.automaticBankSync?.value
        #expect(bridgeLog.paths.isEmpty)

        await store.autoSyncBanksIfDue(in: "bank-sync-tests")
        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
    }

    /// A refresh landing while another bank sync runs can't download, so it
    /// mustn't count as this device's attempt and hold the next one off a
    /// whole interval.
    @Test(.timeLimit(.minutes(5)))
    func automaticSyncWaitsOutARunningBankSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: oneDownload())
        try await storeInterval("720", in: database)
        let (held, release) = holdDownloads(of: store)
        defer { release.signal() }

        let running = Task { try await store.syncBankAccounts() }
        await held.wait()
        try #require(store.isBankSyncing)
        await store.autoSyncBanksIfDue(in: "bank-sync-tests")
        release.signal()
        _ = try await running.value

        #expect(try walletDefaults(for: url).object(forKey: "bankSyncLastAutomaticRun_bank-sync-tests") == nil)
    }

    /// A running sync settles the Review queue itself and can replace the
    /// row, so an approval landing on top of it is ignored and the row stays
    /// waiting. Review greys bank rows out meanwhile.
    @Test(.timeLimit(.minutes(5)))
    func approvingDuringABankSyncLeavesTheRowWaiting() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let row = """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held"}
        """
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: row)
        defer { cleanUp() }
        try await store.syncBankAccounts(stageNew: true)
        let staged = try #require(store.stagedBankTransactions.first)
        let (held, release) = holdDownloads(of: store)
        defer { release.signal() }

        let running = Task { try await store.syncBankAccounts(stageNew: true) }
        await held.wait()
        try await store.approveStagedBankTransactions([staged])

        #expect(store.stagedBankTransactions.map(\.id) == [staged.id])
        #expect(try importedRows(url).isEmpty)
        release.signal()
        _ = try await running.value
    }

    // MARK: Due check (upstream's `isAutomaticSyncDue` cases)

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func minutesAgo(_ minutes: Double) -> Date {
        Self.now.addingTimeInterval(-minutes * 60)
    }

    private func feed(
        _ id: String = "acct", source: String = "simpleFin", lastSync: Date? = nil, closed: Bool = false
    ) -> BankSyncAccount {
        BankSyncAccount(
            id: id, name: id, externalAccountId: "ext-\(id)", syncSource: source,
            offBudget: false, closed: closed, lastSync: lastSync
        )
    }

    private func isDue(_ accounts: [BankSyncAccount], interval: Int = 60, lastRun: Date? = nil) -> Bool {
        BudgetStore.isAutomaticBankSyncDue(
            now: Self.now, intervalMinutes: interval, lastAutomaticRun: lastRun, accounts: accounts
        )
    }

    @Test func notDueWhenAutomaticSyncingIsOff() {
        #expect(!isDue([feed()], interval: 0))
    }

    @Test func notDueWithoutAnAccountItCanRefresh() {
        #expect(!isDue([]))
        #expect(!isDue([feed(closed: true)]))
        #expect(!isDue([feed(source: "financeKit")]))
        #expect(!isDue([feed(source: "goCardless")]))
    }

    @Test func dueForEitherRefreshableProviderThatNeverSynced() {
        #expect(isDue([feed()]))
        #expect(isDue([feed(source: "enableBanking")]))
    }

    @Test func notDueWhenASyncHappenedWithinTheInterval() {
        #expect(!isDue([feed(lastSync: minutesAgo(30))]))
        #expect(!isDue([feed("a", lastSync: minutesAgo(1)), feed("b", lastSync: minutesAgo(30))]))
    }

    @Test func dueOnceTheLastSyncIsAsOldAsTheInterval() {
        #expect(isDue([feed(lastSync: minutesAgo(60))]))
    }

    /// Another client can store an interval under the floor; syncing that
    /// often would only spend the bank's refresh allowance.
    @Test func anIntervalUnderTheFloorCountsAsTheFloor() {
        #expect(!isDue([feed(lastSync: minutesAgo(10))], interval: 5))
        #expect(isDue([feed(lastSync: minutesAgo(15))], interval: 5))
    }

    /// The oldest sync is the reference, so one fresh account can't hold back
    /// another that is overdue or has never synced.
    @Test func dueWhenAnyAccountIsOverdue() {
        #expect(isDue([feed("recent", lastSync: minutesAgo(1)), feed("stale", lastSync: minutesAgo(120))]))
        #expect(isDue([feed("recent", lastSync: minutesAgo(1)), feed("never")]))
    }

    /// Neither can ever be synced here, so an old `last_sync` on one must not
    /// keep the sync due.
    @Test func closedAndUnrefreshableAccountsDontForceASync() {
        let recent = feed("recent", lastSync: minutesAgo(1))
        #expect(!isDue([recent, feed("closed", lastSync: minutesAgo(300), closed: true)]))
        #expect(!isDue([recent, feed("other", source: "goCardless", lastSync: minutesAgo(300))]))
    }

    /// A failed sync leaves `last_sync` alone, so only this device's last
    /// attempt keeps a failing bank from being retried on every refresh.
    @Test func notRetriedWithinTheIntervalAfterAnAttempt() {
        #expect(!isDue([feed()], lastRun: minutesAgo(10)))
        #expect(isDue([feed()], lastRun: minutesAgo(60)))
    }

    // MARK: - Approve before importing

    /// A store on a budget id of its own: the queue persists per budget, and
    /// the suite's stores otherwise share one id while they run side by side.
    private func makeStagingStore(
        database: BudgetDatabase, transactions: String
    ) async throws -> (store: BudgetStore, cleanUp: () -> Void) {
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: transactions))
        let previousBudgetId = store.currentBudgetId
        let budgetId = "staging-\(UUID().uuidString)"
        store.openBudgetIdForTesting(budgetId)
        return (store, {
            MainActor.assumeIsolated { store.currentBudgetId = previousBudgetId }
            UserDefaults.standard.removeObject(forKey: "stagedBankTransactions.\(budgetId)")
            UserDefaults.standard.removeObject(forKey: "rejectedBankImports.\(budgetId)")
        })
    }

    private func importedRows(_ url: URL) throws -> [Row] {
        try rows(path: url, where: "acct = '\(Self.accountId)' AND financial_id IS NOT NULL AND tombstone = 0")
    }

    /// The queue keeps the bank's notes from when a transaction was held, so
    /// the setting has to apply again when it is approved.
    @Test func turningNotesOffAppliesToTransactionsAlreadyHeld() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held",
         "description": "HELD 1234"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let held = try #require(store.stagedBankTransactions.first)
        #expect(held.candidate.notes == "HELD 1234")

        try disableTransactionNotes(at: url)
        try await store.approveStagedBankTransactions([held])

        let imported = try importedRows(url)
        #expect(imported.count == 1)
        #expect(imported.first?["notes"] as String? == nil)
    }

    @Test func aHeldTransactionStaysOutOfTheBudgetUntilItIsApproved() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held"}
        """)
        defer { cleanUp() }

        let first = try await store.syncBankAccounts(stageNew: true)

        #expect(first.added == 0)
        #expect(first.staged == 1)
        #expect(try importedRows(url).isEmpty)
        let held = try #require(store.stagedBankTransactions.first)
        #expect(store.stagedBankTransactions.count == 1)
        #expect(held.importedId == "sf-held")
        #expect(held.amount == -1200)
        #expect(held.accountId == Self.accountId)

        // The same download again holds nothing new and doesn't double the row.
        let second = try await store.syncBankAccounts(stageNew: true)
        #expect(second.staged == 0)
        #expect(store.stagedBankTransactions.count == 1)

        try await store.approveStagedBankTransactions([held])

        #expect(store.stagedBankTransactions.isEmpty)
        let imported = try importedRows(url)
        #expect(imported.count == 1)
        #expect(imported[0]["financial_id"] == "sf-held")
        #expect(imported[0]["amount"] == -1200)
        // Approved through Review, so it isn't also flagged as new.
        #expect(store.unreviewedTransactions.isEmpty)

        // It is in the budget now, so the next download matches it.
        let third = try await store.syncBankAccounts(stageNew: true)
        #expect(third.staged == 0)
        #expect(third.added == 0)
        #expect(try importedRows(url).count == 1)
    }

    @Test func aRejectedTransactionIsNotOfferedOrImportedAgain() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-rejected", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Rejected"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        #expect(store.stagedBankTransactions.count == 1)

        store.rejectStagedBankTransactions(store.stagedBankTransactions)
        #expect(store.stagedBankTransactions.isEmpty)

        let held = try await store.syncBankAccounts(stageNew: true)
        #expect(held.staged == 0)
        #expect(store.stagedBankTransactions.isEmpty)
        // Not with the setting off either: it was turned down, not postponed.
        let direct = try await store.syncBankAccounts(stageNew: false)
        #expect(direct.added == 0)
        #expect(try importedRows(url).isEmpty)
    }

    @Test func turningApprovalOffImportsWhatWasWaiting() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-waiting", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Waiting"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        #expect(store.stagedBankTransactions.count == 1)

        let result = try await store.syncBankAccounts(stageNew: false)

        #expect(result.added == 1)
        #expect(store.stagedBankTransactions.isEmpty)
        #expect(try importedRows(url).count == 1)
    }

    @Test func approvingMatchesATransactionEnteredInTheMeantime() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-later", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Later"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let held = try #require(store.stagedBankTransactions.first)
        let accountId = Self.accountId
        let day = Self.expectedDay(2)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO transactions (id, acct, date, amount, cleared, tombstone, sort_order)
            VALUES ('tx-by-hand', ?, ?, -1200, 0, 0, 2)
            """, arguments: [accountId, day])
        }

        try await store.approveStagedBankTransactions([held])

        #expect(store.stagedBankTransactions.isEmpty)
        let imported = try importedRows(url)
        #expect(imported.count == 1)
        #expect(imported.first?["id"] == "tx-by-hand")
    }

    @Test func approvingASecondIdenticalChargeKeepsTheFirst() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let first = """
        {"id": "sf-cafe-1", "posted": \(Self.daysAgo(3)), "amount": "-5.00", "payee": "Cafe"}
        """
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: first)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        try await store.approveStagedBankTransactions(store.stagedBankTransactions)
        #expect(try importedRows(url).count == 1)

        store.setSimpleFINClientForTesting(SimpleFINClient(session: bridgeSession(body: accountSet(transactions: first + """
        , {"id": "sf-cafe-2", "posted": \(Self.daysAgo(2)), "amount": "-5.00", "payee": "Cafe"}
        """))))
        _ = try await store.syncBankAccounts(stageNew: true)
        #expect(store.stagedBankTransactions.map(\.importedId) == ["sf-cafe-2"])

        try await store.approveStagedBankTransactions(store.stagedBankTransactions)

        let ids = try importedRows(url).map { $0["financial_id"] as String? ?? "" }
        #expect(ids.sorted() == ["sf-cafe-1", "sf-cafe-2"])
    }

    @Test func aFailedApprovalLeavesTheTransactionWaiting() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-stuck", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Stuck"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let held = try #require(store.stagedBankTransactions.first)
        // Unlinked elsewhere after the store loaded its links, so the write fails.
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE accounts SET account_id = NULL WHERE id = ?", arguments: [accountId])
        }

        await #expect(throws: (any Error).self) {
            try await store.approveStagedBankTransactions([held])
        }

        #expect(store.stagedBankTransactions == [held])
        #expect(try importedRows(url).isEmpty)
    }

    @Test func aHeldRowTheBankStopsSendingLeavesTheQueue() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-pending", "posted": \(Self.daysAgo(3)), "amount": "-12.00", "payee": "Bakery"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        #expect(store.stagedBankTransactions.map(\.importedId) == ["sf-pending"])

        // The charge posted under a new id, so the pending one is gone.
        store.setSimpleFINClientForTesting(SimpleFINClient(session: bridgeSession(body: accountSet(transactions: """
        {"id": "sf-posted", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Bakery"}
        """))))
        _ = try await store.syncBankAccounts(stageNew: true)

        #expect(store.stagedBankTransactions.map(\.importedId) == ["sf-posted"])
    }

    @Test func anAccountsFirstDownloadIsImportedEvenWithApprovalOn() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-first", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "First"}
        """)
        defer { cleanUp() }

        let result = try await store.syncBankAccounts(stageNew: true)

        // The opening balance is worked out from what the first download
        // inserts, so holding rows back would leave the account wrong.
        #expect(result.staged == 0)
        #expect(store.stagedBankTransactions.isEmpty)
        #expect(try importedRows(url).count == 1)
    }

    @Test func theQueuePersistsPerBudgetAndReloadsOnSwitch() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-kept", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Kept"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let queue = store.stagedBankTransactions
        #expect(queue.count == 1)
        let budgetId = try #require(store.currentBudgetId)

        store.currentBudgetId = "staging-other-\(UUID().uuidString)"
        #expect(store.stagedBankTransactions.isEmpty)
        store.currentBudgetId = budgetId
        #expect(store.stagedBankTransactions == queue)
    }

    @Test func theSummarySaysHowManyAreWaiting() {
        let summary = BudgetStore.BankSyncResult(accountsSynced: 1, staged: 3)
            .summary(locale: Locale(identifier: "en"), bundle: appBundle)
        #expect(summary == "Waiting for approval: 3.")
    }

    @Test func eachUpstreamStatusWordGetsItsOwnMessage() {
        func account(_ status: String?) -> BankSyncAccount {
            BankSyncAccount(
                id: "a", name: "A", externalAccountId: "ext",
                syncSource: "simpleFin", offBudget: false, closed: false,
                status: status
            )
        }
        let words = [
            "reauth-required", "attention-required",
            "rate-limit-exceeded", "timed-out", "account-missing",
        ]
        let messages = words.compactMap { account($0).attentionMessage }
        // A distinct message per word, so none of them fell to the generic text.
        #expect(Set(messages).count == words.count)
        #expect(messages.allSatisfy { $0 != account("failed").attentionMessage })
        #expect(account("ok").attentionMessage == nil)
        #expect(!account("ok").needsAttention)
        #expect(account(nil).attentionMessage == nil)
    }

    @Test func marksPersistPerBudgetAndReloadOnSwitch() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-kept", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Kept"}
        """))
        // Budgets of this test's own: the suite's stores share one id, and
        // with it one defaults key, while they run side by side.
        let previousBudgetId = store.currentBudgetId
        let budgetId = "marks-\(UUID().uuidString)"
        let otherBudgetId = "marks-\(UUID().uuidString)"
        store.openBudgetIdForTesting(budgetId)
        defer {
            store.currentBudgetId = previousBudgetId
            UserDefaults.standard.removeObject(forKey: "unreviewedTransactions.\(budgetId)")
            UserDefaults.standard.removeObject(forKey: "unreviewedTransactions.\(otherBudgetId)")
        }
        store.markAllReviewed()

        _ = try await store.syncBankAccounts()
        let marked = store.unreviewedTransactions
        #expect(!marked.isEmpty)
        #expect(UserDefaults.standard.dictionary(forKey: "unreviewedTransactions.\(budgetId)") as? [String: String] == marked)

        store.currentBudgetId = otherBudgetId
        #expect(store.unreviewedTransactions.isEmpty)
        store.currentBudgetId = budgetId
        #expect(store.unreviewedTransactions == marked)
    }

    // MARK: - Budget switches

    /// A switch ends a running bank sync before anything changes. The
    /// download is cancelled rather than waited out, and the run leaves
    /// nothing behind: no rows, no status, nothing waiting in either budget,
    /// and Sync Now says nothing.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aSwitchCancelsARunningDownload(syncNow: Bool) async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let download = """
        {"id": "sf-switch", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Switch"}
        """
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: download)
        defer { cleanUp() }
        let budgetId = try #require(store.currentBudgetId)
        let target = try addSwitchTarget(to: store)
        defer { target.cleanUp() }
        let held = Gate()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let body = accountSet(transactions: download)
        store.setSimpleFINClientForTesting(SimpleFINClient(session: StubTransport.session { _ in
            held.open()
            release.wait()
            return StubTransport.Response(body: Data(body.utf8))
        }))

        let running = Task {
            if syncNow {
                await store.runBankSync()
            } else {
                _ = try await store.syncBankAccounts(stageNew: true)
            }
        }
        await held.wait()
        // Returns with the download still held: cancelled, not waited out.
        #expect(await store.switchToShortcutRecoveryBudget(target.budgetId))
        #expect(!store.isBankSyncing)
        release.signal()
        let outcome = await running.result
        // Where the rows used to land: the queue of the budget opened next.
        #expect(store.stagedBankTransactions.isEmpty)
        await store.closeBudgetConnectionsForTesting()

        if syncNow {
            #expect(throws: Never.self) { try outcome.get() }
            #expect(store.bankSyncNotice == nil)
            #expect(store.bankSyncSummary == nil)
        } else {
            #expect(throws: CancellationError.self) { try outcome.get() }
        }
        #expect(try importedRows(url).isEmpty)
        #expect(UserDefaults.standard.data(forKey: "stagedBankTransactions.\(budgetId)") == nil)
        #expect(try row(
            path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [Self.accountId]
        )?["bank_sync_status"] as String? == nil)
    }

    /// A switch that lands before the bank download starts stops the run
    /// there: the bank is never asked, so there is no download to wait out.
    @Test(.timeLimit(.minutes(5)))
    func aSwitchBeforeTheDownloadStopsTheRunThere() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try seedWalletAccount(at: url)
        let reached = Gate()
        let release = Gate()
        var wallet = appleCardStub()
        wallet.beforeAvailability = {
            reached.open()
            await release.wait()
        }
        let bridgeLog = RequestLog()
        let store = try await makeStore(
            database: database,
            responseBody: accountSet(transactions: """
            {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
            """),
            walletStore: wallet,
            bridgeLog: bridgeLog
        )
        let target = try addSwitchTarget(to: store)
        defer { target.cleanUp() }

        let running = Task { try await store.syncBankAccounts() }
        await reached.wait()
        // The switch runs on this actor until it suspends waiting for the sync.
        Task { @MainActor in release.open() }
        let switched = await store.switchToShortcutRecoveryBudget(target.budgetId)
        let outcome = await running.result
        await store.closeBudgetConnectionsForTesting()

        #expect(switched)
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(bridgeLog.paths.isEmpty)
        #expect(try rows(path: url, where: "financial_id IS NOT NULL").isEmpty)
    }

    /// A switch that lands while an import writes waits for it: the rows,
    /// their status and their new marks all land in the budget the run
    /// started in, and the budget opened next gets none of them, nor Sync
    /// Now's toast about them.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func aSwitchWaitsForTheImportUnderWay(syncNow: Bool) async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-switch", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Switch"}
        """)
        defer { cleanUp() }
        let budgetId = try #require(store.currentBudgetId)
        defer { UserDefaults.standard.removeObject(forKey: "unreviewedTransactions.\(budgetId)") }
        let target = try addSwitchTarget(to: store)
        defer { target.cleanUp() }
        store.markAllReviewed()
        let targetId = target.budgetId
        var switching: Task<Bool, Never>?
        store.bankSyncBeforeMaterializationHook = {
            switching = Task { await store.switchToShortcutRecoveryBudget(targetId) }
        }

        if syncNow {
            await store.runBankSync()
        } else {
            #expect(try await store.syncBankAccounts().added == 1)
        }
        let switched = await switching?.value
        #expect(switched == true)
        await store.closeBudgetConnectionsForTesting()

        if syncNow {
            #expect(store.bankSyncNotice == nil)
            #expect(store.bankSyncSummary == nil)
        }
        #expect(try importedRows(url).count == 1)
        #expect(try row(
            path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?", arguments: [Self.accountId]
        )?["bank_sync_status"] as String? == "ok")
        let marks = UserDefaults.standard.dictionary(forKey: "unreviewedTransactions.\(budgetId)") as? [String: String]
        #expect(marks?.count == 1)
        // Opening the target saves its own marks, which are empty.
        let targetMarks = UserDefaults.standard.dictionary(forKey: "unreviewedTransactions.\(target.budgetId)") as? [String: String]
        #expect(targetMarks?.isEmpty ?? true)
    }

    /// Nothing starts while a switch is under way, since a run would read the
    /// budget being replaced. A sync stops as a cancelled one does, Sync Now
    /// says nothing, and Approve does nothing: no rows land in the budget
    /// being left.
    @Test func noBankSyncStartsDuringASwitch() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let staged = try #require(store.stagedBankTransactions.first)
        let target = try addSwitchTarget(to: store)
        defer { target.cleanUp() }
        var refusal: (any Error)?
        store.budgetLoadStartedForTesting = {
            do {
                _ = try await store.syncBankAccounts()
            } catch {
                refusal = error
            }
            await store.runBankSync()
            try? await store.approveStagedBankTransactions([staged])
        }

        #expect(await store.switchToShortcutRecoveryBudget(target.budgetId))
        await store.closeBudgetConnectionsForTesting()

        #expect(refusal is CancellationError)
        // Sync Now has nothing to say over the budget being opened.
        #expect(store.bankSyncNotice == nil)
        #expect(store.bankSyncSummary == nil)
        #expect(try importedRows(url).isEmpty)
    }

    /// Once a switch has closed the budget, as the picker does before it
    /// downloads the next one, Approve still does nothing rather than show
    /// an error over Review.
    @Test func approveDoesNothingOnceASwitchHasClosedTheBudget() async throws {
        let (database, url) = try await makeDatabase(seedTransactions: true)
        defer { cleanup(url) }
        let (store, cleanUp) = try await makeStagingStore(database: database, transactions: """
        {"id": "sf-held", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Held"}
        """)
        defer { cleanUp() }
        _ = try await store.syncBankAccounts(stageNew: true)
        let staged = try #require(store.stagedBankTransactions.first)
        await store.closeBudgetConnectionsForTesting()

        await #expect(throws: Never.self) { try await store.approveStagedBankTransactions([staged]) }
    }

    @Test func anAccountsFirstDownloadIsNotMarkedNew() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-history", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "History"}
        """))
        store.markAllReviewed()

        await store.runBankSync()

        #expect(store.unreviewedTransactions.isEmpty)
        // Nothing to review, so the toast doesn't offer to.
        #expect(store.bankSyncNotice?.offersReview == false)
    }

    @Test func aCleanSyncReportsThroughTheToastAndOffersReviewOnlyForImports() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-toast", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Toast"}
        """))

        await store.runBankSync()

        #expect(store.bankSyncSummary == nil)
        let first = try #require(store.bankSyncNotice)
        #expect(first.offersReview)
        #expect(!first.text.contains("\n"))

        // The same download again matches what is already there.
        await store.runBankSync()
        #expect(store.bankSyncNotice?.offersReview == false)

        store.dismissBankSyncNotice()
        #expect(store.bankSyncNotice == nil)
    }

    @Test func aSyncWithProblemsStillReportsThroughTheAlert() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: ""))
        store.setSimpleFINAccessKeyForTesting(nil)

        await store.runBankSync()

        #expect(store.bankSyncSummary != nil)
        #expect(store.bankSyncNotice == nil)
    }

    @Test func theNewTransactionsListDropsMarksWhoseTransactionIsGone() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await markAlreadySynced(database)
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-kept", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Kept"},
        {"id": "sf-gone", "posted": \(Self.daysAgo(3)), "amount": "-8.00", "payee": "Gone"}
        """))
        store.markAllReviewed()
        _ = try await store.syncBankAccounts()
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 2)

        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "UPDATE transactions SET tombstone = 1 WHERE financial_id = 'sf-gone'")
        }
        let listed = await store.fetchUnreviewedTransactions()

        #expect(listed.count == 1)
        #expect(store.unreviewedCount(forAccountId: Self.accountId) == 1)

        store.markAllReviewed()
        #expect(store.unreviewedTransactions.isEmpty)
        let afterReview = await store.fetchUnreviewedTransactions()
        #expect(afterReview.isEmpty)
    }

    @Test func aRunningSyncNamesTheAccountsItIsDownloading() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeStore(database: database, responseBody: accountSet(transactions: """
        {"id": "sf-running", "posted": \(Self.daysAgo(2)), "amount": "-12.00", "payee": "Running"}
        """))
        var idsDuringSync: Set<String> = []
        store.bankSyncBeforeMaterializationHook = { idsDuringSync = store.bankSyncingAccountIds }

        _ = try await store.syncBankAccounts()

        #expect(idsDuringSync == [Self.accountId])
        #expect(store.bankSyncingAccountIds.isEmpty)
        #expect(!store.isBankSyncing)
    }

    /// A `YYYY-MM-DD` string the sync window will accept, however long this
    /// test lives.
    private static func isoDaysAgo(_ days: Int) -> String {
        DayDate.today().adding(days: -days).iso
    }

    /// A store whose server answers the `/simplefin/*` routes by path.
    private func makeServerStore(
        database: BudgetDatabase,
        bodies: [String: String],
        serverLog: RequestLog? = nil
    ) async throws -> BudgetStore {
        let store = try await makeTestStore(database: database)
        store.setSimpleFINAccessKeyForTesting(nil)

        let serverClient = ActualServerClient(session: StubTransport.session { request in
            serverLog?.urls.withLock { $0.append(request.url!) }
            let body = bodies[request.url?.path ?? ""]
            return StubTransport.Response(status: body == nil ? 404 : 200, body: Data((body ?? "").utf8))
        })
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("session-token")
        store.setServerClientForTesting(serverClient)

        // Deliberately not given a SimpleFIN client or a stored access key:
        // anything that reaches the bridge directly would fail the test.
        await store.loadBankSyncAccounts()
        return store
    }

    // MARK: - Through the server

    /// The point of the whole arrangement: a server that already has SimpleFIN
    /// needs no second setup token here.
    @Test func syncsThroughTheServerWithNoDeviceKey() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let serverLog = RequestLog()
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":true}}"#,
            "/simplefin/transactions": """
            {"status":"ok","data":{"\(Self.externalAccountId)":{
              "startingBalance": 10000,
              "transactions": {"all": [
                {"transactionId": "sf-1", "date": "\(Self.isoDaysAgo(5))",
                 "payeeName": "Blue Bottle", "notes": "BLUE BOTTLE COFFEE", "booked": true,
                 "transactionAmount": {"amount": "-33.45", "currency": "USD"}}
              ]}}}}
            """,
        ], serverLog: serverLog)

        let result = try await store.syncBankAccounts()

        #expect(result.added == 2) // the download and the opening balance
        #expect(result.accountsSynced == 1)
        #expect(result.problems.isEmpty)
        #expect(store.serverProvidesBankSync)
        #expect(serverLog.paths.contains("/simplefin/transactions"))

        let imported = try rows(path: url, where: "financial_id = 'sf-1'")
        #expect(imported.count == 1)
        #expect(imported[0]["amount"] == -3345)
        #expect(imported[0]["cleared"] == 1)
    }

    @Test func partialServerFailureImportsDataWithoutReplacingLastSuccessfulSync() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ? WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":true}}"#,
            "/simplefin/transactions": """
            {"status":"ok","data":{
              "\(Self.externalAccountId)":{
                "startingBalance": 10000,
                "transactions": {"all": [
                  {"transactionId": "sf-partial", "date": "\(Self.isoDaysAgo(5))",
                   "payeeName": "Blue Bottle", "booked": true,
                   "transactionAmount": {"amount": "-33.45", "currency": "USD"}}
                ]}},
              "errors":{"\(Self.externalAccountId)":[
                {"error_type":"TIMED_OUT","error_code":"TIMED_OUT",
                 "reason":"Some data may be delayed."}
              ]}}}
            """,
        ])

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 1)
        #expect(result.problems == ["Checking: Some data may be delayed."])
        #expect(try rows(path: url, where: "financial_id = 'sf-partial'").count == 1)
        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["bank_sync_status"] == "timed-out")
        #expect(account["last_sync"] == "1600000000000")
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'last_sync'",
            arguments: [Self.accountId]
        )?["count"] as Int? == 0)
    }

    /// A server without its own connection, and no key here either, is the one
    /// case where there's genuinely nothing to sync with.
    @Test func refusesWhenNeitherTheServerNorTheDeviceHasAConnection() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":false}}"#,
        ])

        await #expect(throws: BudgetStoreError.bankSyncNotConfigured) {
            _ = try await store.syncBankAccounts()
        }
        #expect(!store.serverProvidesBankSync)
    }

    /// An Actual release that predates the routes 404s them, which must read as
    /// "this server can't do bank sync" rather than as a failure.
    @Test func treatsAMissingRouteAsNoServerConnection() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeServerStore(database: database, bodies: [:])

        await #expect(throws: BudgetStoreError.bankSyncNotConfigured) {
            _ = try await store.syncBankAccounts()
        }
    }

    @Test func reportsAnAccountTheServerCouldntFetch() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "UPDATE accounts SET last_sync = ? WHERE id = ?",
                arguments: ["1600000000000", accountId]
            )
        }
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":true}}"#,
            "/simplefin/transactions": """
            {"status":"ok","data":{"errors":{"\(Self.externalAccountId)":[
              {"error_type":"ACCOUNT_NEEDS_ATTENTION","error_code":"ACCOUNT_NEEDS_ATTENTION",
               "reason":"The account needs your attention at SimpleFIN."}
            ]}}}
            """,
        ])

        let result = try await store.syncBankAccounts()

        #expect(result.problems.count == 1)
        #expect(result.problems[0].contains("needs your attention"))

        // The status the web UI reads comes across too.
        let account = try #require(
            try row(path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId])
        )
        #expect(account["bank_sync_status"] == "attention-required")
        #expect(account["last_sync"] == "1600000000000")
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'last_sync'",
            arguments: [Self.accountId]
        )?["count"] as Int? == 0)
    }

    @Test func aRejectedServerKeyIsReportedNotSwallowed() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":true}}"#,
            "/simplefin/transactions": """
            {"status":"ok","data":{"error_type":"INVALID_ACCESS_TOKEN",
             "error_code":"INVALID_ACCESS_TOKEN","status":"rejected",
             "reason":"Invalid SimpleFIN access token."}}
            """,
        ])

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 0)
        #expect(result.problems.contains { $0.contains("Invalid SimpleFIN access token.") })
    }

    @Test func linkingScreenListsTheServersAccounts() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let store = try await makeServerStore(database: database, bodies: [
            "/simplefin/status": #"{"status":"ok","data":{"configured":true}}"#,
            "/simplefin/accounts": """
            {"status":"ok","data":{"accounts":[
              {"org":{"domain":"mybank.com","name":"My Bank"},"id":"sf-acct-1",
               "name":"Checking","balance":"100.00"}
            ]}}
            """,
        ])

        let accounts = try await store.fetchBankAccounts()

        #expect(accounts.count == 1)
        #expect(accounts[0].id == "sf-acct-1")
        #expect(accounts[0].org.bankId == "mybank.com")
        #expect(accounts[0].balanceCents == 10000)
    }

    /// Actual Server 26.11 keeps per-budget SimpleFIN credentials, chosen by
    /// the `X-Actual-File-Id` header; a request without it only sees the
    /// global ones (upstream `app-simplefin.js`).
    @Test func perBudgetServerCredentialsAreFoundByTheBudgetsFileId() async throws {
        let (store, manager, root) = makeFileBackedStore()
        defer {
            store.currentBudgetId = nil
            try? FileManager.default.removeItem(at: root)
        }
        try seedBudget(id: "per-file", in: manager)
        store.currentBudgetId = "per-file"

        let fileIds = Mutex<[String?]>([])
        let serverClient = ActualServerClient(session: StubTransport.session { request in
            let fileId = request.value(forHTTPHeaderField: "X-Actual-File-Id")
            fileIds.withLock { $0.append(fileId) }
            let body = switch (request.url?.path, fileId == "cf-1") {
            case ("/simplefin/status", let perFile):
                #"{"status":"ok","data":{"configured":\#(perFile)}}"#
            case ("/simplefin/accounts", true):
                #"{"status":"ok","data":{"accounts":[{"org":{"domain":"mybank.com","name":"My Bank"},"id":"sf-acct-1","name":"Checking","balance":"100.00"}]}}"#
            default:
                #"{"status":"ok","data":{"error_type":"INVALID_ACCESS_TOKEN","error_code":"INVALID_ACCESS_TOKEN","reason":"Invalid SimpleFIN access token."}}"#
            }
            return StubTransport.Response(body: Data(body.utf8))
        })
        try await serverClient.configure(serverURL: "https://budget.example.com")
        await serverClient.setToken("session-token")
        store.setServerClientForTesting(serverClient)
        store.setSimpleFINAccessKeyForTesting(nil)

        let accounts = try await store.fetchBankAccounts()

        #expect(accounts.map(\.id) == ["sf-acct-1"])
        #expect(store.serverProvidesBankSync)
        #expect(fileIds.withLock { $0 } == ["cf-1", "cf-1"])
    }

    // MARK: - Mixed sources (SimpleFIN + Apple Wallet)

    @Test func mixedSourcesSyncInOneRun() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try seedWalletAccount(at: url)
        let store = try await makeStore(
            database: database,
            responseBody: accountSet(transactions: """
            {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
            """),
            walletStore: appleCardStub()
        )

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 2)
        #expect(result.problems.isEmpty)
        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)
        let walletRow = try rows(
            path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111'"
        )
        #expect(walletRow.count == 1)
        #expect(walletRow[0]["acct"] == Self.walletAccountId)
    }

    /// A broken SimpleFIN setup is that source's problem: the Wallet half of
    /// the run must still import, with the failure carried in the result.
    @Test func aSimpleFINFailureDoesntBlockTheWalletImport() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try seedWalletAccount(at: url)
        let store = try await makeStore(
            database: database,
            responseBody: accountSet(transactions: ""),
            walletStore: appleCardStub(),
            hasAccessKey: false
        )

        // No device key and no reachable server: the SimpleFIN download can't
        // even start. With only SimpleFIN linked this throws (see
        // syncingWithoutAnAccessKeyIsRefused) — with Wallet in the run it
        // must not.
        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 1)
        #expect(!result.problems.isEmpty)
        #expect(try rows(
            path: url, where: "financial_id = '11111111-1111-1111-1111-111111111111'"
        ).count == 1)
        let simpleFinAccount = try #require(try row(
            path: url, sql: "SELECT bank_sync_status FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        let status: String? = simpleFinAccount["bank_sync_status"]
        #expect(status == nil)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'accounts' AND row = ? AND column = 'bank_sync_status'",
            arguments: [Self.accountId]
        )?["count"] as Int? == 0)
    }

    /// And the mirror image: a Wallet read blowing up must not cost the
    /// SimpleFIN accounts their sync.
    @Test func aWalletFailureDoesntBlockTheSimpleFINImport() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try seedWalletAccount(at: url)
        var wallet = appleCardStub()
        wallet.throwsOnAccounts = true
        let store = try await makeStore(
            database: database,
            responseBody: accountSet(transactions: """
            {"id": "sf-1", "posted": \(Self.daysAgo(5)), "amount": "-33.45", "payee": "Blue Bottle"}
            """),
            walletStore: wallet
        )

        let result = try await store.syncBankAccounts()

        #expect(result.accountsSynced == 1)
        #expect(!result.problems.isEmpty)
        #expect(try rows(path: url, where: "financial_id = 'sf-1'").count == 1)

        // The Wallet failure is this device's, so the synced status columns
        // stay untouched for that account.
        let walletAccount = try #require(try row(
            path: url, sql: "SELECT * FROM accounts WHERE id = ?",
            arguments: [Self.walletAccountId]
        ))
        let status: String? = walletAccount["bank_sync_status"]
        #expect(status == nil)
    }

    @Test func aWalletFailureDoesntMisclassifyAMissingSimpleFINAccount() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        try seedWalletAccount(at: url)
        var wallet = appleCardStub()
        wallet.throwsOnAccounts = true
        let store = try await makeStore(
            database: database,
            responseBody: #"{"errors":[],"accounts":[]}"#,
            walletStore: wallet
        )

        let result = try await store.syncBankAccounts()

        #expect(result.problems.contains { $0.contains("SimpleFIN didn't return this account") })
        let simpleFinAccount = try #require(try row(
            path: url, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [Self.accountId]
        ))
        #expect(simpleFinAccount["bank_sync_status"] == "account-missing")
    }

    private nonisolated static func linkMessages(
        accountId: String,
        externalAccountId: String,
        proposal: BankSyncLinkProposal,
        seed: Int64
    ) -> [CRDTMessage] {
        var messages = [
            CRDTMessage(timestamp: HLCTimestamp(millis: seed, counter: 0, node: "0000000000000001"), dataset: "accounts", row: accountId, column: "account_id", value: CRDTValue.serialize(externalAccountId)),
            CRDTMessage(timestamp: HLCTimestamp(millis: seed + 1, counter: 0, node: "0000000000000001"), dataset: "accounts", row: accountId, column: "account_sync_source", value: CRDTValue.serialize("simpleFin")),
            CRDTMessage(timestamp: HLCTimestamp(millis: seed + 2, counter: 0, node: "0000000000000001"), dataset: "accounts", row: accountId, column: "bank", value: CRDTValue.serialize(proposal.bank.id)),
        ]
        if proposal.created || proposal.revived {
            messages += [
                CRDTMessage(timestamp: HLCTimestamp(millis: seed + 3, counter: 0, node: "0000000000000001"), dataset: "banks", row: proposal.bank.id, column: "bank_id", value: CRDTValue.serialize(proposal.bank.bankId)),
                CRDTMessage(timestamp: HLCTimestamp(millis: seed + 4, counter: 0, node: "0000000000000001"), dataset: "banks", row: proposal.bank.id, column: "name", value: CRDTValue.serialize(proposal.bank.name)),
                CRDTMessage(timestamp: HLCTimestamp(millis: seed + 5, counter: 0, node: "0000000000000001"), dataset: "banks", row: proposal.bank.id, column: "tombstone", value: CRDTValue.serialize(0)),
            ]
        }
        return messages
    }

    @Test func concurrentLinksShareOneCanonicalBankAndAccountPointer() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let accountId = Self.accountId
        let source = BankSyncSource.simpleFin.rawValue

        // Both proposals are taken before either apply, so each sees no bank
        // yet — proposing inside the tasks let one link finish before the other
        // proposed, and then both legitimately won.
        let proposals = try (0..<2).map { index in
            try database.proposeBankSyncLink(
                proposedBank: Bank(id: "candidate-\(index)", bankId: "same-bank", name: "Same Bank")
            )
        }
        let results = try await withThrowingTaskGroup(of: Bool.self) { group in
            for (index, proposal) in proposals.enumerated() {
                group.addTask {
                    do {
                        _ = try database.applyBankSyncLink(
                            accountId: accountId,
                            externalAccountId: "external-\(index)",
                            syncSource: source,
                            proposal: proposal,
                            messages: Self.linkMessages(
                                accountId: accountId,
                                externalAccountId: "external-\(index)",
                                proposal: proposal,
                                seed: 1_700_000_000_000 + Int64(index * 10)
                            )
                        )
                        return true
                    } catch let error as BankSyncDatabaseError where error == .bankSyncLinkChanged {
                        return false
                    }
                }
            }
            var results: [Bool] = []
            for try await result in group {
                results.append(result)
            }
            return results
        }

        #expect(results.count == 2)
        #expect(results.filter(\.self).count == 1)
        let account = try #require(try row(
            path: url,
            sql: "SELECT bank FROM accounts WHERE id = ?",
            arguments: [accountId]
        ))
        let accountBankValue: String? = account["bank"]
        let accountBank = try #require(accountBankValue)
        #expect(accountBank == "candidate-0" || accountBank == "candidate-1")
        let bankCountRow = try #require(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM banks WHERE bank_id = ? AND tombstone = 0",
            arguments: ["same-bank"]
        ))
        let bankCount: Int? = bankCountRow["count"]
        let bankCountValue = try #require(bankCount)
        #expect(bankCountValue == 1)
        let messageRows = try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt WHERE dataset = 'banks'"
        )
        let messageCount: Int? = messageRows?["count"]
        #expect(messageCount == 3)
    }

    @Test func staleBankLinkProposalIsRejectedThenReproposalCommitsCanonicalPointer() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }

        let staleProposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "stale-candidate", bankId: "same-bank", name: "Same Bank")
        )
        let competingProposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "winning-candidate", bankId: "same-bank", name: "Same Bank")
        )
        _ = try database.applyBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: "winning-external",
            syncSource: BankSyncSource.simpleFin.rawValue,
            proposal: competingProposal,
            messages: Self.linkMessages(
                accountId: Self.accountId,
                externalAccountId: "winning-external",
                proposal: competingProposal,
                seed: 1_700_000_000_300
            )
        )

        #expect(throws: BankSyncDatabaseError.bankSyncLinkChanged) {
            _ = try database.applyBankSyncLink(
                accountId: Self.accountId,
                externalAccountId: Self.externalAccountId,
                syncSource: BankSyncSource.simpleFin.rawValue,
                proposal: staleProposal,
                messages: Self.linkMessages(
                    accountId: Self.accountId,
                    externalAccountId: Self.externalAccountId,
                    proposal: staleProposal,
                    seed: 1_700_000_000_400
                )
            )
        }

        let reproposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "retry-candidate", bankId: "same-bank", name: "Same Bank")
        )
        #expect(reproposal.bank.id == competingProposal.bank.id)
        #expect(!reproposal.created)
        #expect(!reproposal.revived)
        _ = try database.applyBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            syncSource: BankSyncSource.simpleFin.rawValue,
            proposal: reproposal,
            messages: Self.linkMessages(
                accountId: Self.accountId,
                externalAccountId: Self.externalAccountId,
                proposal: reproposal,
                seed: 1_700_000_000_500
            )
        )

        #expect(try row(
            path: url,
            sql: "SELECT bank FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        )?["bank"] as String? == competingProposal.bank.id)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM banks WHERE bank_id = ? AND tombstone = 0",
            arguments: ["same-bank"]
        )?["count"] as Int? == 1)
    }

    @Test func liveBankProposalIsRejectedIfBankIsTombstonedBeforeApply() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
            INSERT INTO banks (id, bank_id, name, tombstone)
            VALUES ('existing-bank', 'same-bank', 'Same Bank', 0)
            """)
        }

        let proposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "unused-candidate", bankId: "same-bank", name: "Same Bank")
        )
        try await queue.write { db in
            try db.execute(sql: "UPDATE banks SET tombstone = 1 WHERE id = 'existing-bank'")
        }

        #expect(throws: BankSyncDatabaseError.bankSyncLinkChanged) {
            _ = try database.applyBankSyncLink(
                accountId: Self.accountId,
                externalAccountId: Self.externalAccountId,
                syncSource: BankSyncSource.simpleFin.rawValue,
                proposal: proposal,
                messages: Self.linkMessages(
                    accountId: Self.accountId,
                    externalAccountId: Self.externalAccountId,
                    proposal: proposal,
                    seed: 1_700_000_000_600
                )
            )
        }
        #expect(try row(
            path: url,
            sql: "SELECT bank FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        )?["bank"] as String? == nil)
        #expect(try row(
            path: url,
            sql: "SELECT COUNT(*) AS count FROM messages_crdt"
        )?["count"] as Int? == 0)
    }

    @Test func linkRevivesMatchingTombstonedBankId() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
            INSERT INTO banks (id, bank_id, name, tombstone)
            VALUES ('deleted-bank', 'same-bank', 'Old Name', 1)
            """)
        }

        let proposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "new-candidate", bankId: "same-bank", name: "New Name")
        )

        #expect(proposal.bank.id == "deleted-bank")
        #expect(proposal.revived)
        #expect(!proposal.created)
        let before = try #require(try row(path: url, sql: "SELECT * FROM banks WHERE id = 'deleted-bank'"))
        let beforeTombstone: Int? = before["tombstone"]
        #expect(beforeTombstone == 1)
        _ = try database.applyBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            syncSource: BankSyncSource.simpleFin.rawValue,
            proposal: proposal,
            messages: Self.linkMessages(
                accountId: Self.accountId,
                externalAccountId: Self.externalAccountId,
                proposal: proposal,
                seed: 1_700_000_000_100
            )
        )
        let bank = try #require(try row(
            path: url,
            sql: "SELECT * FROM banks WHERE id = 'deleted-bank'"
        ))
        let bankName: String? = bank["name"]
        let bankTombstone: Int? = bank["tombstone"]
        let bankNameValue = try #require(bankName)
        let bankTombstoneValue = try #require(bankTombstone)
        #expect(bankNameValue == "New Name")
        #expect(bankTombstoneValue == 0)
        let account = try #require(try row(
            path: url,
            sql: "SELECT bank FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        let accountBank: String? = account["bank"]
        let accountBankValue = try #require(accountBank)
        #expect(accountBankValue == "deleted-bank")
    }

    @Test func bankLinkRollsBackMaterializedRowsWhenMessageInsertAborts() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_bank_link_messages
            BEFORE INSERT ON messages_crdt
            WHEN NEW.dataset = 'banks'
            BEGIN
                SELECT RAISE(ABORT, 'blocked bank message');
            END
            """)
        }

        let proposal = try database.proposeBankSyncLink(
            proposedBank: Bank(id: "candidate", bankId: "blocked-bank", name: "Blocked Bank")
        )
        var didThrow = false
        do {
            _ = try database.applyBankSyncLink(
                accountId: Self.accountId,
                externalAccountId: Self.externalAccountId,
                syncSource: BankSyncSource.simpleFin.rawValue,
                proposal: proposal,
                messages: Self.linkMessages(
                    accountId: Self.accountId,
                    externalAccountId: Self.externalAccountId,
                    proposal: proposal,
                    seed: 1_700_000_000_200
                )
            )
        } catch {
            didThrow = true
        }
        #expect(didThrow)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM banks")?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT bank FROM accounts WHERE id = ?", arguments: [Self.accountId])?["bank"] as String? == nil)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func staleProviderReplacementCASLeavesRowsAndMessagesUnchanged() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let before = try #require(try row(
            path: url,
            sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        let proposal = BankSyncLinkProposal(
            bank: Bank(id: "new-bank", bankId: "new-provider", name: "New Provider"),
            created: true,
            revived: false
        )
        do {
            _ = try database.applyBankSyncLink(
                accountId: Self.accountId,
                externalAccountId: "new-account",
                syncSource: BankSyncSource.simpleFin.rawValue,
                proposal: proposal,
                expectedOldLink: ExpectedBankSyncLink(
                    accountId: Self.accountId,
                    externalAccountId: "stale-account",
                    source: BankSyncSource.simpleFin.rawValue
                ),
                verifyExpectedOldLink: true,
                messages: []
            )
            Issue.record("stale provider replacement unexpectedly committed")
        } catch let error as BankSyncDatabaseError {
            #expect(error == .bankSyncMaterializationStale)
        }
        let after = try #require(try row(
            path: url,
            sql: "SELECT account_id, account_sync_source, bank FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        #expect(before["account_id"] as String? == after["account_id"] as String?)
        #expect(before["account_sync_source"] as String? == after["account_sync_source"] as String?)
        #expect(before["bank"] as String? == after["bank"] as String?)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }

    @Test func crossProviderLocalReplacementRollsBackWhenMessagesFail() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
            CREATE TRIGGER reject_provider_replacement_messages
            BEFORE INSERT ON messages_crdt
            WHEN NEW.dataset = 'accounts'
            BEGIN
                SELECT RAISE(ABORT, 'blocked provider replacement');
            END
            """)
        }
        let old = ExpectedBankSyncLink(
            accountId: Self.accountId,
            externalAccountId: Self.externalAccountId,
            source: BankSyncSource.simpleFin.rawValue
        )
        let clear = CRDTMessage(
            timestamp: HLCTimestamp(millis: 1_700_000_000_300, counter: 0, node: "0000000000000001"),
            dataset: "accounts",
            row: Self.accountId,
            column: "account_id",
            value: CRDTValue.serialize(nil as String?)
        )
        do {
            _ = try database.applyBankSyncLocalLink(
                ExpectedBankSyncLink(
                    accountId: Self.accountId,
                    externalAccountId: "wallet-account",
                    source: BankSyncSource.financeKit.rawValue
                ),
                expectedOldLink: old,
                messages: [clear]
            )
            Issue.record("provider replacement unexpectedly committed")
        } catch {
            // The trigger failure is expected; the transaction must roll back.
        }
        let account = try #require(try row(
            path: url,
            sql: "SELECT account_id, account_sync_source FROM accounts WHERE id = ?",
            arguments: [Self.accountId]
        ))
        #expect(account["account_id"] as String? == Self.externalAccountId)
        #expect(account["account_sync_source"] as String? == BankSyncSource.simpleFin.rawValue)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM bank_sync_local_links WHERE account_id = ?", arguments: [Self.accountId])?["count"] as Int? == 0)
        #expect(try row(path: url, sql: "SELECT COUNT(*) AS count FROM messages_crdt")?["count"] as Int? == 0)
    }
}
