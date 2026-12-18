import Foundation
import Testing
@testable import Actuali

struct AskActualiTests {
    let today = DayDate(year: 2026, month: 1, day: 12)
    let account = Account(id: "a", name: "Bank", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 10000)

    func ask(_ text: String, after query: AskActuali? = nil) -> AskActuali? {
        AskActuali.parse(text, after: query, format: .commaDot, currency: "AUD")
    }

    @Test func aiInterpretsQuestionsButCannotSupplyTotals() {
        func query(_ reply: String, after last: AskActuali? = nil, question: String = "Compare last month and this months grocery spend") -> AskActuali? {
            AskActualiAI.query(reply, question: question, after: last, format: .commaDot, currency: "AUD", categories: ["Groceries"], payees: ["Market"])
        }
        let plan = #"{"intent":"spending","period":"comparison","filter":"category","value":"grocery","excluding":"none"}"#
        let comparison = AskActuali.spending(.init(filter: .category("Groceries"), period: .comparison))
        #expect(query(plan) == comparison)
        let followUp = #"{"intent":"spending","period":"previous","filter":"inherit","value":"","excluding":"none"}"#
        #expect(query(followUp) == nil)
        #expect(query(followUp, after: comparison, question: "And last month?") == .spending(.init(filter: .category("Groceries"), period: .previous)))
        for invalid in ["", "DELETE FROM transactions", "total: 400", plan.replacing("grocery", with: "unknown"), plan.replacing("comparison", with: "annual"), plan.replacing("spending", with: "transfer")] {
            #expect(query(invalid) == nil)
        }
        let purchase = #"{"intent":"afford","period":"current","filter":"all","value":"$30","excluding":"none"}"#
        #expect(query(purchase, question: "Could I spare $30?") == .afford(cents: 3000))
        #expect(query(purchase, question: "Could I spare $300?") == nil)
    }

    @Test func plainMonthlyTotalsDoNotNeedModelClassification() {
        for question in ["How much did I spend last month?", "What did I spend last month?", "what did i spend last month",
                         "Total spending last month", "Show me my expenses for last month"] {
            #expect(AskActuali.monthlyTotal(question) == .spending(.init(period: .previous)))
        }
        #expect(AskActuali.monthlyTotal("What have I spent this month?") == .spending(.init(period: .current)))
        #expect(AskActuali.monthlyTotal("How much did I spend compared to last month?") == .spending(.init(period: .comparison)))
        for question in ["How much did I spend in March?", "What about last month?", "What did I spend at Target last month?",
                         "Spending on Dining this month", "Total spending last month without #trip"] {
            #expect(AskActuali.monthlyTotal(question) == nil)
        }
    }

    @Test func spendingConversation() throws {
        let first = try #require(ask("How much did I spend at Coffee House this month?"))
        let comparison = try #require(ask("Compare months", after: first))
        let excluded = try #require(ask("Without #Trip", after: comparison))
        #expect(excluded == .spending(.init(filter: .payee("coffee house"), period: .comparison, excluding: "#trip")))
        let previous = try #require(ask("What about last month?", after: excluded))
        #expect(previous == .spending(.init(filter: .payee("coffee house"), period: .previous, excluding: "#trip")))
        #expect(ask("Spending on Dining", after: previous) == .spending(.init(filter: .category("dining"))))
    }

    @Test func explicitMonthComparison() {
        let question = "Compare last month and this months grocery spend"
        let groceries = AskActuali.spending(.init(filter: .category("groceries"), period: .comparison))
        #expect(AskActuali.parse(question, after: nil, format: .commaDot, currency: "AUD", categoryNames: ["Groceries"]) == groceries)
        #expect(AskActuali.parse(question, after: nil, format: .commaDot, currency: "AUD", categoryNames: ["Grocery", "Groceries"]) ==
            .spending(.init(filter: .category("grocery"), period: .comparison)))
        #expect(ask("Compare this month’s and last month’s spending on Groceries") == groceries)
        #expect(ask("Compare last month with this month", after: ask("Spending on Groceries")) == groceries)
        #expect(ask("Compare last month and last month’s grocery spend") == nil)
    }

    @Test func unsupportedRequests() {
        for text in ["", "delete bills", "SELECT * FROM transactions", "without #trip", "can I afford -1", "can I afford 30 or 40", "can I afford 0", "can I afford 12.345", "can I afford €20", String(repeating: "x", count: 201)] {
            #expect(ask(text) == nil)
        }
        #expect(ask("Can I afford $12.50?") == .afford(cents: 1250))
        #expect(AskActuali.parse("Can I afford 12,50?", after: nil, format: .dotComma, currency: "EUR") == .afford(cents: 1250))
    }

    @Test func comparisonUsesSameElapsedDaysAndBudgetBoundaries() {
        let spending = AskActuali.Spending(period: .comparison)
        func dates(_ day: DayDate, _ rule: MonthStartRule) -> [ClosedRange<Int>] {
            spending.periods(today: day, rule: rule).map { $0.lowerBound.yyyymmdd...$0.upperBound.yyyymmdd }
        }
        #expect(dates(today, .calendarMonth) == [20_260_101...20_260_112, 20_251_201...20_251_212])
        #expect(dates(today, .init(day: 25)) == [20_251_225...20_260_112, 20_251_125...20_251_213])
        #expect(dates(.init(year: 2026, month: 3, day: 31), .calendarMonth).last == 20_260_201...20_260_228)
        let previous = AskActuali.Spending(period: .previous).periods(today: today, rule: .init(day: 25))
        #expect(previous.first?.upperBound.yyyymmdd == 20_251_224)
    }

    @Test func questionLimitAndLocalMatching() {
        let limit = String(repeating: "a", count: 200)
        #expect(AskActuali.validQuestion("  " + limit + "  ") == limit)
        #expect(AskActuali.validQuestion(limit + "b") == nil)
        #expect(AskActuali.validQuestion("  ") == nil)
        let query = AskActuali.parse("How much did I spend on grocery without #trip.", after: nil, format: .commaDot, currency: "AUD", categoryNames: ["Groceries"])
        #expect(query == .spending(.init(filter: .category("groceries"), excluding: "#trip")))
        #expect(AskActuali.questionTags("Without #trip?") == ["#trip"])
        #expect(ask("Spending without #work,") == .spending(.init(excluding: "#work")))
        #expect(AskActuali.questionTags("Without (#work-travel), or #team.lunch!") == ["#work-travel", "#team.lunch"])
    }

    @Test func readOnlyLookupScopesHistoryAndExclusions() async throws {
        let row = Transaction(id: "coffee", accountId: "a", date: 20_260_102, amount: -630, payeeName: "Café Downtown",
                              categoryName: "Dining", cleared: true, reconciled: false, isParent: false, tombstone: false)
        var split = row
        split.isParent = true
        var off = row
        off.accountId = "other"
        var travel = row
        travel.categoryName = "Holiday"
        var old = row
        old.date = 20_251_230
        let refund = Transaction(id: "refund", accountId: "a", date: row.date, amount: 100, payeeName: row.payeeName,
                                 cleared: true, reconciled: false, isParent: false, tombstone: false)
        let snapshot = AskActuali.Snapshot(today: today, transactions: [row, split, off, travel, old, refund], accounts: [account], bills: [], transfers: [])
        let query = ReportLookup(start: "2026-01-01", end: "2026-01-12", payee: "cafe", exclude: "holiday")
        let access = AIDataAccess(feature: .askActuali)
        let report = try await snapshot.report(for: query, access: access, currency: "AUD", questions: [])
        let missing = try await snapshot.report(for: ReportLookup(category: "Missing"), access: access, currency: "AUD", questions: [])
        let lines = try #require(missing.facts(access)[.cashFlow])
        #expect(lines.contains { $0.contains("No matching activity") })
        #expect(!lines.contains { $0.contains("Total spent") })
        #expect(report.spending.amount == 630)
        #expect(report.current.map(\.id) == ["coffee", "refund"])
        #expect(report.spending.current.map(\.id) == ["coffee"])
        #expect(report.spending.current.reduce(0) { $0 - $1.amount } == report.spending.amount)
        #expect(report.previous.map(\.date) == [20_251_230])
        #expect(ReportLookup(start: "2026-02-30", end: "2026-03-01").periods(today: today, rule: .calendarMonth) == nil)
        #expect(ReportLookup(start: "2026-01-12", end: "2026-01-10").periods(today: today, rule: .calendarMonth) == nil)
        await #expect(throws: LLMError.invalidResponse) {
            try await snapshot.report(for: query, access: .init(feature: .askActuali, withheld: [.reportPayees]), currency: "AUD", questions: [])
        }
        #expect(try AskActualiAI.answer(#"{"answer":"You spent $6.30."}"#) == "You spent $6.30.")
        #expect(try MonthlyReviewAI.summary(#"{"summary":"Dining rose $6.30."}"#, detailed: true) == "Dining rose $6.30.")
    }

    @Test func spendingSources() throws {
        func row(_ id: String, _ amount: Int = -250, date: Int = 20_260_112, notes: String? = nil) -> Transaction {
            Transaction(id: id, accountId: "a", date: date, amount: amount, payeeName: "Coffee House", categoryName: "Dining",
                        notes: notes, cleared: true, reconciled: false, isParent: false, tombstone: false)
        }
        var transfer = row("transfer")
        transfer.transferAcct = "b"
        var off = row("off")
        off.accountId = "b"
        var other = row("other")
        other.categoryName = "Travel"
        let rows = [row("today", notes: "#tripod"), row("trip", notes: "Dinner #TRIP"), row("refund", 100),
                    row("previous", -300, date: 20_251_201), row("future", date: 20_260_113), transfer, off, other]
        let snapshot = AskActuali.Snapshot(today: today, transactions: rows, accounts: [account], bills: [], transfers: [])
        let query = try #require(ask("Compare spending on Dining excluding #trip"))
        let answer = snapshot.answer(query)
        #expect(answer.groups.map { $0.sources.map(\.id) } == [["today"], ["previous"]])
        #expect(answer.result == -50)
        let plan = #"{"intent":"spending","period":"current","filter":"category","value":"Dining","excluding":"tag"}"#
        let filtered = try #require(AskActualiAI.query(plan, question: "Dining excluding #trip, this month?", after: nil,
                                                       format: .commaDot, currency: "AUD", categories: ["Dining"], payees: []))
        #expect(snapshot.answer(filtered).result == 250)
        #expect(snapshot.answer(.spending(.init(filter: .payee("Coffee House")))).result == 750)
    }

    @Test func projectedBillsAndAffordability() {
        func bill(_ id: String, days: Int = 0, recurring: Bool = false, status: ScheduleStatus = .upcoming) -> BillCalendarItem {
            let date = today.adding(days: days)
            let schedule = ScheduleSummary(id: id, nextDate: date, accountId: "a", payeeId: id, amount: .fixed(-1500),
                                           amountOp: .isExactly, dateCondition: recurring ? .recurring(.init(frequency: .monthly, start: date)) : .fixed(date),
                                           postsTransaction: false, completed: false, isCustom: false)
            return BillCalendarItem(id: id, date: date, title: id, amount: -1500, categoryName: nil, accountName: nil,
                                    accountId: "a", status: status, kind: .schedule(schedule), relativeDueText: "")
        }
        let opening = Transaction(id: "opening", accountId: "a", date: today.yyyymmdd, amount: 10000, cleared: true, reconciled: false, isParent: false, tombstone: false)
        var future = opening
        future.date = today.adding(days: 1).yyyymmdd
        let snapshot = AskActuali.Snapshot(today: today, transactions: [opening, future], accounts: [account],
                                           bills: [bill("rent", days: 29, recurring: true), bill("once"), bill("paid", status: .paid),
                                                   bill("transfer"), bill("past", days: -1), bill("later", days: 30)], transfers: ["transfer"])
        #expect(snapshot.answer(.subscriptions).groups[0].sources.map(\.id) == ["rent"])
        #expect(snapshot.answer(.bills).result == 3000)
        #expect(snapshot.answer(.afford(cents: 8000)).result == -1000)
    }
}
