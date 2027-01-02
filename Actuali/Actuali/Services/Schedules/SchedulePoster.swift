import Foundation
import os

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "SchedulePoster")

/// The two server-visible writes the poster performs, abstracted so tests can
/// record them. `SyncClient` is the production conformance. Sendable so the
/// value can cross into the `SchedulePoster` actor without a data race (the
/// production conformer is itself an actor).
protocol SchedulePostingActions: Sendable {
    func createTransaction(_ transaction: Transaction) async throws
    func createTransfer(source: Transaction, target: Transaction) async throws
    func advanceScheduleNextDate(nextDateRowId: String, newNextDate: Int, baseNextDateTs: Int64?) async throws
}

func scheduledTransfer(
    for transaction: Transaction,
    in database: BudgetDatabase
) throws -> (source: Transaction, target: Transaction)? {
    guard let transferAccountId = try database.transferAccountId(forPayeeId: transaction.payeeId) else {
        return nil
    }
    guard transferAccountId != transaction.accountId else {
        throw BudgetStoreError.transferAccountsMatch
    }
    guard let sourcePayeeId = try database.transferPayeeId(forAccountId: transaction.accountId) else {
        throw BudgetStoreError.transferPayeeMissing
    }

    let target = Transaction(
        id: UUID().uuidString.lowercased(),
        accountId: transferAccountId,
        date: transaction.date,
        amount: -transaction.amount,
        payeeId: sourcePayeeId,
        payeeName: nil,
        categoryId: nil,
        categoryName: nil,
        notes: transaction.notes,
        cleared: transaction.cleared,
        reconciled: false,
        transferId: transaction.id,
        isParent: false,
        parentId: nil,
        tombstone: false,
        sortOrder: nil,
        importedPayee: nil
    )
    var source = transaction
    source.transferId = target.id
    return (source: source, target: target)
}

/// Posts due automatic schedules and advances their next dates.
/// Mirrors loot-core `advanceSchedulesService`: `runIfNeeded` is the posting
/// half, `advancePaidSchedules` the one that moves manual schedules on.
///
/// Every write here lands on the user's real Actual server, so failure
/// behavior is conservative throughout: a fetch error is a logged no-op, a
/// schedule-level error skips only that schedule, and the once-per-day gate
/// is set only after a pass with zero schedule-level errors — a dirty pass
/// retries on the next trigger the same day.
///
/// An actor so overlapping `runIfNeeded` calls (e.g. foreground flapping)
/// can't interleave: the UserDefaults gate only moves at the END of a clean
/// pass, so two concurrent passes would both clear it, and pass B's
/// `hasTransaction` dedup check can run before pass A's `createTransaction`
/// (a network round-trip) commits — double-posting to the user's real server.
/// The synchronous, actor-isolated `isRunning` check-and-set below closes
/// that window.
actor SchedulePoster {
    let database: BudgetDatabase
    let actions: any SchedulePostingActions
    let defaults: UserDefaults

    /// In-flight guard; see the actor rationale above.
    private var isRunning = false

    /// The same guard for `advancePaidSchedules`. Separate, because the two
    /// handle different schedules and must not make each other skip a pass.
    private var isAdvancing = false

    /// Hard stop for a single schedule's catch-up loop. A schedule can fall
    /// arbitrarily far behind (long-unopened budget); 200 occurrences is far
    /// beyond anything sane to backfill and guards against recurrence bugs
    /// spinning forever.
    private static let iterationCap = 200

    init(database: BudgetDatabase, actions: any SchedulePostingActions, defaults: UserDefaults = .standard) {
        self.database = database
        self.actions = actions
        self.defaults = defaults
    }

    private func gateKey(_ budgetId: String) -> String {
        "lastScheduleRun-\(budgetId)"
    }

    /// Post every due occurrence of every postable schedule, advancing next
    /// dates as it goes. At most one CLEAN pass per calendar day per budget;
    /// only a pass with zero schedule-level errors sets the gate. A call that
    /// overlaps an in-flight pass returns 0 without running.
    /// - Returns: number of transactions posted.
    @discardableResult
    func runIfNeeded(budgetId: String, today: DayDate = .today()) async -> Int {
        assert(!budgetId.isEmpty, "empty budgetId would collapse the once-per-day gate across budgets")
        guard !isRunning else { return 0 }
        isRunning = true
        defer { isRunning = false }

        guard defaults.integer(forKey: gateKey(budgetId)) != today.yyyymmdd else { return 0 }
        let schedules: [Schedule]
        do {
            schedules = try database.fetchPostableSchedules()
        } catch {
            // No gate write: the next trigger (same day included) retries.
            logger.error("fetchPostableSchedules failed - skipping pass: \(error, privacy: .public)")
            return 0
        }

        var posted = 0
        var clean = true
        for schedule in schedules {
            do {
                posted += try await process(schedule, today: today)
            } catch {
                // NEVER abort the pass — other schedules must still post.
                clean = false
                logger.error("Schedule \(schedule.id, privacy: .public) failed to post/advance: \(error, privacy: .public)")
            }
        }
        if clean {
            defaults.set(today.yyyymmdd, forKey: gateKey(budgetId))
        }
        if posted > 0 {
            logger.info("Posted \(posted, privacy: .public) scheduled transaction(s)")
        }
        return posted
    }

    /// Move manual recurring schedules on once a transaction covers their
    /// current occurrence. The next date becomes the first occurrence on or
    /// after `today`, so a schedule paid on its due date moves a day later.
    /// Unlike upstream there is no once-per-day gate, as a schedule can be paid
    /// after the day's first sync.
    /// A call that overlaps an in-flight pass returns 0 without running.
    /// - Returns: number of schedules advanced.
    @discardableResult
    func advancePaidSchedules(today: DayDate = .today()) async -> Int {
        guard !isAdvancing else { return 0 }
        isAdvancing = true
        defer { isAdvancing = false }

        let paid: [ScheduleSummary]
        do {
            let schedules = try await database.fetchSchedules().filter {
                $0.isRecurring && !$0.postsTransaction && !$0.completed
            }
            let paidIds = try await database.fetchPaidScheduleIds(for: schedules, today: today)
            let closedAccounts = try database.closedAccountIds()
            paid = schedules.filter { schedule in
                paidIds.contains(schedule.id) && !(schedule.accountId.map(closedAccounts.contains) ?? false)
            }
        } catch {
            logger.error("Fetching paid schedules failed - skipping advance: \(error, privacy: .public)")
            return 0
        }

        var advanced = 0
        for schedule in paid {
            // Only ever forward: an occurrence paid early can lie past `next`.
            // Without a base timestamp the new date never takes effect
            // (v_schedules falls back to base_next_date), and as each write
            // starts a sync, it would be written again after every one.
            guard let current = schedule.nextDate,
                  let rowId = schedule.nextDateRowId,
                  schedule.baseNextDateTs != nil,
                  case .recurring(let config)? = schedule.dateCondition,
                  var next = ScheduleRecurrence.nextDate(config: config, from: today)
            else { continue }
            // A date moved back to Friday is still found over the weekend.
            if next <= current, current < today {
                next = ScheduleRecurrence.nextDate(config: config, after: current) ?? next
            }
            guard next > current else { continue }
            do {
                try await actions.advanceScheduleNextDate(
                    nextDateRowId: rowId,
                    newNextDate: next.yyyymmdd,
                    baseNextDateTs: schedule.baseNextDateTs
                )
                advanced += 1
            } catch {
                logger.error("Schedule \(schedule.id, privacy: .public) failed to advance: \(error, privacy: .public)")
            }
        }
        return advanced
    }

    /// Post all due occurrences of one schedule, advancing after each.
    private func process(_ schedule: Schedule, today: DayDate) async throws -> Int {
        var current = schedule.nextDate
        var posted = 0
        var iterations = 0
        while current <= today, iterations < Self.iterationCap {
            iterations += 1

            // Dedup guard (loot-core parity): an alive transaction already
            // linked to this schedule on/after the occurrence means the user
            // (or another client) covered it — advance without posting.
            let paid = try database.hasTransaction(scheduleId: schedule.id, onOrAfter: current.yyyymmdd)
            if !paid {
                var txn = Transaction(
                    id: UUID().uuidString.lowercased(),
                    accountId: schedule.accountId,
                    date: current.yyyymmdd,
                    amount: schedule.amount?.postAmount ?? 0,
                    payeeId: schedule.payeeId,
                    payeeName: nil,
                    categoryId: schedule.categoryId,
                    categoryName: nil,
                    notes: nil,
                    cleared: false,
                    reconciled: false,
                    transferId: nil,
                    isParent: false,
                    parentId: nil,
                    tombstone: false,
                    sortOrder: nil,
                    importedPayee: nil
                )
                txn.schedule = schedule.id
                // Apply the linked rule's actions directly (loot-core parity).
                // RulesEngine.apply skips schedule rules when txn.schedule is
                // already set, so actions fire once here and won't double-apply
                // during createTransaction's general rules pass.
                let result = RulesEngine.apply(
                    actions: schedule.actions,
                    to: txn,
                    ruleId: schedule.id
                )
                if !result.isDeleted {
                    txn = result.transaction
                    txn.schedule = schedule.id
                    if try database.transferAccountId(forPayeeId: txn.payeeId) != nil,
                       let transfer = try scheduledTransfer(for: txn, in: database) {
                        try await actions.createTransfer(source: transfer.source, target: transfer.target)
                    } else {
                        try await actions.createTransaction(txn)
                    }
                }
                // A delete action consumes this occurrence and still advances
                // the schedule (loot-core parity).
                posted += 1
            }

            // One-off and unsupported-recurrence schedules post at most once
            // and never advance; completion (or the advance the port can't
            // compute) is left to the web app (loot-core parity — its advance
            // throws on such shapes and the service swallows it after posting).
            guard case .recurring(let config) = schedule.dateCondition,
                  let next = ScheduleRecurrence.nextDate(config: config, after: current)
            else { break } // ended: treat as not-advanced and stop

            try await actions.advanceScheduleNextDate(
                nextDateRowId: schedule.nextDateRowId,
                newNextDate: next.yyyymmdd,
                baseNextDateTs: schedule.baseNextDateTs
            )
            current = next
        }
        return posted
    }
}
