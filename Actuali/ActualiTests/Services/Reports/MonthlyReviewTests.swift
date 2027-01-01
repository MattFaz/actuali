import Foundation
import Testing
@testable import Actuali

struct MonthlyReviewTests {
    private func transaction(_ date: Int, _ amount: Int, category: String? = nil) -> Transaction {
        Transaction(id: UUID().uuidString, accountId: "checking", date: date, amount: amount,
                    payeeId: nil, payeeName: nil, categoryId: category, categoryName: category,
                    notes: nil, cleared: false, reconciled: false, transferId: nil,
                    isParent: false, parentId: nil, tombstone: false, sortOrder: nil, importedPayee: nil)
    }

    @Test func rejectsUnverifiedAmounts() throws {
        #expect(try MonthlyReviewAI.summary(#"{"summary":" Spending fell. "}"#) == "Spending fell.")
        for reply in ["{}", #"{"summary":" "}"#, #"{"summary":"You saved $500."}"#] {
            #expect(throws: LLMError.invalidResponse) { try MonthlyReviewAI.summary(reply) }
        }
    }

    @Test @MainActor func monthChangesReuseOnlyTheSameBudgetVersion() async throws {
        let cache = MonthlyReview.RowCache()
        let first = NSObject()
        let second = NSObject()
        var reads = 0
        func load(_ source: NSObject, _ version: Int) async throws -> [Transaction] {
            try await cache.transactions(for: source, version: version) {
                reads += 1
                return [transaction(20_260_101, -reads)]
            }
        }
        let initial = try await load(first, 1)
        let reused = try await load(first, 1)
        #expect(reused == initial)
        #expect(reads == 1)
        let refreshed = try await load(first, 2)
        #expect(refreshed.first?.amount == -2)
        let switched = try await load(second, 2)
        #expect(switched.first?.amount == -3)
        #expect(reads == 3)
    }

    @Test func futureMonthsAreUnavailable() {
        let today = DayDate(year: 2026, month: 12, day: 12)
        #expect(!MonthlyReview.isFuture("2026-12", today: today))
        #expect(MonthlyReview.isFuture("2027-01", today: today))
    }

    @Test func currentMonthUsesMatchingDaysForAmountsDriversAndAI() {
        let rows = [transaction(20_260_202, -100), transaction(20_260_203, -400),
                    transaction(20_260_302, -150), transaction(20_260_303, -900)]
        func review(_ today: DayDate) -> MonthlyReview {
            MonthlyReview(month: "2026-03", today: today, transactions: rows, offBudgetAccountIds: [], categories: [])
        }
        let partial = review(.init(year: 2026, month: 3, day: 2))
        #expect(partial.expenses.amount == 150)
        #expect(partial.expenses.priorAmount == 100)
        #expect(partial.drivers.first?.comparison.change == -50)
        #expect(MonthlyReviewAI.Trends(partial).expenses == .increased)
        #expect(MonthlyReviewAI.Trends(partial).monthToDate)
        let complete = review(.init(year: 2026, month: 4, day: 1))
        #expect(complete.expenses.amount == 1050)
        #expect(complete.expenses.priorAmount == 500)
        #expect(!MonthlyReviewAI.Trends(complete).monthToDate)
    }

    /// On Dec 10 with day 25 the month under way is November: Nov 25 - Dec 10 against Oct 25 - Nov 9.
    @Test func monthsFollowABudgetThatStartsOnPayday() {
        let months = BudgetMonths(
            followsMonthStart: "true", monthStart: #"{"day":25,"adjustment":"none","weekend":["sat","sun"]}"#
        )
        let rows = [(20_261_024, -1), (20_261_025, -20), (20_261_109, -300), (20_261_110, -4000),
                    (20_261_125, -50000), (20_261_210, -600_000), (20_261_211, -7_000_000)].map { transaction($0.0, $0.1) }
        func review(_ month: String, _ today: DayDate) -> MonthlyReview {
            MonthlyReview(month: month, today: today, transactions: rows, offBudgetAccountIds: [], categories: [], months: months)
        }
        let today = DayDate(year: 2026, month: 12, day: 10)
        let partial = review("2026-11", today)
        #expect(partial.through == today)
        #expect(partial.priorThrough == DayDate(year: 2026, month: 11, day: 9))
        #expect(partial.expenses.amount == 650_000)
        #expect(partial.expenses.priorAmount == 320)
        let complete = review("2026-11", DayDate(year: 2026, month: 12, day: 25))
        #expect(complete.through == nil)
        #expect(complete.expenses.amount == 7_650_000)
        #expect(complete.expenses.priorAmount == 4320)
        #expect(!MonthlyReview.isFuture("2026-11", today: today, months: months))
        #expect(MonthlyReview.isFuture("2026-12", today: today, months: months))
    }

    @Test func priorMonthToDateStopsAtAShorterMonthsEnd() {
        let review = MonthlyReview(month: "2026-03", today: .init(year: 2026, month: 3, day: 31), transactions: [],
                                   offBudgetAccountIds: [], categories: [])
        #expect(review.priorThrough == DayDate(year: 2026, month: 2, day: 28))
    }

    @Test func yearBoundaryAndSupportingRows() {
        var transfer = transaction(20_260_110, -800)
        transfer.transferAcct = "savings"
        var parent = transaction(20_260_101, -200)
        parent.isParent = true
        var child = transaction(20_260_101, -200, category: "food")
        child.parentId = parent.id
        var deleted = transaction(20_260_101, 1000)
        deleted.tombstone = true
        var excluded = transaction(20_251_201, 300)
        excluded.accountId = "off"
        let review = MonthlyReview(month: "2026-01", today: .init(year: 2026, month: 2, day: 1), transactions: [
            transaction(20_251_130, 1), transaction(20_251_201, 500, category: "salary"),
            transaction(20_251_231, -50), transaction(20_260_131, 600, category: "salary"),
            transaction(20_260_201, -5), transfer, parent, child, deleted, excluded,
        ], offBudgetAccountIds: ["off"], categories: [])
        #expect(review.income.change == 100)
        #expect(review.expenses.change == 150)
        #expect(review.expenses.current == [child])
        #expect(review.net.amount == 400)
        #expect(review.net.priorAmount == 450)
        #expect(review.net.change == -50)
        let trends = MonthlyReviewAI.Trends(review)
        #expect(trends.hasPriorActivity)
        #expect(trends.income == .increased)
        #expect(trends.expenses == .increased)
        #expect(trends.net == .decreased)
        #expect(trends.outcome == .surplus)
        #expect(trends.goals == .none)
        #expect(review.drivers.map(\.id) == ["food", "salary", nil])
        #expect(review.drivers.map(\.comparison.change) == [-200, 100, 50])
        #expect(review.drivers.last?.comparison.previous == review.expenses.previous)
    }

    @Test func unchangedCategoriesAndOffsettingRefund() {
        let review = MonthlyReview(month: "2024-02", transactions: [
            transaction(20_240_101, -50), transaction(20_240_229, -150), transaction(20_240_229, 100),
        ], offBudgetAccountIds: [], categories: [])
        #expect(review.drivers.isEmpty)
        #expect(review.net.change == 0)
        #expect(review.income.amount == 100)
        #expect(review.expenses.amount == 150)
    }

    @Test func goalsTrackBudgetOrBalanceEvenWithoutTransactions() {
        func category(_ id: String, long: Bool = false, hidden: Bool = false, goal: Int? = 100) -> CategoryBudget {
            CategoryBudget(month: "2026-01", categoryId: id, categoryName: id, groupId: "g",
                           groupName: "Group", groupSortOrder: 0, categorySortOrder: 0,
                           budgeted: 75, spent: -25, available: 110, carryover: 60,
                           hidden: hidden, goal: goal, longGoal: long)
        }
        let review = MonthlyReview(month: "2026-01", today: .init(year: 2026, month: 2, day: 1), transactions: [], offBudgetAccountIds: [], categories: [
            category("monthly"), category("saving", long: true), category("hidden", hidden: true), category("none", goal: nil),
        ])
        #expect(review.net.amount == 0)
        #expect(review.goals.map(\.differenceToGoal) == [-25, 10])
    }
}
