import Foundation
import GRDB
import Testing
@testable import Actuali

/// The lifecycle actions. The skip rule's weekend case is the one with real
/// teeth: skipping a "move before weekend" schedule must not find the same
/// date again.
struct ScheduleLifecycleTests {
    private func config(_ json: [String: Any]) -> RecurConfig {
        var merged: [String: Any] = ["frequency": "monthly", "start": "2026-01-15"]
        merged.merge(json) { _, new in new }
        return RecurConfig(json: merged)!
    }

    /// `skipScheduleNextDate`'s step, from Saturday 15 August 2026 and from
    /// Friday the 14th, which "before" moves that Saturday back to.
    @Test(arguments: [
        ([:] as [String: any Sendable], 20_260_815, 20_260_915),
        (["skipWeekend": true, "weekendSolveMode": "before"], 20_260_814, 20_260_915),
        (["skipWeekend": true, "weekendSolveMode": "after"], 20_260_814, 20_260_817),
    ])
    func skipStepsPastTheCurrentDate(weekend: [String: any Sendable], current: Int, expected: Int) throws {
        let next = try ScheduleRecurrence.nextDate(config: config(weekend), after: #require(DayDate(yyyymmdd: current)))
        #expect(next?.yyyymmdd == expected)
    }

    /// A skip lands on the next date after the current one, as loot-core
    /// `getNextDateAfter`, with nothing in between passed over.
    @MainActor
    @Test(arguments: [
        // A daily schedule moved back to Friday the 2nd: Monday the 5th is next.
        (#"{"frequency":"daily","start":"2026-01-01","skipWeekend":true,"weekendSolveMode":"before"}"#,
         20_260_102, 20_260_105),
        // Friday the 2nd is a real date here, and Monday the 5th follows it.
        (#"{"frequency":"monthly","start":"2026-01-01","patterns":[{"type":"day","value":2},{"type":"day","value":5}],"skipWeekend":true,"weekendSolveMode":"before"}"#,
         20_260_102, 20_260_105),
        (#"{"frequency":"monthly","start":"2026-01-31","skipWeekend":true,"weekendSolveMode":"before"}"#,
         20_260_130, 20_260_227),
        (#"{"frequency":"monthly","start":"2026-01-31","skipWeekend":true,"weekendSolveMode":"after"}"#,
         20_260_202, 20_260_302),
    ])
    func skipMovesToTheNextDate(recurrence: String, current: Int, expected: Int) async throws {
        let (database, url) = try await makeTestDatabase(TestSchema.core + [
            TestSchema.preferences,
            TestSchema.rules, TestSchema.schedules, TestSchema.schedulesNextDate,
        ])
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO rules (id, conditions_op, conditions, actions) VALUES ('r', 'and', ?, '[]')
            """, arguments: ["[{\"op\":\"is\",\"field\":\"date\",\"value\":\(recurrence)}]"])
            try db.execute(sql: "INSERT INTO schedules (id, rule, completed, tombstone) VALUES ('s', 'r', 0, 0)")
            try db.execute(sql: """
            INSERT INTO schedules_next_date VALUES ('nd', 's', ?, 1000, ?, 1000)
            """, arguments: [current, current])
        }
        let store = try await makeTestStore(database: database)

        try await store.skipScheduleNextDate(#require(try await database.fetchSchedules().first))

        #expect(try await database.fetchSchedules().first?.nextDate?.yyyymmdd == expected)
    }

    @Test func postAmountAveragesARange() {
        var schedule = ScheduleSummary(
            id: "s1", name: nil, ruleId: "r1", nextDate: DayDate(yyyymmdd: 20_260_815),
            nextDateRowId: "nd1", baseNextDateTs: 1, accountId: "acct-1",
            payeeId: nil, amount: .range(-1200, -1000), amountOp: .isBetween,
            dateOp: "isapprox", dateCondition: nil, postsTransaction: false,
            completed: false, customUpcomingLength: nil, sortOrder: nil,
            isCustom: false, conditionsJSON: nil, actionsJSON: nil
        )
        #expect(schedule.postAmount == -1100)

        schedule.amount = nil
        // A schedule with no amount condition posts zero, not a crash.
        #expect(schedule.postAmount == 0)
    }
}
