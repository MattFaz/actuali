import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetDatabaseCategoryHistoryTests {
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(TestSchema.transactions)
    }

    @Test func returnsNilWhenNoTransactionsForPayee() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == nil)
    }

    @Test func returnsCategoryFromMostRecentTransaction() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-1', 'cat-old',    20240101, 1.0, 0),
                    ('t2', 'payee-1', 'cat-recent', 20240501, 2.0, 0);
            """)
        }
        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == "cat-recent")
    }

    @Test func tiebreaksBySortOrderWhenSameDate() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-1', 'cat-lower',  20240501, 1.0, 0),
                    ('t2', 'payee-1', 'cat-higher', 20240501, 2.0, 0);
            """)
        }
        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == "cat-higher")
    }

    @Test func skipsTombstonedTransactions() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-1', 'cat-old',     20240101, 1.0, 0),
                    ('t2', 'payee-1', 'cat-deleted', 20240501, 2.0, 1);
            """)
        }
        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == "cat-old")
    }

    @Test func skipsTransactionsWithNilCategory() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-1', 'cat-old', 20240101, 1.0, 0),
                    ('t2', 'payee-1', NULL,      20240501, 2.0, 0);
            """)
        }
        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == "cat-old")
    }

    @Test func filtersByPayeeId() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-2', 'cat-other', 20240601, 1.0, 0),
                    ('t2', 'payee-1', 'cat-mine',  20240501, 1.0, 0);
            """)
        }
        #expect(try await db.mostRecentCategoryId(forPayeeId: "payee-1") == "cat-mine")
    }

    @Test func recentCategoriesComeNewestFirstEachOnce() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, description, category, date, sort_order, tombstone) VALUES
                    ('t1', 'payee-1', 'cat-a',       20240101, 1.0, 0),
                    ('t2', 'payee-2', 'cat-b',       20240301, 1.0, 0),
                    ('t3', 'payee-1', 'cat-a',       20240501, 1.0, 0),
                    ('t4', 'payee-3', 'cat-c',       20240201, 1.0, 0),
                    ('t5', 'payee-3', NULL,          20240601, 1.0, 0),
                    ('t6', 'payee-3', 'cat-deleted', 20240701, 1.0, 1);
            """)
        }
        #expect(try await db.recentCategoryIds(limit: 10) == ["cat-a", "cat-b", "cat-c"])
        #expect(try await db.recentCategoryIds(limit: 2) == ["cat-a", "cat-b"])
    }
}
