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

    @Test func onlyUnscheduledPayeesGoToAI() throws {
        func named(_ name: String, scheduled: Bool) throws -> SubscriptionCandidate {
            let charges = [20_260_315, 20_260_215, 20_260_115].map { date in
                var charge = Transaction(id: "\(name)\(date)", accountId: "a", date: date, amount: -1200,
                                         payeeId: name, cleared: true, reconciled: false, isParent: false, tombstone: false)
                charge.payeeName = name
                charge.schedule = scheduled ? "s" : nil
                return charge
            }
            return try #require(SubscriptionCandidate(key: .init(account: "a", payee: name), charges: charges,
                                                      schedules: [], today: DayDate(yyyymmdd: 20_260_315)!))
        }
        let candidates = try [named("Rent", scheduled: true), named("Gym", scheduled: false),
                              named("", scheduled: false), named("City Water", scheduled: false)]
        #expect(SubscriptionsReportView.unscheduledPayeeNames(candidates) == ["City Water", "Gym"])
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
