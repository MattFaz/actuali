import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetDatabasePreferenceRowsTests {
    @Test func returnsRowsUnderThePrefixAndKeepsClearedOnes() async throws {
        let (db, url) = try await makeTestDatabase(TestSchema.preferences)
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: ["actuali:icon:category:a", #"{"icon":"emoji:🏠"}"#])
            try conn.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, NULL)", arguments: ["actuali:icon:category:b"])
            try conn.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: ["actuali:icon:account:a", "{}"])
            try conn.execute(sql: "INSERT INTO preferences (id, value) VALUES (?, ?)", arguments: ["defaultCurrencyCode", "USD"])
        }
        let rows = try await db.fetchPreferenceRows(prefix: SyncedIcon.categoryPrefix)
        #expect(rows.count == 2)
        #expect(rows["a"] == .some(#"{"icon":"emoji:🏠"}"#))
        #expect(rows["b"] == .some(nil))
        #expect(rows["c"] == nil)
    }
}
