import Foundation
import GRDB
import Testing
@testable import Actuali

@MainActor
struct BudgetDatabaseCreditCardStatementTests {
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(
            TestSchema.accounts, TestSchema.payees, TestSchema.payeeMapping,
            TestSchema.categories, TestSchema.categoryMapping, TestSchema.transactions
        )
    }

    @Test func fetchCreditCardStatementDueCalculatesUnpaidAndPaidStatements() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        // Setup:
        // Statement closes on 20260215 with $500.00 debt (-50000 cents).
        // On 20260220, user spends $200.00 (-20000 cents).
        // Live balance is -70000 cents (-$700.00).
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, tombstone, isParent, isChild, parent_id) VALUES
                    ('t1', 'card1', -30000, 20260201, 0, 0, 0, NULL),   -- before statement ($300)
                    ('t2', 'card1', -20000, 20260215, 0, 0, 0, NULL),   -- on statement date ($200)
                    ('t3', 'card1', -20000, 20260220, 0, 0, 0, NULL);   -- new cycle spend ($200)
            """)
        }

        let statementDate = DayDate(year: 2026, month: 2, day: 15)
        let dueDate = DayDate(year: 2026, month: 3, day: 2)

        // Case 1: Before payment, statement balance is $500, remaining due is $500, live balance is $700.
        let resultsBefore = try await db.fetchCreditCardStatementDues(for: [
            (accountId: "card1", statementDate: statementDate, dueDate: dueDate, liveBalance: -70000),
        ])
        let dueBeforePayment = resultsBefore["card1"]!.first!
        #expect(dueBeforePayment.statementBalance == 50000)
        #expect(dueBeforePayment.paymentsSince == 0)
        #expect(dueBeforePayment.remainingDue == 50000)
        #expect(dueBeforePayment.isPaid == false)

        // Case 2: User makes a $500 cleared payment (+50000) on 20260225. Live balance is now -20000 (-$200.00).
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, cleared, tombstone, isParent, isChild, parent_id) VALUES
                    ('t4', 'card1', 50000, 20260225, 1, 0, 0, 0, NULL);
            """)
        }

        let resultsAfter = try await db.fetchCreditCardStatementDues(for: [
            (accountId: "card1", statementDate: statementDate, dueDate: dueDate, liveBalance: -20000),
        ])
        let dueAfterPayment = resultsAfter["card1"]!.first!
        #expect(dueAfterPayment.statementBalance == 50000)
        #expect(dueAfterPayment.paymentsSince == 50000)
        #expect(dueAfterPayment.remainingDue == 0)
        #expect(dueAfterPayment.isPaid == true)
    }

    @Test func fetchCreditCardStatementDuesBatchHandlesMultipleCards() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, tombstone, isParent, isChild, parent_id) VALUES
                    ('c1_t1', 'card1', -40000, 20260115, 0, 0, 0, NULL),
                    ('c2_t1', 'card2', -15000, 20260110, 0, 0, 0, NULL);
            """)
        }

        let results = try await db.fetchCreditCardStatementDues(for: [
            (accountId: "card1", statementDate: DayDate(year: 2026, month: 1, day: 15), dueDate: DayDate(year: 2026, month: 2, day: 1), liveBalance: -40000),
            (accountId: "card2", statementDate: DayDate(year: 2026, month: 1, day: 10), dueDate: DayDate(year: 2026, month: 1, day: 25), liveBalance: -15000),
        ])

        #expect(results["card1"]?.first?.statementBalance == 40000)
        #expect(results["card1"]?.first?.remainingDue == 40000)
        #expect(results["card2"]?.first?.statementBalance == 15000)
        #expect(results["card2"]?.first?.remainingDue == 15000)
    }

    @Test func fetchRecentStatementsReturnsOnlyStatementsWithData() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        // Cycle 1: 2026-07-16 to 2026-08-15 (closing 2026-08-15)
        // Cycle 2: 2026-06-16 to 2026-07-15 (closing 2026-07-15)
        // Cycle 3: 2026-05-16 to 2026-06-15 (closing 2026-06-15) - empty, no transactions
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, cleared, tombstone, isParent, isChild, parent_id) VALUES
                    ('t_c2_1', 'card1', -25000, 20260620, 1, 0, 0, 0, NULL),
                    ('t_c2_2', 'card1', -15000, 20260701, 1, 0, 0, 0, NULL),
                    ('t_pay_c2', 'card1', 40000, 20260720, 1, 0, 0, 0, NULL),
                    ('t_c1_1', 'card1', -30000, 20260801, 1, 0, 0, 0, NULL);
            """)
        }

        let cycles = [
            (start: DayDate(year: 2026, month: 7, day: 16), end: DayDate(year: 2026, month: 8, day: 15), dueDate: DayDate(year: 2026, month: 9, day: 9)),
            (start: DayDate(year: 2026, month: 6, day: 16), end: DayDate(year: 2026, month: 7, day: 15), dueDate: DayDate(year: 2026, month: 8, day: 9)),
            (start: DayDate(year: 2026, month: 5, day: 16), end: DayDate(year: 2026, month: 6, day: 15), dueDate: DayDate(year: 2026, month: 7, day: 10)),
        ]

        let records = try await db.fetchRecentStatements(
            accountId: "card1",
            cycles: cycles,
            liveBalance: -30000
        )

        // Cycle 3 has no transactions and 0 balance, so only 2 records are returned
        #expect(records.count == 2)

        // Most recent statement (Cycle 1)
        #expect(records[0].endDate == DayDate(year: 2026, month: 8, day: 15))
        #expect(records[0].statementBalance == 30000)
        #expect(records[0].totalSpend == 30000)
        #expect(records[0].remainingDue == 30000)
        #expect(records[0].isPaid == false)

        // Older statement (Cycle 2)
        #expect(records[1].endDate == DayDate(year: 2026, month: 7, day: 15))
        #expect(records[1].statementBalance == 40000)
        #expect(records[1].totalSpend == 40000)
        #expect(records[1].paymentsSince == 40000)
        #expect(records[1].remainingDue == 0)
        #expect(records[1].isPaid == true)
    }

    @Test func fetchTransactionsWithDateRangeFiltersAccurately() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, tombstone, isParent, isChild, parent_id, sort_order) VALUES
                    ('t_before', 'card1', -1000, 20260610, 0, 0, 0, NULL, 1),
                    ('t_start',  'card1', -2000, 20260616, 0, 0, 0, NULL, 2),
                    ('t_mid',    'card1', -3000, 20260701, 0, 0, 0, NULL, 3),
                    ('t_end',    'card1', -4000, 20260715, 0, 0, 0, NULL, 4),
                    ('t_after',  'card1', -5000, 20260716, 0, 0, 0, NULL, 5);
            """)
        }

        let txs = try await db.fetchTransactions(
            accountId: "card1",
            startDate: 20_260_616,
            endDate: 20_260_715
        )

        #expect(txs.count == 3)
        let ids = txs.map(\.id)
        #expect(ids == ["t_end", "t_mid", "t_start"])
    }

    @Test func unclearedPaymentMarksStatementPendingInsteadOfPaid() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, cleared, tombstone, isParent, isChild, parent_id) VALUES
                    ('c1', 'card1', -50000, 20260210, 1, 0, 0, 0, NULL),
                    ('p1', 'card1', 50000, 20260220, 0, 0, 0, 0, NULL),
                    ('c2', 'card2', -40000, 20260210, 1, 0, 0, 0, NULL),
                    ('p2', 'card2', 40000, 20260214, 0, 0, 0, 0, NULL);
            """)
        }

        let today = DayDate(year: 2026, month: 2, day: 25)
        let results = try await db.fetchCreditCardStatementDues(for: [
            (
                accountId: "card1",
                statementDate: DayDate(year: 2026, month: 2, day: 15),
                dueDate: DayDate(year: 2026, month: 3, day: 2),
                liveBalance: 0
            ),
            (
                accountId: "card2",
                statementDate: DayDate(year: 2026, month: 2, day: 15),
                dueDate: DayDate(year: 2026, month: 3, day: 2),
                liveBalance: 0
            ),
        ], today: today)

        let due1 = results["card1"]!.first!
        #expect(due1.statementBalance == 50000)
        #expect(due1.paymentsSince == 0)
        #expect(due1.pendingPaymentsSince == 50000)
        #expect(due1.remainingDue == 50000)
        #expect(due1.isPaid == false)
        #expect(due1.isPending == true)

        // A payment on or before closing is part of the statement balance, cleared or not.
        let due2 = results["card2"]!.first!
        #expect(due2.statementBalance == 0)
        #expect(due2.pendingPaymentsSince == 0)
        #expect(due2.remainingDue == 0)
        #expect(due2.isPending == false)
    }

    @Test func unclearedPaymentsBeforeClosingStillReduceStatementBalance() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        // Hand-entered transactions default to uncleared. The Jan 5 payment
        // settles the Dec statement and lands inside the Jan cycle.
        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, cleared, tombstone, isParent, isChild, parent_id) VALUES
                    ('dec_charge', 'card1', -50000, 20251210, 0, 0, 0, 0, NULL),
                    ('dec_payment', 'card1', 50000, 20260105, 0, 0, 0, 0, NULL),
                    ('jan_charge', 'card1', -30000, 20260110, 0, 0, 0, 0, NULL);
            """)
        }

        let due = try await db.fetchCreditCardStatementDues(for: [(
            accountId: "card1",
            statementDate: DayDate(year: 2026, month: 1, day: 15),
            dueDate: DayDate(year: 2026, month: 1, day: 30),
            liveBalance: -30000
        )], today: DayDate(year: 2026, month: 1, day: 20))["card1"]!.first!

        #expect(due.statementBalance == 30000)
        #expect(due.pendingPaymentsSince == 0)
        #expect(due.remainingDue == 30000)
        #expect(due.isPending == false)
    }

    @Test func statementTagsMoveBoundaryAndSplitTransactionsBetweenStatements() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, notes, cleared, tombstone, isParent, isChild, parent_id, sort_order) VALUES
                    ('in_nov', 'card1', -20000, 20261110, NULL, 1, 0, 0, 0, NULL, 1),
                    ('moved_to_dec', 'card1', -10000, 20261114, 'Dinner #stmt-2026-12', 1, 0, 0, 0, NULL, 2),
                    ('moved_to_nov', 'card1', -5000, 20261116, 'Early post #stmt-2026-11', 1, 0, 0, 0, NULL, 3),
                    ('split_parent', 'card1', -8000, 20261114, 'Split #stmt-2026-12', 1, 0, 1, 0, NULL, 4),
                    ('split_c1', 'card1', -5000, 20261114, 'Wine', 1, 0, 0, 1, 'split_parent', 5),
                    ('split_c2', 'card1', -3000, 20261114, NULL, 1, 0, 0, 1, 'split_parent', 6);
            """)
        }

        let novCycle = (
            start: DayDate(year: 2026, month: 10, day: 16),
            end: DayDate(year: 2026, month: 11, day: 15),
            dueDate: DayDate(year: 2026, month: 11, day: 30)
        )
        let decCycle = (
            start: DayDate(year: 2026, month: 11, day: 16),
            end: DayDate(year: 2026, month: 12, day: 15),
            dueDate: DayDate(year: 2026, month: 12, day: 30)
        )

        let records = try await db.fetchRecentStatements(
            accountId: "card1",
            cycles: [decCycle, novCycle],
            liveBalance: -43000,
            today: DayDate(year: 2026, month: 12, day: 16)
        )
        #expect(records.count == 2)
        // Dec has moved_to_dec ($100) + split_parent ($80) = $180 spend, cumulative balance $430
        #expect(records[0].totalSpend == 18000)
        #expect(records[0].statementBalance == 43000)
        // Nov has in_nov ($200) + moved_to_nov ($50) = $250
        #expect(records[1].totalSpend == 25000)
        #expect(records[1].statementBalance == 25000)

        let novSpend = try await db.fetchAccountSpend(
            accountId: "card1",
            fromDate: novCycle.start.yyyymmdd,
            toDate: novCycle.end.yyyymmdd
        )
        #expect(novSpend == 25000)

        let decSpend = try await db.fetchAccountSpend(
            accountId: "card1",
            fromDate: decCycle.start.yyyymmdd,
            toDate: decCycle.end.yyyymmdd
        )
        #expect(decSpend == 18000)

        let novTxs = try await db.fetchTransactions(
            accountId: "card1",
            limit: .max,
            creditCardCycle: (start: novCycle.start, end: novCycle.end)
        )
        #expect(Set(novTxs.map(\.id)) == ["in_nov", "moved_to_nov"])

        let decTxs = try await db.fetchTransactions(
            accountId: "card1",
            limit: .max,
            creditCardCycle: (start: decCycle.start, end: decCycle.end)
        )
        #expect(Set(decTxs.map(\.id)) == ["moved_to_dec", "split_parent"])
    }
}
