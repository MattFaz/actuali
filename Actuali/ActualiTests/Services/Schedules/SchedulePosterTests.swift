import Foundation
import GRDB
import Synchronization
import Testing
@testable import Actuali

/// Recording fake for SchedulePostingActions. Mirrors the real SyncClient's
/// observable side effects on the local DB: create operations insert their
/// transaction rows (so the poster's hasTransaction dedup guard sees them,
/// same as production) and advanceScheduleNextDate applies the local_next_date
/// override to the schedules_next_date row.
private final class RecordingActions: SchedulePostingActions {
    let database: BudgetDatabase

    /// All mutable recording state is guarded by a Mutex so the fake is
    /// Sendable and can be shared between the test (@MainActor) and the
    /// SchedulePoster actor, mirroring how the production conformer (the
    /// SyncClient actor) is itself Sendable.
    private struct State {
        var created: [Transaction] = []
        var advances: [(rowId: String, newNextDate: Int, baseTs: Int64?)] = []
        /// Schedule ids whose createTransaction should throw (schedule-level error).
        var failingScheduleIds: Set<String> = []
        /// Runs once, before the next create's write — the network round-trip
        /// — so the concurrency test can hold a pass mid-flight.
        var beforeNextCreate: (@Sendable () async -> Void)?
        /// The same for the next advance.
        var beforeNextAdvance: (@Sendable () async -> Void)?
    }

    private let state = Mutex(State())

    var created: [Transaction] {
        state.withLock { $0.created }
    }

    var advances: [(rowId: String, newNextDate: Int, baseTs: Int64?)] {
        state.withLock { $0.advances }
    }

    var failingScheduleIds: Set<String> {
        get { state.withLock { $0.failingScheduleIds } }
        set { state.withLock { $0.failingScheduleIds = newValue } }
    }

    var beforeNextCreate: (@Sendable () async -> Void)? {
        get { state.withLock { $0.beforeNextCreate } }
        set { state.withLock { $0.beforeNextCreate = newValue } }
    }

    var beforeNextAdvance: (@Sendable () async -> Void)? {
        get { state.withLock { $0.beforeNextAdvance } }
        set { state.withLock { $0.beforeNextAdvance = newValue } }
    }

    struct FakeError: Error {}

    init(database: BudgetDatabase) {
        self.database = database
    }

    func createTransaction(_ transaction: Transaction) async throws {
        if let schedule = transaction.schedule, failingScheduleIds.contains(schedule) {
            throw FakeError()
        }
        if let hook = state.withLock({ state in
            defer { state.beforeNextCreate = nil }
            return state.beforeNextCreate
        }) {
            await hook()
        }
        try await database.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO transactions (id, acct, date, amount, description, schedule, cleared, tombstone)
            VALUES (?, ?, ?, ?, ?, ?, ?, 0)
            """, arguments: [
                transaction.id, transaction.accountId, transaction.date,
                transaction.amount, transaction.payeeId, transaction.schedule,
                transaction.cleared ? 1 : 0,
            ])
        }
        state.withLock { $0.created.append(transaction) }
    }

    func createTransfer(source: Transaction, target: Transaction) async throws {
        if let schedule = source.schedule, failingScheduleIds.contains(schedule) {
            throw FakeError()
        }
        try await database.dbQueueForTesting.write { conn in
            for transaction in [source, target] {
                try conn.execute(sql: """
                INSERT INTO transactions
                    (id, acct, date, amount, description, transferred_id, schedule, cleared, tombstone)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
                """, arguments: [
                    transaction.id, transaction.accountId, transaction.date,
                    transaction.amount, transaction.payeeId, transaction.transferId,
                    transaction.schedule, transaction.cleared ? 1 : 0,
                ])
            }
        }
        state.withLock { $0.created.append(contentsOf: [source, target]) }
    }

    func advanceScheduleNextDate(nextDateRowId: String, newNextDate: Int, baseNextDateTs: Int64?) async throws {
        if let hook = state.withLock({ state in
            defer { state.beforeNextAdvance = nil }
            return state.beforeNextAdvance
        }) {
            await hook()
        }
        try await database.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            UPDATE schedules_next_date
            SET local_next_date = ?, local_next_date_ts = ?
            WHERE id = ?
            """, arguments: [newNextDate, baseNextDateTs, nextDateRowId])
        }
        state.withLock { $0.advances.append((rowId: nextDateRowId, newNextDate: newNextDate, baseTs: baseNextDateTs)) }
    }
}

private struct PostedTransactionRow: Sendable {
    let id: String
    let accountId: String
    let amount: Int
    let transferId: String?
    let schedule: String?
}

@MainActor
struct SchedulePosterTests {
    // MARK: - Fixtures

    private static let budgetId = "budget-1"
    /// Fixed "today" for every test: 2026-07-15 (an occurrence day of the
    /// monthly fixtures, which start 2026-01-15).
    private static let today = DayDate(yyyymmdd: 20_260_715)!

    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(
            TestSchema.core + [
                TestSchema.rules, TestSchema.schedules, TestSchema.schedulesNextDate,
                "INSERT INTO accounts (id, name) VALUES ('acct-1', 'Checking')",
                "INSERT INTO payee_mapping (id, targetId) VALUES ('payee-1', 'payee-1')",
            ]
        )
    }

    /// Also returns the random suite name so every test can
    /// `defer { defaults.removePersistentDomain(forName: suite) }` and not
    /// leave stray preference plists in the simulator container.
    private func makePoster(_ db: BudgetDatabase) -> (SchedulePoster, RecordingActions, UserDefaults, String) {
        let actions = RecordingActions(database: db)
        let suite = UUID().uuidString
        // UserDefaults isn't Sendable, so the poster gets its own instance and
        // the test keeps a separate one backed by the same suite (they share
        // the persistent domain) — avoids sending a shared reference into the
        // SchedulePoster actor.
        let poster = SchedulePoster(database: db, actions: actions, defaults: UserDefaults(suiteName: suite)!)
        let defaults = UserDefaults(suiteName: suite)!
        return (poster, actions, defaults, suite)
    }

    private static let monthlyDateJSON = """
    {"op":"is","field":"date","value":{"frequency":"monthly","start":"2026-01-15","interval":1}}
    """

    /// Inserts a postable schedule (rule + schedule + next-date row).
    /// Defaults: recurring monthly on the 15th, acct-1, payee-1, -1500.
    private func insertSchedule(
        _ db: BudgetDatabase,
        id: String = "sched-1",
        conditions: String? = nil,
        actions: String = "[]",
        nextDate: Int,
        nextDateTs: Int64? = 1000,
        postsTransaction: Bool = true,
        completed: Bool = false
    ) throws {
        let conditionsJSON = conditions ?? """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"payee-1"},
         {"op":"isapprox","field":"amount","value":-1500},
         \(Self.monthlyDateJSON)]
        """
        try db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO rules (id, stage, conditions_op, conditions, actions)
            VALUES (?, NULL, 'and', ?, ?)
            """, arguments: ["rule-\(id)", conditionsJSON, actions])
            try conn.execute(sql: """
            INSERT INTO schedules (id, rule, completed, posts_transaction, tombstone, name)
            VALUES (?, ?, ?, ?, 0, ?)
            """, arguments: [id, "rule-\(id)", completed, postsTransaction, "Schedule \(id)"])
            try conn.execute(sql: """
            INSERT INTO schedules_next_date
                (id, schedule_id, local_next_date, local_next_date_ts, base_next_date, base_next_date_ts)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: ["nd-\(id)", id, nextDate, nextDateTs, nextDate, nextDateTs])
        }
    }

    private func insertTransaction(
        _ db: BudgetDatabase, id: String, schedule: String, date: Int
    ) throws {
        try db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO transactions (id, acct, date, amount, schedule, tombstone)
            VALUES (?, 'acct-1', ?, -1500, ?, 0)
            """, arguments: [id, date, schedule])
        }
    }

    // MARK: - Posting

    @Test func transferSchedulePostsBothLinkedLegs() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('acct-2', 'Savings');
            INSERT INTO payees (id, name, transfer_acct) VALUES
                ('payee-source', '', 'acct-1'),
                ('payee-target', '', 'acct-2');
            INSERT INTO payee_mapping (id, targetId) VALUES ('transfer-payee', 'payee-target');
            """)
        }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"transfer-payee"},
         {"op":"is","field":"amount","value":-1500},
         \(Self.monthlyDateJSON)]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.count == 2)
        let source = try #require(actions.created.first)
        let target = try #require(actions.created.last)
        #expect(source.accountId == "acct-1")
        #expect(source.amount == -1500)
        #expect(source.transferId == target.id)
        #expect(source.schedule == "sched-1")
        #expect(target.accountId == "acct-2")
        #expect(target.amount == 1500)
        #expect(target.transferId == source.id)
        #expect(target.schedule == nil)
    }

    @Test func manualTransferSchedulePostsBothLinkedLegs() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('acct-2', 'Savings');
            INSERT INTO payees (id, name, transfer_acct) VALUES
                ('payee-source', '', 'acct-1'),
                ('payee-target', '', 'acct-2');
            INSERT INTO payee_mapping (id, targetId) VALUES ('transfer-payee', 'payee-target');
            """)
        }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"transfer-payee"},
         {"op":"is","field":"amount","value":-1500},
         \(Self.monthlyDateJSON)]
        """, nextDate: 20_260_715)
        let schedule = try #require(await db.fetchSchedules().first)
        let client = try await makeTestSyncClient(database: db)

        try await client.postScheduleTransaction(schedule, today: false)

        let rows: [PostedTransactionRow] = try await db.dbQueueForTesting.read { conn in
            try Row.fetchAll(conn, sql: """
            SELECT id, acct, amount, transferred_id, schedule
            FROM transactions ORDER BY acct
            """).map { row in
                PostedTransactionRow(
                    id: row["id"],
                    accountId: row["acct"],
                    amount: row["amount"],
                    transferId: row["transferred_id"],
                    schedule: row["schedule"]
                )
            }
        }
        #expect(rows.count == 2)
        #expect(rows[0].accountId == "acct-1")
        #expect(rows[0].amount == -1500)
        #expect(rows[0].schedule == "sched-1")
        #expect(rows[1].accountId == "acct-2")
        #expect(rows[1].amount == 1500)
        #expect(rows[1].schedule == nil)
        #expect(rows[0].transferId == rows[1].id)
    }

    @Test func manualOrdinaryScheduleKeepsScheduleLink() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        let schedule = try #require(await db.fetchSchedules().first)
        let client = try await makeTestSyncClient(database: db)

        try await client.postScheduleTransaction(schedule, today: false)

        let rowCount = try await db.dbQueueForTesting.read { conn in
            try Int.fetchOne(conn, sql: "SELECT COUNT(*) FROM transactions") ?? 0
        }
        let scheduleId = try await db.dbQueueForTesting.read { conn in
            try String.fetchOne(conn, sql: "SELECT schedule FROM transactions")
        }
        #expect(rowCount == 1)
        #expect(scheduleId == "sched-1")
    }

    /// GH #690: Manual posting via SyncClient must apply rule actions (set notes, set cleared)
    /// to ordinary non-transfer schedules too.
    @Test func manualOrdinaryScheduleAppliesRuleActions() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"set","field":"notes","value":"electric bill"},
         {"op":"set","field":"cleared","value":true}]
        """, nextDate: 20_260_715)
        let schedule = try #require(await db.fetchSchedules().first)
        let client = try await makeTestSyncClient(database: db)

        try await client.postScheduleTransaction(schedule, today: false)

        let (notes, cleared, scheduleId) = try await db.dbQueueForTesting.read { conn in
            guard let row = try Row.fetchOne(conn, sql: "SELECT notes, cleared, schedule FROM transactions") else {
                return (nil as String?, false, nil as String?)
            }
            let notes: String? = row["notes"]
            let cleared: Bool = (row["cleared"] as Int? ?? 0) != 0
            let schedule: String? = row["schedule"]
            return (notes, cleared, schedule)
        }
        #expect(notes == "electric bill")
        #expect(cleared)
        #expect(scheduleId == "sched-1")
    }

    @Test func manualOrdinaryScheduleWithDeleteActionDoesNotPost() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"delete-transaction","value":null}]
        """, nextDate: 20_260_715)
        let schedule = try #require(await db.fetchSchedules().first)
        let client = try await makeTestSyncClient(database: db)

        try await client.postScheduleTransaction(schedule, today: false)

        let rowCount = try await db.dbQueueForTesting.read { conn in
            try Int.fetchOne(conn, sql: "SELECT COUNT(*) FROM transactions") ?? 0
        }
        #expect(rowCount == 0)
    }

    @Test func transferScheduleAppliesRuleActionsBeforePairing() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('acct-2', 'Savings');
            INSERT INTO payees (id, name, transfer_acct) VALUES
                ('payee-source', '', 'acct-1'),
                ('payee-target', '', 'acct-2');
            INSERT INTO payee_mapping (id, targetId) VALUES ('transfer-payee', 'payee-target');
            """)
        }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"transfer-payee"},
         {"op":"is","field":"amount","value":-1500},
         \(Self.monthlyDateJSON)]
        """, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"set","field":"amount","value":-2200},
         {"op":"set","field":"notes","value":"scheduled transfer"},
         {"op":"set","field":"cleared","value":true}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today) == 1)

        let source = try #require(actions.created.first)
        let target = try #require(actions.created.last)
        #expect(source.amount == -2200)
        #expect(source.notes == "scheduled transfer")
        #expect(source.cleared)
        #expect(target.amount == 2200)
        #expect(target.notes == source.notes)
        #expect(target.cleared)
    }

    @Test func deletedTransferScheduleAdvancesWithoutCreatingLegs() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('acct-2', 'Savings');
            INSERT INTO payees (id, name, transfer_acct) VALUES
                ('payee-source', '', 'acct-1'),
                ('payee-target', '', 'acct-2');
            INSERT INTO payee_mapping (id, targetId) VALUES ('transfer-payee', 'payee-target');
            """)
        }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"transfer-payee"},
         {"op":"is","field":"amount","value":-1500},
         \(Self.monthlyDateJSON)]
        """, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"delete-transaction","value":null}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today) == 1)
        #expect(actions.created.isEmpty)
        #expect(actions.advances.count == 1)
    }

    @Test func singleDueSchedulePostsOnceAndAdvancesPastToday() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.count == 1)
        let txn = try #require(actions.created.first)
        #expect(txn.accountId == "acct-1")
        #expect(txn.payeeId == "payee-1")
        #expect(txn.amount == -1500)
        #expect(txn.date == 20_260_715)
        #expect(txn.schedule == "sched-1")
        #expect(txn.cleared == false)
        #expect(txn.reconciled == false)
        #expect(txn.tombstone == false)

        #expect(actions.advances.count == 1)
        let advance = try #require(actions.advances.first)
        #expect(advance.rowId == "nd-sched-1")
        #expect(advance.newNextDate == 20_260_815)
        #expect(advance.newNextDate > Self.today.yyyymmdd)
        #expect(advance.baseTs == 1000)
    }

    @Test func postedTransactionCarriesScheduleCategory() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"set","field":"category","value":"cat-rent"}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        let txn = try #require(actions.created.first)
        #expect(txn.categoryId == "cat-rent")
    }

    /// GH #690: rule actions (set notes, set cleared, etc.) must fire for
    /// ordinary (non-transfer) schedules too — not just transfers.
    @Test func postedNonTransferTransactionAppliesRuleActions() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"set","field":"notes","value":"monthly rent"},
         {"op":"set","field":"cleared","value":true}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        let txn = try #require(actions.created.first)
        #expect(txn.notes == "monthly rent")
        #expect(txn.cleared)
    }

    @Test func postedNonTransferScheduleAppliesPrependAndAppendNotes() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"set","field":"notes","value":"rent"},
         {"op":"prepend-notes","value":"July "},
         {"op":"append-notes","value":" paid"}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        let txn = try #require(actions.created.first)
        #expect(txn.notes == "July rent paid")
    }

    @Test func deletedNonTransferScheduleAdvancesWithoutCreatingTransaction() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, actions: """
        [{"op":"link-schedule","value":"sched-1"},
         {"op":"delete-transaction","value":null}]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.isEmpty)
        let advanced = try #require(actions.advances.first)
        #expect(advanced.newNextDate == 20_260_815)
    }

    @Test func monthEndSchedulePostsAndAdvancesThroughShortMonths() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(
            db,
            conditions: Self.conditions(date: #"{"frequency":"monthly","start":"2026-01-31"}"#),
            nextDate: 20_260_131
        )
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        _ = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(actions.created.map(\.date)
            == [20_260_131, 20_260_228, 20_260_331, 20_260_430, 20_260_531, 20_260_630])
        #expect(actions.advances.map(\.newNextDate)
            == [20_260_228, 20_260_331, 20_260_430, 20_260_531, 20_260_630, 20_260_731])
    }

    /// 31 January, 28 February and 31 May 2026 fall on a weekend: a date moved
    /// back to Friday must not be found again as the next one.
    @Test func weekendBeforeSchedulePostsAndAdvancesEveryMonth() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.conditions(
            date: #"{"frequency":"monthly","start":"2026-01-31","skipWeekend":true,"weekendSolveMode":"before"}"#
        ), nextDate: 20_260_130)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        _ = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(actions.created.map(\.date)
            == [20_260_130, 20_260_227, 20_260_331, 20_260_430, 20_260_529, 20_260_630])
        #expect(actions.advances.map(\.newNextDate)
            == [20_260_227, 20_260_331, 20_260_430, 20_260_529, 20_260_630, 20_260_731])
    }

    @Test func threeMissedMonthsCatchUpWithAdvancesBetweenEach() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_515)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 3)
        #expect(actions.created.map(\.date) == [20_260_515, 20_260_615, 20_260_715])
        #expect(actions.advances.map(\.newNextDate) == [20_260_615, 20_260_715, 20_260_815])
    }

    @Test func alreadyPaidOccurrenceAdvancesWithoutPosting() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        try insertTransaction(db, id: "t-paid", schedule: "sched-1", date: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 0)
        #expect(actions.created.isEmpty)
        #expect(actions.advances.map(\.newNextDate) == [20_260_815])
    }

    // MARK: - One-off schedules

    private static let oneOffConditions = """
    [{"op":"is","field":"acct","value":"acct-1"},
     {"op":"is","field":"description","value":"payee-1"},
     {"op":"is","field":"amount","value":-1500},
     {"op":"is","field":"date","value":"2026-07-01"}]
    """

    @Test func dueOneOffPostsOnceAndNeverAdvances() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.oneOffConditions, nextDate: 20_260_701)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.map(\.date) == [20_260_701])
        #expect(actions.advances.isEmpty)
    }

    @Test func paidOneOffNeitherPostsNorAdvances() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.oneOffConditions, nextDate: 20_260_701)
        try insertTransaction(db, id: "t-paid", schedule: "sched-1", date: 20_260_701)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 0)
        #expect(actions.created.isEmpty)
        #expect(actions.advances.isEmpty)
    }

    /// Web parity (GH #97 follow-up): a recurrence the port can't advance
    /// still posts the stored due occurrence — upstream posts from the stored
    /// next_date and only the advance throws (swallowed by the service). The
    /// paid dedup then keeps every later pass from re-posting.
    @Test func unsupportedDateConditionPostsStoredOccurrenceOnceAndNeverAdvances() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"date","value":{"frequency":"fortnightly","start":"2026-01-15"}}]
        """, nextDate: 20_260_710)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        #expect(posted == 1)
        #expect(actions.created.map(\.date) == [20_260_710])
        #expect(actions.advances.isEmpty)

        // Next day: the posted transaction marks the occurrence paid, so
        // nothing re-posts and the schedule still never advances.
        let nextDay = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today.adding(days: 1))
        #expect(nextDay == 0)
        #expect(actions.created.count == 1)
        #expect(actions.advances.isEmpty)
    }

    /// Web parity (GH #97 follow-up): NULL next-date timestamps mean the
    /// v_schedules CASE falls through to base_next_date; posting proceeds and
    /// the advance writes local_next_date_ts = base_next_date_ts (NULL), the
    /// same cell values loot-core's setNextDate writes.
    @Test func nullBaseNextDateTsPostsAndAdvancesWithNullTs() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715, nextDateTs: nil)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.map(\.date) == [20_260_715])
        #expect(actions.advances.map(\.newNextDate) == [20_260_815])
        #expect(actions.advances.first?.baseTs == nil)
    }

    // MARK: - Gate

    @Test func nothingDueDoesNothingButStillSetsGate() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_815)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 0)
        #expect(actions.created.isEmpty)
        #expect(actions.advances.isEmpty)
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 20_260_715)
    }

    @Test func secondRunSameDayIsGatedButNextDayRunsAgain() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        #expect(first == 1)
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 20_260_715)

        let second = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        #expect(second == 0)
        #expect(actions.created.count == 1) // no new posts on the gated run

        // Next calendar day: the gate no longer matches, so the pass runs
        // (nothing is due — the fake applied the advance to the nd row — but
        // the clean pass moves the gate forward).
        let tomorrow = Self.today.adding(days: 1)
        let third = await poster.runIfNeeded(budgetId: Self.budgetId, today: tomorrow)
        #expect(third == 0)
        #expect(actions.created.count == 1)
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == tomorrow.yyyymmdd)
    }

    // MARK: - Reentrancy

    @Test func overlappingRunsPostExactlyOnce() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }
        // Hold the first pass inside createTransaction so the second call
        // arrives while it is mid-flight — before its transaction commits, i.e.
        // inside the window where the dedup guard can't see the post yet.
        let createStarted = Gate(), release = Gate()
        actions.beforeNextCreate = {
            createStarted.open()
            await release.wait()
        }

        async let a = poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        await createStarted.wait()
        let second = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        release.open()
        let first = await a

        // The in-flight guard turns the overlapping call into a 0-post no-op.
        #expect(first + second == 1)
        #expect(actions.created.count == 1)
        #expect(actions.advances.count == 1)
    }

    // MARK: - Failure isolation

    @Test func fetchErrorReturnsZeroAndLeavesGateUnset() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        // fetchPostableSchedules reads the accounts table (closed-account set)
        // WITHOUT a tableExists guard — dropping it makes the fetch throw for
        // real, exercising the poster's do/catch skip path. NOTE: this test
        // relies on that missing guard; if fetchPostableSchedules ever gains a
        // tableExists("accounts") check, it would return [] instead of
        // throwing and this test would stop covering the error path — swap in
        // another deterministic throw-inducer then.
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: "DROP TABLE accounts")
        }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 0)
        #expect(actions.created.isEmpty)
        #expect(actions.advances.isEmpty)
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 0)

        // Gate untouched: same day, DB repaired, the pass runs and posts.
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: TestSchema.accounts)
            try conn.execute(sql: "INSERT INTO accounts (id, name) VALUES ('acct-1', 'Checking')")
        }
        let retried = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        #expect(retried == 1)
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 20_260_715)
    }

    @Test func scheduleErrorSkipsGateButOtherSchedulesStillProcess() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, id: "sched-a", nextDate: 20_260_715)
        try insertSchedule(db, id: "sched-b", nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }
        actions.failingScheduleIds = ["sched-a"]

        let first = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        // B still posted despite A's failure; the dirty pass must NOT set the gate.
        #expect(first == 1)
        #expect(actions.created.map(\.schedule) == ["sched-b"])
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 0)

        // Same day, error gone: the pass runs again, posts A, and B (already
        // paid, nd row already advanced) is untouched. Clean pass sets the gate.
        actions.failingScheduleIds = []
        let second = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)
        #expect(second == 1)
        #expect(actions.created.map(\.schedule) == ["sched-b", "sched-a"])
        #expect(defaults.integer(forKey: "lastScheduleRun-budget-1") == 20_260_715)
    }

    // MARK: - Iteration cap

    @Test func dailySchedule300DaysBehindStopsAtIterationCap() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        let start = Self.today.adding(days: -300)
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"is","field":"description","value":"payee-1"},
         {"op":"is","field":"amount","value":-1500},
         {"op":"is","field":"date","value":{"frequency":"daily","start":"\(start.iso)","interval":1}}]
        """, nextDate: start.yyyymmdd)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 200)
        #expect(actions.created.count == 200)
        #expect(actions.created.first?.date == start.yyyymmdd)
        #expect(actions.created.last?.date == start.adding(days: 199).yyyymmdd)
    }

    // MARK: - Advancing paid manual schedules

    private static func conditions(account: String = "acct-1", date: String) -> String {
        """
        [{"op":"is","field":"acct","value":"\(account)"},
         {"op":"isapprox","field":"amount","value":-1500},
         {"op":"isapprox","field":"date","value":\(date)}]
        """
    }

    /// GH #1007: every two weeks, the 13th was missed and posted on the 15th.
    @Test func paidManualScheduleMovesToItsNextOccurrence() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.conditions(
            date: #"{"frequency":"weekly","interval":2,"start":"2026-06-29"}"#
        ), nextDate: 20_260_713, postsTransaction: false)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)

        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_713)
        #expect(await poster.advancePaidSchedules(today: Self.today) == 1)
        #expect(try await db.fetchSchedules().first?.nextDate?.yyyymmdd == 20_260_727)

        // The new occurrence isn't paid, so another pass leaves it alone.
        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)
        #expect(actions.advances.count == 1)
        #expect(actions.advances.first?.baseTs == 1000)
        #expect(actions.created.isEmpty)
    }

    @Test func manualSchedulePaidOnItsDueDateMovesTheDayAfter() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_715, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_715)
        let (poster, _, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)
        #expect(await poster.advancePaidSchedules(today: Self.today.adding(days: 1)) == 1)
        #expect(try await db.fetchSchedules().first?.nextDate?.yyyymmdd == 20_260_815)
    }

    /// Every Saturday, moved to the Monday after. The one from Saturday the
    /// 18th is due on Monday the 20th and must not be passed over that day.
    @Test func advancingStopsAtAnOccurrenceMovedOntoToday() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.conditions(
            date: #"{"frequency":"weekly","start":"2026-07-04","skipWeekend":true,"weekendSolveMode":"after"}"#
        ), nextDate: 20_260_713, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_713)
        let (poster, _, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }
        let monday = try #require(DayDate(yyyymmdd: 20_260_720))

        #expect(await poster.advancePaidSchedules(today: monday) == 1)
        #expect(try await db.fetchSchedules().first?.nextDate == monday)

        try insertTransaction(db, id: "t-2", schedule: "sched-1", date: 20_260_720)
        #expect(await poster.advancePaidSchedules(today: monday) == 0)
        #expect(await poster.advancePaidSchedules(today: monday.adding(days: 1)) == 1)
        #expect(try await db.fetchSchedules().first?.nextDate?.yyyymmdd == 20_260_727)
    }

    /// The 22nd was skipped and the 29th paid early: the first occurrence from
    /// today on is the 15th, which must not bring the skipped ones back.
    /// Saturday the 18th moved back to Friday the 17th, paid that day: it moves
    /// on the day after, as a schedule that is not moved does.
    @Test func paidScheduleMovedBackToFridayAdvancesTheDayAfter() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.conditions(
            date: #"{"frequency":"weekly","start":"2026-07-04","skipWeekend":true,"weekendSolveMode":"before"}"#
        ), nextDate: 20_260_717, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_717)
        let (poster, _, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today.adding(days: 2)) == 0)
        #expect(await poster.advancePaidSchedules(today: Self.today.adding(days: 3)) == 1)
        #expect(try await db.fetchSchedules().first?.nextDate?.yyyymmdd == 20_260_724)
    }

    @Test func advancingNeverMovesAScheduleBack() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: Self.conditions(
            date: #"{"frequency":"weekly","interval":1,"start":"2026-07-01"}"#
        ), nextDate: 20_260_729, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_729)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)
        #expect(actions.advances.isEmpty)
    }

    /// A new date can't take effect here, so writing one would only start the
    /// next sync, which would write it again.
    @Test func advancingSkipsSchedulesWithoutABaseTimestamp() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_615, nextDateTs: nil, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_615)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)
        #expect(actions.advances.isEmpty)
    }

    /// Every foreground sync starts two passes: its own and the one the
    /// sync-state sink starts.
    @Test func overlappingAdvancesWriteOnce() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, nextDate: 20_260_615, postsTransaction: false)
        try insertTransaction(db, id: "t-1", schedule: "sched-1", date: 20_260_615)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }
        let advanceStarted = Gate(), release = Gate()
        actions.beforeNextAdvance = {
            advanceStarted.open()
            await release.wait()
        }

        async let a = poster.advancePaidSchedules(today: Self.today)
        await advanceStarted.wait()
        let second = await poster.advancePaidSchedules(today: Self.today)
        release.open()
        let first = await a

        #expect(first == 1)
        #expect(second == 0)
        #expect(actions.advances.count == 1)
    }

    @Test func advancingLeavesOtherPaidSchedulesAlone() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: "INSERT INTO accounts (id, name, closed) VALUES ('acct-closed', 'Old', 1)")
        }
        let monthly = #"{"frequency":"monthly","start":"2026-01-13"}"#
        try insertSchedule(db, id: "automatic", conditions: Self.conditions(date: monthly), nextDate: 20_260_713)
        try insertSchedule(db, id: "completed", conditions: Self.conditions(date: monthly),
                           nextDate: 20_260_713, postsTransaction: false, completed: true)
        try insertSchedule(db, id: "closed", conditions: Self.conditions(account: "acct-closed", date: monthly),
                           nextDate: 20_260_713, postsTransaction: false)
        try insertSchedule(db, id: "once", conditions: Self.conditions(date: #""2026-07-13""#),
                           nextDate: 20_260_713, postsTransaction: false)
        for id in ["automatic", "completed", "closed", "once"] {
            try insertTransaction(db, id: "t-\(id)", schedule: id, date: 20_260_713)
        }
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await poster.advancePaidSchedules(today: Self.today) == 0)
        #expect(actions.advances.isEmpty)
    }

    // MARK: - Amounts

    @Test func rangeAmountPostsJSRoundedMidpoint() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        // JS Math.round((-3 + -4) / 2) == -3 (half rounds toward +∞).
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         {"op":"isbetween","field":"amount","value":{"num1":-3,"num2":-4}},
         \(Self.monthlyDateJSON)]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.first?.amount == -3)
    }

    @Test func missingAmountConditionPostsZero() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }
        try insertSchedule(db, conditions: """
        [{"op":"is","field":"acct","value":"acct-1"},
         \(Self.monthlyDateJSON)]
        """, nextDate: 20_260_715)
        let (poster, actions, defaults, suite) = makePoster(db)
        defer { defaults.removePersistentDomain(forName: suite) }

        let posted = await poster.runIfNeeded(budgetId: Self.budgetId, today: Self.today)

        #expect(posted == 1)
        #expect(actions.created.first?.amount == 0)
    }
}
