import Foundation
import GRDB
import Testing
@testable import Actuali

/// A rule that sets a transfer payee turns a new transaction into a transfer,
/// so both legs must land (GH #923). Upstream `transfer.ts` `onInsert` calls
/// `addTransfer` on any insert whose final payee is a transfer payee.
struct SyncClientRuleTransferTests {
    private func makeDatabase(
        walletOffBudget: Bool = false,
        ruleTarget: String = "payee-wallet"
    ) async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.core + [TestSchema.rules, """
        INSERT INTO accounts (id, name, offbudget) VALUES
            ('acct-card', 'CC 1234', 0),
            ('acct-wallet', 'Wallet', \(walletOffBudget ? 1 : 0));
        INSERT INTO payees (id, name, transfer_acct) VALUES
            ('payee-card', 'CC 1234', 'acct-card'),
            ('payee-wallet', 'Wallet', 'acct-wallet'),
            ('payee-store', 'SomePayee', NULL);
        INSERT INTO payee_mapping (id, targetId) VALUES
            ('payee-card', 'payee-card'),
            ('payee-wallet', 'payee-wallet'),
            ('payee-store', 'payee-store');
        INSERT INTO rules (id, stage, conditions_op, conditions, actions) VALUES ('rule-wallet', 'pre', 'and',
            '[{"op":"is","field":"payee","value":"payee-store"}]',
            '[{"op":"set","field":"payee","value":"\(ruleTarget)"}]');
        """])
    }

    private func logged(accountId: String = "acct-card", categoryId: String? = nil) -> Transaction {
        Transaction(
            id: "tx-logged", accountId: accountId, date: 20_261_207, amount: -2500,
            payeeId: "payee-store", payeeName: nil, categoryId: categoryId, categoryName: nil,
            notes: "lunch", cleared: false, reconciled: false, transferId: nil,
            isParent: false, parentId: nil, tombstone: false, sortOrder: nil, importedPayee: nil
        )
    }

    private func rows(_ url: URL) throws -> [Row] {
        try DatabaseQueue(path: url.path).read { db in
            try Row.fetchAll(db, sql: """
            SELECT id, acct, amount, description, category, notes, transferred_id
            FROM transactions ORDER BY amount
            """)
        }
    }

    @Test func ruleSettingTransferPayeeCreatesBothLegs() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let syncClient = try await makeTestSyncClient(database: database)

        let result = try await syncClient.createTransaction(logged(categoryId: "cat-food"), applyRules: true)

        #expect(result == .inserted("tx-logged"))
        let rows = try rows(url)
        try #require(rows.count == 2)
        let (source, target) = (rows[0], rows[1])
        #expect(source["id"] as String? == "tx-logged")
        #expect(source["description"] as String? == "payee-wallet")
        #expect(target["acct"] as String? == "acct-wallet")
        #expect(target["amount"] as Int? == 2500)
        #expect(target["description"] as String? == "payee-card")
        #expect(target["notes"] as String? == "lunch")
        #expect(source["transferred_id"] as String? == target["id"] as String?)
        #expect(target["transferred_id"] as String? == "tx-logged")
        // Two on-budget accounts: neither leg keeps a category (`clearCategory`).
        #expect(source["category"] as String? == nil)
        #expect(target["category"] as String? == nil)

        // The partner leg syncs too, not just the local row.
        let synced = try Set(messageRows(path: url).map { $0["row"] as String })
        #expect(synced.contains(target["id"] as String))
    }

    @Test func transferToOffBudgetKeepsSourceCategory() async throws {
        let (database, url) = try await makeDatabase(walletOffBudget: true)
        defer { cleanup(url) }
        let syncClient = try await makeTestSyncClient(database: database)

        try await syncClient.createTransaction(logged(categoryId: "cat-food"), applyRules: true)

        let rows = try rows(url)
        try #require(rows.count == 2)
        #expect(rows[0]["category"] as String? == "cat-food")
        #expect(rows[1]["category"] as String? == nil)
    }

    /// Off-budget source, on-budget partner: the app's rule
    /// (`BudgetStore.transferLegTakesCategory`) keeps no category on either leg.
    @Test func transferFromOffBudgetClearsSourceCategory() async throws {
        let (database, url) = try await makeDatabase(walletOffBudget: true, ruleTarget: "payee-card")
        defer { cleanup(url) }
        let syncClient = try await makeTestSyncClient(database: database)

        try await syncClient.createTransaction(
            logged(accountId: "acct-wallet", categoryId: "cat-food"), applyRules: true
        )

        let rows = try rows(url)
        try #require(rows.count == 2)
        #expect(rows[0]["acct"] as String? == "acct-wallet")
        #expect(rows[0]["category"] as String? == nil)
        #expect(rows[1]["category"] as String? == nil)
    }

    /// A rule can set the transfer payee of the very account the transaction
    /// is in. That isn't a transfer, and the write must still succeed.
    @Test func transferPayeeOfOwnAccountSavesOnePlainRow() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let syncClient = try await makeTestSyncClient(database: database)

        let result = try await syncClient.createTransaction(logged(accountId: "acct-wallet"), applyRules: true)

        #expect(result == .inserted("tx-logged"))
        let rows = try rows(url)
        #expect(rows.count == 1)
        #expect(rows.first?["description"] as String? == "payee-wallet")
        #expect(rows.first?["transferred_id"] as String? == nil)
    }

    @Test func ordinaryPayeeStillCreatesOneRow() async throws {
        let (database, url) = try await makeDatabase()
        defer { cleanup(url) }
        let syncClient = try await makeTestSyncClient(database: database)
        var transaction = logged()
        transaction.payeeId = "payee-other"

        try await syncClient.createTransaction(transaction, applyRules: true)

        let rows = try rows(url)
        #expect(rows.count == 1)
        #expect(rows.first?["transferred_id"] as String? == nil)
    }
}
