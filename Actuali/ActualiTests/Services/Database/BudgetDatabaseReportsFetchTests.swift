import Foundation
import GRDB
import Testing
@testable import Actuali

/// Pins the row set and fields of `fetchTransactionsForReports()`, which feeds
/// every dashboard widget engine:
/// - `transferAcct` must carry the payee's `transfer_acct` so report engines
///   can exclude transfers the way the WebUI does (GH #15: cash flow income
///   and expenses over 2x because transfer legs counted as both).
/// - Children of a tombstoned split parent must be excluded — deleting a
///   split tombstones only the parent, leaving live orphan child rows (same
///   rule `fetchAccounts()` already applies to balances).
@MainActor
struct BudgetDatabaseReportsFetchTests {
    private func makeDatabase() async throws -> (BudgetDatabase, URL) {
        try await makeTestDatabase(
            TestSchema.accounts, TestSchema.payees, TestSchema.payeeMapping,
            TestSchema.categories, TestSchema.categoryMapping, TestSchema.transactions
        )
    }

    @Test func populatesTransferAcctFromPayee() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO accounts (id, name) VALUES
                    ('acct-checking', 'Checking'),
                    ('acct-savings',  'Savings');

                INSERT INTO payees (id, name, transfer_acct) VALUES
                    ('payee-shop',     'Coffee Shop', NULL),
                    ('payee-transfer', NULL,          'acct-savings');

                INSERT INTO payee_mapping (id, targetId) VALUES
                    ('payee-shop',     'payee-shop'),
                    ('payee-transfer', 'payee-transfer');

                INSERT INTO transactions (id, acct, description, amount, date, transferred_id) VALUES
                    ('t-spend',    'acct-checking', 'payee-shop',      -550,  20260601, NULL),
                    ('t-transfer', 'acct-checking', 'payee-transfer', -10000, 20260602, 't-other-leg');
            """)
        }

        let txns = try await db.fetchTransactionsForReports()
        let spend = txns.first { $0.id == "t-spend" }
        let transfer = txns.first { $0.id == "t-transfer" }

        #expect(spend?.transferAcct == nil)
        #expect(transfer?.transferAcct == "acct-savings")
    }

    /// Merging payees leaves the old id on the transaction row; Actual's
    /// transaction view resolves it through payee_mapping, so reports must
    /// see the surviving payee or a Payee-grouped report drops the history.
    @Test func resolvesMergedPayeeThroughMapping() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO payees (id, name, transfer_acct) VALUES
                    ('payee-kept', 'Coffee Shop', NULL);

                INSERT INTO payee_mapping (id, targetId) VALUES
                    ('payee-kept',   'payee-kept'),
                    ('payee-merged', 'payee-kept');

                INSERT INTO transactions (id, acct, description, amount, date) VALUES
                    ('t-old',  'acct-checking', 'payee-merged', -550, 20260601),
                    ('t-new',  'acct-checking', 'payee-kept',   -450, 20260602),
                    ('t-none', 'acct-checking', NULL,           -100, 20260603);
            """)
        }

        let txns = try await db.fetchTransactionsForReports()
        let old = txns.first { $0.id == "t-old" }
        #expect(old?.payeeId == "payee-kept")
        #expect(old?.payeeName == "Coffee Shop")
        #expect(txns.first { $0.id == "t-new" }?.payeeId == "payee-kept")
        #expect(txns.first { $0.id == "t-none" }?.payeeId == nil)
    }

    /// Insights leaves opening balances out of income, so the flag has to
    /// reach it.
    @Test func carriesTheStartingBalanceFlag() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, starting_balance_flag) VALUES
                    ('opening', 'acct-1', 100000, 20260601, 1),
                    ('zero',    'acct-1',    500, 20260602, 0),
                    ('null',    'acct-1',    500, 20260602, NULL);
            """)
        }

        let txns = try await db.fetchTransactionsForReports()
        #expect(txns.filter(\.startingBalanceFlag).map(\.id) == ["opening"])
    }

    /// Deleting a category moves its transactions through category_mapping and
    /// leaves the old id on the row, as merging does for payees.
    @Test func resolvesDeletedCategoryThroughMapping() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO categories (id, name) VALUES ('cat-kept', 'Food');
                INSERT INTO category_mapping (id, transferId) VALUES
                    ('cat-kept', 'cat-kept'),
                    ('cat-gone', 'cat-kept');
                INSERT INTO transactions (id, acct, category, amount, date) VALUES
                    ('t-old',      'acct-1', 'cat-gone',     -550, 20260601),
                    ('t-new',      'acct-1', 'cat-kept',     -450, 20260602),
                    ('t-unmapped', 'acct-1', 'cat-unmapped', -100, 20260603),
                    ('t-none',     'acct-1', NULL,           -100, 20260603);
            """)
        }

        let txns = try await db.fetchTransactionsForReports()
        let categories = Dictionary(uniqueKeysWithValues: txns.map { ($0.id, $0.categoryId) })
        #expect(categories == ["t-old": "cat-kept", "t-new": "cat-kept", "t-unmapped": "cat-unmapped", "t-none": nil])
    }

    /// A report figure's transactions open as the lines it counted: a split's
    /// children, under the parent's payee.
    @Test func reportTransactionsIncludeSplitLines() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO payees (id, name) VALUES ('payee-shop', 'Shop');
                INSERT INTO payee_mapping (id, targetId) VALUES ('payee-shop', 'payee-shop');
                INSERT INTO transactions (id, acct, description, amount, date, isParent, isChild, parent_id) VALUES
                    ('parent', 'acct-1', 'payee-shop', -10000, 20260602, 1, 0, NULL),
                    ('c1',     'acct-1', NULL,          -6000, 20260602, 0, 1, 'parent'),
                    ('c2',     'acct-1', NULL,          -4000, 20260602, 0, 1, 'parent');
            """)
        }

        let rows = try await db.fetchReportTransactions(ids: ["c1"])
        #expect(rows.map(\.id) == ["c1"])
        #expect(rows.first?.payeeName == "Shop")
    }

    @Test func excludesSplitParentsAndOrphanedChildren() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, tombstone) VALUES
                    ('main', 'acct-1', 10000, 20260601, 0);

                -- A live split: children count, the parent must not.
                INSERT INTO transactions (id, acct, amount, date, isParent, isChild, parent_id, tombstone) VALUES
                    ('live-parent', 'acct-1', -10000, 20260602, 1, 0, NULL,          0),
                    ('live-c1',     'acct-1',  -6000, 20260602, 0, 1, 'live-parent', 0),
                    ('live-c2',     'acct-1',  -4000, 20260602, 0, 1, 'live-parent', 0);

                -- A deleted split: the parent is tombstoned but its children
                -- still carry tombstone = 0. Neither may appear in reports.
                INSERT INTO transactions (id, acct, amount, date, isParent, isChild, parent_id, tombstone) VALUES
                    ('dead-parent', 'acct-1', -1000, 20260603, 1, 0, NULL,          1),
                    ('orphan-c1',   'acct-1',  -500, 20260603, 0, 1, 'dead-parent', 0),
                    ('orphan-c2',   'acct-1',  -500, 20260603, 0, 1, 'dead-parent', 0);
            """)
        }

        let ids = try await db.fetchTransactionsForReports().map(\.id).sorted()
        #expect(ids == ["live-c1", "live-c2", "main"])
    }

    // MARK: - custom_reports configs

    @Test func fetchesCustomReportConfigs() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            // A synced budget file carries upstream columns the app's own
            // migrations don't create; add them so the fetch reads real values.
            // (show_trend_lines is already added by migration 1780099200000.)
            try conn.execute(sql: """
                ALTER TABLE custom_reports ADD COLUMN date_static INTEGER DEFAULT 0;
                ALTER TABLE custom_reports ADD COLUMN include_current INTEGER DEFAULT 0;
                ALTER TABLE custom_reports ADD COLUMN sort_by TEXT DEFAULT 'desc';
                ALTER TABLE custom_reports ADD COLUMN trim_intervals INTEGER DEFAULT 0;

                INSERT INTO custom_reports
                    (id, name, mode, group_by, balance_type, interval, graph_type,
                     date_range, date_static, start_date, end_date, include_current,
                     show_empty, show_offbudget, show_hidden, show_uncategorized,
                     sort_by, show_trend_lines, trim_intervals,
                     conditions, conditions_op, tombstone)
                VALUES
                    ('r1', 'Category Spending', 'total', 'Category', 'Payment', 'Monthly',
                     'BarGraph', 'All time', 0, '2025-08-30', '2026-04-26', 1,
                     0, 0, 0, 0, 'name', 1, 1,
                     '[{"field":"transfer","op":"is","value":false,"type":"boolean"}]',
                     'and', 0),
                    ('r2', 'Deleted', 'total', 'Category', 'Payment', 'Monthly',
                     'BarGraph', 'All time', 0, NULL, NULL, 1,
                     0, 0, 0, 0, 'desc', 0, 0, NULL, 'and', 1);
            """)
        }

        let configs = try await db.fetchCustomReportConfigs(ids: ["r1", "r2", "missing"])
        #expect(configs.count == 1)
        let r1 = try #require(configs["r1"])
        #expect(r1.name == "Category Spending")
        #expect(r1.mode == "total")
        #expect(r1.groupBy == "Category")
        #expect(r1.balanceType == "Payment")
        #expect(r1.graphType == "BarGraph")
        #expect(r1.dateRange == "All time")
        #expect(r1.dateStatic == false)
        #expect(r1.includeCurrent == true)
        #expect(r1.sortBy == "name")
        #expect(r1.showTrendLines == true)
        #expect(r1.trimIntervals == true)
        #expect(r1.startDate == "2025-08-30")
        #expect(r1.endDate == "2026-04-26")
        #expect(r1.conditions?.first?.field == "transfer")
        #expect(r1.conditionsOp == "and")

        let empty = try await db.fetchCustomReportConfigs(ids: [])
        #expect(empty.isEmpty)
    }

    /// The app's own migration creates `custom_reports` without upstream's
    /// later columns (date_static, include_current, sort_by); the fetch must
    /// default them instead of failing.
    @Test func fetchesCustomReportConfigsWhenUpstreamColumnsMissing() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO custom_reports
                    (id, name, mode, group_by, balance_type, interval, graph_type,
                     date_range, conditions, conditions_op, tombstone)
                VALUES
                    ('r1', 'Net Worth', 'time', 'Group', 'Net', 'Weekly',
                     'LineGraph', 'Year to date', NULL, 'or', 0)
            """)
        }

        let configs = try await db.fetchCustomReportConfigs(ids: ["r1"])
        let r1 = try #require(configs["r1"])
        #expect(r1.name == "Net Worth")
        #expect(r1.interval == "Weekly")
        #expect(r1.dateStatic == false)
        #expect(r1.includeCurrent == false)
        #expect(r1.sortBy == "desc")
        #expect(r1.showTrendLines == false)
        #expect(r1.trimIntervals == false)
        #expect(r1.conditions == nil)
        #expect(r1.conditionsOp == "or")
    }

    // MARK: - firstDayOfWeekIdx preference

    @Test func firstDayOfWeekDefaultsToSunday() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        // No preferences table in this fixture: must default to 0 (Sunday).
        #expect(try await db.fetchFirstDayOfWeekIdx() == 0)
    }

    @Test func firstDayOfWeekReadsPreference() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT INTO preferences (id, value) VALUES ('firstDayOfWeekIdx', '1');
            """)
        }

        #expect(try await db.fetchFirstDayOfWeekIdx() == 1)
    }

    @Test func firstDayOfWeekDefaultsWhenRowMissingOrInvalid() async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT INTO preferences (id, value) VALUES ('defaultCurrencyCode', 'USD');
            """)
        }
        #expect(try await db.fetchFirstDayOfWeekIdx() == 0)

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO preferences (id, value) VALUES ('firstDayOfWeekIdx', 'bogus');
            """)
        }
        #expect(try await db.fetchFirstDayOfWeekIdx() == 0)
    }

    /// Upstream split-parent-note-filter.test.ts (#9836): a split's money is on
    /// its lines, so a note on the parent has to count for them.
    @Test(arguments: [
        ([("contains", "#test-tag")], -105_000),
        ([("hasTags", "#test-tag")], -105_000),
        ([("hasAnyTag", "#test-tag")], -105_000),
        ([("hasNoneOfTags", "#test-tag")], -14073),
        ([("is", "#test-tag")], -105_000),
        ([("is", "mine")], -4073),
        ([("matches", "^kro")], -14073),
        ([("contains", "kro"), ("doesNotContain", "mine")], -10000),
        // A missing note is empty text to a pattern, on the line and on its
        // parent, but an unsplit row has no parent to match on.
        ([("matches", "^(mine)?$")], -114_073),
        // Upstream checks the parent for the ops above only.
        ([("isNot", "#test-tag")], -114_073),
    ] as [([(String, String)], Int)])
    func splitLinesMatchTheirParentsNote(conditions: [(String, String)], total: Int) async throws {
        let (db, url) = try await makeDatabase()
        defer { cleanup(url) }

        try await db.dbQueueForTesting.write { conn in
            try conn.execute(sql: """
                INSERT INTO transactions (id, acct, amount, date, notes, isParent, isChild, parent_id) VALUES
                    ('n1', 'acc',   -5000, 20260105, '#test-tag', 0, 0, NULL),
                    ('p1', 'acc', -100000, 20260105, '#test-tag', 1, 0, NULL),
                    ('c1', 'acc',  -75000, 20260105, NULL,        0, 1, 'p1'),
                    ('c2', 'acc',  -25000, 20260105, NULL,        0, 1, 'p1'),
                    ('p2', 'acc',  -14073, 20260106, 'kro',       1, 0, NULL),
                    ('c3', 'acc',   -4073, 20260106, 'mine',      0, 1, 'p2'),
                    ('c4', 'acc',  -10000, 20260106, NULL,        0, 1, 'p2');
            """)
        }

        let filters = conditions.map { WidgetRuleCondition.makeMock(op: $0.0, field: "notes", stringValue: $0.1) }
        let matched = try await db.fetchTransactionsForReports()
            .filter { ConditionsFilter.matches(transaction: $0, conditions: filters, op: "and") }

        #expect(matched.reduce(0) { $0 + $1.amount } == total)
    }
}
