import GRDB
import Testing
@testable import Actuali

struct SubscriptionCandidateTests {
    private let key = SubscriptionCandidate.Key(account: "a", payee: "p")

    private func candidate(_ dates: [Int], amounts: [Int] = [-1500, -1200, -1200],
                           schedules: [ScheduleSummary] = [], today: Int? = nil) -> SubscriptionCandidate? {
        let charges = zip(dates, amounts).map { date, amount in
            Transaction(id: String(date), accountId: "a", date: date, amount: amount,
                        payeeId: "p", cleared: true, reconciled: false, isParent: false, tombstone: false)
        }
        return SubscriptionCandidate(key: key, charges: charges, schedules: schedules,
                                     today: DayDate(yyyymmdd: today ?? dates[0])!)
    }

    @Test func monthlyEquivalentAndRise() throws {
        for (dates, cost, change) in [
            ([20_260_331, 20_260_228, 20_260_131], 1500, 300),
            ([20_260_315, 20_260_308, 20_260_301], 6500, 1300),
            ([20_260_315, 20_251_215, 20_250_915], 500, 100),
            ([20_260_315, 20_250_315, 20_240_315], 125, 25),
        ] {
            let result = try #require(candidate(dates))
            #expect(result.monthlyCost == cost)
            #expect(result.monthlyChange == change)
            #expect(result.monthlyChange > 0)
            #expect(!result.isScheduled)
        }
    }

    @Test func avoidsNoiseAndExpiredSeries() {
        let dates = [20_260_315, 20_260_214, 20_260_115]
        #expect(candidate([20_260_315, 20_260_215]) == nil)
        #expect(candidate([20_260_315, 20_260_204, 20_260_115]) == nil)
        #expect(candidate(dates, amounts: [-1200, -1300, -1100]) == nil)
        #expect(candidate(dates, today: 20_260_418) == nil)
        #expect(candidate(dates, amounts: [-900, -1200, -1200])?.monthlyChange == -300)
        #expect(candidate(dates, amounts: [-1500, -1500, -1200])?.monthlyChange == 0)
    }

    @Test func activeScheduleMatchesEvenAfterPriceChange() {
        let dates = [20_260_315, 20_260_215, 20_260_115]
        var schedule = ScheduleSummary(id: "s", accountId: "a", payeeId: "p", amount: .fixed(-1200),
                                       amountOp: .isExactly, dateCondition: .recurring(
                                           RecurConfig(frequency: .monthly, start: DayDate(yyyymmdd: dates[2])!)
                                       ), postsTransaction: false, completed: false, isCustom: false)
        #expect(candidate(dates, schedules: [schedule])?.isScheduled == true)
        schedule.completed = true
        #expect(candidate(dates, schedules: [schedule])?.isScheduled == false)
    }

    @Test func scheduleFieldsMatchTheCharge() throws {
        // Month ends included: a schedule must not skip a month that lacks the charge's day.
        for dates in [[20_260_331, 20_260_228, 20_260_131], [20_260_315, 20_260_308, 20_260_301],
                      [20_260_315, 20_251_215, 20_250_915], [20_260_331, 20_251_231, 20_250_930],
                      [20_260_315, 20_250_315, 20_240_315], [20_280_229, 20_270_228, 20_260_228],
                      [20_260_130, 20_250_130, 20_240_130]] {
            let charge = try #require(candidate(dates))
            let fields = charge.scheduleFields
            #expect(fields.payeeId == "p" && fields.accountId == "a" && fields.amount == .fixed(-1500))
            guard case .recurring(let config) = fields.date else { Issue.record("no recurrence"); continue }
            #expect(config.start == DayDate(yyyymmdd: dates[0]))
            let upcoming = ScheduleRecurrence.upcomingDates(for: config, count: 4, from: config.start)
            #expect(upcoming.count == 4)
            #expect(upcoming.first == config.start, "\(dates): \(upcoming)")
            #expect(zip(upcoming, upcoming.dropFirst()).allSatisfy { charge.cadence.matches($1, after: $0) }, "\(dates): \(upcoming)")
            // A schedule built from the fields is the one the report then sees.
            let schedule = ScheduleSummary(id: "s", accountId: "a", payeeId: "p", amount: fields.amount, amountOp: fields.amountOp,
                                           dateCondition: fields.date, postsTransaction: false, completed: false, isCustom: false)
            #expect(candidate(dates, schedules: [schedule])?.isScheduled == true)
        }
    }

    /// Charge dates newest first, then the next three dates the proposed schedule gives.
    @Test(arguments: [
        ([20_260_130, 20_251_230, 20_251_130], ["2026-02-28", "2026-03-30", "2026-04-30"]),
        ([20_260_430, 20_260_330, 20_260_228], ["2026-05-30", "2026-06-30", "2026-07-30"]),
        ([20_260_430, 20_260_331, 20_260_228], ["2026-05-31", "2026-06-30", "2026-07-31"]),
        ([20_260_228, 20_260_131, 20_251_231], ["2026-03-31", "2026-04-30", "2026-05-31"]),
    ] as [([Int], [String])])
    func scheduleKeepsTheChargeDayThroughShortMonths(dates: [Int], next: [String]) throws {
        let charge = try #require(candidate(dates))
        guard case .recurring(let config) = charge.scheduleFields.date else { Issue.record("no recurrence"); return }
        let upcoming = ScheduleRecurrence.upcomingDates(for: config, count: 4, from: config.start)
        #expect(upcoming.map(\.iso) == [config.start.iso] + next)
    }

    @Test func localReadGroupsMappedPayeesAndSkipsNonCharges() async throws {
        let (database, url) = try await makeTestDatabase(TestSchema.core)
        defer { cleanup(url) }
        try await database.dbQueueForTesting.write { db in
            try db.execute(sql: """
            INSERT INTO accounts (id, name) VALUES ('a', 'Checking'), ('b', 'Savings');
            INSERT INTO payees (id, name) VALUES ('p', 'Music');
            INSERT INTO payee_mapping (id, targetId) VALUES ('old', 'p'), ('p', 'p');
            INSERT INTO transactions (id, acct, description, date, amount, schedule) VALUES
              ('1', 'a', 'old', 20260110, -500, 's'),
              ('2', 'a', 'p', 20260210, -500, NULL),
              ('3', 'a', 'p', 20260310, -700, NULL),
              ('4', 'a', 'p', 20260311, 700, NULL),
              ('5', 'a', 'p', 20260410, -700, NULL),
              ('6', 'b', 'p', 20260311, -700, NULL);
            INSERT INTO transactions (id, acct, description, date, amount, transferred_id)
              VALUES ('7', 'a', 'p', 20260311, -700, '8');
            """)
        }
        let results = try await database.fetchSubscriptions(today: DayDate(yyyymmdd: 20_260_312)!)
        #expect(results.map(\.id) == ["3"])
        let result = try #require(results.first)
        #expect(result.isScheduled)
        #expect(result.previous.id == "2")
        #expect(result.monthlyChange == 200)
        #expect(result.latest.payeeName == "Music")
    }
}
