import Foundation
import GRDB
import Testing
@testable import Actuali

/// Saving, editing, reordering and deleting Insights reports through the store.
@Suite(.serialized) @MainActor
struct BudgetStoreSavedReportsTests {
    private func withStore(
        rows: [String: String] = [:], _ body: (BudgetStore, DatabaseQueue) async throws -> Void
    ) async throws {
        let (store, manager, root) = makeFileBackedStore()
        let budgetId = "budget-\(UUID().uuidString)"
        let previousBudgetId = UserDefaults.standard.object(forKey: "currentBudgetId")
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.set(previousBudgetId, forKey: "currentBudgetId")
        }
        try seedBudget(id: budgetId, in: manager)
        let queue = try DatabaseQueue(path: manager.databasePath(for: budgetId).path)
        try await queue.write { db in
            for (id, value) in rows {
                try db.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: [id, value])
            }
        }
        store.currentBudgetId = budgetId
        await store.loadLocalBudget(budgetId)
        try await body(store, queue)
    }

    /// The rows written to the sync log, in order.
    private func written(_ queue: DatabaseQueue) async throws -> [String] {
        try await queue.read { db in
            try String.fetchAll(db, sql: """
            SELECT "row" FROM messages_crdt WHERE "row" LIKE 'actuali:report%' ORDER BY timestamp
            """)
        }
    }

    @Test func reportsAreSavedEditedMovedAndDeletedAsSyncedRows() async throws {
        try await withStore { store, queue in
            #expect(try await store.fetchInsightsReports() == SavedReportList())
            #expect(try await written(queue).isEmpty)

            var first = SavedReport(id: "z", type: .spending, name: "Dining", comparePrevious: true)
            let second = SavedReport(id: "a", type: .netWorth)
            try await store.saveInsightsReport(first)
            try await store.saveInsightsReport(second)
            // A new report goes last, whatever its id.
            #expect(try await store.fetchInsightsReports().reports == [first, second])
            #expect(try await written(queue)
                == ["actuali:report:z", "actuali:report_layout", "actuali:report:a", "actuali:report_layout"])

            first.name = "Eating out"
            try await store.saveInsightsReport(first)
            try await store.saveInsightsReport(first)
            #expect(try await store.fetchInsightsReports().reports == [first, second])
            #expect(try await written(queue).count == 5, "an unchanged report was written again")

            try await store.moveInsightsReport(id: "a", up: true)
            #expect(try await store.fetchInsightsReports().reports == [second, first])
            try await store.moveInsightsReport(id: "a", up: true)
            #expect(try await written(queue).count == 6, "a report already first was moved")

            try await store.deleteInsightsReport(id: "a")
            #expect(try await store.fetchInsightsReports().reports == [first])
            let row = try await queue.read { db in
                try Row.fetchOne(db, sql: "SELECT value FROM preferences WHERE id = 'actuali:report:a'").map { $0["value"] as String? }
            }
            #expect(row == .some(nil), "a delete keeps a null row, so it syncs")
        }
    }

    @Test func aLayoutInAnUnknownVersionIsKeptWhenAReportIsAdded() async throws {
        let layout = #"{"v":2,"grid":[]}"#
        try await withStore(rows: ["actuali:report_layout": layout]) { store, queue in
            try await store.saveInsightsReport(SavedReport(id: "r", type: .cashFlow))
            let list = try await store.fetchInsightsReports()
            #expect(list.reports.map(\.id) == ["r"])
            #expect(!list.canReorder)
            let stored = try await queue.read { db in
                try String.fetchOne(db, sql: "SELECT value FROM preferences WHERE id = 'actuali:report_layout'")
            }
            #expect(stored == layout)
        }
    }
}
