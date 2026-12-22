import Foundation
import GRDB
import os

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "BudgetDatabase")

enum BankSyncDatabaseError: Error, Equatable {
    case bankSyncLinkChanged
    case bankSyncRulesChanged
    case bankSyncMaterializationStale
    case bankSyncPendingPayeeConflict
}

struct BankSyncLocalLinkMigrationResult: Sendable, Equatable {
    let staleAccountIds: Set<String>
    let adoptedAccountIds: Set<String>
}

struct BankSyncRulesFingerprint: Sendable, Equatable {
    let data: Data

    static let empty = BankSyncRulesFingerprint(data: Data())
}

struct BankSyncRulesSnapshot {
    let rules: [Rule]
    let context: RuleContext
    let fingerprint: BankSyncRulesFingerprint
}

struct BankSyncLinkProposal: Sendable {
    let bank: Bank
    let created: Bool
    let revived: Bool
}

struct PreparedBankSyncInsert {
    let transaction: Transaction
    let messages: [CRDTMessage]
    let pendingPayees: [Payee]
    let maxLiveFinancialIdOccurrences: Int
}

struct BankSyncOpeningInsert {
    let transaction: Transaction
    let payee: Payee
    let messages: [CRDTMessage]
    let expectedInsertedIds: Set<String>
}

struct BankSyncOpeningUpdate {
    let expectedAmount: Int
    let transaction: Transaction
    let messages: [CRDTMessage]
    let expectedInsertedIds: Set<String>
}

// MARK: - Database Records (matching Actual's schema)

struct AccountRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "accounts"

    let id: String
    let name: String?
    let type: String?
    let offbudget: Int?
    let closed: Int?
    let tombstone: Int?
    let sortOrder: Double?
    let accountGroupId: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case offbudget
        case closed
        case tombstone
        case sortOrder = "sort_order"
        case accountGroupId = "account_group_id"
    }
}

struct AccountGroupRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "account_groups"
    let id: String
    let name: String?
    let sortOrder: Double?
    let tombstone: Int?
    enum CodingKeys: String, CodingKey {
        case id, name, tombstone
        case sortOrder = "sort_order"
    }
}

struct AccountMoveResult: Sendable {
    let accountId: String
    let groupId: String?
    let groupChanged: Bool
    let sortOrder: Double
    let movedSiblings: [SortOrder.Position]
}

struct TransactionRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "transactions"

    let id: String
    let isParent: Int?
    let isChild: Int?
    let acct: String?
    let category: String?
    let amount: Int?
    let description: String?
    let notes: String?
    let date: Int?
    let importedDescription: String?
    let transferredId: String?
    let cleared: Int?
    let reconciled: Int?
    let sortOrder: Double?
    let tombstone: Int?
    let parentId: String?

    enum CodingKeys: String, CodingKey {
        case id
        case isParent
        case isChild
        case acct
        case category
        case amount
        case description
        case notes
        case date
        case importedDescription = "imported_description"
        case transferredId = "transferred_id"
        case cleared
        case reconciled
        case sortOrder = "sort_order"
        case tombstone
        case parentId = "parent_id"
    }
}

struct CategoryRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "categories"

    let id: String
    let name: String?
    let isIncome: Int?
    let catGroup: String?
    let sortOrder: Double?
    let hidden: Int?
    let tombstone: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case isIncome = "is_income"
        case catGroup = "cat_group"
        case sortOrder = "sort_order"
        case hidden
        case tombstone
    }
}

struct CategoryGroupRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "category_groups"

    let id: String
    let name: String?
    let isIncome: Int?
    let sortOrder: Double?
    let hidden: Int?
    let tombstone: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case isIncome = "is_income"
        case sortOrder = "sort_order"
        case hidden
        case tombstone
    }
}

struct PayeeRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "payees"

    let id: String
    let name: String?
    let transferAcct: String?
    let tombstone: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case transferAcct = "transfer_acct"
        case tombstone
    }
}

struct PayeeMappingRecord: Codable, FetchableRecord, TableRecord {
    static let databaseTableName = "payee_mapping"

    let id: String
    let targetId: String?

    enum CodingKeys: String, CodingKey {
        case id
        case targetId
    }
}

// MARK: - Budget Database

/// SQLite access for a single budget file (GRDB).
///
/// Methods are deliberately split between async and sync, and new methods
/// must pick the side that matches their caller:
///
/// - **Async methods** are UI-facing reads called from `BudgetStore`
///   (`@MainActor`). They run via `await dbQueue.read { ... }` so the query
///   executes off the caller's executor and never blocks the main thread.
///   Any new read that feeds published UI state belongs here.
///
/// - **Sync (throwing, non-async) methods** are `SyncClient`'s transactional
///   paths: single-transaction shapes (insert/apply/filter messages, clock
///   persistence) that the actor must complete without a suspension point.
///   In particular, `saveClock` must stay synchronous — `SyncClient` relies
///   on the clock read → assignment → save sequence running without
///   interleaving (see the reentrancy comment in `SyncClient.swift`). Making
///   one of these async introduces an `await`, which opens an actor
///   reentrancy window mid-transaction. Any new write that participates in
///   CRDT message application or clock state belongs here.
/// Safe to share across actors: the only stored property is an immutable
/// GRDB `DatabaseQueue`, which serializes all access and is itself Sendable.
final class BudgetDatabase: Sendable {
    /// Only cross into Swift for possible receipts. Filter before LIMIT so pages stay full.
    private nonisolated static func visibleNotesSQL(_ column: String) -> String {
        "(CASE WHEN instr(\(column), '--- purchase-details:v') THEN visibleNotes(\(column)) ELSE \(column) END)"
    }

    func messageTimestamps(dataset: String, row: String) throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
            SELECT timestamp FROM messages_crdt
            WHERE dataset = ? AND row = ?
            ORDER BY timestamp
            """, arguments: [dataset, row])
        }
    }

    enum TransactionWriteError: Error, Equatable {
        case incompleteFinancialIdMessages
    }

    private let dbQueue: DatabaseQueue

    init(path: URL) throws {
        // Concurrent opens of the same file are expected: on a cold headless
        // Shortcut launch, the store's budget load races the temporary
        // connection `accountsForIntent()` opens for entity resolution. GRDB's
        // default busy mode (.immediateError) turns that brief overlap into a
        // spurious SQLITE_BUSY, which BudgetStore then treats as a failed
        // load. Wait for the lock instead — contention here is milliseconds.
        var config = Configuration()
        config.busyMode = .timeout(5)
        config.prepareDatabase { db in
            db.add(function: DatabaseFunction("visibleNotes", argumentCount: 1, pure: true) { values in
                String.fromDatabaseValue(values[0]).map { PurchaseNote($0).visibleText }
            })
        }
        dbQueue = try DatabaseQueue(path: path.path, configuration: config)
        try runPendingMigrations()
    }

    // MARK: - Schema Migrations

    /// Upstream Actual schema migrations we mirror. These only run if the source
    /// table exists and every `requiresColumns` column is present (otherwise
    /// they stay unapplied and are retried on a later open). When `addsColumn`
    /// is already present — a freshly downloaded file migrated by an up-to-date
    /// client — the migration is recorded as applied without executing, since
    /// the ALTER would fail with "duplicate column". CREATE migrations always
    /// run (CREATE TABLE IF NOT EXISTS handles idempotency).
    private static let upstreamSchemaMigrations: [(
        id: Int64, table: String, addsColumn: String?, requiresColumns: [String], sql: String
    )] = [
        // Second half of upstream 1765518577215 (multiple dashboards, see
        // createTableMigrations): widgets gain a page pointer. Files that
        // predate the migration get the column here so page-assignment CRDT
        // messages can land instead of being skipped.
        (1_765_518_577_216, "dashboard", "dashboard_page_id", [],
         "ALTER TABLE dashboard ADD COLUMN dashboard_page_id TEXT"),
        // Upstream 1694438752000 (goal templates) alters three tables; split
        // here so each waits for its own table, with the upstream id on the
        // first half and locally minted ids on the rest.
        (1_694_438_752_000, "zero_budgets", "goal", [],
         "ALTER TABLE zero_budgets ADD COLUMN goal INTEGER DEFAULT null"),
        (1_694_438_752_001, "reflect_budgets", "goal", [],
         "ALTER TABLE reflect_budgets ADD COLUMN goal INTEGER DEFAULT null"),
        (1_694_438_752_002, "categories", "goal_def", [],
         "ALTER TABLE categories ADD COLUMN goal_def TEXT DEFAULT null"),
        // Upstream 1720665000000 (long goal context), same split.
        (1_720_665_000_000, "zero_budgets", "long_goal", [],
         "ALTER TABLE zero_budgets ADD COLUMN long_goal INTEGER DEFAULT null"),
        (1_720_665_000_001, "reflect_budgets", "long_goal", [],
         "ALTER TABLE reflect_budgets ADD COLUMN long_goal INTEGER DEFAULT null"),
        // Upstream 1754611200000 also rewrites NULL template_settings to
        // '{"source": "ui"}', but no row can be NULL right after the ALTER's
        // default applies, so only the schema half is mirrored.
        (1_754_611_200_000, "categories", "template_settings", [],
         "ALTER TABLE categories ADD COLUMN template_settings JSON DEFAULT '{\"source\": \"notes\"}'"),
        (1_769_000_000_000, "schedules", "custom_upcoming_length", [],
         "ALTER TABLE schedules ADD COLUMN custom_upcoming_length TEXT DEFAULT NULL"),
        // Upstream 1778510362740 also creates cleanup_groups (see createTableMigrations).
        (1_778_510_362_741, "categories", "cleanup_def", [],
         "ALTER TABLE categories ADD COLUMN cleanup_def TEXT DEFAULT NULL"),
        (1_780_099_200_000, "custom_reports", "show_trend_lines", [],
         "ALTER TABLE custom_reports ADD COLUMN show_trend_lines INTEGER DEFAULT 0"),
        (1_780_327_681_000, "tags", "hidden", [],
         "ALTER TABLE tags ADD COLUMN hidden BOOLEAN DEFAULT 0"),
        // Locally minted id mirroring upstream's schedules feature, which
        // predates every migration in this list: old snapshots can lack
        // transactions.schedule, but the transaction fetches now select it
        // (posted scheduled transactions link back to their schedule), so
        // backfill the column here. Must precede the index migration below so
        // both apply in one open.
        (1_780_606_214_999, "transactions", "schedule", [],
         "ALTER TABLE transactions ADD COLUMN schedule TEXT"),
        (1_780_606_215_000, "accounts", "bank_sync_status", [],
         "ALTER TABLE accounts ADD COLUMN bank_sync_status TEXT"),
        // Upstream ships both indexes as one migration (1780606215001); split
        // here so each waits for its own columns.
        (1_780_606_215_001, "transactions", nil, ["acct", "tombstone"],
         "CREATE INDEX IF NOT EXISTS idx_transactions_acct_tombstone ON transactions(acct, tombstone)"),
        (1_780_606_215_002, "transactions", nil, ["schedule"],
         "CREATE INDEX IF NOT EXISTS idx_transactions_schedule ON transactions(schedule)"),
        // Locally minted ids for the bank-sync columns, which upstream added
        // long before any migration in this list: a snapshot old enough to
        // lack them would otherwise have nowhere for a link to land, and
        // nowhere for the web UI's own link messages to apply.
        (1_780_606_215_003, "accounts", "account_sync_source", [],
         "ALTER TABLE accounts ADD COLUMN account_sync_source TEXT"),
        (1_787_013_118_116, "accounts", "account_group_id", [],
         "ALTER TABLE accounts ADD COLUMN account_group_id TEXT DEFAULT NULL"),
        (1_780_606_215_004, "accounts", "last_sync", [],
         "ALTER TABLE accounts ADD COLUMN last_sync TEXT"),
    ]

    /// Tables added upstream after the original budget file was created. These run
    /// unconditionally so CRDT messages targeting these tables have somewhere to land.
    private static let createTableMigrations: [(id: Int64, table: String, sql: String)] = [
        (1_780_606_215_005, "bank_sync_local_links", """
            CREATE TABLE IF NOT EXISTS bank_sync_local_links (
                account_id TEXT PRIMARY KEY,
                external_account_id TEXT NOT NULL,
                source TEXT NOT NULL
            )
        """),
        // Envelope buffers are synced rows in Actual's zero_budget_months
        // table. Older files may not have received the table-creation
        // migration yet, but local writes still need a real CRDT target.
        (1_780_606_215_006, "zero_budget_months", """
            CREATE TABLE IF NOT EXISTS zero_budget_months (
                id TEXT PRIMARY KEY,
                buffered INTEGER NOT NULL DEFAULT 0
            )
        """),
        // Upstream 1765518577215 (multiple dashboards): pages table. Only the
        // schema half of upstream's migration — upstream also mints a default
        // "Main" page and moves widgets onto it, but that half generates no
        // CRDT messages and forks a fresh page id on every client that runs
        // it, so doing it here would add yet another divergent page. Pageless
        // widgets still render via the nil-page fallback (ReportsTabView's
        // resolvePageId → fetchWidgets(pageId: nil)).
        (1_765_518_577_215, "dashboard_pages", """
        CREATE TABLE IF NOT EXISTS dashboard_pages (
            id TEXT PRIMARY KEY,
            name TEXT,
            tombstone INTEGER DEFAULT 0
        )
        """),
        // Upstream 1768872504000 (Actual 26.4.0): payee locations. Same SQL
        // as upstream's migration, so we reuse its id — a file already
        // migrated by a modern client skips this cleanly.
        (1_768_872_504_000, "payee_locations", """
        CREATE TABLE IF NOT EXISTS payee_locations (
            id TEXT PRIMARY KEY,
            payee_id TEXT,
            latitude REAL,
            longitude REAL,
            created_at INTEGER,
            tombstone INTEGER DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_payee_locations_payee_id ON payee_locations (payee_id);
        CREATE INDEX IF NOT EXISTS idx_payee_locations_tombstone_payee_created ON payee_locations (tombstone, payee_id, created_at);
        CREATE INDEX IF NOT EXISTS idx_payee_locations_geo_tombstone ON payee_locations (tombstone, latitude, longitude)
        """),
        (1_770_000_000_001, "dashboard", """
            CREATE TABLE IF NOT EXISTS dashboard (
                id TEXT PRIMARY KEY,
                type TEXT,
                dashboard_page_id TEXT,
                x INTEGER DEFAULT 0,
                y INTEGER DEFAULT 0,
                width INTEGER DEFAULT 4,
                height INTEGER DEFAULT 2,
                meta TEXT,
                tombstone INTEGER NOT NULL DEFAULT 0
            )
        """),
        (1_770_000_000_002, "custom_reports", """
            CREATE TABLE IF NOT EXISTS custom_reports (
                id TEXT PRIMARY KEY,
                name TEXT,
                start_date TEXT,
                end_date TEXT,
                date_range TEXT,
                mode TEXT,
                group_by TEXT,
                interval TEXT,
                balance_type TEXT,
                show_empty INTEGER DEFAULT 0,
                show_offbudget INTEGER DEFAULT 0,
                show_hidden INTEGER DEFAULT 0,
                show_uncategorized INTEGER DEFAULT 0,
                selected_categories TEXT,
                graph_type TEXT,
                conditions TEXT,
                conditions_op TEXT,
                metadata TEXT,
                tombstone INTEGER NOT NULL DEFAULT 0
            )
        """),
        (1_778_510_362_740, "cleanup_groups", """
            CREATE TABLE IF NOT EXISTS cleanup_groups (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                tombstone INTEGER DEFAULT 0
            )
        """),
        (1_787_013_118_115, "account_groups", """
            CREATE TABLE IF NOT EXISTS account_groups (
                id TEXT PRIMARY KEY,
                name TEXT,
                sort_order REAL,
                tombstone INTEGER DEFAULT 0
            )
        """),
        // Defensive, like the two above: `banks` is upstream base schema, but
        // the bank-sync link writes both the row and the accounts.bank pointer
        // to it, and a runtime check on one without the other would only half
        // protect the write.
        (1_770_000_000_003, "banks", """
            CREATE TABLE IF NOT EXISTS banks (
                id TEXT PRIMARY KEY,
                bank_id TEXT,
                name TEXT,
                tombstone INTEGER DEFAULT 0
            )
        """),
        (1_770_000_000_004, "tags", """
            CREATE TABLE IF NOT EXISTS tags (
                id TEXT PRIMARY KEY,
                tag TEXT,
                color TEXT,
                description TEXT,
                hidden BOOLEAN DEFAULT 0,
                tombstone INTEGER DEFAULT 0
            )
        """),
    ]

    /// Migration ids Actuali mints itself, no upstream migration file has
    /// them (split halves of upstream migrations, plus defensive backfills).
    /// Actual's import validates a file's __migrations__ rows against its
    /// migrations directory and rejects unknown ids (loot-core
    /// migrations.ts, checkDatabaseValidity), so backups strip these before
    /// archiving. Any id added to upstreamSchemaMigrations or
    /// createTableMigrations that doesn't exist in upstream's migrations/
    /// directory MUST also be listed here.
    static let actualiOnlyMigrationIds: [Int64] = [
        1_765_518_577_216, // ALTER half of upstream 1765518577215 (dashboard_page_id)
        1_694_438_752_001, // second ALTER of upstream 1694438752000 (reflect goal)
        1_694_438_752_002, // third ALTER of upstream 1694438752000 (goal_def)
        1_720_665_000_001, // second ALTER of upstream 1720665000000 (reflect long_goal)
        1_770_000_000_001, // defensive CREATE dashboard
        1_770_000_000_002, // defensive CREATE custom_reports
        1_778_510_362_741, // ALTER half of upstream 1778510362740 (cleanup_def)
        1_780_606_214_999, // locally minted transactions.schedule backfill
        1_780_606_215_002, // second half of upstream index migration 1780606215001
        1_780_606_215_003, // locally minted accounts.account_sync_source backfill
        1_780_606_215_004, // locally minted accounts.last_sync backfill
        1_787_013_118_116, // locally minted accounts.account_group_id backfill
        1_787_013_118_117, // locally minted one-off replay of stored messages into created tables
        1_770_000_000_003, // defensive CREATE banks
        1_770_000_000_004, // defensive CREATE tags
        1_780_606_215_005, // device-local FinanceKit link identities
        1_780_606_215_006, // envelope buffer rows
    ]

    static let storedMessageReplayMigrationId: Int64 = 1_787_013_118_117

    /// Whether `runPendingMigrations()` would perform any write. Mirrors the
    /// guards of the write path below so a fully migrated file opens without
    /// ever taking the write lock — opening is a hot, concurrent path (see
    /// `init`). Migrations whose guards aren't satisfied yet (source table or
    /// required columns missing) are not work: the write path would skip them
    /// too. Internal for tests.
    static func pendingMigrationWork(_ db: Database) throws -> Bool {
        guard try db.tableExists("__migrations__") else { return true }
        let appliedIds = try Set(Int64.fetchAll(db, sql: "SELECT id FROM __migrations__"))

        if createTableMigrations.contains(where: { !appliedIds.contains($0.id) }) {
            return true
        }
        for migration in upstreamSchemaMigrations where !appliedIds.contains(migration.id) {
            guard try db.tableExists(migration.table) else { continue }
            let existing = try Set(db.columns(in: migration.table).map(\.name))
            guard migration.requiresColumns.allSatisfy(existing.contains) else { continue }
            // Runnable (ALTER/CREATE INDEX), or the column already exists and
            // needs its bookkeeping row — either way the write path has work.
            return true
        }
        if !appliedIds.contains(storedMessageReplayMigrationId) {
            return true
        }
        return false
    }

    private func runPendingMigrations() throws {
        guard try dbQueue.read({ try Self.pendingMigrationWork($0) }) else { return }
        try dbQueue.write { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS __migrations__ (id INTEGER PRIMARY KEY)")

            let appliedIds = try Set(Int64.fetchAll(db, sql: "SELECT id FROM __migrations__"))

            // CREATE migrations: run unconditionally (CREATE IF NOT EXISTS handles existing tables)
            var createdTables: [String] = []
            for migration in Self.createTableMigrations where !appliedIds.contains(migration.id) {
                logger.info("Applying create-table migration \(migration.id, privacy: .public)")
                try db.execute(sql: migration.sql)
                try db.execute(
                    sql: "INSERT INTO __migrations__ (id) VALUES (?)",
                    arguments: [migration.id]
                )
                createdTables.append(migration.table)
            }

            // Schema-guarded migrations: skip if the source table doesn't exist
            var addedColumns: [(table: String, column: String)] = []
            for migration in Self.upstreamSchemaMigrations where !appliedIds.contains(migration.id) {
                guard try db.tableExists(migration.table) else { continue }
                let existing = try Set(db.columns(in: migration.table).map(\.name))
                guard migration.requiresColumns.allSatisfy(existing.contains) else { continue }
                if let column = migration.addsColumn, existing.contains(column) {
                    // Downloaded file was already migrated by an up-to-date
                    // client; ALTER would fail with "duplicate column".
                    try db.execute(
                        sql: "INSERT INTO __migrations__ (id) VALUES (?)",
                        arguments: [migration.id]
                    )
                    continue
                }
                logger.info("Applying upstream schema migration \(migration.id, privacy: .public)")
                try db.execute(sql: migration.sql)
                try db.execute(
                    sql: "INSERT INTO __migrations__ (id) VALUES (?)",
                    arguments: [migration.id]
                )
                if let column = migration.addsColumn {
                    addedColumns.append((migration.table, column))
                }
            }

            // Messages for a table that didn't exist yet stay in messages_crdt
            // too, so a new table replays every column. Tables created before
            // this replay existed get it once, under storedMessageReplayMigrationId.
            let replayAllTables = !appliedIds.contains(Self.storedMessageReplayMigrationId)
            let replayTables = try (replayAllTables ? Self.createTableMigrations.map(\.table) : createdTables)
                .filter { try db.tableExists($0) }
            let tableColumns = try replayTables.flatMap { table in
                try db.columns(in: table).map { (table, $0.name) }
            }
            try Self.replayStoredMessages(db, into: addedColumns + tableColumns)
            if replayAllTables {
                try db.execute(
                    sql: "INSERT INTO __migrations__ (id) VALUES (?)",
                    arguments: [Self.storedMessageReplayMigrationId]
                )
            }
        }
    }

    /// CRDT messages targeting columns the local schema didn't have yet are
    /// skipped by applyMessages but kept in messages_crdt. Once a migration
    /// adds such a column, materialize the latest stored value per row so the
    /// data isn't missing until the next remote edit. HLC timestamp strings
    /// order lexicographically (filterNewMessages already relies on this), so
    /// MAX(timestamp) per row is the winning message.
    private static func replayStoredMessages(
        _ db: Database,
        into addedColumns: [(table: String, column: String)]
    ) throws {
        guard !addedColumns.isEmpty, try db.tableExists("messages_crdt") else { return }

        // Same whitelist as applyMessages: the stored messages are server
        // data, and device-local tables like bank_sync_local_links have no id.
        let schema = try syncableSchema(db)
        for (table, column) in addedColumns where schema[table]?.contains(column) == true {
            let rows = try Row.fetchAll(db, sql: """
            SELECT row, value, MAX(timestamp) AS ts
            FROM messages_crdt
            WHERE dataset = ? AND column = ?
            GROUP BY row
            """, arguments: [table, column])
            guard !rows.isEmpty else { continue }

            logger.info("Replaying \(rows.count, privacy: .public) stored message(s) into \(table, privacy: .public).\(column, privacy: .public)")
            let quotedTable = quotedIdentifier(table)
            let quotedColumn = quotedIdentifier(column)
            for row in rows {
                guard let rowId: String = row["row"], let value: String = row["value"] else { continue }
                try upsertValue(
                    db, table: quotedTable, column: quotedColumn,
                    rowId: rowId, value: CRDTValue.deserialize(value)
                )
            }
        }
    }

    // MARK: - Backup Support

    /// Writes a consistent single-file snapshot of the live database, regardless of journal mode.
    func snapshotDatabase(to url: URL) async throws {
        try await dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [url.path])
        }
    }

    // MARK: - Accounts

    /// Refuse to emit a CRDT update for an account that has been deleted
    /// locally, or whose new name another account already uses. The name check
    /// mirrors the web app's `validateAccountName` (exact match, closed
    /// accounts included).
    func validateAccountRename(id: String, name: String) throws {
        try dbQueue.read { db in
            let exists = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM accounts
            WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id]) ?? false
            guard exists else { throw AccountWriteError.accountNotFound }

            let taken = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM accounts
            WHERE name = ? AND id != ? AND tombstone IS NOT 1
            """, arguments: [name, id]) ?? false
            if taken {
                throw AccountWriteError.duplicateAccountName(name)
            }
        }
    }

    func fetchAccounts() async throws -> [Account] {
        try await dbQueue.read { db in
            let records = try AccountRecord
                .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
                .order(Column("sort_order").asc)
                .fetchAll(db)

            // Balances in one grouped query instead of a SUM per account (N+1).
            // Split transactions are stored as a parent row carrying the full
            // amount plus child rows carrying each portion, so the children sum
            // to the parent. We must exclude parents (isParent = 0) or every
            // split would be counted twice — matching Actual's own aggregate
            // semantics and fetchTransactionsForReports(). We must also exclude
            // children whose parent is tombstoned or missing: deleting a split
            // tombstones the parent but leaves the child rows with tombstone =
            // 0, so a per-row tombstone check alone would still count those
            // orphans, and upstream's alive view joins the parent row itself,
            // so a child whose parent row never materialized doesn't count
            // either. Transfer legs still count; accounts with no transactions
            // get 0.
            //
            // date IS NOT NULL mirrors upstream v_transactions_internal: a
            // CRDT update for a row whose insert messages are gone (e.g.
            // after a sync reset) materializes a half-applied row with no
            // date, which official clients never show or count (GH #275).
            let balanceRows = try Row.fetchAll(db, sql: """
            SELECT t.acct AS acct, COALESCE(SUM(t.amount), 0) AS balance
            FROM transactions t
            LEFT JOIN transactions p ON p.id = t.parent_id
            WHERE t.acct IS NOT NULL
              AND t.date IS NOT NULL
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "p"))
              AND (t.isParent = 0 OR t.isParent IS NULL)
            GROUP BY t.acct
            """)
            var balances: [String: Int] = [:]
            for row in balanceRows {
                guard let acct: String = row["acct"] else { continue }
                balances[acct] = row["balance"] ?? 0
            }

            return records.map { record in
                Account(
                    id: record.id,
                    name: record.name ?? "Unknown",
                    type: AccountType(rawValue: record.type ?? "checking") ?? .checking,
                    offBudget: record.offbudget == 1,
                    closed: record.closed == 1,
                    sortOrder: Int(record.sortOrder ?? 0),
                    groupId: record.accountGroupId,
                    balance: balances[record.id] ?? 0
                )
            }
        }
    }

    func fetchAccountGroups() async throws -> [AccountGroup] {
        try await dbQueue.read { db in
            try AccountGroupRecord.filter(Column("tombstone") == 0 || Column("tombstone") == nil)
                .order(Column("sort_order").asc, Column("id").asc).fetchAll(db).map {
                    AccountGroup(id: $0.id, name: $0.name ?? "Unknown", sortOrder: $0.sortOrder ?? 0)
                }
        }
    }

    func insertAccountGroup(id: String, name: String) throws -> AccountGroup {
        try dbQueue.write { db in
            let last = try Double.fetchOne(db, sql: "SELECT MAX(sort_order) FROM account_groups WHERE tombstone IS NOT 1") ?? 0
            let group = AccountGroup(id: id, name: name, sortOrder: last + SortOrder.increment)
            try db.execute(sql: "INSERT INTO account_groups (id, name, sort_order, tombstone) VALUES (?, ?, ?, 0)", arguments: [id, name, group.sortOrder])
            return group
        }
    }

    func renameAccountGroup(id: String, name: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE account_groups SET name = ? WHERE id = ?", arguments: [name, id])
        }
    }

    func deleteAccountGroup(id: String) throws -> [String] {
        try dbQueue.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM accounts WHERE account_group_id = ?", arguments: [id])
            try db.execute(sql: "UPDATE accounts SET account_group_id = NULL WHERE account_group_id = ?", arguments: [id])
            try db.execute(sql: "UPDATE account_groups SET tombstone = 1 WHERE id = ?", arguments: [id])
            return ids
        }
    }

    func setAccountGroup(accountId: String, groupId: String?) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE accounts SET account_group_id = ? WHERE id = ?", arguments: [groupId, accountId])
        }
    }

    func setAccountClosed(accountId: String, closed: Bool) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE accounts SET closed = ? WHERE id = ?", arguments: [closed ? 1 : 0, accountId])
        }
    }

    func tombstoneAccount(accountId: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
        }
    }

    /// Whether the account has any non-deleted transaction. Unlike
    /// `hasAnyTransactionRow`, deleted rows don't count: upstream's close
    /// only deletes an account outright when `v_transactions` is empty for it.
    /// A NULL tombstone counts as alive, as in every other query here.
    func hasLiveTransactions(accountId: String) async throws -> Bool {
        try await dbQueue.read { db in
            try Bool.fetchOne(db, sql: """
            SELECT EXISTS (
                SELECT 1 FROM transactions
                WHERE acct = ? AND (tombstone = 0 OR tombstone IS NULL)
            )
            """, arguments: [accountId]) ?? false
        }
    }

    struct ForceCloseTargets: Sendable {
        /// Every live row in the account (split children included).
        let transactionIds: [String]
        /// Transfer partners to unlink; rows in the account itself are
        /// tombstoned anyway, so they are left out.
        let partnerIds: [String]
    }

    /// Same live predicate as the account balance, so every row the write
    /// below tombstones gets a CRDT message.
    func forceCloseTargets(accountId: String) throws -> ForceCloseTargets {
        try dbQueue.read { db in
            let ids = try String.fetchAll(db, sql: """
            SELECT id FROM transactions WHERE acct = ? AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: [accountId])
            let partners = try String.fetchAll(db, sql: """
            SELECT p.id FROM transactions t JOIN transactions p ON p.id = t.transferred_id
            WHERE t.acct = ? AND (t.tombstone = 0 OR t.tombstone IS NULL) AND p.acct != ?
            """, arguments: [accountId, accountId])
            return ForceCloseTargets(transactionIds: ids, partnerIds: partners)
        }
    }

    /// Delete the account, its transactions and its transfer payee, and unlink
    /// the partner legs, with all CRDT messages, in one SQLite transaction.
    func forceCloseAccount(
        accountId: String,
        targets: ForceCloseTargets,
        transferPayeeId: String,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try db.execute(sql: "UPDATE transactions SET tombstone = 1 WHERE acct = ?", arguments: [accountId])
            for partnerId in targets.partnerIds {
                try db.execute(sql: "UPDATE transactions SET description = NULL, transferred_id = NULL WHERE id = ?", arguments: [partnerId])
            }
            try db.execute(sql: "UPDATE accounts SET tombstone = 1 WHERE id = ?", arguments: [accountId])
            try db.execute(sql: "UPDATE payees SET tombstone = 1 WHERE id = ?", arguments: [transferPayeeId])
            return try Self.insertMessageRows(db, messages)
        }
    }

    struct AccountGroupMoveResult: Equatable {
        let id: String
        let sortOrder: Double
        let movedSiblings: [SortOrder.Position]
    }

    /// Move a group in the shared account-group order. The sort_order messages
    /// are understood by Actual's web/PWA clients as well as Actuali.
    func moveAccountGroup(id: String, before targetId: String?) throws -> AccountGroupMoveResult {
        try dbQueue.write { db in
            guard try Row.fetchOne(db, sql: """
                SELECT 1 FROM account_groups
                WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id]) != nil else {
                throw DatabaseError(message: "Account group no longer exists")
            }

            let siblings = try Row.fetchAll(db, sql: """
                SELECT id, sort_order FROM account_groups
                WHERE id != ? AND tombstone IS NOT 1
                ORDER BY sort_order, id
            """, arguments: [id]).map { row in
                SortOrder.Position(id: row["id"], sortOrder: row["sort_order"] ?? 0)
            }
            let placement = SortOrder.shove(siblings, before: targetId)

            for moved in placement.moved {
                try db.execute(
                    sql: "UPDATE account_groups SET sort_order = ? WHERE id = ?",
                    arguments: [moved.sortOrder, moved.id]
                )
            }
            try db.execute(
                sql: "UPDATE account_groups SET sort_order = ? WHERE id = ?",
                arguments: [placement.sortOrder, id]
            )
            return AccountGroupMoveResult(id: id, sortOrder: placement.sortOrder, movedSiblings: placement.moved)
        }
    }

    func moveAccount(accountId: String, toGroupId: String?, beforeAccountId: String?) throws -> AccountMoveResult {
        try dbQueue.write { db in
            guard let source = try Row.fetchOne(db, sql: "SELECT offbudget, closed, account_group_id FROM accounts WHERE id = ?", arguments: [accountId]) else {
                throw DatabaseError(message: "Account no longer exists")
            }
            let offBudget: Int = source["offbudget"] ?? 0
            let closed: Int = source["closed"] ?? 0
            let fromGroupId: String? = source["account_group_id"]
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, sort_order FROM accounts
            WHERE (tombstone IS NULL OR tombstone != 1)
              AND COALESCE(offbudget, 0) = ? AND COALESCE(closed, 0) = ?
              AND account_group_id IS ? AND id != ?
            ORDER BY sort_order, id
            """, arguments: [offBudget, closed, toGroupId, accountId])
            let positions = try rows.map { row -> SortOrder.Position in
                guard let id: String = row["id"] else { throw DatabaseError(message: "Invalid account row") }
                return SortOrder.Position(id: id, sortOrder: row["sort_order"] ?? 0)
            }
            let placement = SortOrder.shove(positions, before: beforeAccountId)
            try db.execute(sql: "UPDATE accounts SET account_group_id = ?, sort_order = ? WHERE id = ?", arguments: [toGroupId, placement.sortOrder, accountId])
            for moved in placement.moved {
                try db.execute(sql: "UPDATE accounts SET sort_order = ? WHERE id = ?", arguments: [moved.sortOrder, moved.id])
            }
            return AccountMoveResult(
                accountId: accountId,
                groupId: toGroupId,
                groupChanged: fromGroupId != toGroupId,
                sortOrder: placement.sortOrder,
                movedSiblings: placement.moved
            )
        }
    }

    /// A month's income and spending for the accounts tab's summary group
    /// (GH #256), on the same footing as the budget tab's Income and Spent.
    struct AccountsMonthSummary: Equatable {
        var incomeCents = 0
        /// Spending sign-flipped to read as money out, so a normal month is
        /// positive. Net activity, like the budget tab's Spent (GH #212):
        /// refunds offset spending, and a month whose refunds outweigh it
        /// goes negative — the same figure the budget tab shows, so both
        /// tabs stay in step.
        var expenseCents = 0

        /// What the month kept: income less what actually went out. A net
        /// refund makes `expenseCents` negative and so adds here, which is
        /// the cash that stayed.
        var netCents: Int {
            incomeCents - expenseCents
        }
    }

    /// Income and spending for one "yyyy-MM" month.
    ///
    /// Same scope as the budget month's income/spent so the two tabs agree
    /// (GH #256): categorised transactions in on-budget accounts only, with
    /// hidden categories and hidden groups left out the way the budget tab's
    /// Income/Spent totals leave them out. Income is the income categories'
    /// activity, expenses the rest — so an off-budget account's spending
    /// doesn't land in either, and transfers need no special-casing (an
    /// on-budget↔on-budget transfer carries no category; a categorised leg
    /// into an off-budget account is spending, as upstream counts it).
    /// Split parents are excluded and their children counted, matching the
    /// budget's spent query. Deleted accounts are excluded as well: upstream
    /// tombstones an account's transactions along with it, so a live
    /// transaction left on a tombstoned account is a sync-race orphan the
    /// all-accounts balance above the card doesn't count either.
    func fetchAccountsMonthSummary(
        month: String,
        excludingCategoryIds: Set<String> = []
    ) async throws -> AccountsMonthSummary {
        let monthStart = Self.monthStringToInt(month) * 100
        return try await fetchAccountsMonthSummary(
            dates: (monthStart + 1)...(monthStart + 31),
            excludingCategoryIds: excludingCategoryIds
        )
    }

    func fetchAccountsMonthSummary(
        dates: ClosedRange<Int>,
        excludingCategoryIds: Set<String> = []
    ) async throws -> AccountsMonthSummary {
        try await dbQueue.read { db in
            // Categories the user left out of Spent drop out of expense only,
            // so Net stays Income less the Spent shown beside it, as the
            // Budget tab's Saved does.
            let excluded = excludingCategoryIds.sorted()
            let excludedClause = excluded.isEmpty
                ? ""
                : " OR c.id IN (\(Array(repeating: "?", count: excluded.count).joined(separator: ", ")))"
            guard let row = try Row.fetchOne(db, sql: """
            SELECT
                COALESCE(SUM(CASE WHEN c.is_income = 1 THEN t.amount ELSE 0 END), 0) AS income,
                COALESCE(SUM(CASE WHEN c.is_income = 1\(excludedClause) THEN 0 ELSE -t.amount END), 0) AS expense
            FROM transactions t
            LEFT JOIN category_mapping cm ON cm.id = t.category
            JOIN categories c ON c.id = COALESCE(cm.transferId, t.category)
            JOIN category_groups g ON g.id = c.cat_group
            JOIN accounts a ON a.id = t.acct
            LEFT JOIN transactions par ON par.id = t.parent_id
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND (t.isParent = 0 OR t.isParent IS NULL)
              AND \(Self.aliveChildPredicate(parent: "par"))
              AND (c.tombstone = 0 OR c.tombstone IS NULL)
              AND (c.hidden = 0 OR c.hidden IS NULL)
              AND (g.tombstone = 0 OR g.tombstone IS NULL)
              AND (g.hidden = 0 OR g.hidden IS NULL)
              AND a.offbudget = 0
              AND (a.tombstone = 0 OR a.tombstone IS NULL)
              AND t.date BETWEEN ? AND ?
            """, arguments: StatementArguments(excluded) + [dates.lowerBound, dates.upperBound]) else {
                return AccountsMonthSummary()
            }
            let income: Int = row["income"] ?? 0
            let expense: Int = row["expense"] ?? 0
            return AccountsMonthSummary(incomeCents: income, expenseCents: expense)
        }
    }

    // MARK: - Transactions

    /// Alive-child filter for every query that counts split children:
    /// mirrors upstream v_transactions_internal_alive, which joins the
    /// parent row of every is_child = 1 row and requires it to exist with
    /// tombstone = 0, so children of tombstoned or never-materialized
    /// parents count nowhere. `parent` is the joined parent row's alias.
    private static func aliveChildPredicate(parent: String) -> String {
        "(t.isChild = 0 OR t.isChild IS NULL OR (\(parent).id IS NOT NULL AND (\(parent).tombstone = 0 OR \(parent).tombstone IS NULL)))"
    }

    /// FROM + display-name joins for queries that list split children:
    /// a child with no payee of its own shows its parent's. `par` is the
    /// parent row `aliveChildPredicate(parent: "par")` checks.
    private static let splitAwareJoins = """
    FROM transactions t
    LEFT JOIN payee_mapping pm ON pm.id = t.description
    LEFT JOIN payees p ON p.id = pm.targetId
    -- Transfer payees carry no name; their display name is the
    -- linked account's name (matches Actual's v_payees view).
    LEFT JOIN accounts pa ON pa.id = p.transfer_acct
        AND (pa.tombstone = 0 OR pa.tombstone IS NULL)
    -- Parent's payee, as the fallback for split children.
    LEFT JOIN transactions par ON par.id = t.parent_id
    LEFT JOIN payee_mapping ppm ON ppm.id = par.description
    LEFT JOIN payees pp ON pp.id = ppm.targetId
    LEFT JOIN accounts ppa ON ppa.id = pp.transfer_acct
        AND (ppa.tombstone = 0 OR ppa.tombstone IS NULL)
    LEFT JOIN category_mapping cm ON cm.id = t.category
    LEFT JOIN categories c ON c.id = COALESCE(cm.transferId, t.category)
    """

    /// FROM + WHERE behind every category's Spent figure; see the spent
    /// query in fetchBudgetMonth for why each condition is there. Callers
    /// append their own date bounds with AND.
    private static let spentSource = """
    FROM transactions t
    LEFT JOIN category_mapping cm ON cm.id = t.category
    LEFT JOIN accounts a ON a.id = t.acct
    LEFT JOIN transactions p ON p.id = t.parent_id
    WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
      AND \(aliveChildPredicate(parent: "p"))
      AND (t.isParent = 0 OR t.isParent IS NULL)
      AND t.category IS NOT NULL
      AND a.offbudget = 0
      AND (a.tombstone = 0 OR a.tombstone IS NULL)
    """

    /// Payee history includes split lines. They can inherit the parent's payee
    /// and must be excluded when that parent is missing or tombstoned.
    private static let splitAwareTransactionSelect = """
    SELECT
        t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
        COALESCE(t.description, par.description) AS description, t.notes, t.date, t.imported_description,
        t.schedule,
        t.transferred_id, t.cleared, t.reconciled, t.sort_order,
        t.tombstone, t.parent_id, t.starting_balance_flag,
        COALESCE(pa.name, p.name, ppa.name, pp.name) as payee_name,
        c.name as category_name,
        CASE WHEN t.description IS NULL THEN pp.transfer_acct ELSE p.transfer_acct END AS transfer_acct, pm.targetId AS mapped_payee
    \(splitAwareJoins)
    WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
      AND t.date IS NOT NULL
      AND t.acct IS NOT NULL
      AND \(aliveChildPredicate(parent: "par"))
    """

    /// Whole-transaction reads exclude children to avoid counting split amounts twice.
    private static let transactionSelect = splitAwareTransactionSelect + " AND (t.isChild = 0 OR t.isChild IS NULL)"

    private static func mapTransaction(_ row: Row) -> Transaction {
        Transaction(
            id: row["id"],
            accountId: row["acct"] ?? "",
            date: row["date"] ?? 0,
            amount: row["amount"] ?? 0,
            payeeId: row["description"],
            payeeName: row["payee_name"],
            categoryId: row["category"],
            categoryName: row["category_name"],
            notes: row["notes"],
            cleared: row["cleared"] == 1,
            reconciled: row["reconciled"] == 1,
            transferId: row["transferred_id"],
            isParent: row["isParent"] == 1,
            parentId: row["parent_id"],
            tombstone: row["tombstone"] == 1,
            sortOrder: row["sort_order"],
            importedPayee: row["imported_description"],
            schedule: row["schedule"],
            // Only the live transaction query selects this nullable flag.
            startingBalanceFlag: (row["starting_balance_flag"] ?? 0) == 1,
            transferAcct: row["transfer_acct"],
            // Only selected when fetchTransactions was given an anchor; a
            // missing column reads as nil.
            runningBalance: row["running_balance"]
        )
    }

    func fetchSubscriptions(today: DayDate = .today()) async throws -> [SubscriptionCandidate] {
        let schedules = try await fetchSchedules()
        return try await dbQueue.read { db in
            let rows = try Row.fetchCursor(db, sql: Self.transactionSelect + """

              AND t.date BETWEEN ? AND ? AND t.amount < 0
              AND t.transferred_id IS NULL AND p.transfer_acct IS NULL
              AND COALESCE(t.starting_balance_flag, 0) = 0
              AND t.acct IN (SELECT id FROM accounts WHERE COALESCE(closed, 0) = 0 AND COALESCE(tombstone, 0) = 0)
              AND t.description IS NOT NULL
            ORDER BY t.date DESC, t.id
            """, arguments: [today.adding(months: -36).adding(days: -5).yyyymmdd, today.yyyymmdd])
            var histories: [SubscriptionCandidate.Key: [Transaction]] = [:]
            while let row = try rows.next() {
                let payee: String = row["mapped_payee"] ?? row["description"]
                guard !payee.isEmpty else { continue }
                let key = SubscriptionCandidate.Key(account: row["acct"], payee: payee)
                if histories[key, default: []].count < 3 {
                    histories[key, default: []].append(Self.mapTransaction(row))
                }
            }
            return histories.compactMap { key, charges in
                SubscriptionCandidate(key: key, charges: charges, schedules: schedules, today: today)
            }.sorted { ($0.latest.date, $0.id) > ($1.latest.date, $1.id) }
        }
    }

    /// Single live transaction by id, with display names. Nil when missing or
    /// tombstoned (notification tap-through falls back to the list).
    func fetchTransaction(id: String) async throws -> Transaction? {
        try await dbQueue.read { db in
            try Row.fetchOne(db, sql: Self.transactionSelect + " AND t.id = ?", arguments: [id])
                .map(Self.mapTransaction)
        }
    }

    /// The live transactions among `ids`, newest first, with display names.
    func fetchTransactions(ids: [String]) async throws -> [Transaction] {
        try await fetchTransactions(ids: ids, query: Self.transactionSelect + " AND t.id")
    }

    func fetchTransactions(payeeIds: [String]) async throws -> [Transaction] {
        let query = Self.splitAwareTransactionSelect + " AND COALESCE(t.description, par.description)"
        return try await fetchTransactions(ids: payeeIds, query: query)
    }

    private func fetchTransactions(ids: [String], query: String) async throws -> [Transaction] {
        guard !ids.isEmpty else { return [] }
        return try await dbQueue.read { db in
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
            return try Row.fetchAll(db, sql: query + """
             IN (\(placeholders))
            ORDER BY t.date DESC, t.sort_order DESC
            """, arguments: StatementArguments(ids)).map(Self.mapTransaction)
        }
    }

    /// Rows per page in the transaction lists. One page is the default for
    /// `fetchTransactions`, and TransactionPager treats a shorter page as
    /// the end of the result set.
    static let transactionPageSize = 500

    /// Page through transactions newest-first, optionally scoped to one
    /// account and/or filtered by a free-text search. `search` applies the
    /// TransactionSearchMatcher semantics (payee, category, notes, and
    /// progressive amount matching) in SQL so it covers full history, not
    /// just the loaded page. `statusFilter` filters in SQL for the same
    /// reason: pages stay full-sized and cover full history.
    func fetchTransactions(
        accountId: String? = nil,
        accountIds: [String]? = nil,
        startDate: Int? = nil,
        endDate: Int? = nil,
        limit: Int = BudgetDatabase.transactionPageSize,
        offset: Int = 0,
        search: String? = nil,
        statusFilter: TransactionStatusFilter = .all,
        runningBalanceStartingAt: Int? = nil,
        creditCardCycle: (start: DayDate, end: DayDate)? = nil
    ) async throws -> [Transaction] {
        try await dbQueue.read { db in
            let includesRunningBalance = runningBalanceStartingAt != nil && accountId != nil
            // The list's display payee: own payee first (transfer payees show
            // the linked account's name), else the split children's agreed
            // payee. Referenced by both SELECT and the search filter, which
            // must match what the row visibly shows.
            let payeeNameSQL = "COALESCE(pa.name, p.name, cpa.name, cp.name)"
            let transactionSourceSQL = if includesRunningBalance {
                """
                (
                    SELECT register_tx.*,
                           ? - COALESCE(
                               SUM(register_tx.amount) OVER (
                                   ORDER BY register_tx.date DESC, register_tx.sort_order DESC
                                   ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
                               ), 0
                           ) AS running_balance
                    FROM transactions register_tx
                    WHERE (register_tx.tombstone = 0 OR register_tx.tombstone IS NULL)
                      AND (register_tx.isChild = 0 OR register_tx.isChild IS NULL)
                      AND register_tx.date IS NOT NULL
                      AND register_tx.acct = ?
                )
                """
            } else {
                "transactions"
            }
            var sql = """
            SELECT
                t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
                t.description, t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id,
                \(payeeNameSQL) as payee_name,
                c.name as category_name,
                p.transfer_acct as transfer_acct
                \(includesRunningBalance ? ", t.running_balance" : "")
            FROM \(transactionSourceSQL) t
            LEFT JOIN payee_mapping pm ON pm.id = t.description
            LEFT JOIN payees p ON p.id = pm.targetId
            -- Transfer payees carry no name; their display name is the
            -- linked account's name (matches Actual's v_payees view).
            LEFT JOIN accounts pa ON pa.id = p.transfer_acct
                AND (pa.tombstone = 0 OR pa.tombstone IS NULL)
            -- Split parents may carry no payee of their own (payees can
            -- live on the children, GH #47). When the live children agree
            -- on one payee, display it; mixed payees resolve NULL and the
            -- row uses "No payee" with "Split" on the category line.
            LEFT JOIN (
                SELECT ct.parent_id AS parent_id,
                       CASE WHEN COUNT(DISTINCT ct.description) = 1
                            THEN MIN(ct.description) END AS payee
                FROM transactions ct
                WHERE ct.isChild = 1
                  AND (ct.tombstone = 0 OR ct.tombstone IS NULL)
                  AND ct.description IS NOT NULL
                GROUP BY ct.parent_id
            ) child_payee ON t.isParent = 1 AND child_payee.parent_id = t.id
            LEFT JOIN payee_mapping cpm ON cpm.id = child_payee.payee
            LEFT JOIN payees cp ON cp.id = cpm.targetId
            LEFT JOIN accounts cpa ON cpa.id = cp.transfer_acct
                AND (cpa.tombstone = 0 OR cpa.tombstone IS NULL)
            LEFT JOIN category_mapping cm ON cm.id = t.category
            LEFT JOIN categories c ON c.id = COALESCE(cm.transferId, t.category)
            \(statusFilter == .uncategorized ? Self.uncategorizedFilterJoins : "")
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND (t.isChild = 0 OR t.isChild IS NULL)
              AND t.date IS NOT NULL
              AND t.acct IS NOT NULL
            """

            var arguments: [(any DatabaseValueConvertible)?] = []

            if includesRunningBalance, let runningBalanceStartingAt, let accountId {
                arguments.append(runningBalanceStartingAt)
                arguments.append(accountId)
            }

            if let accountId {
                sql += " AND t.acct = ?"
                arguments.append(accountId)
            }

            if let accountIds {
                guard !accountIds.isEmpty else { return [] }
                let placeholders = Array(repeating: "?", count: accountIds.count).joined(separator: ", ")
                sql += " AND t.acct IN (\(placeholders))"
                for id in accountIds {
                    arguments.append(id)
                }
            }

            if let creditCardCycle {
                sql += " AND ((t.date >= ? AND t.date <= ?) OR (t.notes LIKE '%#stmt-%' AND t.transferred_id IS NULL))"
                arguments.append(creditCardCycle.start.yyyymmdd)
                arguments.append(creditCardCycle.end.yyyymmdd)
            } else {
                if let startDate {
                    sql += " AND t.date >= ?"
                    arguments.append(startDate)
                }

                if let endDate {
                    sql += " AND t.date <= ?"
                    arguments.append(endDate)
                }
            }

            switch statusFilter {
            case .all:
                break
            case .uncategorized:
                // The chip also surfaces split parents the dedicated list
                // excludes: the list renders a split as one collapsed parent
                // row and drops the children (`isChild = 0`), so a parent
                // with a live uncategorized child must appear here or the
                // split is invisible under the filter.
                sql += " AND (\(Self.uncategorizedConditions)"
                    + " OR \(Self.uncategorizedSplitParentConditions))"
            case .uncleared:
                sql += " AND (t.cleared = 0 OR t.cleared IS NULL)"
            case .cleared:
                sql += " AND t.cleared = 1 AND (t.reconciled = 0 OR t.reconciled IS NULL)"
            case .reconciled:
                sql += " AND t.reconciled = 1"
            case .unreconciled:
                sql += " AND (t.reconciled = 0 OR t.reconciled IS NULL)"
            }

            if let search {
                let matcher = TransactionSearchMatcher(search)
                if !matcher.text.isEmpty {
                    let escaped = matcher.text
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "%", with: "\\%")
                        .replacingOccurrences(of: "_", with: "\\_")
                    let pattern = "%\(escaped)%"
                    var clauses = [
                        "\(payeeNameSQL) LIKE ? ESCAPE '\\'",
                        "c.name LIKE ? ESCAPE '\\'",
                        "\(Self.visibleNotesSQL("t.notes")) LIKE ? ESCAPE '\\'",
                    ]

                    arguments.append(contentsOf: [pattern, pattern, pattern])
                    // ponytail: Keep split-child matching in SQL so pagination still
                    // spans full history; the correlated EXISTS only probes children
                    // belonging to the current parent row.
                    clauses.append("""
                        EXISTS (
                            SELECT 1
                            FROM transactions child
                            LEFT JOIN payee_mapping cpm ON cpm.id = child.description
                            LEFT JOIN payees cpay ON cpay.id = cpm.targetId
                            LEFT JOIN accounts child_account ON child_account.id = cpay.transfer_acct
                                AND (child_account.tombstone = 0 OR child_account.tombstone IS NULL)
                            WHERE child.parent_id = t.id
                              AND (child.tombstone = 0 OR child.tombstone IS NULL)
                              AND (
                                  COALESCE(child_account.name, cpay.name) LIKE ? ESCAPE '\\'
                                  OR \(Self.visibleNotesSQL("child.notes")) LIKE ? ESCAPE '\\'
                              )
                        )
                    """)

                    arguments.append(contentsOf: [pattern, pattern])
                    if let range = matcher.amountCentsRange {
                        clauses.append("ABS(t.amount) BETWEEN ? AND ?")
                        arguments.append(range.lowerBound)
                        arguments.append(range.upperBound)
                    }
                    sql += " AND (" + clauses.joined(separator: " OR ") + ")"
                }
            }

            sql += " ORDER BY t.date DESC, t.sort_order DESC LIMIT ? OFFSET ?"
            arguments.append(limit)
            arguments.append(offset)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            let mapped = rows.map(Self.mapTransaction)
            if let creditCardCycle {
                return mapped.filter {
                    CreditCardCycle.isTransactionInCycle(
                        date: $0.date,
                        notes: $0.notes,
                        isTransfer: $0.transferId != nil,
                        start: creditCardCycle.start,
                        end: creditCardCycle.end
                    )
                }
            }
            return mapped
        }
    }

    private static let childTransactionSelect = """
    SELECT
        t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
        t.description, t.notes, t.date, t.imported_description,
        t.schedule,
        t.transferred_id, t.cleared, t.reconciled, t.sort_order,
        t.tombstone, t.parent_id,
        COALESCE(pa.name, p.name) as payee_name,
        c.name as category_name,
        p.transfer_acct as transfer_acct
    FROM transactions t
    LEFT JOIN payee_mapping pm ON pm.id = t.description
    LEFT JOIN payees p ON p.id = pm.targetId
    LEFT JOIN accounts pa ON pa.id = p.transfer_acct
        AND (pa.tombstone = 0 OR pa.tombstone IS NULL)
    LEFT JOIN category_mapping cm ON cm.id = t.category
    LEFT JOIN categories c ON c.id = COALESCE(cm.transferId, t.category)
    WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
    """

    /// All live children of a split parent, in entry order (descending
    /// sort_order, matching the list convention).
    func fetchChildTransactions(parentId: String) async throws -> [Transaction] {
        try await dbQueue.read { db in
            try Row.fetchAll(
                db,
                sql: Self.childTransactionSelect + " AND t.parent_id = ? ORDER BY t.sort_order DESC",
                arguments: [parentId]
            ).map(Self.mapTransaction)
        }
    }

    /// Single live split child by id — `fetchTransaction` skips children.
    func fetchSplitChild(id: String) async throws -> Transaction? {
        try await dbQueue.read { db in
            try Row.fetchOne(db, sql: Self.childTransactionSelect + " AND t.isChild = 1 AND t.id = ?", arguments: [id])
                .map(Self.mapTransaction)
        }
    }

    struct LiveTransactionSnapshot: Sendable {
        let transactions: [Transaction]
        let splitChildren: [Transaction]
        /// Highest messages_crdt id at read time: the next snapshot's watermark.
        let messageID: Int64
        /// Transaction rows another node wrote after the requested watermark.
        let remoteRowIDs: Set<String>
    }

    /// Every live top-level transaction and every live split child, read as
    /// one snapshot. History diffs this whole set: diffing the newest page
    /// instead reads rows sliding off it as deletions and rows sliding onto
    /// it as creations. `remoteRowIDs` comes from the same read, so a sync
    /// landing between a publication and this read is still attributed to
    /// the node that wrote it (HLC timestamps end in the 16-char node id).
    func fetchAllLiveTransactions(
        remoteChangesAfter watermark: Int64? = nil,
        localNode nodeId: String? = nil
    ) async throws -> LiveTransactionSnapshot {
        try await dbQueue.read { db in
            let splitChildren = try Row.fetchAll(
                db,
                sql: Self.childTransactionSelect + " AND t.parent_id IS NOT NULL ORDER BY t.sort_order DESC"
            ).map(Self.mapTransaction)
            var portions: [String: [Transaction.SplitPortion]] = [:]
            for child in splitChildren {
                guard let parentId = child.parentId else { continue }
                portions[parentId, default: []].append(
                    Transaction.SplitPortion(categoryName: child.categoryName, amount: child.amount)
                )
            }
            let transactions = try Row.fetchAll(db, sql: Self.transactionSelect).map { row in
                var transaction = Self.mapTransaction(row)
                if transaction.isParent {
                    transaction.splitPortions = portions[transaction.id]
                }
                return transaction
            }
            let messageID = try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM messages_crdt") ?? 0
            var remoteRowIDs: Set<String> = []
            if let watermark, let nodeId {
                remoteRowIDs = try Set(String.fetchAll(db, sql: """
                SELECT DISTINCT row FROM messages_crdt
                WHERE dataset = 'transactions' AND id > ? AND substr(timestamp, -16) <> ?
                """, arguments: [watermark, nodeId]))
            }
            return LiveTransactionSnapshot(
                transactions: transactions,
                splitChildren: splitChildren,
                messageID: messageID,
                remoteRowIDs: remoteRowIDs
            )
        }
    }

    /// Highest messages_crdt rowid — the watermark for new-transaction
    /// detection. 0 when the budget has no messages yet.
    func fetchMaxMessageId() async throws -> Int64 {
        try await dbQueue.read { db in
            try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM messages_crdt") ?? 0
        }
    }

    /// Transactions whose first-ever CRDT message landed after `watermark`
    /// and was authored by another device (HLC timestamps end in the 16-char
    /// node id). First message > watermark means the row itself is new, not
    /// an edit to an existing transaction; the creator's node id keeps this
    /// device's own writes (manual adds, Wallet automation) out of the result.
    func fetchTransactionsCreated(afterMessageId watermark: Int64,
                                  excludingNode nodeId: String) async throws -> [Transaction] {
        try await dbQueue.read { db in
            let sql = Self.transactionSelect + """

              AND t.id IN (
                  SELECT row FROM messages_crdt
                  WHERE dataset = 'transactions'
                  GROUP BY row
                  HAVING MIN(id) > ? AND substr(MIN(timestamp), -16) <> ?
              )
            ORDER BY t.date DESC, t.sort_order DESC
            """
            let rows = try Row.fetchAll(db, sql: sql, arguments: [watermark, nodeId])
            return rows.map(Self.mapTransaction)
        }
    }

    /// Cleared balance for one account: what the bank should agree with
    /// during reconciliation. Same aggregate semantics as the fetchAccounts()
    /// balance query (children count, parents excluded, orphaned children of
    /// tombstoned parents excluded), narrowed to cleared rows.
    func clearedBalance(accountId: String) async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: """
            SELECT COALESCE(SUM(t.amount), 0)
            FROM transactions t
            LEFT JOIN transactions p ON p.id = t.parent_id
            WHERE t.acct = ?
              AND t.cleared = 1
              AND t.date IS NOT NULL
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "p"))
              AND (t.isParent = 0 OR t.isParent IS NULL)
            """, arguments: [accountId]) ?? 0
        }
    }

    /// Cleared / uncleared / reconciled totals for one account in a single
    /// consistent read (GH #134). Reconciled rows are a subset of cleared,
    /// so cleared + uncleared equals the account balance while reconciled is
    /// informational. Same aggregate semantics as the fetchAccounts() balance
    /// query (children count, parents excluded, orphaned children of
    /// tombstoned parents excluded).
    func balanceBreakdown(accountId: String) async throws -> AccountBalanceBreakdown {
        try await dbQueue.read { db in
            let row = try Row.fetchOne(db, sql: """
            SELECT
                COALESCE(SUM(CASE WHEN t.cleared = 1 THEN t.amount ELSE 0 END), 0) AS cleared,
                COALESCE(SUM(CASE WHEN t.cleared = 0 OR t.cleared IS NULL THEN t.amount ELSE 0 END), 0) AS uncleared,
                COALESCE(SUM(CASE WHEN t.reconciled = 1 THEN t.amount ELSE 0 END), 0) AS reconciled
            FROM transactions t
            LEFT JOIN transactions p ON p.id = t.parent_id
            WHERE t.acct = ?
              AND t.date IS NOT NULL
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "p"))
              AND (t.isParent = 0 OR t.isParent IS NULL)
            """, arguments: [accountId])
            return AccountBalanceBreakdown(
                cleared: row?["cleared"] ?? 0,
                uncleared: row?["uncleared"] ?? 0,
                reconciled: row?["reconciled"] ?? 0
            )
        }
    }

    /// Total charges / debits in cents for an account between two dates (inclusive).
    /// Amounts in Actual are negative for expenses, so this sums negative transactions and returns positive cents.
    func fetchAccountSpend(
        accountId: String,
        fromDate: Int,
        toDate: Int
    ) async throws -> Int {
        try await dbQueue.read { db in
            guard let start = DayDate(yyyymmdd: fromDate),
                  let end = DayDate(yyyymmdd: toDate) else {
                return 0
            }
            // The split parent owns the tag, even when a child has its own note, so the
            // amounts move with the parent row the statement list shows.
            let rows = try Row.fetchAll(db, sql: """
            SELECT t.amount, t.date, COALESCE(p.notes, t.notes) AS notes, t.transferred_id
            FROM transactions t
            LEFT JOIN transactions p ON p.id = t.parent_id
            WHERE t.acct = ?
              AND t.amount < 0
              AND ((t.date >= ? AND t.date <= ?) OR ((t.notes LIKE '%#stmt-%' OR p.notes LIKE '%#stmt-%') AND t.transferred_id IS NULL))
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "p"))
              AND (t.isParent = 0 OR t.isParent IS NULL)
            """, arguments: [accountId, fromDate, toDate])

            var total = 0
            for row in rows {
                let amount: Int = row["amount"] ?? 0
                let date: Int = row["date"] ?? 0
                let notes: String? = row["notes"]
                let isTransfer = (row["transferred_id"] as String?) != nil
                if CreditCardCycle.isTransactionInCycle(
                    date: date,
                    notes: notes,
                    isTransfer: isTransfer,
                    start: start,
                    end: end
                ) {
                    total += -amount
                }
            }
            return total
        }
    }

    private struct CreditCardTxProjection: Sendable {
        let amount: Int
        let date: Int
        let notes: String?
        let cleared: Bool
        let isTransfer: Bool
        let statementDate: Int
    }

    // ponytail: Tag routing needs the note of every row, so the aggregate moved
    // into Swift. Ceiling is O(cycles x account history) per call, held in memory.
    // Upgrade path: keep the SQL SUM for untagged rows and correct only the rows
    // whose notes LIKE '%#stmt-%'.
    private static func fetchCreditCardTransactions(
        db: Database,
        accountId: String
    ) throws -> [CreditCardTxProjection] {
        // The split parent owns the tag, even when a child has its own note, so the
        // amounts move with the parent row the statement list shows.
        let rows = try Row.fetchAll(db, sql: """
        SELECT t.amount, t.date, COALESCE(p.notes, t.notes) AS notes, t.cleared, t.transferred_id
        FROM transactions t
        LEFT JOIN transactions p ON p.id = t.parent_id
        WHERE t.acct = ?
          AND t.date IS NOT NULL
          AND (t.tombstone = 0 OR t.tombstone IS NULL)
          AND \(Self.aliveChildPredicate(parent: "p"))
          AND (t.isParent = 0 OR t.isParent IS NULL)
        """, arguments: [accountId])

        return rows.map { row in
            let date: Int = row["date"] ?? 0
            let notes: String? = row["notes"]
            let isTransfer = (row["transferred_id"] as String?) != nil
            return CreditCardTxProjection(
                amount: row["amount"] ?? 0,
                date: date,
                notes: notes,
                cleared: (row["cleared"] as Int?) == 1,
                isTransfer: isTransfer,
                statementDate: CreditCardCycle.effectiveStatementDate(
                    date: date,
                    notes: notes,
                    isTransfer: isTransfer
                )
            )
        }
    }

    /// Raw balance at `closing`, plus cleared and uncleared payments/credits after it.
    /// Rows on or before `closing` count whatever their cleared flag: hand-entered
    /// payments default to uncleared, and one made during this cycle usually
    /// settles the previous statement, so holding it back would inflate this one.
    private static func statementTotals(
        _ rows: [CreditCardTxProjection],
        closing: DayDate
    ) -> (rawBalance: Int, paymentsSince: Int, pendingPaymentsSince: Int) {
        var totals = (rawBalance: 0, paymentsSince: 0, pendingPaymentsSince: 0)
        for row in rows {
            if row.statementDate <= closing.yyyymmdd {
                totals.rawBalance += row.amount
            } else if row.amount > 0 {
                if row.cleared {
                    totals.paymentsSince += row.amount
                } else {
                    totals.pendingPaymentsSince += row.amount
                }
            }
        }
        return totals
    }

    /// Statement balance, cleared/pending payments made since statement closing,
    /// and remaining statement due for credit card accounts. Run in a single read lock.
    func fetchCreditCardStatementDues(
        for requests: [(accountId: String, statementDate: DayDate, dueDate: DayDate, liveBalance: Int)],
        today: DayDate = .today()
    ) async throws -> [String: [CreditCardCycle.StatementDue]] {
        guard !requests.isEmpty else { return [:] }
        return try await dbQueue.read { db in
            var txByAccount: [String: [CreditCardTxProjection]] = [:]
            var results: [String: [CreditCardCycle.StatementDue]] = [:]
            for req in requests {
                let rows: [CreditCardTxProjection]
                if let cached = txByAccount[req.accountId] {
                    rows = cached
                } else {
                    let fetched = try Self.fetchCreditCardTransactions(db: db, accountId: req.accountId)
                    txByAccount[req.accountId] = fetched
                    rows = fetched
                }

                let totals = Self.statementTotals(rows, closing: req.statementDate)
                results[req.accountId, default: []].append(CreditCardCycle.calculateStatementDue(
                    statementRawBalance: totals.rawBalance,
                    paymentsSince: totals.paymentsSince,
                    pendingPaymentsSince: totals.pendingPaymentsSince,
                    liveBalance: req.liveBalance,
                    dueDate: req.dueDate,
                    today: today
                ))
            }
            return results
        }
    }

    /// Statement records for the given closed cycles on a credit card account.
    /// Cycles with no recorded transactions and zero statement balance are excluded.
    func fetchRecentStatements(
        accountId: String,
        cycles: [(start: DayDate, end: DayDate, dueDate: DayDate)],
        liveBalance: Int,
        today: DayDate = .today()
    ) async throws -> [CreditCardCycle.StatementRecord] {
        guard !cycles.isEmpty else { return [] }
        return try await dbQueue.read { db in
            let rows = try Self.fetchCreditCardTransactions(db: db, accountId: accountId)
            var records: [CreditCardCycle.StatementRecord] = []
            for cycle in cycles {
                var totalSpend = 0
                var transactionCount = 0
                for row in rows {
                    if CreditCardCycle.isTransactionInCycle(
                        date: row.date,
                        notes: row.notes,
                        isTransfer: row.isTransfer,
                        start: cycle.start,
                        end: cycle.end
                    ) {
                        transactionCount += 1
                        if row.amount < 0 {
                            totalSpend += -row.amount
                        }
                    }
                }

                let totals = Self.statementTotals(rows, closing: cycle.end)
                let statementDue = CreditCardCycle.calculateStatementDue(
                    statementRawBalance: totals.rawBalance,
                    paymentsSince: totals.paymentsSince,
                    pendingPaymentsSince: totals.pendingPaymentsSince,
                    liveBalance: liveBalance,
                    dueDate: cycle.dueDate,
                    today: today
                )

                // Only include if data is available (has transactions or non-zero statement balance)
                if transactionCount > 0 || statementDue.statementBalance > 0 {
                    records.append(CreditCardCycle.StatementRecord(
                        startDate: cycle.start,
                        endDate: cycle.end,
                        dueDate: cycle.dueDate,
                        statementBalance: statementDue.statementBalance,
                        paymentsSince: statementDue.paymentsSince,
                        pendingPaymentsSince: statementDue.pendingPaymentsSince,
                        remainingDue: statementDue.remainingDue,
                        totalSpend: totalSpend
                    ))
                }
            }
            return records
        }
    }

    /// Every live cleared-but-not-yet-reconciled row in an account — parents
    /// and children included, because locking marks each stored row the way
    /// upstream's ungrouped batch update does. No display joins: callers
    /// write these rows back verbatim with only `reconciled` changed.
    func fetchClearedUnreconciledTransactions(accountId: String) async throws -> [Transaction] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT
                t.id, t.isParent, t.acct, t.category, t.amount,
                t.description, t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id
            FROM transactions t
            LEFT JOIN transactions p ON p.id = t.parent_id
            WHERE t.acct = ?
              AND t.cleared = 1
              AND t.date IS NOT NULL
              AND (t.reconciled = 0 OR t.reconciled IS NULL)
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "p"))
            ORDER BY t.date DESC, t.sort_order DESC
            """, arguments: [accountId])

            return rows.map { row in
                Transaction(
                    id: row["id"],
                    accountId: row["acct"] ?? "",
                    date: row["date"] ?? 0,
                    amount: row["amount"] ?? 0,
                    payeeId: row["description"],
                    payeeName: nil,
                    categoryId: row["category"],
                    categoryName: nil,
                    notes: row["notes"],
                    cleared: row["cleared"] == 1,
                    reconciled: row["reconciled"] == 1,
                    transferId: row["transferred_id"],
                    isParent: row["isParent"] == 1,
                    parentId: row["parent_id"],
                    tombstone: row["tombstone"] == 1,
                    sortOrder: row["sort_order"],
                    importedPayee: row["imported_description"],
                    schedule: row["schedule"]
                )
            }
        }
    }

    /// Joins + filter shared by the uncategorized list and count queries.
    /// Mirrors the WebUI's "uncategorized" pseudo-account filter
    /// (desktop-client accountFilter('uncategorized')): on-budget account,
    /// no category, not a split parent (children are where categories live),
    /// and not a transfer unless the other side is off-budget — money leaving
    /// the budget still needs a category. Children of tombstoned split
    /// parents are excluded like fetchTransactionsForReports().
    private static let uncategorizedJoins = """
    FROM transactions t
    JOIN accounts a ON a.id = t.acct
    LEFT JOIN payee_mapping pm ON pm.id = t.description
    LEFT JOIN payees p ON p.id = pm.targetId
    LEFT JOIN accounts ta ON ta.id = p.transfer_acct
    LEFT JOIN transactions par ON par.id = t.parent_id
    """

    /// The extra joins `uncategorizedConditions` needs, for callers that
    /// already join transactions t and payees p themselves. The fuller
    /// `uncategorizedJoins` keeps the list and count queries working. `a`
    /// is an inner join like `uncategorizedJoins`: a live transaction whose
    /// account row is missing is a sync-race orphan the dedicated list
    /// excludes, so the chip must exclude it too.
    private static let uncategorizedFilterJoins = """
    JOIN accounts a ON a.id = t.acct
    LEFT JOIN accounts ta ON ta.id = p.transfer_acct
    """

    /// WHERE-body of the uncategorized filter, shared by the Uncategorized
    /// list/count queries and the transaction lists' uncategorized chip.
    /// Requires t, p, a, and ta in scope. Split children are excluded here
    /// (categories live on children); callers that can see children — the
    /// list query — also check `aliveChildPredicate`.
    private static let uncategorizedConditions = """
    t.category IS NULL
    AND (t.isParent = 0 OR t.isParent IS NULL)
    AND \(uncategorizedAccountConditions)
    """

    /// Account-side half of the uncategorized filter: on-budget, live
    /// account, and not an on-budget transfer — money leaving the budget
    /// still needs a category.
    private static let uncategorizedAccountConditions = """
    (a.offbudget = 0 OR a.offbudget IS NULL)
    AND (a.tombstone = 0 OR a.tombstone IS NULL)
    AND (p.transfer_acct IS NULL OR ta.offbudget = 1)
    """

    /// The transaction lists' uncategorized chip additionally shows split
    /// parents with a live uncategorized child, which the dedicated
    /// Uncategorized list intentionally counts through the children instead
    /// (`uncategorizedWhere` must not use this). Children share the parent's
    /// account, but their payees can differ, so the transfer check stays in
    /// the child subquery.
    private static let uncategorizedSplitParentConditions = """
    t.isParent = 1
    AND EXISTS (
        SELECT 1
        FROM transactions tc
        LEFT JOIN payee_mapping tcpm ON tcpm.id = tc.description
        LEFT JOIN payees tcp ON tcp.id = tcpm.targetId
        LEFT JOIN accounts tca ON tca.id = tcp.transfer_acct
        WHERE tc.parent_id = t.id
          AND tc.isChild = 1
          AND (tc.tombstone = 0 OR tc.tombstone IS NULL)
          AND tc.category IS NULL
          AND (tcp.transfer_acct IS NULL OR tca.offbudget = 1)
    )
    AND (a.offbudget = 0 OR a.offbudget IS NULL)
    AND (a.tombstone = 0 OR a.tombstone IS NULL)
    """

    private static let uncategorizedWhere = """
    WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
      AND t.date IS NOT NULL
      AND \(aliveChildPredicate(parent: "par"))
      AND \(uncategorizedConditions)
    """

    /// ponytail: cap evidence at 1,000 recent categorized rows. Use a merchant
    /// index if frequent spending crowds out less common payees.
    func fetchCategorySuggestionHistory() async throws -> [Transaction] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, t.acct, t.date, t.amount, t.notes, t.parent_id, t.imported_description,
                   t.description, t.cleared, t.reconciled, t.transferred_id, t.isParent,
                   t.tombstone, t.sort_order, t.schedule, p.transfer_acct, NULL AS category_name,
                   COALESCE(cm.transferId, t.category) AS category,
                   COALESCE(p.name, pp.name) AS payee_name
            \(Self.uncategorizedJoins)
            LEFT JOIN payee_mapping ppm ON ppm.id = par.description
            LEFT JOIN payees pp ON pp.id = ppm.targetId
            LEFT JOIN category_mapping cm ON cm.id = t.category
            WHERE \(Self.uncategorizedAccountConditions)
              AND \(Self.aliveChildPredicate(parent: "par"))
              AND COALESCE(t.tombstone, 0) = 0 AND COALESCE(t.isParent, 0) = 0
              AND t.date IS NOT NULL AND t.amount != 0 AND t.category IS NOT NULL
              AND t.transferred_id IS NULL AND p.transfer_acct IS NULL
              AND (t.description IS NOT NULL OR pp.transfer_acct IS NULL)
            ORDER BY t.date DESC, t.sort_order DESC, t.id DESC
            LIMIT 1000
            """)
            return rows.map(Self.mapTransaction)
        }
    }

    /// All transactions still needing a category, newest first (GH #26).
    /// Split children carry no payee of their own, so their display name
    /// falls back to the parent's payee.
    func fetchUncategorizedTransactions() async throws -> [Transaction] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT
                t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
                t.description, t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id,
                COALESCE(pa.name, p.name, ppa.name, pp.name) as payee_name,
                p.transfer_acct as transfer_acct
            \(Self.uncategorizedJoins)
            -- Transfer payees carry no name; their display name is the
            -- linked account's name (matches Actual's v_payees view).
            LEFT JOIN accounts pa ON pa.id = p.transfer_acct
                AND (pa.tombstone = 0 OR pa.tombstone IS NULL)
            -- Parent's payee, as the fallback for split children.
            LEFT JOIN payee_mapping ppm ON ppm.id = par.description
            LEFT JOIN payees pp ON pp.id = ppm.targetId
            LEFT JOIN accounts ppa ON ppa.id = pp.transfer_acct
                AND (ppa.tombstone = 0 OR ppa.tombstone IS NULL)
            \(Self.uncategorizedWhere)
            ORDER BY t.date DESC, t.sort_order DESC
            """)

            return rows.map { row in
                Transaction(
                    id: row["id"],
                    accountId: row["acct"] ?? "",
                    date: row["date"] ?? 0,
                    amount: row["amount"] ?? 0,
                    payeeId: row["description"],
                    payeeName: row["payee_name"],
                    categoryId: nil,
                    categoryName: nil,
                    notes: row["notes"],
                    cleared: row["cleared"] == 1,
                    reconciled: row["reconciled"] == 1,
                    transferId: row["transferred_id"],
                    isParent: row["isParent"] == 1,
                    parentId: row["parent_id"],
                    tombstone: row["tombstone"] == 1,
                    sortOrder: row["sort_order"],
                    importedPayee: row["imported_description"],
                    schedule: row["schedule"],
                    transferAcct: row["transfer_acct"]
                )
            }
        }
    }

    /// Number of transactions `fetchUncategorizedTransactions()` would
    /// return, without materializing the rows (drives the Budget tab link).
    func fetchUncategorizedCount() async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) \(Self.uncategorizedJoins) \(Self.uncategorizedWhere)") ?? 0
        }
    }

    /// Net spending per category in one "yyyy-MM" month from its 1st through
    /// `through` (YYYYMMDD), keyed by the mapped category id. The Spent
    /// figure's rules (spentSource), bounded by date for month-to-date
    /// comparisons. A category with no transactions in the window has no key.
    func spentByCategory(month: String, through: Int) async throws -> [String: Int] {
        guard let monthInt = Int(month.replacingOccurrences(of: "-", with: "")) else { return [:] }
        return try await dbQueue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT COALESCE(cm.transferId, t.category) AS category_id, SUM(t.amount) AS spent
            \(Self.spentSource)
              AND (t.date / 100) = ?
              AND t.date <= ?
            GROUP BY COALESCE(cm.transferId, t.category)
            """, arguments: [monthInt, through])
                .reduce(into: [:]) { result, row in
                    if let categoryId: String = row["category_id"] {
                        result[categoryId] = row["spent"] ?? 0
                    }
                }
        }
    }

    /// Every transaction that counts toward a category's spend, newest first,
    /// optionally narrowed to one "yyyy-MM" month (GH #56). Mirrors the
    /// budget month's spent query so the list reconciles with the "Spent"
    /// figure the user tapped: split children included (that's where split
    /// spend lives), split parents excluded even when a pre-split category
    /// lingers on the parent row, category ids resolved through
    /// category_mapping, and tombstoned rows / orphaned children /
    /// off-budget accounts filtered out.
    func fetchCategoryTransactions(categoryId: String, month: String?) async throws -> [Transaction] {
        try await dbQueue.read { db in
            var sql = """
            SELECT
                t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
                t.description, t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id,
                COALESCE(pa.name, p.name, ppa.name, pp.name) as payee_name,
                c.name as category_name
            \(Self.splitAwareJoins)
            JOIN accounts a ON a.id = t.acct
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND t.date IS NOT NULL
              AND \(Self.aliveChildPredicate(parent: "par"))
              AND (t.isParent = 0 OR t.isParent IS NULL)
              AND COALESCE(cm.transferId, t.category) = ?
              AND a.offbudget = 0
              AND (a.tombstone = 0 OR a.tombstone IS NULL)
            """

            var arguments: [any DatabaseValueConvertible] = [categoryId]

            // Dates are YYYYMMDD ints, so date/100 is the YYYYMM month.
            if let month, let monthInt = Int(month.replacingOccurrences(of: "-", with: "")) {
                sql += " AND (t.date / 100) = ?"
                arguments.append(monthInt)
            }

            sql += " ORDER BY t.date DESC, t.sort_order DESC"

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))

            return rows.map { row in
                Transaction(
                    id: row["id"],
                    accountId: row["acct"] ?? "",
                    date: row["date"] ?? 0,
                    amount: row["amount"] ?? 0,
                    payeeId: row["description"],
                    payeeName: row["payee_name"],
                    categoryId: row["category"],
                    categoryName: row["category_name"],
                    notes: row["notes"],
                    cleared: row["cleared"] == 1,
                    reconciled: row["reconciled"] == 1,
                    transferId: row["transferred_id"],
                    isParent: row["isParent"] == 1,
                    parentId: row["parent_id"],
                    tombstone: row["tombstone"] == 1,
                    sortOrder: row["sort_order"],
                    importedPayee: row["imported_description"],
                    schedule: row["schedule"]
                )
            }
        }
    }

    // MARK: - Categories

    func fetchCategoryGroups() async throws -> [CategoryGroup] {
        try await dbQueue.read { db in
            let groupRecords = try CategoryGroupRecord
                .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
                .order(Column("sort_order").asc)
                .fetchAll(db)

            let categoryRecords = try CategoryRecord
                .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
                .order(Column("sort_order").asc)
                .fetchAll(db)

            return groupRecords.map { group in
                let categories = categoryRecords
                    .filter { $0.catGroup == group.id }
                    .map { cat in
                        Category(
                            id: cat.id,
                            name: cat.name ?? "Unknown",
                            groupId: cat.catGroup ?? "",
                            isIncome: cat.isIncome == 1,
                            hidden: cat.hidden == 1,
                            sortOrder: cat.sortOrder ?? 0
                        )
                    }

                return CategoryGroup(
                    id: group.id,
                    name: group.name ?? "Unknown",
                    isIncome: group.isIncome == 1,
                    hidden: group.hidden == 1,
                    sortOrder: group.sortOrder ?? 0,
                    categories: categories
                )
            }
        }
    }

    /// Everything a category insert wrote: the new row, plus the siblings the
    /// shove had to move to make room for it.
    struct CategoryInsertion: Equatable {
        let category: Category
        let movedSiblings: [SortOrder.Position]
    }

    enum AccountWriteError: LocalizedError, Equatable {
        case accountNotFound
        case duplicateAccountName(String)

        var errorDescription: String? {
            switch self {
            case .accountNotFound:
                String(localized: "That account no longer exists")
            case .duplicateAccountName(let name):
                String(localized: "An account named \"\(name)\" already exists")
            }
        }
    }

    /// Refusals that come from the budget's own contents rather than SQLite,
    /// worded for the person who typed the name. Upstream rejects the same
    /// two cases in `insertCategoryGroup` / `insertCategory`.
    enum CategoryWriteError: LocalizedError, Equatable {
        case duplicateGroupName(String)
        case duplicateCategoryName(name: String, groupName: String)
        case groupNotFound
        case categoryNotFound
        case transferCategoryTypeMismatch

        var errorDescription: String? {
            switch self {
            case .duplicateGroupName(let name):
                String(localized: "A category group named \"\(name)\" already exists")
            case .duplicateCategoryName(let name, let groupName):
                String(localized: "\(groupName) already has a category named \"\(name)\"")
            case .groupNotFound:
                String(localized: "That category group no longer exists")
            case .categoryNotFound:
                String(localized: "That category no longer exists")
            case .transferCategoryTypeMismatch:
                String(localized: "You can only transfer to a category of the same type.")
            }
        }
    }

    private static func duplicateName(_ name: String, among names: [String]) -> String? {
        let foldedName = name.uppercased()
        return names.first { $0.uppercased() == foldedName }
    }

    /// Validate a group rename before emitting its CRDT message. Group names
    /// remain unique across the budget, matching creation and upstream Actual.
    func validateCategoryGroupRename(id: String, name: String) throws {
        try dbQueue.read { db in
            let exists = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM category_groups
            WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id]) ?? false
            guard exists else { throw CategoryWriteError.groupNotFound }

            let names = try String.fetchAll(db, sql: """
            SELECT name FROM category_groups
            WHERE id != ? AND name IS NOT NULL AND tombstone IS NOT 1
            """, arguments: [id])
            if let clash = Self.duplicateName(name, among: names) {
                throw CategoryWriteError.duplicateGroupName(clash)
            }
        }
    }

    /// Validate a category rename before the sync layer emits its name
    /// message. Names remain unique within a group, matching category
    /// creation and the web app.
    func validateCategoryRename(id: String, name: String) throws {
        try dbQueue.read { db in
            let row = try Row.fetchOne(db, sql: """
            SELECT cat_group FROM categories
            WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id])
            guard let row else { throw CategoryWriteError.categoryNotFound }
            let groupId: String = row["cat_group"] ?? ""
            let groupName = try String.fetchOne(db, sql: """
            SELECT name FROM category_groups
            WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [groupId]) ?? "That group"
            let names = try String.fetchAll(db, sql: """
            SELECT name FROM categories
            WHERE cat_group = ? AND id != ? AND name IS NOT NULL AND tombstone IS NOT 1
            """, arguments: [groupId, id])
            if Self.duplicateName(name, among: names) != nil {
                throw CategoryWriteError.duplicateCategoryName(
                    name: name,
                    groupName: groupName
                )
            }
        }
    }

    /// Create a category group after every existing one, mirroring upstream
    /// `insertCategoryGroup`: names are unique across the whole budget
    /// (case-insensitively), and the group sorts one increment past the last.
    /// Returns the row as written, so the caller can turn it into CRDT
    /// messages.
    func insertCategoryGroup(id: String, name: String) throws -> CategoryGroup {
        try dbQueue.write { db in
            let names = try String.fetchAll(db, sql: """
            SELECT name FROM category_groups
            WHERE name IS NOT NULL AND tombstone IS NOT 1
            """)
            if let clash = Self.duplicateName(name, among: names) {
                throw CategoryWriteError.duplicateGroupName(clash)
            }

            let lastSortOrder = try Double.fetchOne(db, sql: """
            SELECT sort_order FROM category_groups
            WHERE tombstone IS NOT 1
            ORDER BY sort_order DESC, id DESC
            LIMIT 1
            """) ?? 0

            let group = CategoryGroup(
                id: id,
                name: name,
                isIncome: false,
                hidden: false,
                sortOrder: lastSortOrder + SortOrder.increment,
                categories: []
            )

            try db.execute(sql: """
            INSERT INTO category_groups (id, name, is_income, hidden, tombstone, sort_order)
            VALUES (?, ?, 0, 0, 0, ?)
            """, arguments: [group.id, group.name, group.sortOrder])

            return group
        }
    }

    /// Create a category at the top of its group, mirroring upstream
    /// `insertCategory`: names are unique within the group, the new row takes
    /// its group's income and hidden flags, and it gets the self-referencing
    /// `category_mapping` row every read path joins through. Siblings the
    /// shove moved are written here too and returned for the caller's CRDT
    /// messages.
    func insertCategory(id: String, name: String, groupId: String) throws -> CategoryInsertion {
        try dbQueue.write { db in
            let group = try Row.fetchOne(db, sql: """
            SELECT name, is_income, hidden FROM category_groups
            WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [groupId])
            guard let group else {
                throw CategoryWriteError.groupNotFound
            }
            let groupName: String = group["name"] ?? "That group"

            let names = try String.fetchAll(db, sql: """
            SELECT name FROM categories
            WHERE cat_group = ? AND name IS NOT NULL AND tombstone IS NOT 1
            """, arguments: [groupId])
            if Self.duplicateName(name, among: names) != nil {
                throw CategoryWriteError.duplicateCategoryName(name: name, groupName: groupName)
            }

            let siblings = try Row.fetchAll(db, sql: """
            SELECT id, sort_order FROM categories
            WHERE cat_group = ? AND tombstone IS NOT 1
            ORDER BY sort_order, id
            """, arguments: [groupId]).map { row in
                SortOrder.Position(id: row["id"], sortOrder: row["sort_order"] ?? 0)
            }
            let placement = SortOrder.shove(siblings, before: siblings.first?.id)

            for moved in placement.moved {
                try db.execute(
                    sql: "UPDATE categories SET sort_order = ? WHERE id = ?",
                    arguments: [moved.sortOrder, moved.id]
                )
            }

            let category = Category(
                id: id,
                name: name,
                groupId: groupId,
                isIncome: group["is_income"] == 1,
                hidden: group["hidden"] == 1,
                sortOrder: placement.sortOrder
            )

            try db.execute(sql: """
            INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order)
            VALUES (?, ?, ?, ?, ?, 0, ?)
            """, arguments: [
                category.id,
                category.name,
                category.groupId,
                category.isIncome ? 1 : 0,
                category.hidden ? 1 : 0,
                category.sortOrder,
            ])
            try db.execute(sql: """
            INSERT INTO category_mapping (id, transferId)
            VALUES (?, ?)
            """, arguments: [category.id, category.id])

            return CategoryInsertion(category: category, movedSiblings: placement.moved)
        }
    }

    /// Everything a category move wrote: where the category now sits, plus
    /// the siblings the shove had to move to make room for it.
    struct CategoryMove: Equatable {
        let id: String
        let groupId: String
        let sortOrder: Double
        let movedSiblings: [SortOrder.Position]
    }

    /// Where a category group sits after a move, plus the siblings the shove
    /// had to move to make room for it.
    struct CategoryGroupMove: Equatable {
        let id: String
        let sortOrder: Double
        let movedSiblings: [SortOrder.Position]
    }

    /// Move a category group immediately before `targetId` (last when nil or
    /// not a group). Mirrors upstream `db.moveCategoryGroup`: every other live
    /// group, income included, is ordered by sort_order and the group takes a
    /// midpoint or a shove, leaving the moving group out of the list so its
    /// own old slot isn't measured against.
    func moveCategoryGroup(id: String, before targetId: String?) throws -> CategoryGroupMove {
        try dbQueue.write { db in
            let exists = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM category_groups WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id]) ?? false
            guard exists else {
                throw CategoryWriteError.groupNotFound
            }

            let siblings = try Row.fetchAll(db, sql: """
            SELECT id, sort_order FROM category_groups
            WHERE id != ? AND tombstone IS NOT 1
            ORDER BY sort_order, id
            """, arguments: [id]).map { row in
                SortOrder.Position(id: row["id"], sortOrder: row["sort_order"] ?? 0)
            }
            let placement = SortOrder.shove(siblings, before: targetId)

            for moved in placement.moved {
                try db.execute(
                    sql: "UPDATE category_groups SET sort_order = ? WHERE id = ?",
                    arguments: [moved.sortOrder, moved.id]
                )
            }
            try db.execute(
                sql: "UPDATE category_groups SET sort_order = ? WHERE id = ?",
                arguments: [placement.sortOrder, id]
            )
            return CategoryGroupMove(id: id, sortOrder: placement.sortOrder, movedSiblings: placement.moved)
        }
    }

    /// Move a category into `groupId`, immediately before `targetId` (last
    /// when nil or not in that group). Mirrors upstream `db.moveCategory`: the
    /// target group's other categories are ordered by sort_order, the new
    /// position is a midpoint or a shove, and the category takes the group
    /// and position in one write. The moving category is left out of the
    /// ordered list, so a move within a group is measured against its
    /// neighbours rather than its own old slot.
    func moveCategory(id: String, toGroup groupId: String, before targetId: String?) throws -> CategoryMove {
        try dbQueue.write { db in
            let groupExists = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM category_groups WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [groupId]) ?? false
            guard groupExists else {
                throw CategoryWriteError.groupNotFound
            }
            let categoryExists = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM categories WHERE id = ? AND tombstone IS NOT 1
            """, arguments: [id]) ?? false
            guard categoryExists else {
                throw CategoryWriteError.categoryNotFound
            }

            let siblings = try Row.fetchAll(db, sql: """
            SELECT id, sort_order FROM categories
            WHERE cat_group = ? AND id != ? AND tombstone IS NOT 1
            ORDER BY sort_order, id
            """, arguments: [groupId, id]).map { row in
                SortOrder.Position(id: row["id"], sortOrder: row["sort_order"] ?? 0)
            }
            let placement = SortOrder.shove(siblings, before: targetId)

            for moved in placement.moved {
                try db.execute(
                    sql: "UPDATE categories SET sort_order = ? WHERE id = ?",
                    arguments: [moved.sortOrder, moved.id]
                )
            }
            try db.execute(
                sql: "UPDATE categories SET cat_group = ?, sort_order = ? WHERE id = ?",
                arguments: [groupId, placement.sortOrder, id]
            )

            return CategoryMove(
                id: id,
                groupId: groupId,
                sortOrder: placement.sortOrder,
                movedSiblings: placement.moved
            )
        }
    }

    // MARK: - Payees

    func fetchPayees() async throws -> [Payee] {
        try await dbQueue.read { db in
            let records = try PayeeRecord
                .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
                .order(Column("name").asc)
                .fetchAll(db)

            return records.map { record in
                Payee(
                    id: record.id,
                    name: record.name ?? "Unknown",
                    transferAccountId: record.transferAcct
                )
            }
        }
    }

    /// Payees used most often in the last 12 weeks, matching Actual's
    /// `getCommonPayees()` behavior. Suggestions are ordered by usage count,
    /// then by payee name.
    func fetchCommonPayees() async throws -> [Payee] {
        try await dbQueue.read { db in
            let twelveWeeksAgo = Calendar.current.date(
                byAdding: .weekOfYear,
                value: -12,
                to: Date()
            ) ?? Date()

            let cutoffDate = Transaction.yyyymmdd(from: twelveWeeksAgo)

            let rows = try Row.fetchAll(db, sql: """
            SELECT
                p.id,
                p.name,
                p.transfer_acct,
                COUNT(t.id) AS usage_count
            FROM payees p
            JOIN payee_mapping pm ON pm.targetId = p.id
            JOIN transactions t ON t.description = pm.id
            WHERE LENGTH(p.name) > 0
              AND p.transfer_acct IS NULL
              AND (p.tombstone = 0 OR p.tombstone IS NULL)
              AND t.date > ?
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND (t.isChild = 0 OR t.isChild IS NULL)
            GROUP BY p.id
            ORDER BY usage_count DESC, p.name COLLATE NOCASE ASC
            LIMIT 10
            """, arguments: [cutoffDate])

            return rows.map { row in
                Payee(
                    id: row["id"],
                    name: row["name"] ?? "Unknown",
                    transferAccountId: row["transfer_acct"]
                )
            }
        }
    }

    // MARK: - Transaction Category History

    /// Returns the category id of the most recent non-tombstoned transaction for `payeeId`
    /// where category is non-null. Returns nil if no such transaction exists.
    ///
    /// Note: in this schema `description` stores the payee id (per `Transaction.syncableFields`).
    func mostRecentCategoryId(forPayeeId payeeId: String) async throws -> String? {
        try await dbQueue.read { db in
            try String.fetchOne(db, sql: """
                SELECT category FROM transactions
                WHERE description = ?
                  AND (tombstone = 0 OR tombstone IS NULL)
                  AND category IS NOT NULL
                ORDER BY date DESC, sort_order DESC
                LIMIT 1
            """, arguments: [payeeId])
        }
    }

    /// The categories of the latest transactions, newest first, each once.
    func recentCategoryIds(limit: Int) async throws -> [String] {
        try await dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT category FROM transactions
                WHERE (tombstone = 0 OR tombstone IS NULL)
                  AND category IS NOT NULL
                GROUP BY category
                ORDER BY MAX(date) DESC, MAX(sort_order) DESC
                LIMIT ?
            """, arguments: [limit])
        }
    }

    #if DEBUG
    /// Test-only escape hatch so unit tests can seed the database directly.
    /// Do NOT call from production code.
    var dbQueueForTesting: DatabaseQueue {
        dbQueue
    }
    #endif

    // MARK: - Budget Data

    /// Everything the month-by-month budget walk produces — shared by
    /// `fetchBudgetMonth` (the Budget tab) and `fetchGoalTemplateSheet` (the
    /// goal-template engine), so the two can never disagree about balances.
    struct BudgetWalkResult {
        struct BudgetRow {
            let amount: Int
            let flag: Bool
            let goal: Int?
            let longGoal: Int?
        }

        let isEnvelope: Bool
        /// Budget rows keyed by YYYYMM month int, then category id.
        let budgetByMonthCat: [Int: [String: BudgetRow]]
        /// Net activity per (YYYYMM, category).
        let spentByMonthCat: [Int: [String: Int]]
        /// End-of-month category balances per (YYYYMM, category).
        let leftoverByMonthCat: [Int: [String: Int]]
        /// Envelope "To Budget" at the target month (0 for tracking).
        let toBudget: Int
        let summaryIncome: Int
        let summaryBudgeted: Int
        let summaryLastMonthOverspent: Int
        let summaryBuffered: Int
        let summaryManualBuffered: Int
        let incomeCatIds: Set<String>
        let categories: [CategoryRecord]
        let groups: [CategoryGroupRecord]
    }

    /// The month-by-month walk `fetchBudgetMonth` documents below, extracted
    /// so goal templates can read any prior month's leftover/carryover.
    static func budgetWalk(_ db: Database, targetMonthInt: Int) throws -> BudgetWalkResult {
        // Detect which budget table the budget uses.
        // Envelope (zero_budgets) clamps negative leftover to 0 unless
        // the carryover flag is set. Tracking (reflect_budgets) drops
        // any prior leftover entirely unless the flag is set.
        let budgetsTable = try Self.budgetTable(db)
        let isEnvelope = budgetsTable != "reflect_budgets"

        // Bulk-load all budget rows up to and including the target month.
        // months are YYYYMM ints in the budgets tables.
        // (budgeted, carryFlag, goal) keyed by (monthInt, categoryId).
        var budgetByMonthCat: [Int: [String: BudgetWalkResult.BudgetRow]] = [:]
        if let budgetsTable {
            let rows = try Row.fetchAll(db, sql: """
            SELECT month, category, amount, carryover, goal, long_goal
            FROM \(budgetsTable)
            WHERE month <= ?
            """, arguments: [targetMonthInt])
            for row in rows {
                let m: Int = row["month"] ?? 0
                guard m > 0, let categoryId: String = row["category"] else { continue }
                let amount: Int = row["amount"] ?? 0
                let flagInt: Int = row["carryover"] ?? 0
                budgetByMonthCat[m, default: [:]][categoryId] = .init(
                    amount: amount, flag: flagInt == 1,
                    goal: row["goal"], longGoal: row["long_goal"]
                )
            }
        }

        // Bulk-load spent per (YYYYMM, category) up to and including the
        // target month. date is YYYYMMDD, so date / 100 = YYYYMM.
        // Mirrors Actual's own spent query (loot-core base.ts
        // getSumAmountsByMonth over v_transactions_internal_alive):
        //   * Resolve the category through category_mapping — merged/renamed
        //     categories keep the old id on their transactions but point it
        //     at the surviving id, so we must group by the mapped id.
        //   * Only count on-budget accounts (accounts.offbudget = 0). A
        //     categorised transaction in an off-budget account is not budget
        //     spending.
        //   * Also skip deleted accounts (accounts.tombstone = 1). Upstream
        //     doesn't check this, because deleteAccount() tombstones or
        //     reassigns every transaction on its way out; a live transaction
        //     left on a deleted account is a sync-race orphan (upstream's own
        //     TODO: in accounts/app.ts) that nothing else in the app counts.
        //   * Do NOT filter transfers. On-budget↔on-budget transfers carry no
        //     category (excluded by category IS NOT NULL); a categorised leg
        //     is a transfer to an off-budget account, which Actual counts as
        //     spent.
        //   * Exclude split parents (isParent = 1). A transaction categorised
        //     BEFORE being split keeps its category on the parent row —
        //     Actual's splitTransaction() never clears it, it only masks it
        //     in the view layer (CASE WHEN isParent = 1 THEN NULL). Counting
        //     the parent on top of its children doubles that month's spent.
        //   * Exclude split children whose parent is tombstoned. Deleting a
        //     split tombstones the parent but leaves the child rows with
        //     tombstone = 0, so a per-row tombstone check alone still counts
        //     those orphans. Actual's alive view (v_transactions_layer1)
        //     requires the parent to be alive too.
        let spentRows = try Row.fetchAll(db, sql: """
        SELECT
            (t.date / 100) AS month,
            COALESCE(cm.transferId, t.category) AS category_id,
            SUM(t.amount) AS spent
        \(Self.spentSource)
          AND (t.date / 100) <= ?
        GROUP BY (t.date / 100), COALESCE(cm.transferId, t.category)
        """, arguments: [targetMonthInt])
        var spentByMonthCat: [Int: [String: Int]] = [:]
        for row in spentRows {
            let m: Int = row["month"] ?? 0
            guard m > 0, let categoryId: String = row["category_id"] else { continue }
            let spent: Int = row["spent"] ?? 0
            spentByMonthCat[m, default: [:]][categoryId] = spent
        }

        // "Hold for next month" amounts, keyed by YYYYMM. Upstream writes
        // zero_budget_months ids as sheet month strings ("2026-07"); parse
        // digits defensively in case another client wrote "202607".
        var bufferedByMonth: [Int: Int] = [:]
        if isEnvelope, try db.tableExists("zero_budget_months") {
            let bufferRows = try Row.fetchAll(db, sql: "SELECT id, buffered FROM zero_budget_months")
            for row in bufferRows {
                guard let id: String = row["id"],
                      let m = Int(id.filter(\.isNumber)),
                      (1...12).contains(m % 100),
                      m <= targetMonthInt else { continue }
                bufferedByMonth[m] = row["buffered"] ?? 0
            }
        }

        // Category id sets for the envelope "to budget" math. Hidden
        // categories still count toward the totals (upstream includes
        // them in the summary sheet); only tombstoned ones drop out.
        let categories = try CategoryRecord
            .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
            .fetchAll(db)
        let incomeCatIds = Set(categories.filter { $0.isIncome == 1 }.map(\.id))
        let expenseCatIds = Set(categories.filter { $0.isIncome != 1 }.map(\.id))

        // Determine the earliest month we need to walk from. min over any
        // budget row, spent row, or held amount. If none, just use the target.
        let earliestMonth: Int = {
            let candidates = Array(budgetByMonthCat.keys) + Array(spentByMonthCat.keys)
                + Array(bufferedByMonth.keys)
            return candidates.min() ?? targetMonthInt
        }()

        // Walk forward month-by-month, computing leftover per category.
        // leftover[cat] holds the *running* leftover up to and including
        // the most recently processed month.
        var runningLeftover: [String: Int] = [:]
        // The carryover flag applied at the boundary M -> M+1 is the
        // flag stored on month M (the source month). Track it across
        // iterations so the next month knows whether to clamp.
        var lastFlag: [String: Bool] = [:]

        // Envelope "To Budget" accumulators (mirrors loot-core
        // envelope.ts createSummary):
        //   to-budget = income + from-last-month + last-month-overspent
        //               - budgeted - buffered
        // where from-last-month = prior to-budget + prior buffered, and
        // last-month-overspent is the negative leftover the clamp below
        // strips from categories — that debt comes out of this month's
        // unallocated funds instead.
        var runningToBudget = 0
        var priorBuffered = 0
        var summaryIncome = 0
        var summaryBudgeted = 0
        var summaryLastMonthOverspent = 0
        var summaryBuffered = 0
        var summaryManualBuffered = 0
        var leftoverByMonthCat: [Int: [String: Int]] = [:]

        var m = earliestMonth
        while m <= targetMonthInt {
            let budgetsForMonth = budgetByMonthCat[m] ?? [:]
            let spentForMonth = spentByMonthCat[m] ?? [:]

            if isEnvelope {
                var income = 0
                var bufferedAuto = 0
                for cat in incomeCatIds {
                    let amount = spentForMonth[cat] ?? 0
                    income += amount
                    // Income marked "carryover" is auto-held for next
                    // month unless a manual hold overrides it.
                    if budgetsForMonth[cat]?.flag == true {
                        bufferedAuto += amount
                    }
                }
                var budgetedTotal = 0
                var lastMonthOverspent = 0
                for cat in expenseCatIds {
                    budgetedTotal += budgetsForMonth[cat]?.amount ?? 0
                    if !(lastFlag[cat] ?? false) {
                        lastMonthOverspent += min(0, runningLeftover[cat] ?? 0)
                    }
                }
                let manualBuffered = bufferedByMonth[m] ?? 0
                let buffered = manualBuffered != 0 ? manualBuffered : bufferedAuto
                runningToBudget = income + runningToBudget + priorBuffered
                    + lastMonthOverspent - budgetedTotal - buffered
                priorBuffered = buffered
                if m == targetMonthInt {
                    summaryIncome = income
                    summaryBudgeted = budgetedTotal
                    summaryLastMonthOverspent = lastMonthOverspent
                    summaryBuffered = buffered
                    summaryManualBuffered = manualBuffered
                }
            }

            let touchedCats = Set(budgetsForMonth.keys)
                .union(spentForMonth.keys)
                .union(runningLeftover.keys)

            var nextLeftover: [String: Int] = [:]
            var nextFlag: [String: Bool] = [:]
            for cat in touchedCats {
                let budgeted = budgetsForMonth[cat]?.amount ?? 0
                let spent = spentForMonth[cat] ?? 0
                let prior = runningLeftover[cat] ?? 0
                let priorFlag = lastFlag[cat] ?? false

                // Contribution of the prior month's leftover into this month.
                let contribution: Int = if priorFlag {
                    prior
                } else if isEnvelope {
                    max(0, prior)
                } else {
                    0
                }

                nextLeftover[cat] = budgeted + spent + contribution
                nextFlag[cat] = budgetsForMonth[cat]?.flag ?? false
            }
            runningLeftover = nextLeftover
            lastFlag = nextFlag
            leftoverByMonthCat[m] = nextLeftover

            m = Self.nextMonth(from: m)
        }

        let groups = try CategoryGroupRecord
            .filter(Column("tombstone") == 0 || Column("tombstone") == nil)
            .fetchAll(db)

        return BudgetWalkResult(
            isEnvelope: isEnvelope,
            budgetByMonthCat: budgetByMonthCat,
            spentByMonthCat: spentByMonthCat,
            leftoverByMonthCat: leftoverByMonthCat,
            toBudget: runningToBudget,
            summaryIncome: summaryIncome,
            summaryBudgeted: summaryBudgeted,
            summaryLastMonthOverspent: summaryLastMonthOverspent,
            summaryBuffered: summaryBuffered,
            summaryManualBuffered: summaryManualBuffered,
            incomeCatIds: incomeCatIds,
            categories: categories,
            groups: groups
        )
    }

    struct EnvelopeBudgetSummaryData: Sendable {
        let availableFunds: Int
        let lastMonthOverspent: Int
        let budgeted: Int
        let toBudget: Int
        let buffered: Int
    }

    func fetchEnvelopeBudgetSummary(month: String) async throws -> EnvelopeBudgetSummaryData? {
        try await dbQueue.read { db in
            let walk = try Self.budgetWalk(db, targetMonthInt: Self.monthStringToInt(month))
            guard walk.isEnvelope else { return nil }
            let availableFunds = walk.toBudget - walk.summaryLastMonthOverspent
                + walk.summaryBudgeted + walk.summaryBuffered
            return EnvelopeBudgetSummaryData(
                availableFunds: availableFunds,
                lastMonthOverspent: walk.summaryLastMonthOverspent,
                budgeted: walk.summaryBudgeted,
                toBudget: walk.toBudget,
                buffered: walk.summaryManualBuffered
            )
        }
    }

    func fetchBudgetMonth(month: String) async throws -> BudgetMonth {
        try await dbQueue.read { db in
            let targetMonthInt = Self.monthStringToInt(month)
            let walk = try Self.budgetWalk(db, targetMonthInt: targetMonthInt)
            let isEnvelope = walk.isEnvelope
            let categories = walk.categories

            // Surface the values for the target month.
            let targetBudgets = walk.budgetByMonthCat[targetMonthInt] ?? [:]
            let targetSpent = walk.spentByMonthCat[targetMonthInt] ?? [:]
            let runningLeftover = walk.leftoverByMonthCat[targetMonthInt] ?? [:]
            // The "carryover into target month" is the prior month's leftover
            // contribution (post clamp / flag). Reverse-derive by recomputing
            // available - budgeted - spent for each category we touched.

            let groupsById = Dictionary(uniqueKeysWithValues: walk.groups.map { ($0.id, $0) })

            let allCategoryBudgets = categories.compactMap { cat -> CategoryBudget? in
                guard cat.isIncome != 1, let group = groupsById[cat.catGroup ?? ""] else { return nil }
                let budgeted = targetBudgets[cat.id]?.amount ?? 0
                let spent = targetSpent[cat.id] ?? 0
                let available = runningLeftover[cat.id] ?? (budgeted + spent)
                let priorContribution = available - budgeted - spent

                return CategoryBudget(
                    month: month,
                    categoryId: cat.id,
                    categoryName: cat.name ?? "Unknown",
                    groupId: cat.catGroup ?? "",
                    groupName: group.name ?? "Unknown",
                    groupSortOrder: group.sortOrder ?? .greatestFiniteMagnitude,
                    categorySortOrder: cat.sortOrder ?? .greatestFiniteMagnitude,
                    budgeted: budgeted,
                    spent: spent,
                    available: available,
                    carryover: priorContribution,
                    hidden: cat.hidden == 1,
                    groupHidden: group.hidden == 1,
                    goal: targetBudgets[cat.id]?.goal,
                    longGoal: targetBudgets[cat.id]?.longGoal == 1,
                    carryoverEnabled: targetBudgets[cat.id]?.flag == true
                )
            }

            // Income categories, shown as their own section like the web
            // UI's Income group. "Received" is the month's net activity on
            // the category (income transactions are positive amounts).
            let allIncomeCategories = categories.compactMap { cat -> IncomeCategory? in
                guard cat.isIncome == 1, let group = groupsById[cat.catGroup ?? ""] else { return nil }

                return IncomeCategory(
                    month: month,
                    categoryId: cat.id,
                    categoryName: cat.name ?? "Unknown",
                    groupName: group.name ?? "Income",
                    sortOrder: cat.sortOrder ?? .greatestFiniteMagnitude,
                    budgeted: targetBudgets[cat.id]?.amount ?? 0,
                    received: targetSpent[cat.id] ?? 0,
                    hidden: cat.hidden == 1,
                    groupHidden: group.hidden == 1
                )
            }
            .sorted { $0.sortOrder < $1.sortOrder }

            return BudgetMonth(
                month: month,
                categoryBudgets: allCategoryBudgets.filter { !$0.isEffectivelyHidden },
                incomeCategories: allIncomeCategories.filter { !$0.isEffectivelyHidden },
                toBudget: isEnvelope ? walk.toBudget : nil,
                buffered: isEnvelope ? walk.summaryManualBuffered : 0,
                hiddenCategoryBudgets: allCategoryBudgets.filter(\.isEffectivelyHidden),
                hiddenIncomeCategories: allIncomeCategories.filter(\.isEffectivelyHidden)
            )
        }
    }

    // MARK: - Notes

    /// The note stored for one row of the budget — a category (GH #131) or an
    /// account (GH #198). Actual's `notes` table is keyed by the annotated
    /// row's own id, so the note lives at `notes.id = <the row's id>` whatever
    /// kind of row it is.
    ///
    /// One read reports both whether the file has the table and what it holds,
    /// so the caller can distinguish "this file can't store notes" from "this
    /// row has none" without a second round trip or a cached capability flag
    /// that could go stale when the open file changes.
    func fetchNote(id: String) async throws -> EntityNote {
        try await dbQueue.read { db in
            guard try db.tableExists("notes") else { return .unsupported }
            // A row can exist with a NULL note (another client cleared it that
            // way); that reads as empty, same as no row at all.
            let note = try String.fetchOne(
                db, sql: "SELECT note FROM notes WHERE id = ?", arguments: [id]
            )
            return EntityNote(supported: true, text: note ?? "")
        }
    }

    /// Whether this file has the `notes` table, for `SyncClient`'s write guard.
    /// Sync (see the async/sync split above): the write path can't suspend.
    func notesTableExists() throws -> Bool {
        try dbQueue.read { db in try db.tableExists("notes") }
    }

    func zeroBudgetMonthsTableExists() throws -> Bool {
        try dbQueue.read { db in try db.tableExists("zero_budget_months") }
    }

    func incomeCategoryIds() throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
            SELECT id FROM categories
            WHERE is_income = 1 AND (tombstone = 0 OR tombstone IS NULL)
            """)
        }
    }

    /// Where a budget amount write for (month, category) must land: which
    /// budget table this file uses, and the row to update or create.
    struct BudgetCellRef: Equatable {
        let table: String // "zero_budgets" (envelope) or "reflect_budgets" (tracking)
        let rowId: String
        let monthInt: Int // YYYYMM
        let exists: Bool
        /// Current budgeted amount in cents (0 when the row doesn't exist),
        /// read in the same transaction as the row lookup so transfer writes
        /// compute source-minus / destination-plus from a consistent snapshot.
        let amount: Int
    }

    /// Resolve the budget cell for a month ("2026-07") and category. Mirrors
    /// upstream setBudget (loot-core budget/actions.ts): look the row up by
    /// (month, category) and reuse its id — rows written by other clients may
    /// not follow the {YYYYMM}-{categoryId} convention, and inserting a second
    /// row for the same cell would fork it. Returns nil when the file has no
    /// budget table or the month string is malformed.
    func budgetCell(month: String, categoryId: String) throws -> BudgetCellRef? {
        let monthInt = Self.monthStringToInt(month)
        guard monthInt > 0 else { return nil }

        return try dbQueue.read { db in
            guard let table = try Self.budgetTable(db) else { return nil }

            let existing = try Row.fetchOne(db, sql: """
            SELECT id, amount FROM \(table) WHERE month = ? AND category = ?
            """, arguments: [monthInt, categoryId])

            return BudgetCellRef(
                table: table,
                rowId: existing?["id"] ?? "\(monthInt)-\(categoryId)",
                monthInt: monthInt,
                exists: existing != nil,
                amount: existing?["amount"] ?? 0
            )
        }
    }

    /// One CRDT write needed to preserve a month's budget when categories
    /// are merged. The source cell is cleared after its value is added to the
    /// surviving category so report reads cannot count the allocation twice.
    struct CategoryBudgetTransferWrite {
        let table: String
        let rowId: String
        let monthInt: Int
        let categoryId: String
        let amount: Int
        let createsRow: Bool
    }

    /// Related budget and mapping writes captured from the same SQLite read.
    struct CategoryTransferPlan {
        let budgetWrites: [CategoryBudgetTransferWrite]
        let mappings: [CategoryMapping]
    }

    func categoryTransferPlan(
        sourceCategoryIds: [String],
        toCategoryId: String
    ) throws -> CategoryTransferPlan {
        let sourceIds = Array(Set(sourceCategoryIds).filter { $0 != toCategoryId }).sorted()
        guard !sourceIds.isEmpty else {
            return CategoryTransferPlan(budgetWrites: [], mappings: [])
        }

        return try dbQueue.read { db in
            let placeholders = sourceIds.map { _ in "?" }.joined(separator: ",")
            let activeSources = try Int.fetchOne(
                db,
                sql: """
                SELECT COUNT(*) FROM categories
                WHERE id IN (\(placeholders)) AND (tombstone = 0 OR tombstone IS NULL)
                """,
                arguments: StatementArguments(sourceIds)
            ) ?? 0
            guard activeSources == sourceIds.count else {
                throw CategoryWriteError.categoryNotFound
            }

            let targetIsActive = try Bool.fetchOne(db, sql: """
            SELECT 1 FROM categories
            WHERE id = ? AND (tombstone = 0 OR tombstone IS NULL)
            LIMIT 1
            """, arguments: [toCategoryId]) ?? false
            guard targetIsActive else { throw CategoryWriteError.categoryNotFound }

            let mappingIds = try Self.categoryMappingIdsForTransfer(db, sourceCategoryIds: sourceIds)
            // Budget rows move only for the categories being deleted, as in
            // upstream doTransfer: an older alias already gave its amount to
            // its survivor when it merged, so sweeping it again double-counts.
            let budgetWrites = try Self.categoryBudgetTransferWrites(
                db,
                sourceCategoryIds: sourceIds,
                toCategoryId: toCategoryId
            )
            let mappings = mappingIds.map { CategoryMapping(id: $0, targetId: toCategoryId) }
            return CategoryTransferPlan(budgetWrites: budgetWrites, mappings: mappings)
        }
    }

    /// Redirect every removed category ID and any older IDs already mapped to
    /// one of them straight to the survivor. Mapping lookups resolve one hop.
    private static func categoryMappingIdsForTransfer(
        _ db: Database,
        sourceCategoryIds: [String]
    ) throws -> [String] {
        let placeholders = sourceCategoryIds.map { _ in "?" }.joined(separator: ",")
        let rows = try Row.fetchAll(db, sql: """
        SELECT id FROM category_mapping
        WHERE id IN (\(placeholders)) OR transferId IN (\(placeholders))
        """, arguments: StatementArguments(sourceCategoryIds + sourceCategoryIds))
        var mappingIds = Set(rows.compactMap { row -> String? in row["id"] })
        // A self-mapping can be missing in older/imported files. Creating
        // it here prevents transaction history pointing to a deleted ID.
        mappingIds.formUnion(sourceCategoryIds)
        return mappingIds.sorted()
    }

    private static func categoryBudgetTransferWrites(
        _ db: Database,
        sourceCategoryIds: [String],
        toCategoryId: String
    ) throws -> [CategoryBudgetTransferWrite] {
        let sourceIds = Array(Set(sourceCategoryIds).filter { $0 != toCategoryId }).sorted()
        guard !sourceIds.isEmpty, let table = try Self.budgetTable(db) else { return [] }

        let placeholders = sourceIds.map { _ in "?" }.joined(separator: ",")
        let rows = try Row.fetchAll(db, sql: """
        SELECT id, month, category, amount
        FROM \(table)
        WHERE category IN (\(placeholders)) AND amount != 0
        ORDER BY month, category, id
        """, arguments: StatementArguments(sourceIds))

        var sourceRowsByMonth: [Int: [(id: String, categoryId: String, amount: Int)]] = [:]
        for row in rows {
            guard let rowId: String = row["id"],
                  let monthInt: Int = row["month"],
                  let categoryId: String = row["category"]
            else { continue }
            sourceRowsByMonth[monthInt, default: []].append((
                id: rowId,
                categoryId: categoryId,
                amount: row["amount"] ?? 0
            ))
        }

        var writes: [CategoryBudgetTransferWrite] = []
        for monthInt in sourceRowsByMonth.keys.sorted() {
            guard let sourceRows = sourceRowsByMonth[monthInt] else { continue }
            let sourceTotal = sourceRows.reduce(0) { $0 + $1.amount }

            if sourceTotal != 0 {
                let targetRow = try Row.fetchOne(
                    db,
                    sql: "SELECT id, amount FROM \(table) WHERE month = ? AND category = ?",
                    arguments: [monthInt, toCategoryId]
                )
                let targetAmount: Int = targetRow?["amount"] ?? 0
                let targetRowId: String = targetRow?["id"] ?? "\(monthInt)-\(toCategoryId)"
                let createsTargetRow = targetRow.map { _ in false } ?? true
                writes.append(CategoryBudgetTransferWrite(
                    table: table,
                    rowId: targetRowId,
                    monthInt: monthInt,
                    categoryId: toCategoryId,
                    amount: targetAmount + sourceTotal,
                    createsRow: createsTargetRow
                ))
            }

            for sourceRow in sourceRows {
                writes.append(CategoryBudgetTransferWrite(
                    table: table,
                    rowId: sourceRow.id,
                    monthInt: monthInt,
                    categoryId: sourceRow.categoryId,
                    amount: 0,
                    createsRow: false
                ))
            }
        }
        return writes
    }

    /// Whether a category has transactions or a non-zero budget that must be
    /// preserved by choosing a destination before deletion. Mirrors upstream
    /// isCategoryTransferRequired: transactions resolve through
    /// category_mapping, but only the category's own budget cells count.
    func categoryRequiresTransfer(id: String) async throws -> Bool {
        try await dbQueue.read { db in
            try Self.categoryRequiresTransfer(db, id: id)
        }
    }

    private static func categoryRequiresTransfer(_ db: Database, id: String) throws -> Bool {
        if try db.tableExists("transactions") {
            let hasTransactions = try Bool.fetchOne(db, sql: """
            SELECT 1
            FROM transactions t
            LEFT JOIN category_mapping cm ON cm.id = t.category
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND COALESCE(cm.transferId, t.category) = ?
            LIMIT 1
            """, arguments: [id]) ?? false
            if hasTransactions {
                return true
            }
        }

        guard let table = try budgetTable(db) else { return false }
        return try Bool.fetchOne(
            db,
            sql: """
            SELECT 1
            FROM \(table) b
            WHERE b.category = ? AND b.amount != 0
            LIMIT 1
            """,
            arguments: [id]
        ) ?? false
    }

    /// Which budget table this file uses, or nil when it has neither. Real
    /// Actual files contain BOTH zero_budgets and reflect_budgets (loot-core's
    /// migrations create them unconditionally), so table existence says
    /// nothing — the budgetType preference is the only signal of which one is
    /// live: 'tracking' ('report' before the Actual 25.5 rename migration)
    /// means reflect_budgets; anything else, including no row at all, means
    /// envelope, matching upstream's default. When only one table exists the
    /// preference can't override it — writing into a missing table would fail.
    private static func budgetTable(_ db: Database) throws -> String? {
        let hasZero = try db.tableExists("zero_budgets")
        let hasReflect = try db.tableExists("reflect_budgets")
        guard hasZero, hasReflect else {
            if hasZero {
                return "zero_budgets"
            }
            if hasReflect {
                return "reflect_budgets"
            }
            return nil
        }

        var isTracking = false
        if try db.tableExists("preferences") {
            let value = try String.fetchOne(
                db, sql: "SELECT value FROM preferences WHERE id = 'budgetType'"
            )
            isTracking = BudgetType.fromPreference(value) == .tracking
        }
        return isTracking ? "reflect_budgets" : "zero_budgets"
    }

    private static func monthStringToInt(_ month: String) -> Int {
        // Convert "2025-12" to 202512
        let parts = month.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let monthNum = Int(parts[1]) else {
            return 0
        }
        return year * 100 + monthNum
    }

    private static func nextMonth(from monthInt: Int) -> Int {
        // Convert 202512 -> 202601
        let year = monthInt / 100
        let month = monthInt % 100
        if month == 12 {
            return (year + 1) * 100 + 1
        }
        return year * 100 + month + 1
    }

    // MARK: - Goal Templates

    /// One category as the goal-template pipeline sees it: identity, whether
    /// its templates are UI-managed (web's template editor) or notes-managed,
    /// the stored `goal_def`, and its note text for the notes → goal_def sync.
    struct GoalTemplateCategoryRow: Sendable {
        let id: String
        let name: String
        let isIncome: Bool
        let hidden: Bool
        let groupHidden: Bool
        let sourceIsUI: Bool
        let goalDef: String?
        let cleanupDef: String?
        let note: String?

        /// The category's target templates: its stored automations when
        /// UI-managed, else the template lines in its note.
        var templates: [GoalTemplate] {
            let templates: [GoalTemplate] = if sourceIsUI {
                goalDef.flatMap(GoalTemplate.decodeArray(fromJSON:)) ?? []
            } else if let note, GoalTemplateNotes.noteHasTemplates(note) {
                GoalTemplateNotes.parseTemplates(fromNote: note)
            } else {
                []
            }
            return templates.filter { $0.directive != .error }
        }
    }

    func fetchGoalTemplateCategories() async throws -> [GoalTemplateCategoryRow] {
        try await dbQueue.read { db in
            let hasNotes = try db.tableExists("notes")
            let noteSelect = hasNotes ? ", n.note AS note" : ""
            let noteJoin = hasNotes ? "LEFT JOIN notes n ON n.id = c.id" : ""
            let rows = try Row.fetchAll(db, sql: """
            SELECT c.id, c.name, c.is_income, c.hidden, c.goal_def, c.cleanup_def,
                   c.template_settings, g.hidden AS group_hidden\(noteSelect)
            FROM categories c
            LEFT JOIN category_groups g ON g.id = c.cat_group
            \(noteJoin)
            WHERE (c.tombstone = 0 OR c.tombstone IS NULL)
            """)
            return rows.compactMap { row -> GoalTemplateCategoryRow? in
                guard let id: String = row["id"] else { return nil }
                // template_settings is a JSON blob; upstream treats anything
                // that isn't explicitly source:'ui' as notes-managed.
                let settings: String? = row["template_settings"]
                let sourceIsUI = settings
                    .flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    .flatMap { $0["source"] as? String } == "ui"
                return GoalTemplateCategoryRow(
                    id: id,
                    name: row["name"] ?? "Unknown",
                    isIncome: (row["is_income"] ?? 0) == 1,
                    hidden: (row["hidden"] ?? 0) == 1,
                    groupHidden: (row["group_hidden"] ?? 0) == 1,
                    sourceIsUI: sourceIsUI,
                    goalDef: row["goal_def"],
                    cleanupDef: row["cleanup_def"],
                    note: hasNotes ? row["note"] : nil
                )
            }
        }
    }

    /// Live cleanup pools (`cleanup_groups`), for the automation editor.
    func fetchCleanupGroups() async throws -> [(id: String, name: String)] {
        try await dbQueue.read { db in
            guard try db.tableExists("cleanup_groups") else { return [] }
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, name FROM cleanup_groups
            WHERE (tombstone = 0 OR tombstone IS NULL)
            ORDER BY name
            """)
            return rows.compactMap { row in
                guard let id: String = row["id"], let name: String = row["name"] else {
                    return nil
                }
                return (id, name)
            }
        }
    }

    /// Find a pool by name, including tombstoned rows so an editor save can
    /// revive the existing id instead of creating a duplicate.
    func findCleanupGroupId(named name: String) async throws -> String? {
        try await dbQueue.read { db in
            guard try db.tableExists("cleanup_groups") else { return nil }
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, name FROM cleanup_groups
            ORDER BY tombstone, name
            """)
            let target = name.lowercased()
            return rows.compactMap { row -> (id: String, name: String)? in
                guard let id: String = row["id"], let name: String = row["name"] else {
                    return nil
                }
                return (id, name)
            }.first { $0.name.lowercased() == target }?.id
        }
    }

    /// Tombstone cleanup pools no live category references any more.
    /// Local-only like upstream's `tombstoneOrphanCleanupGroups` (a plain
    /// UPDATE, no CRDT messages) — every client re-derives it from the
    /// synced cleanup_defs.
    func tombstoneOrphanCleanupGroups() async throws {
        try await dbQueue.write { db in
            guard try db.tableExists("cleanup_groups") else { return }
            let defs = try String.fetchAll(db, sql: """
            SELECT cleanup_def FROM categories
            WHERE (tombstone = 0 OR tombstone IS NULL) AND cleanup_def IS NOT NULL
            """)
            var referenced: Set<String> = []
            for def in defs {
                for row in CleanupTemplate.decodeArray(fromJSON: def) ?? [] {
                    if let groupId = row.groupId {
                        referenced.insert(groupId)
                    }
                }
            }
            if referenced.isEmpty {
                try db.execute(sql: "UPDATE cleanup_groups SET tombstone = 1 WHERE tombstone = 0")
            } else {
                let placeholders = referenced.map { _ in "?" }.joined(separator: ",")
                try db.execute(
                    sql: "UPDATE cleanup_groups SET tombstone = 1 WHERE tombstone = 0 AND id NOT IN (\(placeholders))",
                    arguments: StatementArguments(Array(referenced))
                )
            }
        }
    }

    /// The sheet-value snapshot the goal-template engine runs against: every
    /// cell it can read, for all months up to and including `month`.
    func fetchGoalTemplateSheet(month: String) async throws -> GoalTemplateSheet {
        try await dbQueue.read { db in
            let targetMonthInt = Self.monthStringToInt(month)
            let walk = try Self.budgetWalk(db, targetMonthInt: targetMonthInt)

            var sheet = GoalTemplateSheet()
            sheet.isTracking = !walk.isEnvelope

            if walk.isEnvelope {
                sheet.availableStart = walk.toBudget
            } else {
                // tracking `total-saved`: budgeted income minus budgeted
                // expenses for the month (loot-core tracking.ts).
                let targetBudgets = walk.budgetByMonthCat[targetMonthInt] ?? [:]
                var saved = 0
                for (categoryId, budgetRow) in targetBudgets {
                    saved += walk.incomeCatIds.contains(categoryId)
                        ? budgetRow.amount : -budgetRow.amount
                }
                sheet.availableStart = saved
            }

            if try db.tableExists("preferences") {
                let hideFraction = try String.fetchOne(
                    db, sql: "SELECT value FROM preferences WHERE id = 'hideFraction'"
                )
                sheet.hideFraction = hideFraction == "true"
            }

            for (monthInt, rowsByCategory) in walk.budgetByMonthCat {
                for (categoryId, budgetRow) in rowsByCategory {
                    let key = GoalTemplateSheet.MonthCat(monthInt, categoryId)
                    sheet.budgeted[key] = budgetRow.amount
                    if budgetRow.flag {
                        sheet.carryover.insert(key)
                    }
                    if let goal = budgetRow.goal {
                        sheet.goals[key] = goal
                    }
                    if budgetRow.goal != nil || budgetRow.longGoal != nil {
                        sheet.goalRows.insert(key)
                    }
                    if let existing = sheet.firstActivityMonth[categoryId] {
                        sheet.firstActivityMonth[categoryId] = min(existing, monthInt)
                    } else {
                        sheet.firstActivityMonth[categoryId] = monthInt
                    }
                }
            }
            for (monthInt, spentByCategory) in walk.spentByMonthCat {
                var income = 0
                for (categoryId, amount) in spentByCategory {
                    sheet.spent[GoalTemplateSheet.MonthCat(monthInt, categoryId)] = amount
                    if walk.incomeCatIds.contains(categoryId) {
                        income += amount
                    }
                    if let existing = sheet.firstActivityMonth[categoryId] {
                        sheet.firstActivityMonth[categoryId] = min(existing, monthInt)
                    } else {
                        sheet.firstActivityMonth[categoryId] = monthInt
                    }
                }
                sheet.totalIncome[monthInt] = income
            }
            for (monthInt, leftoverByCategory) in walk.leftoverByMonthCat {
                for (categoryId, amount) in leftoverByCategory {
                    sheet.leftover[GoalTemplateSheet.MonthCat(monthInt, categoryId)] = amount
                }
            }
            return sheet
        }
    }

    /// Clear `goal_def` on categories whose notes no longer hold templates.
    /// Deliberately not CRDT-synced: upstream's
    /// `resetCategoryGoalDefsWithNoTemplates` is a plain UPDATE too — every
    /// client re-derives the reset from the synced notes.
    func resetGoalDefs(categoryIds: [String]) async throws {
        guard !categoryIds.isEmpty else { return }
        try await dbQueue.write { db in
            let placeholders = categoryIds.map { _ in "?" }.joined(separator: ",")
            try db.execute(
                sql: "UPDATE categories SET goal_def = NULL WHERE id IN (\(placeholders))",
                arguments: StatementArguments(categoryIds)
            )
        }
    }

    /// A synced preference value (`preferences` table), nil when unset or the
    /// table is missing.
    func fetchPreference(id: String) async throws -> String? {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return nil }
            return try String.fetchOne(
                db, sql: "SELECT value FROM preferences WHERE id = ?", arguments: [id]
            )
        }
    }

    /// Every `preferences` row whose id starts with `prefix`, keyed by the rest of the id. A cleared
    /// row (null value) is kept, so callers can tell "cleared" from "never set".
    func fetchPreferenceRows(prefix: String) async throws -> [String: String?] {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return [:] }
            var result: [String: String?] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, value FROM preferences WHERE id LIKE ?", arguments: ["\(prefix)%"]) {
                guard let id: String = row["id"], id.hasPrefix(prefix) else { continue }
                let value: String? = row["value"]
                result[String(id.dropFirst(prefix.count))] = .some(value)
            }
            return result
        }
    }

    // MARK: - Clock Storage

    struct ClockRecord: Codable {
        let timestamp: String
        let merkle: MerkleNode
    }

    func loadClock() throws -> ClockRecord? {
        try dbQueue.read { db in
            // Check if table exists first
            let tableExists = try db.tableExists("messages_clock")
            guard tableExists else {
                logger.info("messages_clock table doesn't exist, starting fresh")
                return nil
            }

            let row = try Row.fetchOne(db, sql: "SELECT clock FROM messages_clock WHERE id = 1")
            guard let clockJson: String = row?["clock"], let data = clockJson.data(using: .utf8) else { return nil }

            // Try to decode as our ClockRecord format first
            if let record = try? JSONDecoder().decode(ClockRecord.self, from: data) {
                return record
            }

            // Fallback: Actual stores just the merkle tree directly, not wrapped in ClockRecord
            // Try to decode as just a MerkleNode
            if let merkle = try? JSONDecoder().decode(MerkleNode.self, from: data) {
                logger.info("Loaded legacy clock format (merkle only)")
                return ClockRecord(timestamp: "", merkle: merkle)
            }

            // If neither works, log and return nil to start fresh
            logger.notice("Could not decode clock data, starting fresh")
            return nil
        }
    }

    func saveClock(_ clock: ClockRecord) throws {
        let data = try JSONEncoder().encode(clock)
        guard let json = String(data: data, encoding: .utf8) else { return }

        try dbQueue.write { db in
            // Create table if it doesn't exist
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS messages_clock (
                id INTEGER PRIMARY KEY,
                clock TEXT
            )
            """)

            try db.execute(
                sql: "INSERT OR REPLACE INTO messages_clock (id, clock) VALUES (1, ?)",
                arguments: [json]
            )
        }
    }

    // MARK: - Dashboard Widgets

    /// Returns transactions suitable for report aggregation:
    /// - Excludes tombstoned rows
    /// - Excludes split PARENTS (their amount equals the sum of children, so
    ///   including both would double-count, and parents have no category which
    ///   breaks category-based conditions)
    /// - Includes split children (where category lives) and standalone txs
    func fetchTransactionsForReports() async throws -> [Transaction] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT
                t.id, t.isParent, t.isChild, t.acct, t.amount,
                t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id, t.starting_balance_flag,
                -- A deleted category's transactions keep its old id on the
                -- row; category_mapping points it at the surviving one.
                COALESCE(cm.transferId, t.category) AS category,
                -- Merged payees keep their old id on the row; Actual's
                -- transaction view resolves it through payee_mapping, so
                -- reports group and filter by the surviving payee.
                COALESCE(pm.targetId, t.description) AS payee_id,
                COALESCE(pa.name, p.name) as payee_name,
                p.transfer_acct as transfer_acct,
                c.name as category_name
            FROM transactions t
            LEFT JOIN payee_mapping pm ON pm.id = t.description
            LEFT JOIN payees p ON p.id = pm.targetId
            -- Transfer payees carry no name; their display name is the
            -- linked account's name (matches Actual's v_payees view).
            LEFT JOIN accounts pa ON pa.id = p.transfer_acct
                AND (pa.tombstone = 0 OR pa.tombstone IS NULL)
            LEFT JOIN category_mapping cm ON cm.id = t.category
            LEFT JOIN categories c ON c.id = COALESCE(cm.transferId, t.category)
            -- Deleting a split tombstones only the parent; its children
            -- keep tombstone = 0, so they must be excluded via the parent
            -- (same rule as the fetchAccounts() balance query).
            LEFT JOIN transactions par ON par.id = t.parent_id
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND (t.isParent = 0 OR t.isParent IS NULL)
              AND \(Self.aliveChildPredicate(parent: "par"))
              AND t.date IS NOT NULL
              AND t.acct IS NOT NULL
            """)

            return rows.map { row in
                Transaction(
                    id: row["id"],
                    accountId: row["acct"] ?? "",
                    date: row["date"] ?? 0,
                    amount: row["amount"] ?? 0,
                    payeeId: row["payee_id"],
                    payeeName: row["payee_name"],
                    categoryId: row["category"],
                    categoryName: row["category_name"],
                    notes: row["notes"],
                    cleared: row["cleared"] == 1,
                    reconciled: row["reconciled"] == 1,
                    transferId: row["transferred_id"],
                    isParent: row["isParent"] == 1,
                    parentId: row["parent_id"],
                    tombstone: row["tombstone"] == 1,
                    sortOrder: row["sort_order"],
                    importedPayee: row["imported_description"],
                    schedule: row["schedule"],
                    startingBalanceFlag: (row["starting_balance_flag"] ?? 0) == 1,
                    transferAcct: row["transfer_acct"]
                )
            }
        }
    }

    /// The rows behind a report figure, with display names. Reports count a
    /// split's lines rather than its parent, so unlike `fetchTransactions(ids:)`
    /// this returns the lines.
    func fetchReportTransactions(ids: [String]) async throws -> [Transaction] {
        try await fetchTransactions(ids: ids, query: Self.splitAwareTransactionSelect + " AND t.id")
    }

    /// Returns raw (id, type, metaJSON) triples for every non-tombstoned
    /// dashboard widget. Useful for sharing exact widget configuration when
    /// triaging report rendering bugs.
    func dumpDashboardRows() async throws -> [(id: String, type: String, metaJSON: String)] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, type, meta
            FROM dashboard
            WHERE (tombstone = 0 OR tombstone IS NULL)
            ORDER BY y ASC, x ASC
            """)
            return rows.compactMap { row in
                guard let id = row["id"] as String?,
                      let type = row["type"] as String? else { return nil }
                let meta = (row["meta"] as String?) ?? "null"
                return (id: id, type: type, metaJSON: meta)
            }
        }
    }

    /// Includes an initial event, then only dashboard definition writes (including sync).
    func dashboardChanges() -> some AsyncSequence<Void, any Error> {
        ValueObservation.tracking(region: Table("dashboard"), Table("dashboard_pages"), fetch: { _ in () })
            .values(in: dbQueue, bufferingPolicy: .bufferingNewest(1))
    }

    /// Live dashboard pages in table order — the same order the web app's
    /// unordered AQL select (`q('dashboard_pages').select('*')`) yields and
    /// its router indexes into for the default dashboard
    /// (ReportsDashboardRouter → dashboardPages[0]).
    func fetchDashboardPages() async throws -> [DashboardPage] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, name FROM dashboard_pages
            WHERE (tombstone = 0 OR tombstone IS NULL)
            ORDER BY rowid ASC
            """)
            return rows.compactMap { row -> DashboardPage? in
                guard let id = row["id"] as String? else { return nil }
                return DashboardPage(id: id, name: (row["name"] as String?) ?? "")
            }
        }
    }

    /// Live widgets on one dashboard page, in reading order (y, then x).
    /// The web app treats pages as separate dashboards (GH #120: rendering
    /// only one merged view scrambled multi-dashboard budgets), so widgets
    /// on other, deleted, or unknown pages must not render for a given page.
    /// Upstream's migration mints a fresh "Main" page id on every client
    /// that runs it, so a synced budget can carry full duplicate widget sets
    /// under orphaned page ids (GH: Reports showed every widget twice).
    ///
    /// A nil `pageId` selects pageless widgets — budgets from servers that
    /// predate multiple dashboards carry no page rows or ids.
    func fetchWidgets(pageId: String?) async throws -> [DashboardWidget] {
        try await dbQueue.read { db in
            let rows: [Row] = if let pageId {
                try Row.fetchAll(db, sql: """
                SELECT id, type, meta
                FROM dashboard
                WHERE (tombstone = 0 OR tombstone IS NULL)
                  AND dashboard_page_id = ?
                ORDER BY y ASC, x ASC
                """, arguments: [pageId])
            } else {
                try Row.fetchAll(db, sql: """
                SELECT id, type, meta
                FROM dashboard
                WHERE (tombstone = 0 OR tombstone IS NULL)
                  AND dashboard_page_id IS NULL
                ORDER BY y ASC, x ASC
                """)
            }

            return rows.compactMap { row -> DashboardWidget? in
                guard let id = row["id"] as String?,
                      let type = row["type"] as String? else {
                    return nil
                }
                let metaJSON = row["meta"] as String?
                return DashboardWidget.parse(id: id, type: type, metaJSON: metaJSON)
            }
        }
    }

    /// Loads the referenced `custom_reports` rows keyed by id. Tombstoned
    /// rows and unknown ids are simply absent from the result.
    func fetchCustomReportConfigs(ids: [String]) async throws -> [String: CustomReportConfig] {
        guard !ids.isEmpty else { return [:] }
        return try await dbQueue.read { db in
            // The app's own migration (1770000000002) creates custom_reports
            // without upstream's later columns (date_static, include_current,
            // sort_by); a synced budget file has all of them. Select what
            // exists and default the rest.
            let existing = try Set(db.columns(in: "custom_reports").map(\.name))
            let wanted = [
                "id", "name", "mode", "group_by", "balance_type", "interval",
                "graph_type", "date_range", "date_static", "start_date",
                "end_date", "include_current", "show_empty", "show_offbudget",
                "show_hidden", "show_uncategorized", "sort_by", "conditions",
                "conditions_op", "show_trend_lines", "trim_intervals",
            ]
            let select = wanted
                .map { existing.contains($0) ? $0 : "NULL AS \($0)" }
                .joined(separator: ", ")
            let marks = ids.map { _ in "?" }.joined(separator: ",")
            let rows = try Row.fetchAll(db, sql: """
            SELECT \(select)
            FROM custom_reports
            WHERE id IN (\(marks)) AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: StatementArguments(ids))
            var out: [String: CustomReportConfig] = [:]
            for row in rows {
                let conditions = (row["conditions"] as String?)
                    .flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONDecoder().decode([WidgetRuleCondition].self, from: $0) }
                let config = CustomReportConfig(
                    id: row["id"],
                    name: row["name"] ?? "Custom Report",
                    mode: row["mode"] ?? "total",
                    groupBy: row["group_by"] ?? "Category",
                    balanceType: row["balance_type"] ?? "Payment",
                    interval: row["interval"] ?? "Monthly",
                    graphType: row["graph_type"] ?? "BarGraph",
                    dateRange: row["date_range"],
                    dateStatic: (row["date_static"] as Int? ?? 0) != 0,
                    startDate: row["start_date"],
                    endDate: row["end_date"],
                    includeCurrent: (row["include_current"] as Int? ?? 0) != 0,
                    showEmpty: (row["show_empty"] as Int? ?? 0) != 0,
                    showOffBudget: (row["show_offbudget"] as Int? ?? 0) != 0,
                    showHidden: (row["show_hidden"] as Int? ?? 0) != 0,
                    showUncategorized: (row["show_uncategorized"] as Int? ?? 0) != 0,
                    sortBy: row["sort_by"] ?? "desc",
                    showTrendLines: (row["show_trend_lines"] as Int? ?? 0) != 0,
                    trimIntervals: (row["trim_intervals"] as Int? ?? 0) != 0,
                    conditions: conditions,
                    conditionsOp: row["conditions_op"] ?? "and"
                )
                out[config.id] = config
            }
            return out
        }
    }

    /// Synced pref controlling week bucketing (0 = Sunday … 6 = Saturday).
    /// Budget rows for report engines from the live budgets table (see
    /// budgetTable(_:)), plus whether that table is reflect_budgets so
    /// callers can mirror upstream budgetType checks.
    struct ReportBudgetData: Equatable {
        var entries: [BudgetAnalysisBudgetEntry] = []
        var isTracking = false
    }

    func fetchBudgetDataForReports() async throws -> ReportBudgetData {
        try await dbQueue.read { db in
            guard let table = try Self.budgetTable(db) else { return ReportBudgetData() }
            let rows = try Row.fetchAll(db, sql: """
            SELECT b.month, COALESCE(cm.transferId, b.category) AS category, b.amount
            FROM \(table) b
            LEFT JOIN category_mapping cm ON cm.id = b.category
            WHERE b.category IS NOT NULL
            """)
            let entries = rows.compactMap { row -> BudgetAnalysisBudgetEntry? in
                guard let month: Int = row["month"], let category: String = row["category"] else { return nil }
                return BudgetAnalysisBudgetEntry(month: month, categoryId: category, amountCents: row["amount"] ?? 0)
            }
            return ReportBudgetData(entries: entries, isTracking: table == "reflect_budgets")
        }
    }

    /// Per-month tracking-budget totals for the balance-forecast engine
    /// (upstream forecast-tracking-budget.ts: income = budgeted amounts across
    /// income categories, expenses = across the rest). Always reads
    /// reflect_budgets; callers gate on the budget type.
    func fetchTrackingBudgetMonths() async throws -> [BalanceForecastBudgetMonth] {
        try await dbQueue.read { db in
            guard try db.tableExists("reflect_budgets") else { return [] }
            let rows = try Row.fetchAll(db, sql: """
            SELECT b.month AS month,
                   SUM(CASE WHEN c.is_income = 1 THEN b.amount ELSE 0 END) AS income,
                   SUM(CASE WHEN c.is_income = 1 THEN 0 ELSE b.amount END) AS expenses
            FROM reflect_budgets b
            LEFT JOIN category_mapping cm ON cm.id = b.category
            LEFT JOIN categories c ON c.id = COALESCE(cm.transferId, b.category)
            WHERE b.category IS NOT NULL
            GROUP BY b.month
            """)
            return rows.compactMap { row in
                guard let month: Int = row["month"] else { return nil }
                return BalanceForecastBudgetMonth(
                    month: month,
                    budgetedIncomeCents: row["income"] ?? 0,
                    budgetedExpensesCents: row["expenses"] ?? 0
                )
            }
        }
    }

    func fetchFirstDayOfWeekIdx() async throws -> Int {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return 0 }
            let value = try String.fetchOne(
                db, sql: "SELECT value FROM preferences WHERE id = 'firstDayOfWeekIdx'"
            )
            return value.flatMap(Int.init) ?? 0
        }
    }

    // MARK: - CRDT Messages

    /// Inserts messages into messages_crdt and returns the subset that was
    /// actually new. The merkle trie hashes with XOR (self-inverse), so callers
    /// must only merkle-insert the returned messages — re-inserting an existing
    /// timestamp would cancel it back out of the trie.
    func insertMessages(_ messages: [CRDTMessage]) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.insertMessageRows(db, messages)
        }
    }

    /// CRDT messages are uniquely identified by their HLC timestamp.
    /// The server can echo back messages we already have (e.g. ones we sent
    /// up on a previous sync), so a plain INSERT would hit a UNIQUE
    /// constraint and abort the batch. INSERT OR IGNORE is correct here —
    /// a duplicate timestamp means the same operation, so silently skipping
    /// is the convergent outcome.
    private static func insertMessageRows(_ db: Database, _ messages: [CRDTMessage]) throws -> [CRDTMessage] {
        var inserted: [CRDTMessage] = []
        // Compiled once for the batch, not once per message.
        let insert = try db.cachedStatement(sql: """
        INSERT OR IGNORE INTO messages_crdt (timestamp, dataset, row, column, value)
        VALUES (?, ?, ?, ?, ?)
        """)
        for msg in messages {
            try insert.execute(arguments: [
                msg.timestamp.toString(),
                msg.dataset,
                msg.row,
                msg.column,
                msg.value,
            ])
            if db.changesCount > 0 {
                inserted.append(msg)
            }
        }
        return inserted
    }

    func getMaxMessageTimestamp() throws -> String? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT MAX(timestamp) AS ts FROM messages_crdt")?["ts"]
        }
    }

    /// Rebuild the sync merkle from `messages_crdt`.
    ///
    /// The trie is nothing but the XOR of every stored message's timestamp hash,
    /// so the message log — not the tree cached in `messages_clock` — is its
    /// source of truth. Re-deriving lets a persisted tree that drifted from the
    /// log be repaired instead of quietly misreporting parity with the server
    /// (see `SyncClient.fullSync`).
    ///
    /// A long-lived budget's log runs to hundreds of thousands of rows, so this
    /// avoids `HLCTimestamp` entirely: it hashes each stored timestamp string
    /// directly (`HLCTimestamp.hash()` murmurs `toString()`, which is exactly
    /// the text the log holds) and reads the trie's minute off the ISO-8601
    /// prefix arithmetically.
    func deriveMerkleFromMessageLog() throws -> MerkleTree {
        try dbQueue.read { db in
            guard try db.tableExists("messages_crdt") else { return MerkleTree() }

            var buckets: [Int64: Int32] = [:]
            let cursor = try String.fetchCursor(db, sql: "SELECT timestamp FROM messages_crdt")
            while let timestamp = try cursor.next() {
                guard let minutes = HLCTimestamp.minutesSinceEpoch(of: timestamp) else { continue }
                buckets[minutes * 60000, default: 0] ^= Int32(bitPattern: MurmurHash3.hash(timestamp))
            }
            return MerkleTree.building(from: buckets).pruned()
        }
    }

    func getMessagesSince(_ since: String) throws -> [CRDTMessage] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT timestamp, dataset, row, column, value
            FROM messages_crdt
            WHERE timestamp > ?
            ORDER BY timestamp
            """, arguments: [since])

            return rows.compactMap { row -> CRDTMessage? in
                guard let timestampStr: String = row["timestamp"],
                      let timestamp = HLCTimestamp.parse(timestampStr) else {
                    return nil
                }

                return CRDTMessage(
                    timestamp: timestamp,
                    dataset: row["dataset"] ?? "",
                    row: row["row"] ?? "",
                    column: row["column"] ?? "",
                    value: row["value"] ?? ""
                )
            }
        }
    }

    /// Compare incoming messages with existing, filtering out already-applied ones
    func filterNewMessages(_ messages: [CRDTMessage]) throws -> [CRDTMessage] {
        try dbQueue.read { db in
            var newMessages: [CRDTMessage] = []
            // Compiled once for the batch, not once per message.
            let newer = try db.cachedStatement(sql: """
            SELECT timestamp FROM messages_crdt
            WHERE dataset = ? AND row = ? AND column = ? AND timestamp >= ?
            """)

            for msg in messages {
                let existing = try Row.fetchOne(newer, arguments: [
                    msg.dataset,
                    msg.row,
                    msg.column,
                    msg.timestamp.toString(),
                ])

                if existing == nil {
                    newMessages.append(msg)
                }
            }

            return newMessages
        }
    }

    /// Apply CRDT messages to the database.
    ///
    /// dataset/column are server-controlled identifiers, so they are validated
    /// against the live SQLite schema before being interpolated into SQL, and
    /// quoted as a second layer of defense. Messages are applied in timestamp
    /// order so the outcome doesn't depend on the order the server sent them.
    func applyMessages(_ messages: [CRDTMessage]) throws {
        try dbQueue.write { db in
            try Self.applyMessageRows(db, messages)
        }
    }

    /// Applies messages and persists their original input ordering in one
    /// SQLite transaction. `applying` is used by receive paths that must apply
    /// only messages not already materialized while still persisting every
    /// received message for deduplication and replay.
    func applyMessagesAndInsertMessages(
        _ messages: [CRDTMessage],
        applying messagesToApply: [CRDTMessage]? = nil
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.applyMessageRows(db, messagesToApply ?? messages)
            return try Self.insertMessageRows(db, messages)
        }
    }

    private static func applyMessageRows(_ db: Database, _ messages: [CRDTMessage]) throws {
        let schema = try syncableSchema(db)

        for msg in messages.sorted(by: { $0.timestamp < $1.timestamp }) {
            // Unknown identifiers are either upstream schema we don't have
            // yet or a hostile server. Skip the message but let sync
            // continue: insertMessages still records it in messages_crdt so
            // a later schema migration can replay it.
            guard let columns = schema[msg.dataset], columns.contains(msg.column) else {
                logger.warning(
                    "Skipping CRDT message for unknown schema \(msg.dataset, privacy: .public).\(msg.column, privacy: .public)"
                )
                continue
            }

            try upsertValue(
                db,
                table: quotedIdentifier(msg.dataset),
                column: quotedIdentifier(msg.column),
                rowId: msg.row,
                value: CRDTValue.deserialize(msg.value)
            )
        }
    }

    /// Write one CRDT cell: update the row if it exists, otherwise create it
    /// with just the id and this column. `table`/`column` must already be
    /// schema-validated and quoted by the caller.
    private static func upsertValue(
        _ db: Database,
        table: String,
        column: String,
        rowId: String,
        value: DatabaseValue
    ) throws {
        // Cached by SQL text, so a batch compiles each table/column pair once.
        let exists = try Row.fetchOne(
            db.cachedStatement(sql: "SELECT id FROM \(table) WHERE id = ?"), arguments: [rowId]
        ) != nil

        if exists {
            try db.cachedStatement(sql: "UPDATE \(table) SET \(column) = ? WHERE id = ?")
                .execute(arguments: [value, rowId])
        } else {
            try db.cachedStatement(sql: "INSERT INTO \(table) (id, \(column)) VALUES (?, ?)")
                .execute(arguments: [rowId, value])
        }
    }

    /// Table -> columns whitelist for CRDT applies, derived from the live
    /// SQLite schema (computed once per batch, not per message). Internal
    /// bookkeeping tables are never valid sync targets, and a table must have
    /// an `id` column for the row-based apply to make sense.
    private static func syncableSchema(_ db: Database) throws -> [String: Set<String>] {
        let internalTables: Set = ["messages_crdt", "messages_clock", "migrations", "__migrations__", "bank_sync_local_links"]
        var schema: [String: Set<String>] = [:]
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        for table in tables where !internalTables.contains(table) && !table.hasPrefix("sqlite_") {
            let columns = try Set(db.columns(in: table).map(\.name))
            if columns.contains("id") {
                schema[table] = columns
            }
        }
        return schema
    }

    private static func quotedIdentifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - Transaction Insert

    func insertTransaction(_ transaction: Transaction) throws {
        try dbQueue.write { db in
            try Self.insertTransactionRow(db, transaction)
        }
    }

    func insertTransactionWithMessages(
        _ transaction: Transaction,
        messages: [CRDTMessage],
        pendingPayees: [Payee] = []
    ) throws -> [CRDTMessage] {
        try insertTransactionWithMessages(
            transaction,
            messages: messages,
            pendingPayees: pendingPayees,
            financialIdPolicy: .unique
        )
    }

    func insertBankSyncTransactionWithMessages(
        _ transaction: Transaction,
        messages: [CRDTMessage],
        maxLiveFinancialIdOccurrences: Int,
        expectedLink: ExpectedBankSyncLink,
        pendingPayees: [Payee] = []
    ) throws -> [CRDTMessage] {
        precondition(maxLiveFinancialIdOccurrences > 0)
        return try insertTransactionWithMessages(
            transaction,
            messages: messages,
            pendingPayees: pendingPayees,
            financialIdPolicy: .occurrences(maxLiveFinancialIdOccurrences),
            expectedLink: expectedLink
        )
    }

    private enum FinancialIdPolicy {
        case unique
        case occurrences(Int)
    }

    private func insertTransactionWithMessages(
        _ transaction: Transaction,
        messages: [CRDTMessage],
        pendingPayees: [Payee],
        financialIdPolicy: FinancialIdPolicy,
        expectedLink: ExpectedBankSyncLink? = nil
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            var insertedPendingPayees: [String: Payee] = [:]
            return try Self.insertBankSyncTransactionWithMessages(
                db,
                transaction: transaction,
                messages: messages,
                pendingPayees: pendingPayees,
                financialIdPolicy: financialIdPolicy,
                insertedPendingPayees: &insertedPendingPayees,
                expectedLink: expectedLink
            ).messages
        }
    }

    private static func insertBankSyncTransactionWithMessages(
        _ db: Database,
        transaction: Transaction,
        messages: [CRDTMessage],
        pendingPayees: [Payee],
        financialIdPolicy: FinancialIdPolicy,
        insertedPendingPayees: inout [String: Payee],
        expectedLink: ExpectedBankSyncLink? = nil
    ) throws -> (inserted: Bool, messages: [CRDTMessage]) {
        if let expectedLink {
            try requireBankSyncLink(db, expectedLink)
        }
        guard let financialId = transaction.financialId else {
            try Self.insertTransactionRow(db, transaction)
            return try (true, Self.insertMessageRows(db, messages))
        }

        if let existing = try Row.fetchOne(db, sql: """
        SELECT acct, tombstone FROM transactions
        WHERE id = ? AND financial_id = ?
        """, arguments: [transaction.id, financialId]) {
            // A retry must not resurrect a deleted import or undo an account move.
            guard existing["acct"] as String? == transaction.accountId,
                  (existing["tombstone"] as Int? ?? 0) == 0 else { return (false, []) }
            let columns = try Set(String.fetchAll(db, sql: """
            SELECT column FROM messages_crdt
            WHERE dataset = 'transactions' AND row = ?
            """, arguments: [transaction.id]))
            if columns.isEmpty {
                try Self.applyMessageRows(db, messages)
                return try (false, Self.insertMessageRows(db, messages))
            }
            if columns == Set(transaction.syncableFields.keys) {
                return (false, [])
            }
            throw TransactionWriteError.incompleteFinancialIdMessages
        }

        let liveCount = try Int.fetchOne(db, sql: """
        SELECT COUNT(*) FROM transactions
        WHERE acct IS ? AND financial_id = ?
            AND (tombstone = 0 OR tombstone IS NULL)
        """, arguments: [transaction.accountId, financialId]) ?? 0
        switch financialIdPolicy {
        case .unique where liveCount > 0:
            return (false, [])
        case .occurrences(let limit) where liveCount >= limit:
            return (false, [])
        default:
            break
        }

        for payee in pendingPayees {
            if let inserted = insertedPendingPayees[payee.id] {
                guard inserted == payee else {
                    throw BankSyncDatabaseError.bankSyncPendingPayeeConflict
                }
                continue
            }
            try db.execute(sql: """
            INSERT INTO payees (id, name, transfer_acct, tombstone)
            VALUES (?, ?, ?, ?)
            """, arguments: [
                payee.id, payee.name, payee.transferAccountId,
                payee.tombstone ? 1 : 0,
            ])
            try db.execute(sql: """
            INSERT INTO payee_mapping (id, targetId)
            VALUES (?, ?)
            """, arguments: [payee.id, payee.id])
            insertedPendingPayees[payee.id] = payee
        }
        try Self.insertTransactionRow(db, transaction)
        return try (true, Self.insertMessageRows(db, messages))
    }

    /// Inserts a newly-created account, its transfer payee (plus the payee's
    /// self-mapping row the transaction joins need), and its opening-balance
    /// transaction (if any) in a single SQLite transaction, so a failure on
    /// any row rolls back everything — mirrors `insertTransfer`'s
    /// all-or-nothing shape.
    func insertAccount(
        _ account: Account,
        transferPayee: Payee,
        startingBalanceTransaction: Transaction?
    ) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name, type, offbudget, closed, tombstone, sort_order)
            VALUES (?, ?, ?, ?, ?, 0, ?)
            """, arguments: [
                account.id,
                account.name,
                account.type.rawValue,
                account.offBudget ? 1 : 0,
                account.closed ? 1 : 0,
                account.sortOrder,
            ])
            try db.execute(sql: """
            INSERT INTO payees (id, name, transfer_acct, tombstone)
            VALUES (?, ?, ?, ?)
            """, arguments: [
                transferPayee.id,
                transferPayee.name,
                transferPayee.transferAccountId,
                transferPayee.tombstone ? 1 : 0,
            ])
            try db.execute(sql: """
            INSERT INTO payee_mapping (id, targetId)
            VALUES (?, ?)
            """, arguments: [
                transferPayee.id,
                transferPayee.id,
            ])
            if let startingBalanceTransaction {
                try Self.insertTransactionRow(db, startingBalanceTransaction)
            }
        }
    }

    /// Inserts both legs of a transfer and their CRDT messages in a single
    /// SQLite transaction, so a failure on either leg rolls back everything
    /// and no orphaned half-transfer can persist.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func insertTransfer(
        source: Transaction,
        target: Transaction,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.insertTransactionRow(db, source)
            try Self.insertTransactionRow(db, target)
            return try Self.insertMessageRows(db, messages)
        }
    }

    /// Repoints an existing transaction at a new partner leg and inserts that
    /// leg, with both rows' CRDT messages, in a single SQLite transaction —
    /// a partial write would leave the edited row's `transferred_id` pointing
    /// at a partner that was never created.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func convertToTransfer(
        leg: Transaction,
        partner: Transaction,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.updateTransactionRow(db, leg)
            try Self.insertTransactionRow(db, partner)
            return try Self.insertMessageRows(db, messages)
        }
    }

    /// Inserts a split parent, its children and their CRDT messages in a
    /// single SQLite transaction, so a failure on any row rolls back
    /// everything and no partial split can persist.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func insertSplit(
        parent: Transaction,
        children: [Transaction],
        transferPartners: [Transaction] = [],
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.insertTransactionRow(db, parent)
            for child in children {
                try Self.insertTransactionRow(db, child)
            }
            for partner in transferPartners {
                try Self.insertTransactionRow(db, partner)
            }
            return try Self.insertMessageRows(db, messages)
        }
    }

    private static func insertTransactionRow(_ db: Database, _ transaction: Transaction) throws {
        // sort_order defaults to the current timestamp (ms) so new
        // transactions appear at the top; split rows pass explicit values so
        // children keep their entry order under the parent.
        let sortOrder = transaction.sortOrder ?? Date().timeIntervalSince1970 * 1000
        try db.execute(sql: """
        INSERT INTO transactions (id, acct, date, description, category, amount, notes, cleared, reconciled, transferred_id, isParent, isChild, parent_id, tombstone, sort_order, imported_description, schedule, financial_id, starting_balance_flag)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, arguments: [
            transaction.id,
            transaction.accountId,
            transaction.date,
            transaction.payeeId,
            transaction.categoryId,
            transaction.amount,
            transaction.notes,
            transaction.cleared ? 1 : 0,
            transaction.reconciled ? 1 : 0,
            transaction.transferId,
            transaction.isParent ? 1 : 0,
            transaction.parentId != nil ? 1 : 0,
            transaction.parentId,
            transaction.tombstone ? 1 : 0,
            sortOrder,
            transaction.importedPayee,
            transaction.schedule,
            transaction.financialId,
            transaction.startingBalanceFlag ? 1 : 0,
        ])
    }

    /// All bank-import dedup keys (`financial_id`) already present on an
    /// account. Tombstoned rows are deliberately included: a user who deleted
    /// an imported transaction shouldn't see it resurrected by a re-import.
    func existingFinancialIds(accountId: String) throws -> Set<String> {
        try dbQueue.read { db in
            let ids = try String.fetchAll(db, sql: """
            SELECT financial_id FROM transactions
            WHERE acct = ? AND financial_id IS NOT NULL
            """, arguments: [accountId])
            return Set(ids)
        }
    }

    /// Which of these transactions came from a bank import (carry a
    /// `financial_id`). Fetched rows don't expose it, and a merge keeps the
    /// imported side.
    func importedTransactionIds(among ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        return try await dbQueue.read { db in
            let found = try String.fetchAll(db, sql: """
            SELECT id FROM transactions
            WHERE financial_id IS NOT NULL AND id IN (\(placeholders))
            """, arguments: StatementArguments(ids))
            return Set(found)
        }
    }

    /// Whether any transaction row already exists matching either the given
    /// id or financial_id (including tombstoned rows, so retries do not
    /// resurrect deleted imports).
    func transactionExists(id: String, financialId: String) async throws -> Bool {
        try await dbQueue.read { db in
            let count = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM transactions
            WHERE id = ? OR financial_id = ?
            """, arguments: [id, financialId]) ?? 0
            return count > 0
        }
    }

    // MARK: - Bank Sync

    private static func bankSyncLinkMatches(
        _ db: Database, _ expected: ExpectedBankSyncLink?, accountId: String? = nil
    ) throws -> Bool {
        guard let expected else {
            return try Bool.fetchOne(db, sql: """
            SELECT NOT EXISTS(
                SELECT 1 FROM accounts
                WHERE id IS ? AND account_id IS NOT NULL AND account_id <> ''
                  AND account_sync_source IS NOT NULL AND account_sync_source <> ''
            ) AND NOT EXISTS(
                SELECT 1 FROM bank_sync_local_links WHERE account_id IS ?
            )
            """, arguments: [accountId, accountId]) ?? false
        }
        if expected.source == BankSyncSource.financeKit.rawValue {
            return try Bool.fetchOne(db, sql: """
            SELECT EXISTS(
                SELECT 1
                FROM bank_sync_local_links AS local
                JOIN accounts ON accounts.id = local.account_id
                WHERE local.account_id IS ?
                  AND local.external_account_id IS ?
                  AND local.source IS ?
                  AND (accounts.tombstone = 0 OR accounts.tombstone IS NULL)
            ) AND NOT EXISTS(
                SELECT 1 FROM accounts
                WHERE id IS ? AND account_id IS NOT NULL AND account_id <> ''
                  AND account_sync_source IS NOT NULL AND account_sync_source <> ''
            )
            """, arguments: [
                expected.accountId, expected.externalAccountId, expected.source,
                expected.accountId,
            ]) ?? false
        }
        return try Bool.fetchOne(db, sql: """
        SELECT EXISTS(
            SELECT 1 FROM accounts
            WHERE id IS ? AND account_id IS ? AND account_sync_source IS ?
                                AND (tombstone = 0 OR tombstone IS NULL)
        )
        """, arguments: [expected.accountId, expected.externalAccountId, expected.source]) ?? false
    }

    private static func requireBankSyncLink(
        _ db: Database, _ expected: ExpectedBankSyncLink?, accountId: String? = nil
    ) throws {
        guard try bankSyncLinkMatches(db, expected, accountId: accountId) else {
            throw BankSyncDatabaseError.bankSyncMaterializationStale
        }
    }

    private static func requireLiveBankSyncAccount(
        _ db: Database, accountId: String
    ) throws {
        let liveAccountCount = try Int.fetchOne(db, sql: """
        SELECT COUNT(*) FROM accounts
        WHERE id IS ? AND (tombstone = 0 OR tombstone IS NULL)
        """, arguments: [accountId]) ?? 0
        guard liveAccountCount == 1 else {
            throw BankSyncDatabaseError.bankSyncMaterializationStale
        }
    }

    private static func bankSyncColumnsMatch(
        _ db: Database, _ expected: ExpectedBankSyncLink
    ) throws -> Bool {
        try Bool.fetchOne(db, sql: """
        SELECT EXISTS(
            SELECT 1 FROM accounts
            WHERE id IS ? AND account_id IS ? AND account_sync_source IS ?
              AND (tombstone = 0 OR tombstone IS NULL)
        )
        """, arguments: [expected.accountId, expected.externalAccountId, expected.source]) ?? false
    }

    func setBankSyncLocalLink(_ link: ExpectedBankSyncLink) throws {
        try dbQueue.write { db in
            try Self.requireLiveBankSyncAccount(db, accountId: link.accountId)
            try db.execute(sql: """
            INSERT INTO bank_sync_local_links (account_id, external_account_id, source)
            VALUES (?, ?, ?)
            ON CONFLICT(account_id) DO UPDATE SET
                external_account_id = excluded.external_account_id,
                source = excluded.source
            """, arguments: [link.accountId, link.externalAccountId, link.source])
        }
    }

    /// Imports device-local link identities without replacing a link that was
    /// already created locally. Account classification and all inserts share
    /// one transaction so a failed write leaves the caller's old source intact.
    func migrateBankSyncLocalLinks(
        _ links: [ExpectedBankSyncLink]
    ) throws -> BankSyncLocalLinkMigrationResult {
        guard !links.isEmpty else {
            return BankSyncLocalLinkMigrationResult(staleAccountIds: [], adoptedAccountIds: [])
        }
        return try dbQueue.write { db in
            var staleAccountIds = Set<String>()
            var adoptedAccountIds = Set<String>()
            for link in links {
                let isLive = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(
                    SELECT 1 FROM accounts
                    WHERE id IS ? AND (tombstone = 0 OR tombstone IS NULL)
                )
                """, arguments: [link.accountId]) ?? false
                guard isLive else {
                    staleAccountIds.insert(link.accountId)
                    continue
                }
                try db.execute(sql: """
                INSERT OR IGNORE INTO bank_sync_local_links
                    (account_id, external_account_id, source)
                VALUES (?, ?, ?)
                """, arguments: [link.accountId, link.externalAccountId, link.source])
                adoptedAccountIds.insert(link.accountId)
            }
            return BankSyncLocalLinkMigrationResult(
                staleAccountIds: staleAccountIds,
                adoptedAccountIds: adoptedAccountIds
            )
        }
    }

    func requireLiveBankSyncAccount(accountId: String) throws {
        try dbQueue.read { db in
            try Self.requireLiveBankSyncAccount(db, accountId: accountId)
        }
    }

    func removeBankSyncLocalLink(_ expectedLink: ExpectedBankSyncLink) throws {
        try dbQueue.write { db in
            guard try Self.bankSyncLinkMatches(db, expectedLink) else {
                throw BankSyncDatabaseError.bankSyncMaterializationStale
            }
            try db.execute(
                sql: """
                DELETE FROM bank_sync_local_links
                WHERE account_id IS ? AND external_account_id IS ? AND source IS ?
                """,
                arguments: [expectedLink.accountId, expectedLink.externalAccountId, expectedLink.source]
            )
        }
    }

    /// Removes a hidden local FinanceKit identity only when a synchronized
    /// non-FinanceKit identity is currently authoritative for the same account.
    /// The exact local identity check prevents a concurrent relink from being
    /// deleted by a stale loader pass.
    @discardableResult
    func removeBankSyncLocalLinkIfSynchronizedProviderWins(
        _ expectedLink: ExpectedBankSyncLink
    ) throws -> Bool {
        try dbQueue.write { db in
            guard expectedLink.source == BankSyncSource.financeKit.rawValue else {
                return false
            }
            try db.execute(
                sql: """
                DELETE FROM bank_sync_local_links
                WHERE account_id IS ? AND external_account_id IS ? AND source IS ?
                  AND EXISTS(
                      SELECT 1 FROM accounts
                      WHERE id IS bank_sync_local_links.account_id
                        AND account_id IS NOT NULL AND account_id <> ''
                        AND account_sync_source IS NOT NULL
                        AND account_sync_source <> ''
                        AND account_sync_source IS NOT 'financeKit'
                        AND (tombstone = 0 OR tombstone IS NULL)
                  )
                """,
                arguments: [
                    expectedLink.accountId,
                    expectedLink.externalAccountId,
                    expectedLink.source,
                ]
            )
            return db.changesCount > 0
        }
    }

    func fetchBankSyncLocalLinks() async throws -> [ExpectedBankSyncLink] {
        try await dbQueue.read { db in
            try Row.fetchAll(db, sql: """
            SELECT account_id, external_account_id, source
            FROM bank_sync_local_links
            """).map {
                ExpectedBankSyncLink(
                    accountId: $0["account_id"],
                    externalAccountId: $0["external_account_id"],
                    source: $0["source"]
                )
            }
        }
    }

    /// The day (`YYYYMMDD`) of the budget's earliest CRDT message — the day
    /// the budget file began, wherever it began: the messages travel with the
    /// file, so every device answers the same. Nil for a budget with no
    /// messages yet. HLC timestamps sort lexically and start with the ISO
    /// date, so MIN gives the earliest and its first ten characters the day.
    ///
    /// That day is UTC, unlike every other `YYYYMMDD` here, which comes from
    /// `Calendar.current`. Deliberate: agreeing across devices is the whole
    /// point, and a local reading would have two phones in different zones
    /// answer differently for the same file. Worst case it names the day
    /// after the one the file was really made on, which only shifts an import
    /// floor by a day.
    func earliestMessageDay() async throws -> Int? {
        try await dbQueue.read { db in
            guard let timestamp = try String.fetchOne(
                db, sql: "SELECT MIN(timestamp) FROM messages_crdt"
            ), timestamp.count >= 10 else { return nil }
            return Int(timestamp.prefix(10).replacingOccurrences(of: "-", with: ""))
        }
    }

    /// The id of an account's opening-balance row, if it has one. A backfill
    /// needs it to hand back what the rows it imports were already counted
    /// for the rows imported by the atomic bank-sync materialization.
    func startingBalanceTransactionId(accountId: String) async throws -> String? {
        try await dbQueue.read { db in
            try String.fetchOne(db, sql: """
            SELECT id FROM transactions
            WHERE acct = ? AND starting_balance_flag = 1
              AND (tombstone = 0 OR tombstone IS NULL)
            ORDER BY date
            """, arguments: [accountId])
        }
    }

    /// Every account wired up to a bank feed, in the order the accounts tab
    /// lists them. Empty (rather than an error) on a budget file old enough
    /// to predate the columns — nothing can be linked in that case anyway.
    func fetchBankSyncAccounts() async throws -> [BankSyncAccount] {
        try await dbQueue.read { db in
            guard try db.columns(in: "accounts").contains(where: { $0.name == "account_sync_source" }) else {
                return []
            }
            return try Row.fetchAll(db, sql: """
            SELECT id, name, account_id, account_sync_source, offbudget, closed,
                   (SELECT name FROM banks WHERE banks.id = accounts.bank) AS institution_name
            FROM accounts
            WHERE (tombstone = 0 OR tombstone IS NULL)
              AND account_id IS NOT NULL AND account_id <> ''
              AND account_sync_source IS NOT NULL AND account_sync_source <> ''
            ORDER BY offbudget, sort_order
            """).map { row in
                BankSyncAccount(
                    id: row["id"],
                    name: row["name"] ?? "Unknown",
                    externalAccountId: row["account_id"],
                    syncSource: row["account_sync_source"],
                    offBudget: row["offbudget"] == 1,
                    closed: row["closed"] == 1,
                    institutionName: row["institution_name"]
                )
            }
        }
    }

    /// When each account's newest link message was written, on any device,
    /// keyed by account id. Linking follows a bank authorization within
    /// minutes, and the server never says when an Enable Banking permission
    /// ends, so this date is what a person can count from.
    ///
    /// Kept out of `fetchBankSyncAccounts`: every reload runs that for every
    /// provider, one screen shows these dates, and a budget without a message
    /// log must not lose its linked accounts over them. Reads the accounts
    /// messages only, through upstream's `messages_crdt_search` index.
    func fetchBankLinkDates() async throws -> [String: Date] {
        try await dbQueue.read { db in
            guard try db.tableExists("messages_crdt") else { return [:] }
            // Timestamps are fixed width, so the string max is the newest.
            let rows = try Row.fetchAll(db, sql: """
            SELECT "row" AS account, MAX(timestamp) AS newest FROM messages_crdt
            WHERE dataset = 'accounts' AND "column" = 'account_id'
            GROUP BY "row"
            """)
            return rows.reduce(into: [String: Date]()) { dates, row in
                guard let stamp = (row["newest"] as String?).flatMap(HLCTimestamp.parse) else { return }
                dates[row["account"] as String] = Date(timeIntervalSince1970: Double(stamp.millis) / 1000)
            }
        }
    }

    /// What bank sync last stamped on each account: when a download last
    /// completed and how the latest attempt ended. Keyed by account id, and
    /// read apart from `fetchBankSyncAccounts` because Wallet links aren't in
    /// the columns that query filters on but are stamped all the same.
    func fetchBankSyncStamps() async throws -> [String: (lastSync: Date?, status: String?)] {
        try await dbQueue.read { db in
            let columns = try db.columns(in: "accounts").map(\.name)
            guard columns.contains("last_sync"), columns.contains("bank_sync_status") else { return [:] }
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, last_sync, bank_sync_status FROM accounts
            WHERE last_sync IS NOT NULL OR bank_sync_status IS NOT NULL
            """)
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                // Milliseconds since the epoch as a string, as upstream writes it.
                let lastSync = (row["last_sync"] as String?).flatMap { Double($0) }
                    .map { Date(timeIntervalSince1970: $0 / 1000) }
                return (row["id"] as String, (lastSync: lastSync, status: row["bank_sync_status"] as String?))
            })
        }
    }

    /// The transactions a download could be matching, projected down to the
    /// columns `BankSyncReconciler` reads. Fuzzy candidates are bounded by
    /// date; exact provider IDs are included account-wide.
    ///
    /// Split children are excluded: a download matches the parent (which
    /// carries the full amount), never one of its portions. Tombstoned rows
    /// are included so the reconciler can apply the account's
    /// `reimportDeleted` setting: they are usable only as exact-ID dedupe keys.
    func bankSyncWindow(
        accountId: String,
        from: Int,
        to: Int,
        importedIds: Set<String>
    ) async throws -> [BankSyncExistingTransaction] {
        try await dbQueue.read { db in
            let placeholders = Array(repeating: "?", count: importedIds.count).joined(separator: ", ")
            var arguments: [any DatabaseValueConvertible] = [accountId, from, to]
            arguments.append(contentsOf: importedIds.map { $0 as any DatabaseValueConvertible })
            return try Row.fetchAll(db, sql: """
            SELECT id, date, amount, description, financial_id, imported_description,
                   notes, cleared, reconciled, tombstone, isParent, transferred_id
            FROM transactions
            WHERE acct = ?
              AND ((date IS NOT NULL AND date >= ? AND date <= ?)
                   OR financial_id IN (\(placeholders)))
              AND (starting_balance_flag = 0 OR starting_balance_flag IS NULL)
              AND (isChild = 0 OR isChild IS NULL)
            """, arguments: StatementArguments(arguments)).map { row in
                BankSyncExistingTransaction(
                    id: row["id"],
                    date: row["date"] ?? 0,
                    amount: row["amount"] ?? 0,
                    payeeId: row["description"],
                    importedId: row["financial_id"],
                    importedPayee: row["imported_description"],
                    notes: row["notes"],
                    cleared: row["cleared"] == 1,
                    reconciled: row["reconciled"] == 1,
                    tombstone: row["tombstone"] == 1,
                    isParent: row["isParent"] == 1,
                    transferId: row["transferred_id"]
                )
            }
        }
    }

    /// The date of an account's earliest transaction, or nil when it has none.
    /// Decides how far back the first sync of an account reaches. Future-dated
    /// rows aren't history, as in upstream's `getAccountOldestTransaction`; a
    /// bill dated next week would otherwise start the window after today.
    func oldestTransactionDate(accountId: String) async throws -> Int? {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: """
            SELECT MIN(date) FROM transactions
            WHERE acct = ? AND date IS NOT NULL AND date <= ?
              AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: [accountId, DayDate.today().yyyymmdd])
        }
    }

    /// Whether the account has any transaction row at all, deleted ones
    /// included — an emptied account is not a first import.
    func hasAnyTransactionRow(accountId: String) async throws -> Bool {
        try await dbQueue.read { db in
            try Bool.fetchOne(db, sql: """
            SELECT EXISTS (SELECT 1 FROM transactions WHERE acct = ?)
            """, arguments: [accountId]) ?? false
        }
    }

    /// Apply the reconciler's updates to transactions the download matched,
    /// with their CRDT messages, in one SQLite transaction.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func applyBankSyncUpdates(
        _ updates: [BankSyncUpdate],
        expectedLink: ExpectedBankSyncLink,
        messages: [CRDTMessage]
    ) throws -> (updatedCount: Int, messages: [CRDTMessage]) {
        try dbQueue.write { db in
            try Self.requireBankSyncLink(db, expectedLink)
            var appliedIds = Set<String>()
            for update in updates {
                try db.execute(sql: """
                UPDATE transactions
                SET financial_id = ?, description = ?, imported_description = ?,
                    notes = ?, cleared = ?, amount = COALESCE(?, amount)
                WHERE id = ? AND (? IS NULL OR acct IS ?)
                                        AND (tombstone = 0 OR tombstone IS NULL)
                                        AND (reconciled = 0 OR reconciled IS NULL)
                                        AND (starting_balance_flag = 0 OR starting_balance_flag IS NULL)
                                        AND (isChild = 0 OR isChild IS NULL)
                                        AND COALESCE(date, 0) = ?
                                        AND COALESCE(amount, 0) = ?
                                        AND description IS ?
                                        AND financial_id IS ?
                                        AND imported_description IS ?
                                        AND notes IS ?
                                        AND COALESCE(cleared, 0) = ?
                                        AND (? IS NULL OR ((isParent = 0 OR isParent IS NULL)
                                                           AND transferred_id IS NULL))
                """, arguments: [
                    update.importedId,
                    update.payeeId,
                    update.importedPayee,
                    update.notes,
                    update.cleared ? 1 : 0,
                    update.amount,
                    update.existingId,
                    expectedLink.accountId,
                    expectedLink.accountId,
                    update.expected.date,
                    update.expected.amount,
                    update.expected.payeeId,
                    update.expected.importedId,
                    update.expected.importedPayee,
                    update.expected.notes,
                    update.expected.cleared ? 1 : 0,
                    update.amount,
                ])
                if db.changesCount > 0 {
                    appliedIds.insert(update.existingId)
                }
            }
            let appliedMessages = messages.filter { appliedIds.contains($0.row) }
            return try (
                appliedIds.count,
                Self.insertMessageRows(db, appliedMessages)
            )
        }
    }

    func materializeBankSync(
        updates: [BankSyncUpdate],
        updateMessages: [CRDTMessage],
        inserts: [PreparedBankSyncInsert],
        openingInsert: BankSyncOpeningInsert?,
        openingUpdate: BankSyncOpeningUpdate?,
        expectedLink: ExpectedBankSyncLink,
        rulesFingerprint: BankSyncRulesFingerprint
    ) throws -> (updatedIds: Set<String>, inserted: [Transaction], messages: [CRDTMessage]) {
        try dbQueue.write { db in
            if try Self.rulesFingerprint(db) != rulesFingerprint {
                throw BankSyncDatabaseError.bankSyncRulesChanged
            }
            try Self.requireBankSyncLink(db, expectedLink)
            var allMessages: [CRDTMessage] = []
            var appliedIds = Set<String>()
            for update in updates {
                try db.execute(sql: """
                UPDATE transactions
                SET financial_id = ?, description = ?, imported_description = ?,
                    notes = ?, cleared = ?, amount = COALESCE(?, amount)
                WHERE id = ? AND acct IS ?
                                        AND (tombstone = 0 OR tombstone IS NULL)
                                        AND (reconciled = 0 OR reconciled IS NULL)
                                        AND (starting_balance_flag = 0 OR starting_balance_flag IS NULL)
                                        AND (isChild = 0 OR isChild IS NULL)
                                        AND COALESCE(date, 0) = ?
                                        AND COALESCE(amount, 0) = ?
                                        AND description IS ?
                                        AND financial_id IS ?
                                        AND imported_description IS ?
                                        AND notes IS ?
                                        AND COALESCE(cleared, 0) = ?
                                        AND (? IS NULL OR ((isParent = 0 OR isParent IS NULL)
                                                           AND transferred_id IS NULL))
                """, arguments: [
                    update.importedId,
                    update.payeeId,
                    update.importedPayee,
                    update.notes,
                    update.cleared ? 1 : 0,
                    update.amount,
                    update.existingId,
                    expectedLink.accountId,
                    update.expected.date,
                    update.expected.amount,
                    update.expected.payeeId,
                    update.expected.importedId,
                    update.expected.importedPayee,
                    update.expected.notes,
                    update.expected.cleared ? 1 : 0,
                    update.amount,
                ])
                if db.changesCount > 0 {
                    appliedIds.insert(update.existingId)
                }
            }
            allMessages += try Self.insertMessageRows(
                db, updateMessages.filter { appliedIds.contains($0.row) }
            )

            var inserted: [Transaction] = []
            var insertedPendingPayees: [String: Payee] = [:]
            for prepared in inserts {
                let result = try Self.insertBankSyncTransactionWithMessages(
                    db,
                    transaction: prepared.transaction,
                    messages: prepared.messages,
                    pendingPayees: prepared.pendingPayees,
                    financialIdPolicy: .occurrences(prepared.maxLiveFinancialIdOccurrences),
                    insertedPendingPayees: &insertedPendingPayees,
                    expectedLink: expectedLink
                )
                allMessages += result.messages
                if result.inserted {
                    inserted.append(prepared.transaction)
                }
            }
            let insertedIds = Set(inserted.map(\.id))
            if let openingInsert {
                guard insertedIds == openingInsert.expectedInsertedIds else {
                    throw BankSyncDatabaseError.bankSyncMaterializationStale
                }
                let payeeExists = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM payees WHERE id IS ?)
                """, arguments: [openingInsert.payee.id]) ?? false
                if !payeeExists {
                    try db.execute(sql: """
                    INSERT INTO payees (id, name, transfer_acct, tombstone)
                    VALUES (?, ?, ?, ?)
                    """, arguments: [
                        openingInsert.payee.id,
                        openingInsert.payee.name,
                        openingInsert.payee.transferAccountId,
                        openingInsert.payee.tombstone ? 1 : 0,
                    ])
                    try db.execute(sql: """
                    INSERT INTO payee_mapping (id, targetId) VALUES (?, ?)
                    """, arguments: [openingInsert.payee.id, openingInsert.payee.id])
                }
                try Self.insertTransactionRow(db, openingInsert.transaction)
                allMessages += try Self.insertMessageRows(db, openingInsert.messages)
            }
            if let openingUpdate {
                guard insertedIds == openingUpdate.expectedInsertedIds else {
                    throw BankSyncDatabaseError.bankSyncMaterializationStale
                }
                let opening = openingUpdate.transaction
                try db.execute(sql: """
                UPDATE transactions SET amount = ?
                WHERE id = ? AND acct IS ? AND amount = ? AND date = ?
                    AND COALESCE(tombstone, 0) = 0
                    AND COALESCE(reconciled, 0) = ?
                    AND COALESCE(isParent, 0) = 0 AND COALESCE(isChild, 0) = 0
                    AND starting_balance_flag = 1
                """, arguments: [opening.amount, opening.id, opening.accountId,
                                 openingUpdate.expectedAmount, opening.date,
                                 opening.reconciled ? 1 : 0])
                guard db.changesCount == 1 else {
                    throw BankSyncDatabaseError.bankSyncMaterializationStale
                }
                allMessages += try Self.insertMessageRows(db, openingUpdate.messages)
            }
            return (appliedIds, inserted, allMessages)
        }
    }

    /// Point an account at a provider's account, writing the institution row
    /// it points at alongside it, with all of their CRDT messages, in one
    /// SQLite transaction. Existing live institution rows are reused; tombstoned
    /// rows are revived when the proposal wins.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func applyBankSyncLink(
        accountId: String,
        externalAccountId: String,
        syncSource: String,
        proposal: BankSyncLinkProposal,
        expectedOldLink: ExpectedBankSyncLink? = nil,
        verifyExpectedOldLink: Bool = false,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.requireLiveBankSyncAccount(db, accountId: accountId)
            if verifyExpectedOldLink {
                try Self.requireBankSyncLink(db, expectedOldLink, accountId: accountId)
            }
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, bank_id, name, tombstone
            FROM banks
            WHERE bank_id = ?
            ORDER BY CASE WHEN tombstone = 0 OR tombstone IS NULL THEN 0 ELSE 1 END, id
            """, arguments: [proposal.bank.bankId])
            let canonical = rows.first
            let canonicalIsLive = canonical.map { ($0["tombstone"] as Int? ?? 0) == 0 } ?? false
            let proposalStillWins: Bool = if proposal.created {
                canonical == nil
            } else if let canonical {
                canonical["id"] == proposal.bank.id
                    && canonicalIsLive == !proposal.revived
            } else {
                false
            }
            guard proposalStillWins else {
                throw BankSyncDatabaseError.bankSyncLinkChanged
            }
            if proposal.created {
                try db.execute(sql: """
                INSERT INTO banks (id, bank_id, name, tombstone)
                VALUES (?, ?, ?, 0)
                """, arguments: [proposal.bank.id, proposal.bank.bankId, proposal.bank.name])
            } else if proposal.revived {
                try db.execute(sql: """
                UPDATE banks SET bank_id = ?, name = ?, tombstone = 0 WHERE id = ?
                """, arguments: [proposal.bank.bankId, proposal.bank.name, proposal.bank.id])
            }
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = ?, account_sync_source = ?, bank = ?
            WHERE id = ?
            """, arguments: [externalAccountId, syncSource, proposal.bank.id, accountId])
            try db.execute(
                sql: "DELETE FROM bank_sync_local_links WHERE account_id IS ?",
                arguments: [accountId]
            )
            return try Self.insertMessageRows(db, messages)
        }
    }

    func applyBankSyncLocalLink(
        _ localLink: ExpectedBankSyncLink,
        expectedOldLink: ExpectedBankSyncLink?,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.requireLiveBankSyncAccount(db, accountId: localLink.accountId)
            try Self.requireBankSyncLink(db, expectedOldLink, accountId: localLink.accountId)
            try db.execute(sql: """
            INSERT INTO bank_sync_local_links (account_id, external_account_id, source)
            VALUES (?, ?, ?)
            ON CONFLICT(account_id) DO UPDATE SET
                external_account_id = excluded.external_account_id,
                source = excluded.source
            """, arguments: [localLink.accountId, localLink.externalAccountId, localLink.source])
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = NULL, account_sync_source = NULL, bank = NULL,
                balance_current = NULL, balance_available = NULL, balance_limit = NULL,
                bank_sync_status = NULL
            WHERE id IS ?
            """, arguments: [localLink.accountId])
            return try Self.insertMessageRows(db, messages)
        }
    }

    /// Select the canonical institution without changing any materialized row.
    /// Live rows win over tombstones; otherwise the oldest tombstoned row is
    /// proposed for revival before a new id is proposed.
    func proposeBankSyncLink(proposedBank: Bank) throws -> BankSyncLinkProposal {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, bank_id, name, tombstone
            FROM banks
            WHERE bank_id = ?
            ORDER BY CASE WHEN tombstone = 0 OR tombstone IS NULL THEN 0 ELSE 1 END, id
            """, arguments: [proposedBank.bankId])

            if let row = rows.first, (row["tombstone"] as Int? ?? 0) == 0 {
                return BankSyncLinkProposal(
                    bank: Bank(id: row["id"], bankId: row["bank_id"], name: row["name"] ?? ""),
                    created: false,
                    revived: false
                )
            } else if let row = rows.first {
                return BankSyncLinkProposal(
                    bank: Bank(id: row["id"], bankId: proposedBank.bankId, name: proposedBank.name),
                    created: false,
                    revived: true
                )
            }
            return BankSyncLinkProposal(bank: proposedBank, created: true, revived: false)
        }
    }

    /// Cut an account loose from its bank feed. Clears every column upstream's
    /// own unlink clears, not just the three that point at the provider: a
    /// left-behind `bank_sync_status` would keep showing an error badge in the
    /// web UI for an account that no longer syncs at all.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func applyBankSyncUnlink(
        accountId: String,
        expectedLink: ExpectedBankSyncLink,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            if expectedLink.source == BankSyncSource.financeKit.rawValue {
                // This branch adopts old synced-column Wallet links. It may
                // clear those columns even when a newer local Wallet link
                // exists; it never deletes the local identity here.
                guard try Self.bankSyncColumnsMatch(db, expectedLink) else {
                    throw BankSyncDatabaseError.bankSyncMaterializationStale
                }
            } else {
                try Self.requireBankSyncLink(db, expectedLink)
            }
            try db.execute(sql: """
            UPDATE accounts
            SET account_id = NULL, account_sync_source = NULL, bank = NULL,
                balance_current = NULL, balance_available = NULL, balance_limit = NULL,
                bank_sync_status = NULL
            WHERE id = ?
            """, arguments: [accountId])
            if expectedLink.source != BankSyncSource.financeKit.rawValue {
                try db.execute(
                    sql: "DELETE FROM bank_sync_local_links WHERE account_id IS ?",
                    arguments: [accountId]
                )
            }
            return try Self.insertMessageRows(db, messages)
        }
    }

    /// Stamp what a sync did on the account, the way every other Actual client
    /// does, so the web UI's "last synced" and status badge reflect a sync
    /// this device ran.
    /// Returns the subset of messages that was actually new (see `insertMessages`).
    func applyBankSyncStatus(
        _ entries: [(
            accountId: String,
            lastSync: String?,
            status: String,
            expectedLink: ExpectedBankSyncLink,
            messages: [CRDTMessage]
        )]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            var appliedMessages: [CRDTMessage] = []
            for entry in entries {
                guard entry.accountId == entry.expectedLink.accountId,
                      try Self.bankSyncLinkMatches(db, entry.expectedLink) else { continue }
                // A failed sync leaves last_sync alone rather than nulling it:
                // "we last had good data at X" stays true, and upstream does
                // the same (it only writes bank_sync_status on failure).
                guard let lastSync = entry.lastSync else {
                    try db.execute(
                        sql: "UPDATE accounts SET bank_sync_status = ? WHERE id = ?",
                        arguments: [entry.status, entry.accountId]
                    )
                    appliedMessages += entry.messages
                    continue
                }
                try db.execute(sql: """
                UPDATE accounts SET last_sync = ?, bank_sync_status = ? WHERE id = ?
                """, arguments: [lastSync, entry.status, entry.accountId])
                appliedMessages += entry.messages
            }
            return try Self.insertMessageRows(db, appliedMessages)
        }
    }

    /// The institution row a provider's institution id already has, if any —
    /// upstream's `findOrCreateBank` lookup half, so two accounts at the same
    /// bank share one row.
    func bank(withBankId bankId: String) async throws -> Bank? {
        try await dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: """
            SELECT id, bank_id, name FROM banks
            WHERE bank_id = ? AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: [bankId]) else { return nil }
            return Bank(id: row["id"], bankId: bankId, name: row["name"] ?? "")
        }
    }

    // MARK: - Transaction Update

    /// Update an existing transaction's columns in place.
    /// Caller is responsible for emitting CRDT messages for the same fields.
    func updateTransaction(_ transaction: Transaction) throws {
        try dbQueue.write { db in
            try Self.updateTransactionRow(db, transaction)
        }
    }

    /// Updates a transaction and stores its CRDT messages in one SQLite
    /// transaction. A failed message insert must roll the row update back, or
    /// another device can never learn about the local edit.
    func updateTransactionWithMessages(
        _ transaction: Transaction,
        messages: [CRDTMessage]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            try Self.updateTransactionRow(db, transaction)
            return try Self.insertMessageRows(db, messages)
        }
    }

    /// Updates every row and persists every generated message in one SQLite
    /// transaction. Message generation must happen before this method is
    /// called so a failure cannot leave only part of a bulk edit applied.
    func updateTransactionsWithMessages(
        _ updates: [(transaction: Transaction, messages: [CRDTMessage])]
    ) throws -> [CRDTMessage] {
        try dbQueue.write { db in
            for update in updates {
                try Self.updateTransactionRow(db, update.transaction)
                // The editor omits schedule, so only explicit schedule edits write it.
                if update.messages.contains(where: { $0.column == "schedule" }) {
                    try db.execute(sql: "UPDATE transactions SET schedule = ? WHERE id = ?",
                                   arguments: [update.transaction.schedule, update.transaction.id])
                }
            }
            return try Self.insertMessageRows(db, updates.flatMap(\.messages))
        }
    }

    private static func updateTransactionRow(_ db: Database, _ transaction: Transaction) throws {
        try db.execute(sql: """
        UPDATE transactions
        SET acct = ?, date = ?, description = ?, category = ?, amount = ?,
            notes = ?, cleared = ?, reconciled = ?, transferred_id = ?,
            isParent = ?, parent_id = ?, tombstone = ?
        WHERE id = ?
        """, arguments: [
            transaction.accountId,
            transaction.date,
            transaction.payeeId,
            transaction.categoryId,
            transaction.amount,
            transaction.notes,
            transaction.cleared ? 1 : 0,
            transaction.reconciled ? 1 : 0,
            transaction.transferId,
            transaction.isParent ? 1 : 0,
            transaction.parentId,
            transaction.tombstone ? 1 : 0,
            transaction.id,
        ])
    }

    // MARK: - Rules

    /// Reads every effective rules input in one SQLite snapshot. Length-prefixing
    /// keeps NULL and empty values distinct, while ORDER BY id makes the bytes
    /// independent of SQLite's row-return order.
    func prepareRulesSnapshot() throws -> BankSyncRulesSnapshot {
        try dbQueue.read { db in
            let rulesTableExists = try db.tableExists("rules")
            let ruleRows: [Row] = rulesTableExists ? try Row.fetchAll(db, sql: """
            SELECT id, stage, conditions_op, conditions, actions
            FROM rules
            WHERE tombstone = 0 OR tombstone IS NULL
            ORDER BY id
            """) : []
            let rules: [Rule] = ruleRows.compactMap { row in
                guard let id: String = row["id"] else { return nil }
                return try? Rule.parse(
                    id: id,
                    stage: row["stage"],
                    conditionsOp: row["conditions_op"],
                    conditionsJSON: row["conditions"],
                    actionsJSON: row["actions"]
                )
            }
            let (offBudgetAccountIds, categoryRows, payeeRows) = try Self.rulesContextRows(
                db, hasRules: !ruleRows.isEmpty
            )

            var categoryGroupIds: [String: String] = [:]
            for row in categoryRows {
                if let id: String = row["id"], let group: String = row["cat_group"] {
                    categoryGroupIds[id] = group
                }
            }
            var payeeNames: [String: String] = [:]
            for row in payeeRows {
                if let id: String = row["id"], let name: String = row["name"] {
                    payeeNames[id] = name
                }
            }

            return BankSyncRulesSnapshot(
                rules: rules,
                context: RuleContext(
                    offBudgetAccountIds: Set(offBudgetAccountIds),
                    categoryGroupIds: categoryGroupIds,
                    payeeNames: payeeNames
                ),
                fingerprint: Self.makeRulesFingerprint(
                    rulesTableExists: rulesTableExists,
                    ruleRows: ruleRows,
                    offBudgetAccountIds: offBudgetAccountIds,
                    categoryRows: categoryRows,
                    payeeRows: payeeRows
                )
            )
        }
    }

    private static func rulesFingerprint(_ db: Database) throws -> BankSyncRulesFingerprint {
        let rulesTableExists = try db.tableExists("rules")
        let ruleRows: [Row] = rulesTableExists ? try Row.fetchAll(db, sql: """
        SELECT id, stage, conditions_op, conditions, actions
        FROM rules
        WHERE tombstone = 0 OR tombstone IS NULL
        ORDER BY id
        """) : []
        let (offBudgetAccountIds, categoryRows, payeeRows) = try rulesContextRows(
            db, hasRules: !ruleRows.isEmpty
        )

        return makeRulesFingerprint(
            rulesTableExists: rulesTableExists,
            ruleRows: ruleRows,
            offBudgetAccountIds: offBudgetAccountIds,
            categoryRows: categoryRows,
            payeeRows: payeeRows
        )
    }

    private static func rulesContextRows(
        _ db: Database,
        hasRules: Bool
    ) throws -> (offBudgetAccountIds: [String], categoryRows: [Row], payeeRows: [Row]) {
        guard hasRules else { return ([], [], []) }
        func hasColumns(_ required: Set<String>, in table: String) throws -> Bool {
            guard try db.tableExists(table) else { return false }
            return try Set(db.columns(in: table).map(\.name)).isSuperset(of: required)
        }
        let offBudgetAccountIds = try hasColumns(["id", "offbudget"], in: "accounts") ? String.fetchAll(
            db, sql: "SELECT id FROM accounts WHERE offbudget = 1 ORDER BY id"
        ) : []
        let categoryRows = try hasColumns(["id", "cat_group", "tombstone"], in: "categories") ? Row.fetchAll(db, sql: """
        SELECT id, cat_group FROM categories
        WHERE tombstone = 0 OR tombstone IS NULL
        ORDER BY id
        """) : []
        let payeeRows = try hasColumns(["id", "name", "tombstone"], in: "payees") ? Row.fetchAll(db, sql: """
        SELECT id, name FROM payees
        WHERE tombstone = 0 OR tombstone IS NULL
        ORDER BY id
        """) : []
        return (offBudgetAccountIds, categoryRows, payeeRows)
    }

    private static func makeRulesFingerprint(
        rulesTableExists: Bool,
        ruleRows: [Row],
        offBudgetAccountIds: [String],
        categoryRows: [Row],
        payeeRows: [Row]
    ) -> BankSyncRulesFingerprint {
        var data = Data([rulesTableExists ? 1 : 0])
        func appendField(_ value: String?) {
            guard let value else {
                data.append(0)
                return
            }
            data.append(1)
            let bytes = Data(value.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(contentsOf: bytes)
        }
        func appendSection(_ marker: UInt8, count: Int) {
            data.append(marker)
            var count = UInt64(count).bigEndian
            withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        }
        appendSection(1, count: ruleRows.count)
        for row in ruleRows {
            appendField(row["id"])
            appendField(row["stage"])
            appendField(row["conditions_op"])
            appendField(row["conditions"])
            appendField(row["actions"])
        }
        appendSection(2, count: offBudgetAccountIds.count)
        for id in offBudgetAccountIds {
            appendField(id)
        }
        appendSection(3, count: categoryRows.count)
        for row in categoryRows {
            appendField(row["id"])
            appendField(row["cat_group"])
        }
        appendSection(4, count: payeeRows.count)
        for row in payeeRows {
            appendField(row["id"])
            appendField(row["name"])
        }
        return BankSyncRulesFingerprint(data: data)
    }

    func rulesTableExists() throws -> Bool {
        try dbQueue.read { db in try db.tableExists("rules") }
    }

    /// Budget-level context the rules engine needs for conditions it can't
    /// answer from the transaction row (upstream `prepareTransactionForRules`).
    func ruleContext() throws -> RuleContext {
        try dbQueue.read { db in
            let offBudget = try Set(String.fetchAll(
                db, sql: "SELECT id FROM accounts WHERE offbudget = 1"
            ))

            var groups: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: """
            SELECT id, cat_group FROM categories
            WHERE tombstone = 0 OR tombstone IS NULL
            """) {
                if let id: String = row["id"], let group: String = row["cat_group"] {
                    groups[id] = group
                }
            }

            var payeeNames: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: """
            SELECT id, name FROM payees
            WHERE tombstone = 0 OR tombstone IS NULL
            """) {
                if let id: String = row["id"], let name: String = row["name"] {
                    payeeNames[id] = name
                }
            }

            return RuleContext(
                offBudgetAccountIds: offBudget,
                categoryGroupIds: groups,
                payeeNames: payeeNames
            )
        }
    }

    /// The live payee with this name, case-insensitively — how a `payee_name`
    /// action resolves to an id before we fall back to creating one.
    func payee(named name: String) throws -> Payee? {
        try dbQueue.read { db in
            let row = try Row.fetchOne(db, sql: """
            SELECT id, name, transfer_acct FROM payees
            WHERE (tombstone = 0 OR tombstone IS NULL) AND name = ? COLLATE NOCASE
            LIMIT 1
            """, arguments: [name])
            guard let row, let id: String = row["id"] else { return nil }
            return Payee(id: id, name: row["name"] ?? name, transferAccountId: row["transfer_acct"])
        }
    }

    func transferAccountId(forPayeeId payeeId: String?) throws -> String? {
        guard let payeeId else { return nil }
        return try dbQueue.read { db in
            try String.fetchOne(db, sql: """
            SELECT transfer_acct FROM payees
            WHERE id = ? AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: [payeeId])
        }
    }

    func isOffBudget(accountId: String) throws -> Bool {
        try dbQueue.read { db in
            try Bool.fetchOne(db, sql: "SELECT offbudget = 1 FROM accounts WHERE id = ?", arguments: [accountId]) ?? false
        }
    }

    func transferPayeeId(forAccountId accountId: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: """
            SELECT id FROM payees
            WHERE transfer_acct = ? AND (tombstone = 0 OR tombstone IS NULL)
            ORDER BY id
            LIMIT 1
            """, arguments: [accountId])
        }
    }

    /// All live rules. Returns [] when the budget file has no `rules` table.
    func fetchRules() throws -> [Rule] {
        try dbQueue.read { db in try Self.liveRules(db) }
    }

    /// Live rules in the order the engine runs them — what the Rules screen shows,
    /// matching upstream's `rules-get` (which returns `rankRules(...)`).
    func fetchRulesRanked() async throws -> [Rule] {
        try await dbQueue.read { db in try RuleRanker.rank(Self.liveRules(db)) }
    }

    private static func liveRules(_ db: Database) throws -> [Rule] {
        guard try db.tableExists("rules") else { return [] }

        let rows = try Row.fetchAll(db, sql: """
        SELECT id, stage, conditions_op, conditions, actions
        FROM rules
        WHERE tombstone = 0 OR tombstone IS NULL
        """)

        return rows.compactMap { row in
            guard let id: String = row["id"] else { return nil }
            // A rule we can't parse is a rule we must not silently half-apply:
            // upstream drops invalid rules on load too (`makeRule` returns null).
            return try? Rule.parse(
                id: id,
                stage: row["stage"],
                conditionsOp: row["conditions_op"],
                conditionsJSON: row["conditions"],
                actionsJSON: row["actions"]
            )
        }
    }

    /// Rule ids a schedule owns. Upstream refuses to delete these
    /// (`deleteRule` returns false when a schedule points at the rule), and the
    /// list badges them so it's clear why.
    func scheduleOwnedRuleIds() throws -> Set<String> {
        try dbQueue.read { db in
            guard try db.tableExists("schedules") else { return [] }
            return try Set(String.fetchAll(db, sql: """
            SELECT rule FROM schedules
            WHERE rule IS NOT NULL AND (tombstone = 0 OR tombstone IS NULL)
            """))
        }
    }

    // MARK: - Schedules

    /// Fetch schedules eligible for auto-posting: alive, not completed, and
    /// flagged `posts_transaction = 1`, with their rule conditions extracted
    /// (port of loot-core `extractScheduleConds`). The poster writes to users'
    /// real servers, so doubt about WHAT to post (conditions, account, next
    /// date) is a logged skip — never a throw. Doubt about the recurrence
    /// alone is `.unsupported`, not a skip: upstream posts the stored due
    /// occurrence either way and only its advance fails. Returns [] when the
    /// schedule tables don't exist (older budget files).
    func fetchPostableSchedules() throws -> [Schedule] {
        try dbQueue.read { db in try Self.schedules(db, postableOnly: true) }
    }

    /// Schedules for the balance-forecast engine: same parsing as the poster,
    /// but manual (posts_transaction = 0) schedules forecast too, matching
    /// upstream forecast-schedules.ts.
    func fetchForecastSchedules() async throws -> [Schedule] {
        try await dbQueue.read { db in try Self.schedules(db, postableOnly: false) }
    }

    private static func schedules(_ db: Database, postableOnly: Bool) throws -> [Schedule] {
        guard try db.tableExists("schedules"),
              try db.tableExists("schedules_next_date"),
              try db.tableExists("rules")
        else { return [] }

        let closedAccounts = try Set(String.fetchAll(
            db, sql: "SELECT id FROM accounts WHERE closed = 1"
        ))

        let rows = try Row.fetchAll(db, sql: """
        SELECT s.id, s.name, nd.id AS nd_id,
               nd.local_next_date, nd.local_next_date_ts,
               nd.base_next_date, nd.base_next_date_ts,
               r.conditions, r.actions
        FROM schedules s
        JOIN schedules_next_date nd ON nd.schedule_id = s.id
        JOIN rules r ON r.id = s.rule
        WHERE (s.tombstone = 0 OR s.tombstone IS NULL)
          AND (s.completed = 0 OR s.completed IS NULL)
          AND (s.posts_transaction = 1 OR \(postableOnly ? 0 : 1))
          AND (r.tombstone = 0 OR r.tombstone IS NULL)
        ORDER BY s.id, nd.id
        """)

        // A duplicated schedules_next_date row (bad sync) would otherwise
        // return the same schedule twice and the poster could double-post.
        // First row wins, deterministically via ORDER BY nd.id above.
        var seenScheduleIds = Set<String>()

        return try rows.compactMap { row -> Schedule? in
            guard let id: String = row["id"] else { return nil }

            guard seenScheduleIds.insert(id).inserted else {
                logger.notice("Skipping duplicate schedules_next_date row for schedule \(id, privacy: .public)")
                return nil
            }

            guard let nextDateRowId: String = row["nd_id"] else {
                logger.notice("Skipping schedule \(id, privacy: .public): incomplete schedules_next_date row")
                return nil
            }
            // NULL is postable: the web's v_schedules CASE falls through
            // to base_next_date for NULL timestamps, and its advance
            // writes local_next_date_ts = NULL — so must ours.
            let baseNextDateTs: Int64? = row["base_next_date_ts"]

            guard let conditions = Self.parseConditionsArray(row["conditions"]) else {
                logger.notice("Skipping schedule \(id, privacy: .public): unparseable rule conditions")
                return nil
            }
            let actionsJSON: String? = row["actions"]

            // Account: required, and must be open.
            guard let accountId = Self.firstCondition(
                in: conditions, ops: ["is"], fields: ["account", "acct"]
            )?["value"] as? String else {
                logger.notice("Skipping schedule \(id, privacy: .public): no account condition")
                return nil
            }
            guard !closedAccounts.contains(accountId) else {
                logger.notice("Skipping schedule \(id, privacy: .public): account is closed")
                return nil
            }

            // Date: informs only the ADVANCE. Upstream posting works off
            // the stored next_date regardless of this condition (its
            // setNextDate throws on unsupported shapes after posting and
            // the service swallows it), so a missing or unparseable date
            // condition still posts — once, without advancing.
            let dateCondition = Self.parseDateCondition(in: conditions)
            if case .unsupported = dateCondition {
                logger.notice("Schedule \(id, privacy: .public): date condition missing or unsupported - due occurrence will post without advancing")
            }

            // Effective next date, per loot-core's v_schedules view:
            // local_next_date when local_next_date_ts = base_next_date_ts,
            // else base_next_date (NULL timestamps fall through to base,
            // matching SQL NULL-comparison semantics).
            let localTs: Int64? = row["local_next_date_ts"]
            let effectiveRaw: Int? = (localTs != nil && localTs == baseNextDateTs)
                ? row["local_next_date"]
                : row["base_next_date"]
            guard let effectiveRaw, let nextDate = DayDate(yyyymmdd: effectiveRaw) else {
                logger.notice("Skipping schedule \(id, privacy: .public): missing or invalid next date")
                return nil
            }

            // Payee: optional. loot-core's v_schedules resolves the raw
            // condition value through payee_mapping (pm.targetId, LEFT
            // JOIN), so an unmapped payee yields nil there too.
            var payeeId: String?
            if let rawPayee = Self.firstCondition(
                in: conditions, ops: ["is"], fields: ["payee", "description"]
            )?["value"] as? String {
                payeeId = try String.fetchOne(
                    db, sql: "SELECT targetId FROM payee_mapping WHERE id = ?",
                    arguments: [rawPayee]
                )
            }

            return Schedule(
                id: id,
                name: row["name"],
                nextDate: nextDate,
                nextDateRowId: nextDateRowId,
                baseNextDateTs: baseNextDateTs,
                accountId: accountId,
                payeeId: payeeId,
                categoryId: Self.parseCategoryAction(row["actions"]),
                amount: Self.parseAmountCondition(in: conditions, scheduleId: id),
                dateCondition: dateCondition,
                actions: ScheduleConditions.actions(from: actionsJSON)
            )
        }
    }

    /// Every live schedule, for the schedules screen — including completed and
    /// manual ones, which `fetchPostableSchedules` deliberately excludes.
    ///
    /// Unlike the poster's fetch, the rule and next-date joins are LEFT joins.
    /// The poster is right to skip a schedule it can't fully understand; the
    /// list is not — a schedule whose rule or next-date row went missing must
    /// still appear so it can be fixed or deleted, rather than becoming an
    /// invisible row only the web app can reach.
    func fetchSchedules() async throws -> [ScheduleSummary] {
        try await dbQueue.read { db in
            guard try db.tableExists("schedules"),
                  try db.tableExists("schedules_next_date"),
                  try db.tableExists("rules")
            else { return [] }

            let rows = try Row.fetchAll(db, sql: """
            SELECT s.*,
                   nd.id AS nd_id,
                   nd.local_next_date, nd.local_next_date_ts,
                   nd.base_next_date, nd.base_next_date_ts,
                   r.id AS rule_id, r.conditions, r.actions
            FROM schedules s
            LEFT JOIN schedules_next_date nd ON nd.schedule_id = s.id
            LEFT JOIN rules r ON r.id = s.rule
                AND (r.tombstone = 0 OR r.tombstone IS NULL)
            WHERE (s.tombstone = 0 OR s.tombstone IS NULL)
            ORDER BY s.id, nd.id
            """)

            // A duplicated schedules_next_date row (bad sync) would list the
            // same schedule twice. First row wins, deterministically via the
            // ORDER BY above — same rule the poster uses.
            var seen = Set<String>()

            return try rows.compactMap { row -> ScheduleSummary? in
                guard let id: String = row["id"], seen.insert(id).inserted else { return nil }

                let conditions = Self.parseConditionsArray(row["conditions"]) ?? []
                let actions = Self.parseConditionsArray(row["actions"]) ?? []

                let accountCond = Self.firstCondition(
                    in: conditions, ops: ["is"], fields: ["account", "acct"]
                )
                let payeeCond = Self.firstCondition(
                    in: conditions, ops: ["is"], fields: ["payee", "description"]
                )
                let amountCond = Self.firstCondition(
                    in: conditions, ops: ["is", "isapprox", "isbetween"], fields: ["amount"]
                )
                let dateCond = Self.firstCondition(
                    in: conditions, ops: ["is", "isapprox"], fields: ["date"]
                )

                // Effective next date, per loot-core's v_schedules view:
                // local when the timestamps agree, else base.
                let localTs: Int64? = row["local_next_date_ts"]
                let baseTs: Int64? = row["base_next_date_ts"]
                let effectiveRaw: Int? = (localTs != nil && localTs == baseTs)
                    ? row["local_next_date"]
                    : row["base_next_date"]

                // Payee ids resolve through payee_mapping, so a merged payee
                // reads as its surviving target — same as the v_schedules
                // LEFT JOIN.
                var payeeId = payeeCond?["value"] as? String
                if let raw = payeeId {
                    payeeId = try String.fetchOne(
                        db,
                        sql: "SELECT targetId FROM payee_mapping WHERE id = ?",
                        arguments: [raw]
                    )
                }

                // "Custom" = the rule says more than the four conditions a
                // schedule owns, or does something other than link itself.
                let recognised = [accountCond, payeeCond, amountCond, dateCond]
                    .compactMap(\.self).count
                let isCustom = conditions.count > recognised
                    || actions.contains { ($0["op"] as? String) != "link-schedule" }

                return ScheduleSummary(
                    id: id,
                    name: row["name"],
                    ruleId: row["rule_id"],
                    nextDate: effectiveRaw.flatMap { DayDate(yyyymmdd: $0) },
                    nextDateRowId: row["nd_id"],
                    baseNextDateTs: baseTs,
                    accountId: accountCond?["value"] as? String,
                    payeeId: payeeId,
                    amount: Self.parseAmountCondition(in: conditions, scheduleId: id),
                    amountOp: (amountCond?["op"] as? String)
                        .flatMap(ScheduleAmountOp.init(rawValue:)) ?? .isApprox,
                    dateOp: dateCond?["op"] as? String,
                    dateCondition: Self.parseDateCondition(in: conditions),
                    postsTransaction: row["posts_transaction"] == 1,
                    completed: row["completed"] == 1,
                    customUpcomingLength: row["custom_upcoming_length"],
                    sortOrder: row["sort_order"],
                    isCustom: isCustom,
                    conditionsJSON: row["conditions"],
                    actionsJSON: row["actions"],
                    categoryId: Self.parseCategoryAction(row["actions"])
                )
            }
        }
    }

    /// Schedules that already have a transaction covering their current
    /// occurrence — the `paid` input to the status calculator. Port of
    /// loot-core `getHasTransactionsQuery`, collapsed into one grouped query
    /// rather than a large OR: each schedule's own lower bound is applied in
    /// Swift against the latest linked transaction date.
    func fetchPaidScheduleIds(
        for schedules: [ScheduleSummary],
        today: DayDate = .today()
    ) async throws -> Set<String> {
        let bounds: [(id: String, start: Int)] = schedules.compactMap { schedule in
            guard let nextDate = schedule.nextDate else { return nil }
            let frequency: RecurConfig.Frequency?
                // A future occurrence must not absorb a late payment that still
                // belongs to the current one.
                = if nextDate <= today, case .recurring(let config)? = schedule.dateCondition {
                config.frequency
            } else {
                nil
            }
            let start = ScheduleStatusCalculator.occurrenceMatchStartDate(
                nextDate: nextDate,
                dateOp: schedule.dateOp,
                postsTransaction: schedule.postsTransaction,
                frequency: frequency
            )
            return (schedule.id, start.yyyymmdd)
        }
        guard !bounds.isEmpty else { return [] }

        return try await dbQueue.read { db in
            let placeholders = Array(repeating: "?", count: bounds.count).joined(separator: ", ")
            let rows = try Row.fetchAll(db, sql: """
            SELECT schedule, MAX(date) AS max_date
            FROM transactions
            WHERE schedule IN (\(placeholders))
              AND (tombstone = 0 OR tombstone IS NULL)
            GROUP BY schedule
            """, arguments: StatementArguments(bounds.map(\.id)))

            var latestDate: [String: Int] = [:]
            for row in rows {
                guard let scheduleId: String = row["schedule"],
                      let maxDate: Int = row["max_date"] else { continue }
                latestDate[scheduleId] = maxDate
            }

            var paid = Set<String>()
            for bound in bounds where (latestDate[bound.id] ?? Int.min) >= bound.start {
                paid.insert(bound.id)
            }
            return paid
        }
    }

    /// Live transaction dates linked to each schedule, used to render past calendar occurrences.
    func fetchSchedulePaymentDates(for schedules: [ScheduleSummary]) async throws -> [String: Set<DayDate>] {
        let ids = schedules.map(\.id)
        guard !ids.isEmpty else { return [:] }

        return try await dbQueue.read { db in
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
            let rows = try Row.fetchAll(db, sql: """
            SELECT schedule, date
            FROM transactions
            WHERE schedule IN (\(placeholders))
              AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: StatementArguments(ids))

            return rows.reduce(into: [String: Set<DayDate>]()) { dates, row in
                guard let scheduleId: String = row["schedule"],
                      let rawDate: Int = row["date"],
                      let date = DayDate(yyyymmdd: rawDate)
                else { return }
                dates[scheduleId, default: []].insert(date)
            }
        }
    }

    /// Is another live schedule already using this name? Mirrors loot-core
    /// `checkIfScheduleExists`, which enforces unique names so the "link to
    /// schedule" pickers stay unambiguous.
    func scheduleNameExists(_ name: String, excluding scheduleId: String?) throws -> Bool {
        try dbQueue.read { db in
            let existingId = try String.fetchOne(db, sql: """
            SELECT id FROM schedules
            WHERE (tombstone = 0 OR tombstone IS NULL)
              AND name = ?
              AND (? IS NULL OR id <> ?)
            LIMIT 1
            """, arguments: [name, scheduleId, scheduleId])
            return existingId != nil
        }
    }

    /// Refresh the local `schedules_json_paths` cache for one schedule.
    ///
    /// This table is NOT synced — loot-core rebuilds it locally from a sync
    /// listener whenever a rule changes, so the web repairs its own copy when
    /// our rule arrives. Actuali doesn't read the table at all (it parses rule
    /// conditions directly), but keeping the local file self-consistent costs
    /// one statement and means nothing depends on a listener we don't run.
    ///
    /// It also has no `id` column, so it could not go through the CRDT apply
    /// path even if it were synced.
    func writeScheduleJSONPaths(scheduleId: String, conditions: [[String: Any]]) throws {
        try dbQueue.write { db in
            guard try db.tableExists("schedules_json_paths") else { return }
            let paths = ScheduleConditions.jsonPaths(for: conditions)
            try db.execute(sql: """
            INSERT OR REPLACE INTO schedules_json_paths
                (schedule_id, payee, account, amount, date)
            VALUES (?, ?, ?, ?, ?)
            """, arguments: [scheduleId, paths.payee, paths.account,
                             paths.amount, paths.date])
        }
    }

    /// Dedup guard for the poster: does an alive transaction linked to this
    /// schedule already exist on/after `date` (YYYYMMDD int)?
    func hasTransaction(scheduleId: String, onOrAfter date: Int) throws -> Bool {
        try dbQueue.read { db in
            try Bool.fetchOne(db, sql: """
            SELECT EXISTS(
                SELECT 1 FROM transactions
                WHERE schedule = ? AND date >= ?
                  AND (tombstone = 0 OR tombstone IS NULL)
            )
            """, arguments: [scheduleId, date]) ?? false
        }
    }

    private static func parseConditionsArray(_ json: String?) -> [[String: Any]]? {
        guard let json, let data = json.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return any as? [[String: Any]]
    }

    /// loot-core `extractScheduleConds` lookup: fields are tried in order
    /// (e.g. a `payee` condition wins over an earlier `description` one),
    /// first array match wins within a field.
    private static func firstCondition(
        in conditions: [[String: Any]], ops: Set<String>, fields: [String]
    ) -> [String: Any]? {
        for field in fields {
            if let match = conditions.first(where: {
                ($0["op"] as? String).map(ops.contains) == true && $0["field"] as? String == field
            }) {
                return match
            }
        }
        return nil
    }

    /// The linked rule's `set category` action, when present. loot-core
    /// applies it through runRules at post time; the iOS RulesEngine can't
    /// match the rule's recurring-date condition (see Rule.swift), so the
    /// category is surfaced here for the poster to set directly. Malformed
    /// actions yield nil — an uncategorized post, never a skipped schedule.
    private static func parseCategoryAction(_ json: String?) -> String? {
        guard let actions = parseConditionsArray(json) else { return nil }
        return firstCondition(in: actions, ops: ["set"], fields: ["category"])?["value"] as? String
    }

    private static func parseAmountCondition(
        in conditions: [[String: Any]], scheduleId: String
    ) -> ScheduledAmount? {
        guard let cond = firstCondition(
            in: conditions, ops: ["is", "isapprox", "isbetween"], fields: ["amount"]
        ) else { return nil }
        if let number = cond["value"] as? NSNumber {
            return .fixed(number.intValue)
        }
        if let range = cond["value"] as? [String: Any],
           let num1 = range["num1"] as? NSNumber, let num2 = range["num2"] as? NSNumber {
            return .range(num1.intValue, num2.intValue)
        }
        // Distinguish "amount condition present but malformed" from "no
        // amount condition" — both yield nil, but only this one is a surprise.
        logger.notice("Schedule \(scheduleId, privacy: .public): amount condition has unrecognized value shape, treating as no amount")
        return nil
    }

    private static func parseDateCondition(in conditions: [[String: Any]]) -> ScheduleDateCondition {
        guard let cond = firstCondition(
            in: conditions, ops: ["is", "isapprox"], fields: ["date"]
        ) else { return .unsupported }
        // Fixed dates inside conditions JSON are "YYYY-MM-DD" strings
        // (unlike the schedules_next_date columns, which are YYYYMMDD ints).
        if let iso = cond["value"] as? String, let day = DayDate(iso: iso) {
            return .fixed(day)
        }
        if let recur = cond["value"] as? [String: Any], let config = RecurConfig(json: recur) {
            return .recurring(config)
        }
        return .unsupported
    }

    /// Transactions linked to a schedule, newest first. Powers the editor's
    /// linked-transactions section and the unlink action.
    func fetchTransactions(scheduleId: String, limit: Int = 50) throws -> [Transaction] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
                   t.description, t.notes, t.date, t.imported_description,
                   t.schedule, t.transferred_id, t.cleared, t.reconciled,
                   t.sort_order, t.tombstone, t.parent_id,
                   COALESCE(pa.name, p.name) AS payee_name,
                   c.name AS category_name
            FROM transactions t
            LEFT JOIN payee_mapping pm ON pm.id = t.description
            LEFT JOIN payees p ON p.id = pm.targetId
            LEFT JOIN payees pa ON pa.id = t.description
            LEFT JOIN categories c ON c.id = t.category
            WHERE t.schedule = ?
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND t.date IS NOT NULL
              AND t.acct IS NOT NULL
            ORDER BY t.date DESC, t.sort_order DESC
            LIMIT ?
            """, arguments: [scheduleId, limit])
            return rows.map(Self.mapTransaction)
        }
    }

    /// Set or clear the schedule link on transactions.
    ///
    /// Deliberately narrow rather than adding `schedule` to `updateTransaction`:
    /// the transaction editor rebuilds its row without carrying that column, so
    /// widening the shared UPDATE would clear the link whenever a scheduled
    /// transaction is edited by hand.
    func setTransactionSchedule(transactionIds: [String], scheduleId: String?) throws {
        guard !transactionIds.isEmpty else { return }
        try dbQueue.write { db in
            let placeholders = Array(repeating: "?", count: transactionIds.count).joined(separator: ", ")
            var arguments: [(any DatabaseValueConvertible)?] = [scheduleId]
            arguments.append(contentsOf: transactionIds)
            try db.execute(
                sql: "UPDATE transactions SET schedule = ? WHERE id IN (\(placeholders))",
                arguments: StatementArguments(arguments)
            )
        }
    }

    /// One account's transactions that are eligible to form a schedule.
    ///
    /// Mirrors the filters in upstream's `getTransactions`: already-scheduled
    /// rows are excluded, transfers are excluded (they pair two accounts and
    /// aren't a bill), and split children are excluded so a split doesn't read
    /// as several independent payments.
    func fetchDiscoveryTransactions(
        accountId: String,
        notBefore: Int
    ) throws -> [ScheduleDiscovery.Candidate] {
        try dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, t.date, t.amount, pm.targetId AS payee_id
            FROM transactions t
            JOIN payee_mapping pm ON pm.id = t.description
            LEFT JOIN payees p ON p.id = pm.targetId
            WHERE t.acct = ?
              AND t.date >= ?
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND t.schedule IS NULL
              AND (t.isChild = 0 OR t.isChild IS NULL)
              AND t.transferred_id IS NULL
              AND p.transfer_acct IS NULL
            ORDER BY t.date ASC
            """, arguments: [accountId, notBefore])

            return rows.compactMap { row in
                guard let id: String = row["id"],
                      let rawDate: Int = row["date"],
                      let date = DayDate(yyyymmdd: rawDate),
                      let payeeId: String = row["payee_id"],
                      let amount: Int = row["amount"]
                else { return nil }
                return ScheduleDiscovery.Candidate(
                    id: id, date: date, amount: amount,
                    payeeId: payeeId, accountId: accountId
                )
            }
        }
    }

    /// Latest transaction date on an account — the anchor every pattern sweep
    /// measures back from.
    func latestTransactionDate(accountId: String) throws -> DayDate? {
        try dbQueue.read { db in
            let raw = try Int.fetchOne(db, sql: """
            SELECT date FROM transactions
            WHERE acct = ? AND (tombstone = 0 OR tombstone IS NULL)
              AND parent_id IS NULL
            ORDER BY date DESC LIMIT 1
            """, arguments: [accountId])
            return raw.flatMap { DayDate(yyyymmdd: $0) }
        }
    }

    // MARK: - Preferences (Synced Budget-level Key-Value Store)

    /// Preference key prefix for synced credit card configurations.
    static let creditCardPreferenceKeyPrefix = "actuali:credit_card:"

    /// Preference key for a specific account's credit card config.
    static func creditCardPreferenceKey(for accountId: String) -> String {
        "\(creditCardPreferenceKeyPrefix)\(accountId)"
    }

    /// Preference key prefix for synced loan configurations.
    static let loanPreferenceKeyPrefix = "actuali:loan:"

    /// Preference key for a specific account's loan config.
    static func loanPreferenceKey(for accountId: String) -> String {
        "\(loanPreferenceKeyPrefix)\(accountId)"
    }

    /// Preference key prefix for synced deposit configurations.
    static let depositPreferenceKeyPrefix = "actuali:deposit:"

    /// Preference key for a specific account's deposit config.
    static func depositPreferenceKey(for accountId: String) -> String {
        "\(depositPreferenceKeyPrefix)\(accountId)"
    }

    /// Decodes every `preferences` row stored under `prefix` into `T`, keyed by
    /// the account id the key ends with. A row that no longer decodes is skipped
    /// rather than failing the load, so one bad value can't cost the others.
    private func fetchAccountConfigs<T: Decodable & Sendable>(prefix: String) async throws -> [String: T] {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return [:] }
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, value FROM preferences WHERE id LIKE ? AND value IS NOT NULL",
                arguments: ["\(prefix)%"]
            )
            return rows.reduce(into: [String: T]()) { result, row in
                guard let id: String = row["id"], id.hasPrefix(prefix),
                      let value: String = row["value"],
                      let config = try? JSONDecoder().decode(T.self, from: Data(value.utf8)) else { return }
                result[String(id.dropFirst(prefix.count))] = config
            }
        }
    }

    /// Fetches all synced credit card configurations stored in the `preferences` table.
    /// Returns a dictionary mapping `accountId -> CreditCardConfig`.
    func fetchCreditCardConfigs() async throws -> [String: CreditCardConfig] {
        try await fetchAccountConfigs(prefix: Self.creditCardPreferenceKeyPrefix)
    }

    /// Fetches all synced loan configurations stored in the `preferences` table.
    /// Returns a dictionary mapping `accountId -> LoanConfig`.
    func fetchLoanConfigs() async throws -> [String: LoanConfig] {
        try await fetchAccountConfigs(prefix: Self.loanPreferenceKeyPrefix)
    }

    /// Fetches all synced deposit configurations stored in the `preferences` table.
    /// Returns a dictionary mapping `accountId -> DepositConfig`.
    func fetchDepositConfigs() async throws -> [String: DepositConfig] {
        try await fetchAccountConfigs(prefix: Self.depositPreferenceKeyPrefix)
    }

    /// Everything ever paid into a loan account, in cents.
    ///
    /// On a loan the money only moves one way: payments arrive as inflows
    /// while the opening balance and the lender's interest and escrow charges
    /// are outflows, so summing the inflows is the total paid — the figure
    /// YNAB's Activity tab shows, against the principal-only progress on
    /// Overview. Split parents are skipped in favour of their children so a
    /// split payment isn't counted twice.
    func totalPaidIntoAccount(accountId: String) async throws -> Int {
        try await dbQueue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COALESCE(SUM(amount), 0)
                FROM transactions
                WHERE acct = ?
                  AND (tombstone = 0 OR tombstone IS NULL)
                  AND (isParent = 0 OR isParent IS NULL)
                  AND amount > 0
            """, arguments: [accountId]) ?? 0
        }
    }

    /// Preference key prefix for synced card-to-account mappings.
    static let cardMappingPreferenceKeyPrefix = "actuali:card_mapping:"

    /// Preference key for one card-to-account mapping.
    static func cardMappingPreferenceKey(for keyword: String) -> String {
        "\(cardMappingPreferenceKeyPrefix)\(keyword)"
    }

    /// Fetches synced card-to-account mappings stored one per `preferences` row.
    /// Returns a dictionary mapping `keyword -> accountId`.
    func fetchCardAccountMappings() async throws -> [String: String] {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return [:] }
            let prefix = Self.cardMappingPreferenceKeyPrefix
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, value FROM preferences WHERE id LIKE ? AND value IS NOT NULL",
                arguments: ["\(prefix)%"]
            )
            return rows.reduce(into: [:]) { result, row in
                guard let id: String = row["id"], id.hasPrefix(prefix),
                      let accountId: String = row["value"] else { return }
                let keyword = String(id.dropFirst(prefix.count))
                guard !keyword.isEmpty else { return }
                result[keyword] = accountId
            }
        }
    }

    /// Fetch currency code from preferences table (stored by Actual Budget)
    /// Returns nil if not set, caller should default to "USD"
    func fetchCurrencyCode() async throws -> String? {
        try await dbQueue.read { db in
            // Check if preferences table exists
            guard try db.tableExists("preferences") else {
                return nil
            }

            let row = try Row.fetchOne(db, sql: """
            SELECT value FROM preferences WHERE id = 'defaultCurrencyCode'
            """)

            return row?["value"]
        }
    }

    /// Budget-wide upcoming-schedule window, as stored by Actual. Nil when
    /// unset, so callers fall back to `ScheduleUpcomingLength.fallback`.
    func fetchUpcomingScheduledTransactionLength() async throws -> String? {
        try await dbQueue.read { db in
            guard try db.tableExists("preferences") else { return nil }
            let row = try Row.fetchOne(db, sql: """
            SELECT value FROM preferences
            WHERE id = 'upcomingScheduledTransactionLength'
            """)
            return row?["value"]
        }
    }

    // MARK: - Payee Insert

    func insertPayee(_ payee: Payee) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO payees (id, name, transfer_acct, tombstone)
            VALUES (?, ?, ?, ?)
            """, arguments: [
                payee.id,
                payee.name,
                payee.transferAccountId,
                payee.tombstone ? 1 : 0,
            ])

            // Also insert into payee_mapping (required for transaction joins)
            try db.execute(sql: """
            INSERT INTO payee_mapping (id, targetId)
            VALUES (?, ?)
            """, arguments: [
                payee.id,
                payee.id,
            ])
        }
    }

    // MARK: - Payee Locations

    func insertPayeeLocation(_ location: PayeeLocation) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO payee_locations (id, payee_id, latitude, longitude, created_at, tombstone)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [
                location.id,
                location.payeeId,
                location.latitude,
                location.longitude,
                location.createdAt,
                location.tombstone ? 1 : 0,
            ])
        }
    }

    /// Soft-delete one recorded location (CRDT tombstone, matching upstream).
    func tombstonePayeeLocation(id: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE payee_locations SET tombstone = 1 WHERE id = ?",
                arguments: [id]
            )
        }
    }

    /// Non-tombstoned locations for a payee, newest first (upstream
    /// getPayeeLocations ordering).
    func fetchPayeeLocations(payeeId: String) async throws -> [PayeeLocation] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT id, payee_id, latitude, longitude, created_at
            FROM payee_locations
            WHERE tombstone IS NOT 1 AND payee_id = ?
              AND latitude IS NOT NULL AND longitude IS NOT NULL AND created_at IS NOT NULL
            ORDER BY created_at DESC
            """, arguments: [payeeId])
            return rows.map { row in
                PayeeLocation(
                    id: row["id"],
                    payeeId: row["payee_id"],
                    latitude: row["latitude"],
                    longitude: row["longitude"],
                    createdAt: row["created_at"]
                )
            }
        }
    }

    /// Every non-tombstoned payee that still has at least one non-tombstoned
    /// location, name-ordered, with its live location count — the top level of
    /// the Payee Locations screen. The NULL guards match
    /// `fetchPayeeLocations`, so a count never overstates what the detail
    /// screen can show.
    func fetchPayeesWithLocations() async throws -> [PayeeLocationSummary] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT p.id, p.name, p.transfer_acct, COUNT(pl.id) AS location_count
            FROM payees p
            JOIN payee_locations pl ON pl.payee_id = p.id
            WHERE p.tombstone IS NOT 1 AND pl.tombstone IS NOT 1
              AND pl.latitude IS NOT NULL AND pl.longitude IS NOT NULL
              AND pl.created_at IS NOT NULL
            GROUP BY p.id
            ORDER BY p.name COLLATE NOCASE ASC, p.id ASC
            """)
            return rows.map { row in
                PayeeLocationSummary(
                    payee: Payee(
                        id: row["id"],
                        name: row["name"] ?? "Unknown",
                        transferAccountId: row["transfer_acct"]
                    ),
                    locationCount: row["location_count"]
                )
            }
        }
    }

    /// Nearby payees: closest non-tombstoned location per non-tombstoned
    /// payee within `maxDistanceMeters`, ascending by distance, limit 10
    /// (upstream getNearbyPayees). Distance is computed in Swift because the
    /// system SQLite math functions (acos etc.) aren't guaranteed on iOS.
    func fetchNearbyPayees(
        latitude: Double,
        longitude: Double,
        maxDistanceMeters: Double = LocationUtils.defaultMaxDistanceMeters
    ) async throws -> [NearbyPayee] {
        guard LocationUtils.isValidCoordinate(latitude: latitude, longitude: longitude),
              maxDistanceMeters.isFinite, maxDistanceMeters > 0 else {
            return []
        }
        // GRDB's `Row` isn't `Sendable`, so it can't escape the `read` closure
        // across the async boundary under Swift 6. Map rows into `NearbyPayee`
        // (a Sendable domain type) inside the closure and only let that cross;
        // the distance filtering then runs on the mapped values below.
        let candidates = try await dbQueue.read { db -> [NearbyPayee] in
            let rows = try Row.fetchAll(db, sql: """
            SELECT pl.id AS location_id, pl.payee_id, pl.latitude, pl.longitude, pl.created_at,
                   p.name, p.transfer_acct
            FROM payee_locations pl
            JOIN payees p ON p.id = pl.payee_id
            WHERE pl.tombstone IS NOT 1 AND p.tombstone IS NOT 1
              AND pl.latitude IS NOT NULL AND pl.longitude IS NOT NULL AND pl.created_at IS NOT NULL
            """)
            return rows.map { row in
                let location = PayeeLocation(
                    id: row["location_id"],
                    payeeId: row["payee_id"],
                    latitude: row["latitude"],
                    longitude: row["longitude"],
                    createdAt: row["created_at"]
                )
                let payee = Payee(
                    id: location.payeeId,
                    name: row["name"] ?? "Unknown",
                    transferAccountId: row["transfer_acct"]
                )
                let distance = LocationUtils.calculateDistanceMeters(
                    lat1: latitude, lon1: longitude,
                    lat2: location.latitude, lon2: location.longitude
                )
                return NearbyPayee(payee: payee, location: location, distanceMeters: distance)
            }
        }
        var closestByPayee: [String: NearbyPayee] = [:]
        for candidate in candidates {
            guard candidate.distanceMeters <= maxDistanceMeters else { continue }
            if let existing = closestByPayee[candidate.payee.id],
               existing.distanceMeters <= candidate.distanceMeters {
                continue
            }
            closestByPayee[candidate.payee.id] = candidate
        }
        return closestByPayee.values
            .sorted {
                ($0.distanceMeters, $0.payee.id) < ($1.distanceMeters, $1.payee.id)
            }
            .prefix(10)
            .map(\.self)
    }

    // MARK: - Tags

    /// Every tag row, tombstoned included. The server's UNIQUE(tags.tag)
    /// spans tombstones (upstream getAllTags() returns them too), so name
    /// checks must run against all rows, not just active ones.
    func allTags() async throws -> [Tag] {
        try await dbQueue.read { db in
            guard try db.tableExists("tags") else { return [] }
            let hasHidden = try db.columns(in: "tags").contains { $0.name == "hidden" }
            return try Row.fetchAll(db, sql: """
            SELECT id, tag, color, description, \(hasHidden ? "hidden" : "0 AS hidden"), tombstone
            FROM tags
            ORDER BY tag COLLATE NOCASE ASC
            """).map { row in
                Tag(
                    id: row["id"],
                    tag: row["tag"] ?? "",
                    color: row["color"],
                    description: row["description"],
                    hidden: (row["hidden"] as Int? ?? 0) != 0,
                    tombstone: (row["tombstone"] as Int? ?? 0) != 0
                )
            }
        }
    }

    func fetchTags(includeHidden: Bool = true) async throws -> [Tag] {
        try await allTags().filter { !$0.tombstone && (includeHidden || !$0.hidden) }
    }

    func insertTag(_ tag: Tag) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
            INSERT INTO tags (id, tag, color, description, hidden, tombstone)
            VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [
                tag.id,
                tag.tag,
                tag.color,
                tag.description,
                tag.hidden ? 1 : 0,
                tag.tombstone ? 1 : 0,
            ])
        }
    }

    func updateTag(_ tag: Tag) throws {
        try dbQueue.write { db in
            try db.execute(sql: """
            UPDATE tags
            SET tag = ?, color = ?, description = ?, hidden = ?, tombstone = ?
            WHERE id = ?
            """, arguments: [
                tag.tag,
                tag.color,
                tag.description,
                tag.hidden ? 1 : 0,
                tag.tombstone ? 1 : 0,
                tag.id,
            ])
        }
    }

    func deleteTag(id: String) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE tags SET tombstone = 1 WHERE id = ?",
                arguments: [id]
            )
        }
    }

    /// Upstream parity: renaming a tag updates the `tags` row AND rewrites
    /// all occurrences of `#oldName` to `#newName` in transaction notes.
    /// Returns the affected transaction IDs and their new notes so callers
    /// can generate CRDT messages for both the tag and the modified transactions.
    func renameTag(id: String, oldName: String, newName: String) throws -> [(transactionId: String, newNotes: String)] {
        try dbQueue.write { db in
            try db.execute(
                sql: "UPDATE tags SET tag = ? WHERE id = ?",
                arguments: [newName, id]
            )

            // Upstream regex: (?<!#)#oldName([\s#]|$)
            let escapedOld = NSRegularExpression.escapedPattern(for: oldName)
            let regex = try NSRegularExpression(pattern: "(?<!#)#\(escapedOld)([\\s#]|$)")

            let rows = try Row.fetchAll(db, sql: """
            SELECT id, notes FROM transactions
            WHERE notes LIKE ? AND (tombstone = 0 OR tombstone IS NULL)
            """, arguments: ["%#\(oldName)%"])

            var updated: [(transactionId: String, newNotes: String)] = []
            for row in rows {
                guard let txId: String = row["id"], let notes: String = row["notes"] else { continue }
                let escapedTemplate = NSRegularExpression.escapedTemplate(for: "#\(newName)") + "$1"
                // Only the user's text: a purchase-details block is the enricher's.
                var parts = PurchaseNote(notes)
                for keyPath in [\PurchaseNote.before, \.after] {
                    guard let text = parts[keyPath: keyPath] else { continue }
                    parts[keyPath: keyPath] = regex.stringByReplacingMatches(
                        in: text,
                        range: NSRange(text.startIndex..., in: text),
                        withTemplate: escapedTemplate
                    )
                }
                let replaced = parts.notes
                if replaced != notes {
                    try db.execute(
                        sql: "UPDATE transactions SET notes = ? WHERE id = ?",
                        arguments: [replaced, txId]
                    )
                    updated.append((txId, replaced))
                }
            }
            return updated
        }
    }

    /// Discovers all unique tag names from transaction notes that no active
    /// tag already uses. Tombstoned names stay discoverable — importing them
    /// reactivates the old row (upstream createTag parity) instead of
    /// inserting a duplicate the server's UNIQUE(tags.tag) would reject.
    func discoverTags() async throws -> [String] {
        try await dbQueue.read { db in
            guard try db.tableExists("tags") else { return [] }
            let existingTags: Set<String> = try Set(
                String.fetchAll(db, sql: "SELECT LOWER(tag) FROM tags WHERE tag IS NOT NULL AND (tombstone = 0 OR tombstone IS NULL)")
            )
            let noteRows = try String.fetchAll(db, sql: """
            SELECT notes FROM transactions
            WHERE notes LIKE '%#%' AND (tombstone = 0 OR tombstone IS NULL)
            """)
            var discovered = Set<String>()
            var order: [String] = []
            for note in noteRows {
                for rawTag in TagFilter.extractHashtags(from: note) {
                    let normalized = Tag.normalizeTagName(rawTag)
                    guard Tag.isValidTagName(normalized) else { continue }
                    let lower = normalized.lowercased()
                    if !existingTags.contains(lower), !discovered.contains(lower) {
                        discovered.insert(lower)
                        order.append(normalized)
                    }
                }
            }
            return order
        }
    }

    /// Aggregates transaction count and total spend for all tags.
    func fetchTagSummaries() async throws -> [TagSummary] {
        let allTags = try await fetchTags(includeHidden: true)
        guard !allTags.isEmpty else { return [] }

        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT t.amount, t.notes, par.notes AS parent_notes
            FROM transactions t
            LEFT JOIN transactions par ON par.id = t.parent_id
            WHERE t.notes IS NOT NULL AND t.notes != ''
              AND (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "par"))
            """)

            let requestedTags = Set(allTags.map { "#\($0.tag)".lowercased() })
            var aggregates: [String: (count: Int, spent: Int, net: Int)] = [:]
            for row in rows {
                guard let notes: String = row["notes"], !notes.isEmpty else { continue }
                let amount: Int = row["amount"] ?? 0
                let hashtags = Self.lowercasedHashtags(notes)
                    .subtracting(Self.lowercasedHashtags(row["parent_notes"]))
                for needle in hashtags where requestedTags.contains(needle) {
                    var aggregate = aggregates[needle] ?? (count: 0, spent: 0, net: 0)
                    aggregate.count += 1
                    aggregate.net += amount
                    if amount < 0 {
                        aggregate.spent += -amount
                    }
                    aggregates[needle] = aggregate
                }
            }

            return allTags.map { tag in
                let needle = "#\(tag.tag)".lowercased()
                let aggregate = aggregates[needle] ?? (count: 0, spent: 0, net: 0)
                return TagSummary(
                    tag: tag,
                    transactionCount: aggregate.count,
                    totalSpent: aggregate.spent,
                    netAmount: aggregate.net
                )
            }
        }
    }

    /// Transactions carrying the given tag in their notes, newest first.
    /// Tagged split lines count on their own (GH #785), unless their parent
    /// carries the same tag and already covers their amount.
    func fetchTransactions(taggedWith tag: String) async throws -> [Transaction] {
        let needle = "#\(tag)"
        return try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
            SELECT
                t.id, t.isParent, t.isChild, t.acct, t.category, t.amount,
                t.description, t.notes, t.date, t.imported_description,
                t.schedule,
                t.transferred_id, t.cleared, t.reconciled, t.sort_order,
                t.tombstone, t.parent_id,
                COALESCE(pa.name, p.name, ppa.name, pp.name) as payee_name,
                c.name as category_name,
                p.transfer_acct as transfer_acct,
                par.notes AS parent_notes
            \(Self.splitAwareJoins)
            WHERE (t.tombstone = 0 OR t.tombstone IS NULL)
              AND \(Self.aliveChildPredicate(parent: "par"))
              AND t.date IS NOT NULL
              AND t.acct IS NOT NULL
              AND t.notes LIKE ?
            ORDER BY t.date DESC, t.sort_order DESC
            """, arguments: ["%#\(tag)%"])
            return rows.filter { row in
                guard let notes: String = row["notes"], !notes.isEmpty,
                      TagFilter.notesContainTag(notes, tag: needle, caseSensitive: false)
                else { return false }
                guard let parentNotes: String = row["parent_notes"] else { return true }
                return !TagFilter.notesContainTag(parentNotes, tag: needle, caseSensitive: false)
            }.map(Self.mapTransaction)
        }
    }

    private static func lowercasedHashtags(_ notes: String?) -> Set<String> {
        Set(TagFilter.extractHashtags(from: notes ?? "").map { $0.lowercased() })
    }
}
