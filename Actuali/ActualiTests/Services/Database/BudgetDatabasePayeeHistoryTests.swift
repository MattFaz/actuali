import Foundation
import Testing
@testable import Actuali

struct BudgetDatabasePayeeHistoryTests {
    @Test func payeeHistoryExcludesChildrenWithoutLiveParents() async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core + ["""
        INSERT INTO transactions (id, acct, description, amount, date, isParent, isChild, parent_id, tombstone) VALUES
            ('deleted', 'a', 'shop', -500, 20261201, 1, 0, NULL, 1),
            ('inherited', 'a', NULL, -500, 20261201, 0, 1, 'deleted', 0),
            ('orphan', 'a', 'shop', -600, 20261202, 0, 1, 'missing', 0),
            ('live', 'a', 'shop', -700, 20261203, 0, 0, NULL, 0);
        """])
        defer { cleanup(path) }
        let rows = try await database.fetchTransactions(payeeIds: ["shop"])
        #expect(rows.map(\.id) == ["live"])
    }
}
