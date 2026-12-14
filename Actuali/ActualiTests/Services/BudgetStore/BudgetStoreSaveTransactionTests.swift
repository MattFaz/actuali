import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreSaveTransactionTests {
    private func transactionRows(path: URL) throws -> [Row] {
        let queue = try DatabaseQueue(path: path.path)
        return try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions ORDER BY id")
        }
    }

    private func form(
        type: TransactionType = .expense,
        amount: String = "10.50",
        payeeName: String = "",
        transferToAccountId: String? = nil,
        categoryId: String? = nil,
        categoryIsExplicit: Bool = false
    ) -> BudgetStore.TransactionForm {
        BudgetStore.TransactionForm(
            accountId: "acct-1",
            type: type,
            amount: amount,
            payeeName: payeeName,
            transferToAccountId: transferToAccountId,
            categoryId: categoryId,
            notes: "",
            date: Date(),
            cleared: false,
            categoryIsExplicit: categoryIsExplicit
        )
    }

    private func payee(id: String, name: String) -> Payee {
        Payee(id: id, name: name, transferAccountId: nil, tombstone: false)
    }

    private func transaction(payeeId: String?, payeeName: String?) -> Transaction {
        Transaction(
            id: "tx-1",
            accountId: "acct-1",
            date: 20_260_610,
            amount: -500,
            payeeId: payeeId,
            payeeName: payeeName,
            categoryId: nil,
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
    }

    // MARK: - Routing (transfer vs regular) and amount signing

    @Test func expenseAmountsBecomeNegativeCents() throws {
        let plan = try BudgetStore.plan(for: form(type: .expense, amount: "10.50"))
        #expect(plan == .standard(amountCents: -1050))
    }

    @Test func incomeAmountsStayPositive() throws {
        let plan = try BudgetStore.plan(for: form(type: .income, amount: "10.50"))
        #expect(plan == .standard(amountCents: 1050))
    }

    @Test func transferRoutesToDestinationWithUnsignedAmount() throws {
        let plan = try BudgetStore.plan(
            for: form(type: .transfer, amount: "25.00", transferToAccountId: "acct-2")
        )
        #expect(plan == .transfer(toAccountId: "acct-2", amountCents: 2500))
    }

    @Test func transferWithoutDestinationIsRejected() {
        #expect(throws: BudgetStoreError.missingTransferDestination) {
            try BudgetStore.plan(for: form(type: .transfer, transferToAccountId: nil))
        }
    }

    @Test func unparseableAmountIsRejected() {
        #expect(throws: BudgetStoreError.invalidAmount) {
            try BudgetStore.plan(for: form(amount: "not a number"))
        }
    }

    // MARK: - Payee resolution (find-or-create)

    @Test func emptyPayeeNameClearsThePayee() async throws {
        let store = BudgetStore.previewInstance()
        let original = transaction(payeeId: "p-1", payeeName: "Grocer")
        let resolved = try await store.resolvePayeeId(name: "", editing: original)
        #expect(resolved == nil)
    }

    @Test func unchangedPayeeNameKeepsTheOriginalPayee() async throws {
        // No payees seeded and no sync client: any find-or-create attempt
        // would throw, so success proves the original id is reused directly.
        let store = BudgetStore.previewInstance()
        let original = transaction(payeeId: "p-1", payeeName: "Grocer")
        let resolved = try await store.resolvePayeeId(name: "Grocer", editing: original)
        #expect(resolved == "p-1")
    }

    @Test func existingPayeeIsFoundCaseInsensitively() async throws {
        let store = BudgetStore.previewInstance()
        store.payees = [payee(id: "p-joe", name: "Trader Joe's")]
        let resolved = try await store.resolvePayeeId(name: "TRADER JOE'S", editing: nil)
        #expect(resolved == "p-joe")
        #expect(store.payees.count == 1) // matched, not created
    }

    @Test func newPayeeNameTriggersCreation() async {
        // The preview store has no sync client, so the create path surfaces
        // as payeeCreationFailed — proving the name missed the find path.
        let store = BudgetStore.previewInstance()
        store.payees = [payee(id: "p-joe", name: "Trader Joe's")]
        await #expect(throws: BudgetStoreError.payeeCreationFailed("Sync not configured")) {
            _ = try await store.resolvePayeeId(name: "Whole Foods", editing: nil)
        }
    }

    @Test func findOrCreatePayeeReturnsExistingMatch() async throws {
        let store = BudgetStore.previewInstance()
        store.payees = [payee(id: "p-1", name: "Bakery"), payee(id: "p-2", name: "Butcher")]
        let found = try await store.findOrCreatePayee(name: "bakery")
        #expect(found.id == "p-1")
        #expect(store.payees.count == 2)
    }

    // MARK: - End-to-end save (create and edit)

    @Test func savingANewTransactionPersistsRowAndReturnsCreatedID() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        let id = try await store.saveTransaction(
            form(type: .expense, amount: "10.50", payeeName: "Trader Joe's")
        )

        let returnedID = try #require(id)
        let rows = try transactionRows(path: path)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["id"] == returnedID)
        #expect(row["acct"] == "acct-1")
        #expect(row["amount"] == -1050)
        // New transactions record the typed payee name as imported_description
        #expect(row["imported_description"] == "Trader Joe's")
        // The payee was created and linked
        let createdPayee = try #require(store.payees.first { $0.name == "Trader Joe's" })
        #expect(row["description"] == createdPayee.id)
        #expect(row["tombstone"] == 0)
    }

    @Test func ruleCategoryOnlyReplacesSuggestedCategory() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.payees = [payee(id: "payee-amazon", name: "Amazon")]
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT INTO payees (id, name) VALUES ('payee-amazon', 'Amazon')"
            )
            try db.execute(sql: """
            INSERT INTO rules (id, conditions_op, conditions, actions)
            VALUES ('amazon-category', 'and',
                '[{"op":"is","field":"description","value":"payee-amazon"}]',
                '[{"op":"set","field":"category","value":"cat-clothing"}]')
            """)
        }

        let explicitId = try #require(try await store.saveTransaction(
            form(
                payeeName: "Amazon",
                categoryId: "cat-groceries",
                categoryIsExplicit: true
            )
        ))
        let explicitNilId = try #require(try await store.saveTransaction(
            form(
                payeeName: "Amazon",
                categoryId: nil,
                categoryIsExplicit: true
            )
        ))
        let suggestedId = try #require(try await store.saveTransaction(
            form(payeeName: "Amazon", categoryId: "cat-groceries")
        ))

        let rows = try transactionRows(path: path)
        let explicitRow = try #require(rows.first { $0["id"] == explicitId })
        let explicitNilRow = try #require(rows.first { $0["id"] == explicitNilId })
        let suggestedRow = try #require(rows.first { $0["id"] == suggestedId })
        #expect(explicitRow["category"] == "cat-groceries")
        #expect(explicitNilRow["category"] == nil)
        #expect(suggestedRow["category"] == "cat-clothing")
    }

    @Test func automaticCategoryShowsRuleResultInsteadOfPayeeHistory() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.payees = [payee(id: "payee-cafe", name: "Cafe")]
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT INTO payees (id, name) VALUES ('payee-cafe', 'Cafe')"
            )
            try db.execute(sql: """
            INSERT INTO transactions
                (id, acct, category, amount, description, date, tombstone)
            VALUES
                ('previous-cafe', 'acct-1', 'cat-gifts', -500,
                 'payee-cafe', 20260913, 0)
            """)
            try db.execute(sql: """
            INSERT INTO rules (id, conditions_op, conditions, actions)
            VALUES ('cafe-category', 'and',
                '[{"op":"is","field":"description","value":"payee-cafe"}]',
                '[{"op":"set","field":"category","value":"cat-dining"}]')
            """)
        }

        let preview = try await store.automaticCategoryPreview(
            for: form(payeeName: "Cafe")
        )
        let historyOnly = try await store.automaticCategoryPreview(
            for: form(payeeName: "Cafe"),
            applyRules: false
        )

        #expect(preview.sourceCategoryId == "cat-gifts")
        #expect(preview.resultCategoryId == "cat-dining")
        #expect(historyOnly.resultCategoryId == "cat-gifts")
    }

    @Test func payeeHistoryOffSkipsHistoryButKeepsRules() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        let key = "suggestCategoryFromPayeeHistory"
        let original = UserDefaults.standard.object(forKey: key)
        defer { restoreUserDefault(key, to: original) }
        store.payees = [
            payee(id: "payee-cafe", name: "Cafe"),
            payee(id: "payee-shop", name: "Shop"),
        ]
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO payees (id, name) VALUES ('payee-cafe', 'Cafe'), ('payee-shop', 'Shop')
            """)
            try db.execute(sql: """
            INSERT INTO transactions
                (id, acct, category, amount, description, date, tombstone)
            VALUES
                ('previous-cafe', 'acct-1', 'cat-gifts', -500, 'payee-cafe', 20260913, 0),
                ('previous-shop', 'acct-1', 'cat-gifts', -500, 'payee-shop', 20260913, 0)
            """)
            try db.execute(sql: """
            INSERT INTO rules (id, conditions_op, conditions, actions)
            VALUES ('cafe-category', 'and',
                '[{"op":"is","field":"description","value":"payee-cafe"}]',
                '[{"op":"set","field":"category","value":"cat-dining"}]')
            """)
        }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name, offbudget) VALUES ('acct-1', 'Checking', 0);
            INSERT INTO payee_mapping (id, targetId) VALUES ('payee-shop', 'payee-shop');
            INSERT INTO transactions (id, acct, category, amount, description, date)
            VALUES ('another-shop', 'acct-1', 'cat-gifts', -700, 'payee-shop', 20260914);
            """)
        }
        store.accounts = [Account(id: "acct-1", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)]
        let categories = ["cat-dining", "cat-gifts"].map {
            Category(id: $0, name: $0, groupId: "g", isIncome: false, hidden: false, sortOrder: 0)
        }
        store.categoryGroups = [CategoryGroup(id: "g", name: "Expenses", isIncome: false, hidden: false, sortOrder: 0, categories: categories)]
        let shop = transaction(payeeId: "payee-shop", payeeName: "Shop")
        let cafe = transaction(payeeId: "payee-cafe", payeeName: "Cafe")
        store.suggestCategoryFromPayeeHistory = true
        #expect(await store.categorySuggestions(for: [shop])[shop.id]?.id == "cat-gifts")
        store.suggestCategoryFromPayeeHistory = false
        #expect(await store.categorySuggestions(for: [shop]).isEmpty)
        #expect(await store.categorySuggestions(for: [cafe])[cafe.id]?.id == "cat-dining")

        let ruled = try await store.automaticCategoryPreview(for: form(payeeName: "Cafe"))
        let unruled = try await store.automaticCategoryPreview(for: form(payeeName: "Shop"))

        #expect(ruled.sourceCategoryId == nil)
        #expect(ruled.resultCategoryId == "cat-dining")
        #expect(unruled.resultCategoryId == nil)

        // A restored budget has local history but no sync client to prepare rules.
        store.configureForTesting(database: database, syncClient: nil)
        #expect(await store.categorySuggestions(for: [shop]).isEmpty)
        store.suggestCategoryFromPayeeHistory = true
        #expect(await store.categorySuggestions(for: [shop])[shop.id]?.id == "cat-gifts")
    }

    @Test func automaticCategoryPreviewDoesNotChangeTheSaveRuleInput() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.payees = [payee(id: "payee-cafe", name: "Cafe")]
        try await database.dbQueueForTesting.write { db in
            try db.execute(
                sql: "INSERT INTO payees (id, name) VALUES ('payee-cafe', 'Cafe')"
            )
            try db.execute(sql: """
            INSERT INTO transactions
                (id, acct, category, amount, description, date, tombstone)
            VALUES
                ('previous-cafe', 'acct-1', 'cat-gifts', -500,
                 'payee-cafe', 20260913, 0)
            """)
            try db.execute(sql: """
            INSERT INTO rules (id, conditions_op, conditions, actions)
            VALUES ('cafe-category', 'and',
                '[{"op":"is","field":"description","value":"payee-cafe"},
                  {"op":"is","field":"category","value":"cat-gifts"}]',
                '[{"op":"set","field":"category","value":"cat-dining"},
                  {"op":"set","field":"notes","value":"rule-ran"}]')
            """)
        }

        let preview = try await store.automaticCategoryPreview(
            for: form(payeeName: "Cafe")
        )
        var savedForm = form(payeeName: "Cafe", categoryId: preview.resultCategoryId)
        savedForm.automaticCategoryPreview = preview
        let savedId = try #require(try await store.saveTransaction(
            savedForm
        ))

        let row = try #require(try transactionRows(path: path).first { $0["id"] == savedId })
        #expect(row["category"] == "cat-dining")
        #expect(row["notes"] as String? == "rule-ran")
    }

    @Test func editingATransactionReturnsNoCreatedID() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        let original = transaction(payeeId: nil, payeeName: nil)
        try database.insertTransaction(original)

        let id = try await store.saveTransaction(
            form(type: .expense, amount: "10.50", payeeName: "Updated"),
            editing: original
        )
        #expect(id == nil)
    }

    @Test func savingANewOffBudgetTransactionDropsCategoriesAndSplits() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-1", name: "Brokerage", type: .investment,
                    offBudget: true, closed: false, sortOrder: 0, balance: 0),
        ]
        var offBudgetForm = form(amount: "10.50")
        offBudgetForm.categoryId = "cat-food"
        offBudgetForm.splits = [
            .init(categoryId: "cat-food", amount: "5.25"),
            .init(categoryId: "cat-fun", amount: "5.25"),
        ]

        try await store.saveTransaction(offBudgetForm)

        let rows = try transactionRows(path: path)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["category"] == nil)
        #expect(row["isParent"] == 0)
    }

    @Test func editingAnOffBudgetTransactionDropsCategoriesAndSplits() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-1", name: "Brokerage", type: .investment,
                    offBudget: true, closed: false, sortOrder: 0, balance: 0),
        ]
        var original = transaction(payeeId: nil, payeeName: nil)
        original.categoryId = "cat-food"
        try database.insertTransaction(original)
        var edit = form()
        edit.categoryId = "cat-food"
        edit.splits = [
            .init(categoryId: "cat-food", amount: "5.25"),
            .init(categoryId: "cat-fun", amount: "5.25"),
        ]

        try await store.saveTransaction(edit, editing: original)

        let rows = try transactionRows(path: path)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["category"] == nil)
        #expect(row["isParent"] == 0)
    }

    /// A new transfer's category survives only on the on-budget leg of an
    /// on/off-budget pair, as Actual's `clearCategory` does (GH #561).
    private func saveNewTransfer(toOffBudget: Bool) async throws -> [Row] {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        store.accounts = [
            Account(id: "acct-1", name: "Checking", type: .checking,
                    offBudget: false, closed: false, sortOrder: 0, balance: 0),
            Account(id: "acct-2", name: "Other", type: .investment,
                    offBudget: toOffBudget, closed: false, sortOrder: 1, balance: 0),
        ]
        store.payees = [
            Payee(id: "payee-1", name: "", transferAccountId: "acct-1", tombstone: false),
            Payee(id: "payee-2", name: "", transferAccountId: "acct-2", tombstone: false),
        ]

        try await store.saveTransaction(
            form(type: .transfer, amount: "25.00", transferToAccountId: "acct-2", categoryId: "cat-food")
        )
        return try transactionRows(path: path)
    }

    @Test func newOnBudgetTransferDropsCategory() async throws {
        let rows = try await saveNewTransfer(toOffBudget: false)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0["category"] as String? == nil })
    }

    @Test func newTransferOffBudgetKeepsCategoryOnOnBudgetLeg() async throws {
        let rows = try await saveNewTransfer(toOffBudget: true)
        #expect(rows.count == 2)
        let source = try #require(rows.first { $0["acct"] as String == "acct-1" })
        let target = try #require(rows.first { $0["acct"] as String == "acct-2" })
        #expect(source["category"] == "cat-food")
        #expect(target["category"] as String? == nil)
    }

    @Test func categoryHiddenByATransferRoundTripSurvivesTheEdit() async throws {
        // The form keeps a pick while an on-budget transfer hides it, so
        // Expense → Transfer → Expense on an edit still carries the category
        // and must not write null over it (GH #561). The same form saved as
        // an on-budget transfer drops it — newOnBudgetTransferDropsCategory.
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        var original = transaction(payeeId: nil, payeeName: nil)
        original.categoryId = "cat-food"
        try database.insertTransaction(original)

        try await store.saveTransaction(form(amount: "7.25", categoryId: "cat-food"), editing: original)

        let row = try #require(try transactionRows(path: path).first)
        #expect(row["amount"] == -725)
        #expect(row["category"] == "cat-food")
    }

    @Test func editingATransactionPreservesImportedPayeeAndCarriedFields() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        // Seed an existing transaction the way a bank import would leave it:
        // reconciled, linked to a transfer leg, with an imported payee memo.
        var original = transaction(payeeId: "p-1", payeeName: "Grocer")
        original.reconciled = true
        original.transferId = "leg-2"
        original.importedPayee = "RAW BANK MEMO"
        try database.insertTransaction(original)
        let seeded = try #require(try transactionRows(path: path).first)
        let seededSortOrder: Double = try #require(seeded["sort_order"])
        original.sortOrder = seededSortOrder

        // Edit: change the amount, keep the payee name unchanged.
        var edit = form(type: .expense, amount: "7.25", payeeName: "Grocer")
        edit.notes = "edited"
        try await store.saveTransaction(edit, editing: original)

        let rows = try transactionRows(path: path)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["amount"] == -725)
        #expect(row["notes"] == "edited")
        // Edits must not rewrite the imported payee memo
        #expect(row["imported_description"] == "RAW BANK MEMO")
        // Carried-over fields survive the edit
        #expect(row["reconciled"] == 1)
        #expect(row["transferred_id"] == "leg-2")
        #expect(row["sort_order"] == seededSortOrder)
        #expect(row["description"] == "p-1")
    }

    @Test func editingASplitParentIntoATransferIsRejectedAndLeavesOriginalIntact() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + [TestSchema.rules])
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)

        // An ordinary row converts in place (GH #259, covered in
        // BudgetStoreConvertToTransferTests), but a split parent's amount is
        // its children's sum — pairing it would orphan them (actios-7u6).
        var original = transaction(payeeId: "p-1", payeeName: "Grocer")
        original.isParent = true
        try database.insertTransaction(original)

        var edit = form(type: .transfer, amount: "25.00", transferToAccountId: "acct-2")
        edit.payeeName = "Grocer"
        await #expect(throws: BudgetStoreError.cannotConvertToTransfer) {
            try await store.saveTransaction(edit, editing: original)
        }

        // No new transfer legs created; the original row is untouched.
        let rows = try transactionRows(path: path)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row["id"] == "tx-1")
        #expect(row["amount"] == -500)
        #expect(row["tombstone"] == 0)
    }

    // MARK: - YYYYMMDD encoding

    @Test func yyyymmddRoundTripsThroughDate() {
        let encoded = 20_251_209
        let decoded = Transaction.date(fromYYYYMMDD: encoded)
        #expect(Transaction.yyyymmdd(from: decoded) == encoded)
    }
}
