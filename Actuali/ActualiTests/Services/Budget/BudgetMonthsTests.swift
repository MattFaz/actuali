import Foundation
import Testing
@testable import Actuali

struct BudgetMonthsTests {
    private func months(day: Int, adjustment: MonthStartRule.Adjustment = .none) -> BudgetMonths {
        BudgetMonths(followsMonthStart: "true", monthStart: MonthStartRule(day: day, adjustment: adjustment).syncedValue)
    }

    @Test func calendarMonthsStayCalendarMonths() {
        let calendar = BudgetMonths.calendar
        #expect(calendar.monthKey(of: 20_270_105) == "2027-01")
        #expect(calendar.dates(in: 202_701) == 20_270_100...20_270_199)
        #expect(calendar.boundary("2027-01") == "2027-01")
        #expect(calendar.datesText("2027-01") == nil)
    }

    @Test func aMonthRunsFromItsStartDayToTheDayBeforeTheNextOne() {
        let payday = months(day: 25)
        #expect(payday.dates(in: 202_612) == 20_261_225...20_270_124)
        #expect(payday.monthKey(of: 20_261_224) == "2026-11")
        #expect(payday.monthKey(of: 20_261_225) == "2026-12")
        #expect(payday.monthKey(of: 20_270_124) == "2026-12")
        #expect(payday.boundary("2026-12") == "2026-12-25")
        #expect(payday.month(of: 20_260_231) == 202_602) // no such day
    }

    @Test func theDatesNameTheYearOnlyWhenTheyCrossOne() {
        func text(_ month: String) -> String? {
            // The system separates them with thin spaces.
            months(day: 25).datesText(month, locale: Locale(identifier: "en_US"))?.replacing(/\s/, with: " ")
        }
        #expect(text("2026-11") == "Nov 25 – Dec 24")
        #expect(text("2026-12") == "Dec 25, 2026 – Jan 24, 2027")
    }

    /// Off, never set, or on without a valid start day.
    @Test func anythingElseIsACalendarMonth() {
        let day25 = MonthStartRule(day: 25).syncedValue
        for (follows, monthStart) in [("false", day25), (nil, day25), ("true", nil), ("true", "not json"), ("true", MonthStartRule().syncedValue)] {
            let months = BudgetMonths(followsMonthStart: follows, monthStart: monthStart)
            #expect(months.isCalendar)
            #expect(months.followsMonthStart == (follows == "true"))
        }
    }

    /// Weekend days and holidays alone move no month, so the widgets must not see a different one.
    @Test func aReportRuleOnCalendarMonthsIsTheCalendar() {
        let rule = MonthStartRule(weekendDays: [6, 7], holidays: [DayDate(year: 2026, month: 12, day: 25).utcDate])
        #expect(BudgetMonths(reportRule: rule) == .calendar)
        #expect(BudgetMonths(reportRule: MonthStartRule(day: 25)) != .calendar)
    }

    /// Every day must land in exactly one month, or spending would be lost or counted twice.
    @Test func everyDayBelongsToTheOneMonthWhoseDatesHoldIt() {
        for day in 1...31 {
            for adjustment in MonthStartRule.Adjustment.allCases {
                let months = months(day: day, adjustment: adjustment)
                var date = DayDate(year: 2027, month: 1, day: 1)
                while date < DayDate(year: 2028, month: 4, day: 1) {
                    let ymd = date.yyyymmdd
                    #expect(months.dates(in: months.month(of: ymd)).contains(ymd), "day \(day) \(adjustment) \(ymd)")
                    date = date.adding(days: 1)
                }
            }
        }
    }
}
