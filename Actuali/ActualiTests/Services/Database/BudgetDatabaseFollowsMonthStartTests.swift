import Foundation
import GRDB
import Testing
@testable import Actuali

/// "Budget Follows Month Start Day": what counts in each month, from the same synthetic rows as Actua's
/// BudgetFollowsMonthStartTest, so both apps give the same amounts.
struct BudgetDatabaseFollowsMonthStartTests {
    private static let day25 = #"{"day":25,"adjustment":"none","weekend":["sat","sun"]}"#

    private func makeDatabase(follows: String?, monthStart: String?) async throws -> (BudgetDatabase, URL) {
        let (db, url) = try await makeTestDatabase(
            TestSchema.accounts, TestSchema.payees, TestSchema.payeeMapping, TestSchema.categoryGroups, TestSchema.categories,
            TestSchema.categoryMapping, TestSchema.transactions, TestSchema.preferences, TestSchema.zeroBudgets,
            TestSchema.zeroBudgetMonths,
            """
            INSERT INTO accounts (id, name, sort_order) VALUES ('checking', 'Checking', 1);
            INSERT INTO category_groups (id, name, is_income) VALUES ('income', 'Income', 1), ('daily', 'Daily', 0);
            INSERT INTO categories (id, name, cat_group, is_income) VALUES
                ('salary', 'Salary', 'income', 1), ('food', 'Food', 'daily', 0), ('fun', 'Fun', 'daily', 0);
            INSERT INTO category_mapping (id, transferId) VALUES ('salary', 'salary'), ('food', 'food'), ('fun', 'fun');
            INSERT INTO transactions (id, acct, category, amount, date, tombstone) VALUES
                ('t1', 'checking', 'food', -300, 20261224, 0), ('t2', 'checking', 'salary', 5000, 20261225, 0),
                ('t3', 'checking', 'food', -200, 20261226, 0), ('t4', 'checking', 'food', -100, 20270110, 0),
                ('t5', 'checking', 'food', -50, 20270125, 0), ('t6', 'checking', 'fun', 0, 20270110, 0);
            INSERT INTO zero_budgets (id, month, category, amount) VALUES
                ('b1', 202611, 'food', 400), ('b2', 202612, 'food', 500);
            """
        )
        try await db.dbQueueForTesting.write { conn in
            for (key, value) in [(SyncedSettings.budgetFollowsMonthStart, follows), (SyncedSettings.monthStart, monthStart)] {
                guard let value else { continue }
                try conn.execute(sql: "INSERT INTO preferences VALUES (?, ?)", arguments: [SyncedSettings.prefix + key, value])
            }
        }
        return (db, url)
    }

    private func food(_ db: BudgetDatabase, _ month: String) async throws -> CategoryBudget {
        try await #require(db.fetchBudgetMonth(month: month).categoryBudgets.first { $0.categoryId == "food" })
    }

    @Test func spendingIncomeAndBalancesFollowThePayPeriod() async throws {
        let (db, url) = try await makeDatabase(follows: "true", monthStart: Self.day25)
        defer { cleanup(url) }

        let november = try await food(db, "2026-11")
        #expect(november.spent == -300)
        #expect(november.available == 100)
        let december = try await food(db, "2026-12")
        #expect(december.spent == -300) // Dec 26 and Jan 10
        #expect(december.available == 300) // 100 left from November
        let month = try await db.fetchBudgetMonth(month: "2026-12")
        #expect(month.incomeCategories.map(\.received) == [5000])
        #expect(month.toBudget == 4100) // income less both months' budgets
        #expect(try await food(db, "2027-01").spent == -50)

        #expect(try await db.fetchCategoryTransactions(categoryId: "food", month: "2026-12").map(\.id) == ["t4", "t3"])
        #expect(try await db.spentByCategory(month: "2026-12", through: 20_261_231, months: db.fetchBudgetMonths())["food"] == -200)
        let sheet = try await db.fetchGoalTemplateSheet(month: "2026-12")
        #expect(sheet.firstActivityMonth["fun"] == 202_612)
        #expect(sheet.months.monthKey(of: 20_270_124) == "2026-12")
    }

    @Test(arguments: [("false", day25), (nil, day25), ("true", nil), ("true", "not json")] as [(String?, String?)])
    func anythingElseKeepsCalendarMonths(follows: String?, monthStart: String?) async throws {
        let (db, url) = try await makeDatabase(follows: follows, monthStart: monthStart)
        defer { cleanup(url) }

        #expect(try await food(db, "2026-12").spent == -500) // Dec 24 and Dec 26
        #expect(try await food(db, "2027-01").spent == -150)
        #expect(try await db.fetchCategoryTransactions(categoryId: "food", month: "2026-12").map(\.id) == ["t3", "t1"])
        #expect(try await db.fetchGoalTemplateSheet(month: "2027-01").firstActivityMonth["fun"] == 202_701)
    }

    @Test func monthToDateComparesTheSameStretchOfBothPeriods() async throws {
        let (db, url) = try await makeDatabase(follows: "true", monthStart: Self.day25)
        defer { cleanup(url) }
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12)))
        let spending = try await BudgetStore.monthToDateSpending(in: db, categoryIds: ["food"], now: now, months: db.fetchBudgetMonths())
        #expect(spending.thisMonth == ["food": -200]) // Dec 25 - 31
        #expect(spending.lastMonth.isEmpty) // Nov 25 - Dec 1; the -300 is Dec 24
    }

    /// The two months can start on different days of the month, or be different lengths.
    @Test(arguments: [
        ("none", 20_270_120, 20_261_221, 20_261_222), // 27 days in: Nov 25 - Dec 21
        ("previousWorkingDay", 20_270_423, 20_270_325, 20_270_326), // the first day: Apr 25 is a Sunday, Mar 25 isn't
    ])
    func monthToDateCountsAsManyDaysOfLastMonth(adjustment: String, today: Int, lastIn: Int, firstOut: Int) async throws {
        let rule = #"{"day":25,"adjustment":"\#(adjustment)","weekend":["sat","sun"]}"#
        let (db, url) = try await makeDatabase(follows: "true", monthStart: rule)
        defer { cleanup(url) }
        try await db.dbQueueForTesting.write { conn in
            for (id, amount, date) in [("in", -7, lastIn), ("out", -90, firstOut)] {
                try conn.execute(
                    sql: "INSERT INTO transactions (id, acct, category, amount, date, tombstone) VALUES (?, 'checking', 'fun', ?, ?, 0)",
                    arguments: [id, amount, date]
                )
            }
        }
        let parts = DateComponents(year: today / 10000, month: today / 100 % 100, day: today % 100, hour: 12)
        let now = try #require(Calendar.current.date(from: parts))
        let spending = try await BudgetStore.monthToDateSpending(in: db, categoryIds: ["fun"], now: now, months: db.fetchBudgetMonths())
        #expect(spending.lastMonth == ["fun": -7])
    }
}
