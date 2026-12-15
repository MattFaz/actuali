import Testing
@testable import Actuali

struct PayeeCleanupTests {
    private let market = Payee(id: "a", name: "MyMarket")
    private let noisy = Payee(id: "b", name: "SQ *MYMARKET #121")

    private func transaction(_ payee: Payee? = nil) -> Transaction {
        Transaction(id: "tx", accountId: "acct", date: 20_260_102, amount: -2310,
                    payeeId: payee?.id, payeeName: payee?.name, notes: "Keep me",
                    cleared: true, reconciled: false, isParent: false, tombstone: false,
                    importedPayee: "POS PURCHASE SQ *MYMARKET #121")
    }

    @Test func matchesBankTextAndDuplicatesWithoutOverridingManualNames() {
        let duplicate = Payee(id: "c", name: "MYMARKET")
        let manual = Payee(id: "d", name: "Other")
        let cleanup = PayeeCleanup(payees: [duplicate, noisy, manual, market])
        for source in [nil, noisy, duplicate] {
            #expect(cleanup.suggestion(for: transaction(source))?.payee == market)
        }
        #expect(cleanup.suggestion(for: transaction(manual)) == nil)
        #expect(cleanup.suggestion(for: transaction(market)) == nil)
        #expect(PayeeCleanup(payees: [market]).suggestion(for: transaction(noisy)) == nil)
    }

    @Test func newNamesNeedReviewAndCannotTargetTransfers() throws {
        let deleted = Payee(id: "gone", name: "MyMarket", tombstone: true)
        let cleanup = PayeeCleanup(payees: [deleted, noisy])
        let proposed = try #require(cleanup.suggestion(for: transaction(noisy)))
        #expect(proposed.name.lowercased() == "mymarket")
        #expect(proposed.payee == nil)
        let transfer = Payee(id: "t", name: "MyMarket", transferAccountId: "other")
        #expect(PayeeCleanup(payees: [transfer]).suggestion(for: transaction()) == nil)
    }

    @Test func excludesUnsafeRowsAndEmptyMerchants() {
        let cleanup = PayeeCleanup(payees: [market])
        let flags: [WritableKeyPath<Transaction, Bool>] = [\.reconciled, \.tombstone, \.startingBalanceFlag, \.isParent]
        for flag in flags {
            var row = transaction()
            row[keyPath: flag] = true
            #expect(cleanup.suggestion(for: row) == nil)
        }
        let fields: [WritableKeyPath<Transaction, String?>] = [\.transferId, \.transferAcct, \.parentId]
        for field in fields {
            var row = transaction()
            row[keyPath: field] = "other"
            #expect(cleanup.suggestion(for: row) == nil)
        }
        for text in ["", "SQ *", "12345"] {
            var row = transaction()
            row.importedPayee = text
            #expect(cleanup.suggestion(for: row) == nil)
        }
    }

    @MainActor @Test func openingBalanceIsExcludedOnBothReadPaths() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core)
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        try database.insertPayee(noisy)
        var opening = transaction(noisy)
        opening.startingBalanceFlag = true
        try database.insertTransaction(opening)

        let snapshot = try await store.fetchAllLiveTransactions()
        let single = try #require(try await database.fetchTransaction(id: opening.id))
        let listed = try #require(snapshot.transactions.first { $0.id == opening.id })
        for row in [single, listed] {
            #expect(row.startingBalanceFlag)
            #expect(PayeeCleanup(payees: [noisy]).suggestion(for: row) == nil)
        }
    }

    @MainActor @Test func aiMatchMustStillExistAndOnlyChangesOneRow() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core)
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        let target = Payee(id: "clean", name: "My Market")
        try database.insertPayee(noisy)
        try database.insertPayee(target)
        try database.insertTransaction(transaction(noisy))
        let original = try #require(try await database.fetchTransaction(id: "tx"))
        let suggestion = try #require(PayeeCleanup(payees: [noisy, target]).suggestion(for: original))
        #expect(try await store.applyPayeeCleanup(suggestion, match: market) == false)
        #expect(try await database.fetchTransaction(id: "tx") == original)
        #expect(try await store.applyPayeeCleanup(suggestion, match: target))
        var expected = original
        expected.payeeId = target.id
        expected.payeeName = target.name
        #expect(try await database.fetchTransaction(id: "tx") == expected)
        #expect(try await store.applyPayeeCleanup(suggestion, match: target) == false)
    }

    @MainActor @Test(arguments: [true, false])
    func reviewReassignsOnlyThePayeeAndRejectsStaleChanges(existing: Bool) async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core)
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        if existing {
            try database.insertPayee(market)
        }
        try database.insertPayee(noisy)
        try database.insertTransaction(transaction(noisy))
        let original = try #require(try await database.fetchTransaction(id: "tx"))
        let payees = try await database.fetchPayees()
        let suggestions = try await PayeeCleanup.suggestions(transactions: [original], payees: payees)
        let proposed = try #require(suggestions.first)
        #expect(try await database.fetchTransaction(id: "tx") == original)
        #expect(try await store.applyPayeeCleanup(proposed))
        var expected = original
        let savedPayees = try await database.fetchPayees()
        let target = try #require(savedPayees.first { $0.name == proposed.name })
        if existing {
            #expect(target == market)
        }
        expected.payeeId = target.id
        expected.payeeName = target.name
        #expect(try await database.fetchTransaction(id: "tx") == expected)
        #expect(try await store.applyPayeeCleanup(proposed) == false)
    }
}
