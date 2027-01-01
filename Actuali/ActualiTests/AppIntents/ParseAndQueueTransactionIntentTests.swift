import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct ParseAndQueueTransactionIntentTests {
    private let appBundle = Bundle(identifier: "com.mfazz.ActualiOS")!

    @Test func formatsAmountWithLocaleAndTwoFractionalDigits() {
        let dialog = ParseAndQueueTransactionIntent.dialogText(
            amount: 12.5,
            payee: "Cafe",
            locale: Locale(identifier: "fr_FR"), bundle: appBundle
        )
        #expect(dialog == "12,50 chez Cafe a été mis en attente pour vérification")
    }

    @Test func formatsUnknownPayeeUsingTheRequestedLocale() {
        let dialog = ParseAndQueueTransactionIntent.dialogText(
            amount: nil,
            payee: nil,
            locale: Locale(identifier: "en_US"), bundle: appBundle
        )
        #expect(dialog == "Queued ? at Unknown for review")
    }

    private func makeOnDiskBudget() throws -> String {
        let budgetId = "test-parse-queue-\(UUID().uuidString)"
        let directory = BudgetFileManager.shared.budgetDirectory(for: budgetId)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let queue = try DatabaseQueue(path: BudgetFileManager.shared.databasePath(for: budgetId).path)
        try queue.write { database in
            try database.execute(sql: """
            CREATE TABLE accounts (
                id TEXT PRIMARY KEY,
                name TEXT,
                type TEXT,
                offbudget INTEGER DEFAULT 0,
                closed INTEGER DEFAULT 0,
                sort_order REAL,
                tombstone INTEGER DEFAULT 0
            );
            """)
        }
        return budgetId
    }

    @Test func coldStartQueuesConfiguredBudgetIdentity() async throws {
        let budgetId = try makeOnDiskBudget()
        defer { try? BudgetFileManager.shared.deleteBudget(budgetId) }

        let budgetStore = BudgetStore.previewInstance()
        budgetStore.currentBudgetId = budgetId
        let pendingStore = PendingImportStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-imports-\(UUID().uuidString).json")
        )

        let pending = try await ParseAndQueueTransactionIntent.queue(
            text: "Paid $12.50 at Cafe",
            store: budgetStore,
            pendingImportStore: pendingStore
        )

        #expect(pending.originBudgetId == budgetId)
        #expect(pendingStore.imports.count == 1)
    }

    @Test func sharedConfirmationQueuesOnlyTransactionFields() async throws {
        let budgetId = try makeOnDiskBudget()
        defer { try? BudgetFileManager.shared.deleteBudget(budgetId) }
        let store = BudgetStore.previewInstance()
        store.currentBudgetId = budgetId
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let pendingStore = PendingImportStore(fileURL: url)

        let item = try await ParseAndQueueTransactionIntent.queue(
            text: "Booking ZX5821\nHotel: Bay Inn\nTotal: USD 45.25",
            confirmation: true,
            store: store,
            pendingImportStore: pendingStore
        )

        #expect(pendingStore.imports.map(\.id) == [item.id])
        #expect(item.originBudgetId == budgetId)
        #expect(item.amount == 45.25)
        #expect(item.payee == "Bay Inn")
        let saved = try String(contentsOf: url, encoding: .utf8)
        #expect(!saved.contains("ZX5821"))
    }

    @Test func readinessFailureIsSurfacedWithoutQueuing() async throws {
        let budgetStore = BudgetStore.previewInstance()
        budgetStore.currentBudgetId = "missing-\(UUID().uuidString)"
        let pendingStore = PendingImportStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-imports-\(UUID().uuidString).json")
        )

        await #expect(throws: LogTransactionError.self) {
            try await ParseAndQueueTransactionIntent.queue(
                text: "Paid $12.50 at Cafe",
                store: budgetStore,
                pendingImportStore: pendingStore
            )
        }

        #expect(pendingStore.imports.isEmpty)
    }

    @Test func messageIntentSkipsBeforeBudgetReadinessWithoutThrowing() async throws {
        let suiteName = "MessageIntentTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = MessageImportFilterSettings(defaults: defaults)
        settings.excludeTerms = ["promo"]
        let budgetStore = BudgetStore.previewInstance()
        budgetStore.currentBudgetId = "missing-\(UUID().uuidString)"
        let pendingStore = PendingImportStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-imports-\(UUID().uuidString).json")
        )

        let noiseOutcome = try await ImportTransactionMessageIntent.queueIfTransaction(
            text: "ok see you soon",
            settings: settings,
            store: budgetStore,
            pendingImportStore: pendingStore
        )
        guard case .skipped(.notTransaction) = noiseOutcome else {
            Issue.record("Expected noise message to be skipped as notTransaction")
            return
        }

        let excludedOutcome = try await ImportTransactionMessageIntent.queueIfTransaction(
            text: "INR 500 promo cashback offer",
            settings: settings,
            store: budgetStore,
            pendingImportStore: pendingStore
        )
        guard case .skipped(.excludedTerm) = excludedOutcome else {
            Issue.record("Expected excluded message to be skipped as excludedTerm")
            return
        }
        #expect(pendingStore.imports.isEmpty)
    }

    @Test func messageIntentQueuesIdenticalTransactionsWithoutDropping() async throws {
        let budgetId = try makeOnDiskBudget()
        defer { try? BudgetFileManager.shared.deleteBudget(budgetId) }

        let suiteName = "MessageIntentDupTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = MessageImportFilterSettings(defaults: defaults)
        let budgetStore = BudgetStore.previewInstance()
        budgetStore.currentBudgetId = budgetId
        let pendingStore = PendingImportStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("pending-imports-\(UUID().uuidString).json")
        )
        let sms = "Card ending 4321: $5.00 at Coffee Shop"

        let first = try await ImportTransactionMessageIntent.queueIfTransaction(
            text: sms,
            settings: settings,
            store: budgetStore,
            pendingImportStore: pendingStore
        )
        let second = try await ImportTransactionMessageIntent.queueIfTransaction(
            text: sms,
            settings: settings,
            store: budgetStore,
            pendingImportStore: pendingStore
        )

        guard case .queued = first, case .queued = second else {
            Issue.record("Expected both identical transaction messages to be queued")
            return
        }
        #expect(pendingStore.imports.count == 2)
    }

    @Test func messageIntentFormatsSkippedDialogsInRequestedLocale() {
        #expect(
            ImportTransactionMessageIntent.skippedDialogText(
                for: .notTransaction,
                locale: Locale(identifier: "en_US"),
                bundle: appBundle
            ) == "Skipped — not a transaction"
        )
        #expect(
            ImportTransactionMessageIntent.skippedDialogText(
                for: .excludedTerm,
                locale: Locale(identifier: "fr_FR"),
                bundle: appBundle
            ) == "Ignoré — exclu par le filtre"
        )
        #expect(
            ImportTransactionMessageIntent.skippedDialogText(
                for: .missingIncludeTerm,
                locale: Locale(identifier: "en_US"),
                bundle: appBundle
            ) == "Skipped — no include term matched"
        )
    }
}
