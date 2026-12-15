import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetStoreScheduleLoadingTests {
    private func populatedDatabase() async throws -> (BudgetDatabase, URL) {
        let (database, url) = try await makeTestDatabase(TestSchema.core + [
            TestSchema.preferences, TestSchema.rules, TestSchema.schedules, TestSchema.schedulesNextDate,
        ])
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "ALTER TABLE schedules ADD COLUMN sort_order REAL")
            try db.execute(sql: "INSERT INTO accounts (id, name) VALUES ('a', 'Checking')")
            try db.execute(sql: "INSERT INTO rules (id, conditions, actions) VALUES ('r', ?, '[]')", arguments: [
                #"[{"op":"is","field":"account","value":"a"},{"op":"is","field":"amount","value":-100}]"#,
            ])
            try db.execute(sql: "INSERT INTO schedules (id, rule, name) VALUES ('s', 'r', 'Rent')")
            try db.execute(sql: "INSERT INTO schedules_next_date (id, schedule_id, local_next_date, base_next_date) VALUES ('nd', 's', ?, ?)",
                           arguments: [DayDate.today().yyyymmdd, DayDate.today().yyyymmdd])
        }
        return (database, url)
    }

    @Test(arguments: [false, true])
    func failedLoadDropsSnapshotAndRecoveryClearsError(refresh: Bool) async throws {
        let (database, url) = try await populatedDatabase()
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        await store.loadSchedules()
        #expect(store.schedules.map(\.id) == ["s"])
        #expect(store.scheduleStatuses["s"] == .due)
        #expect(store.schedulesLoaded)
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "ALTER TABLE schedules_next_date RENAME COLUMN local_next_date TO broken_date")
        }
        if refresh {
            await store.sync()
        } else {
            await store.loadSchedules()
        }
        #expect(store.schedules.isEmpty)
        #expect(store.scheduleStatuses.isEmpty)
        #expect(store.schedulePaymentDates.isEmpty)
        #expect(store.schedulesLoaded)
        #expect(store.scheduleLoadError != nil)
        #expect(throws: LLMError.unavailable(String(localized: "Could not load reports"))) {
            try store.reportBills(today: .today())
        }
        let source = AIReport(currency: "AUD", period: "2026-01", current: [], previous: [])
        let review = try await store.aiReport(source, access: .init(feature: .monthlyReview), month: "2026-01",
                                              today: .today(), transactions: [])
        #expect(review.payments.isEmpty)
        #expect(review.period == source.period)
        await #expect(throws: LLMError.unavailable(String(localized: "Could not load reports"))) {
            try await store.aiReport(source, access: .init(feature: .askActuali), month: "2026-01",
                                     today: .today(), transactions: [])
        }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "ALTER TABLE schedules_next_date RENAME COLUMN broken_date TO local_next_date")
        }
        if refresh {
            await store.sync()
        } else {
            await store.loadSchedules()
        }
        #expect(store.schedules.map(\.id) == ["s"])
        #expect(store.scheduleLoadError == nil)
    }

    /// GH #904: a card payment booked on the card also shows in checking.
    @Test func transferScheduleShowsInvertedInTheOtherAccountsRegister() async throws {
        let (database, url) = try await makeTestDatabase(TestSchema.core + [
            TestSchema.preferences, TestSchema.rules, TestSchema.schedules, TestSchema.schedulesNextDate,
        ])
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: "ALTER TABLE schedules ADD COLUMN sort_order REAL")
            try db.execute(sql: "INSERT INTO accounts (id, name) VALUES ('checking', 'Checking'), ('card', 'Card')")
            try db.execute(sql: "INSERT INTO payees (id, transfer_acct) VALUES ('to-checking', 'checking')")
            try db.execute(sql: "INSERT INTO payee_mapping (id, targetId) VALUES ('to-checking', 'to-checking')")
            try db.execute(sql: "INSERT INTO rules (id, conditions, actions) VALUES ('r', ?, '[]')", arguments: [
                #"[{"op":"is","field":"account","value":"card"},{"op":"is","field":"payee","value":"to-checking"},{"op":"is","field":"amount","value":300}]"#,
            ])
            try db.execute(sql: "INSERT INTO schedules (id, rule, name) VALUES ('s', 'r', 'Card payment')")
            try db.execute(sql: "INSERT INTO schedules_next_date (id, schedule_id, local_next_date, base_next_date) VALUES ('nd', 's', ?, ?)",
                           arguments: [DayDate.today().yyyymmdd, DayDate.today().yyyymmdd])
        }
        let store = try await makeTestStore(database: database)
        store.accounts = try await database.fetchAccounts()
        store.payees = try await database.fetchPayees()
        await store.loadSchedules()

        let checking = store.upcomingRegisterEntries(accountId: "checking")
        #expect(checking.map(\.schedule.id) == ["s"])
        #expect(checking.map(\.invertedInto) == ["checking"])
        #expect(checking.map(\.runningBalance) == [-300])

        let card = store.upcomingRegisterEntries(accountId: "card")
        #expect(card.map(\.invertedInto) == [nil])
        #expect(card.map(\.runningBalance) == [300])
    }

    @Test func changingDatabaseClearsAllScheduleState() async throws {
        let (database, url) = try await populatedDatabase()
        defer { cleanup(url) }
        let store = try await makeTestStore(database: database)
        await store.loadSchedules()
        #expect(!store.schedules.isEmpty)
        store.closeDatabaseForTesting()
        #expect(store.schedules.isEmpty)
        #expect(store.scheduleStatuses.isEmpty)
        #expect(store.schedulePaymentDates.isEmpty)
        #expect(!store.schedulesLoaded)
        #expect(store.scheduleLoadError == nil)
        await store.loadSchedules()
        #expect(store.schedulesLoaded)
        #expect(store.schedules.isEmpty)
        #expect(store.scheduleLoadError == nil)
    }
}
