import SwiftUI
import Testing
@testable import Actuali

/// The Credit Cards list orders by urgency rather than by name, and colors each
/// row off the same day count. Both are pure functions so they can be pinned to
/// a fixed `today` here instead of whatever day the suite happens to run on.
@Suite("Credit cards settings")
struct CreditCardsSettingsViewTests {
    private func account(_ name: String) -> Account {
        Account(id: name, name: name, type: .credit, offBudget: false, closed: false, sortOrder: 0, balance: 0)
    }

    // MARK: - Sort order

    /// Feb 20 2026, statement day 15, default 15-day offset: the Feb 15
    /// statement is due Mar 2, ten days out. Statement day 25 is still mid-cycle
    /// on Feb 20, so its next payment is the Feb 25 statement, due Mar 12.
    @Test func sortsBySoonestPaymentNotByName() {
        let today = DayDate(year: 2026, month: 2, day: 20)
        let soon = CreditCardCycle(statementDay: 15)
        let later = CreditCardCycle(statementDay: 25)
        #expect(soon.daysUntilDue(for: today) == 10)
        #expect(later.daysUntilDue(for: today) == 20)

        let sorted = CreditCardsSettingsView.sortedCards(
            [(account: account("Alpha"), cycle: later), (account: account("Zeta"), cycle: soon)],
            today: today
        )
        #expect(sorted.map(\.account.name) == ["Zeta", "Alpha"])
    }

    @Test func sortsWithMixOfOffsetAndDayOfMonth() {
        let today = DayDate(year: 2026, month: 2, day: 20)
        // Statement day 15, due 1st of month: Feb 15 statement is due Mar 1 (9 days out)
        let dayOfMonthCard = CreditCardCycle(statementDay: 15, paymentDue: .dayOfMonth(1))
        // Statement day 15, default 15-day offset: Feb 15 statement is due Mar 2 (10 days out)
        let offsetCard = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))

        let sorted = CreditCardsSettingsView.sortedCards(
            [(account: account("Offset"), cycle: offsetCard), (account: account("DayOfMonth"), cycle: dayOfMonthCard)],
            today: today
        )
        #expect(sorted.map(\.account.name) == ["DayOfMonth", "Offset"])
    }

    /// `daysUntilDue` clamps at 0, so past-due cards all tie there. Without the
    /// name tie-break the surviving order comes from a Dictionary, which Swift
    /// reseeds every launch.
    @Test func breaksTiesByNameSoTheOrderIsStable() {
        let today = DayDate(year: 2026, month: 2, day: 20)
        let cycle = CreditCardCycle(statementDay: 15)
        let cards = [
            (account: account("Zeta"), cycle: cycle),
            (account: account("Alpha"), cycle: cycle),
            (account: account("Mid"), cycle: cycle),
        ]
        #expect(CreditCardsSettingsView.sortedCards(cards, today: today).map(\.account.name)
            == ["Alpha", "Mid", "Zeta"])
        // Same set, different input order, same result.
        #expect(CreditCardsSettingsView.sortedCards(cards.reversed(), today: today).map(\.account.name)
            == ["Alpha", "Mid", "Zeta"])
    }

    @Test func sortingAnEmptyListIsEmpty() {
        #expect(CreditCardsSettingsView.sortedCards([]).isEmpty)
    }

    @Test func statementDayOrdinalUsesRequestedLocale() {
        #expect(ScheduleDescription.ordinal(1, locale: Locale(identifier: "fr_FR")) == "1er")
        #expect(ScheduleDescription.ordinal(1, locale: Locale(identifier: "en_US")) == "1st")
    }

    @Test func dayOptionLabelAppendsLastDayOfMonthForDay31() {
        #expect(CreditCardsSettingsView.dayOptionLabel(1, locale: Locale(identifier: "en_US")) == "1st")
        #expect(CreditCardsSettingsView.dayOptionLabel(15, locale: Locale(identifier: "en_US")) == "15th")
        #expect(CreditCardsSettingsView.dayOptionLabel(30, locale: Locale(identifier: "en_US")) == "30th")
        #expect(CreditCardsSettingsView.dayOptionLabel(31, locale: Locale(identifier: "en_US")) == "31st (Last day of month)")
        #expect(CreditCardsSettingsView.dayOptionLabel(31, locale: Locale(identifier: "de_DE")) == "31. (Letzter Tag des Monats)")
        #expect(CreditCardsSettingsView.dayOptionLabel(31, locale: Locale(identifier: "fr_FR")) == "31e (Dernier jour du mois)")
    }

    @Test func cardsWithZeroBalanceSortAtTheEnd() {
        let today = DayDate(year: 2026, month: 2, day: 20)
        let soon = CreditCardCycle(statementDay: 15) // due in 10d
        let later = CreditCardCycle(statementDay: 25) // due in 20d

        let paidSoon = Account(id: "1", name: "Paid Soon", type: .credit, offBudget: false, closed: false, sortOrder: 0, balance: 0)
        let unpaidLater = Account(id: "2", name: "Unpaid Later", type: .credit, offBudget: false, closed: false, sortOrder: 0, balance: -5000)
        let unpaidSoon = Account(id: "3", name: "Unpaid Soon", type: .credit, offBudget: false, closed: false, sortOrder: 0, balance: -10000)
        let paidLater = Account(id: "4", name: "Paid Later", type: .credit, offBudget: false, closed: false, sortOrder: 0, balance: 0)

        let cards = [
            (account: paidSoon, cycle: soon),
            (account: unpaidLater, cycle: later),
            (account: unpaidSoon, cycle: soon),
            (account: paidLater, cycle: later),
        ]

        let sorted = CreditCardsSettingsView.sortedCards(cards, today: today)
        #expect(sorted.map(\.account.name) == ["Unpaid Soon", "Unpaid Later", "Paid Soon", "Paid Later"])
    }

    // MARK: - Urgency color

    @Test func urgencyColorSwitchesAtThreeAndSevenDays() {
        #expect(CreditCardCycleRow.urgencyColor(days: 0) == .red)
        #expect(CreditCardCycleRow.urgencyColor(days: 3) == .red)
        #expect(CreditCardCycleRow.urgencyColor(days: 4) == .orange)
        #expect(CreditCardCycleRow.urgencyColor(days: 7) == .orange)
        #expect(CreditCardCycleRow.urgencyColor(days: 8) == .yellow)
        #expect(CreditCardCycleRow.urgencyColor(days: 60) == .yellow)
    }

    // MARK: - Filters

    @Test func filterMatchesMissingFieldsCorrectly() {
        let complete = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: 9500,
            annualFeeRenewalDate: 20_260_315
        )
        let noAnnualFeeComplete = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: 0,
            annualFeeRenewalDate: 20_260_315
        )
        let noAnnualFeeWithoutRenewal = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: 0,
            annualFeeRenewalDate: nil
        )
        let missingLimit = CreditCardConfig(
            statementDay: 15,
            limit: nil,
            annualFee: 0,
            annualFeeRenewalDate: 20_260_315
        )
        let missingFee = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: nil,
            annualFeeRenewalDate: 20_260_315
        )
        let missingRenewal = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: 9500,
            annualFeeRenewalDate: nil
        )

        let cycle = CreditCardCycle(statementDay: 15)
        let cards = [
            (account: account("Complete"), cycle: cycle),
            (account: account("LTF"), cycle: cycle),
            (account: account("LTFNoRenewal"), cycle: cycle),
            (account: account("NoLimit"), cycle: cycle),
            (account: account("NoFeeSet"), cycle: cycle),
            (account: account("NoRenewal"), cycle: cycle),
        ]
        let configs: [String: CreditCardConfig] = [
            "Complete": complete,
            "LTF": noAnnualFeeComplete,
            "LTFNoRenewal": noAnnualFeeWithoutRenewal,
            "NoLimit": missingLimit,
            "NoFeeSet": missingFee,
            "NoRenewal": missingRenewal,
        ]

        #expect(CreditCardsSettingsView.filteredCards(cards, configs: configs, filter: .all).map(\.account.name)
            == ["Complete", "LTF", "LTFNoRenewal", "NoLimit", "NoFeeSet", "NoRenewal"])
        #expect(CreditCardsSettingsView.filteredCards(cards, configs: configs, filter: .anyMissing).map(\.account.name)
            == ["NoLimit", "NoFeeSet", "NoRenewal"])
        #expect(CreditCardsSettingsView.filteredCards(cards, configs: configs, filter: .missingLimit).map(\.account.name)
            == ["NoLimit"])
        #expect(CreditCardsSettingsView.filteredCards(cards, configs: configs, filter: .missingAnnualFee).map(\.account.name)
            == ["NoFeeSet"])
        #expect(CreditCardsSettingsView.filteredCards(cards, configs: configs, filter: .missingRenewalDate).map(\.account.name)
            == ["NoRenewal"])
    }

    @Test func clearedFilterStaysOnAllWhenAnotherCardMatches() {
        let cycle = CreditCardCycle(statementDay: 15)
        let cards = [(account: account("A"), cycle: cycle), (account: account("B"), cycle: cycle)]
        var configs = ["A": CreditCardConfig(statementDay: 15), "B": CreditCardConfig(statementDay: 15, limit: 1)]
        var selection = CreditCardsSettingsView.CardFilter.missingLimit
        func updateSelection() {
            selection = selection.resolved(in: CreditCardsSettingsView.availableFilterOptions(for: cards, configs: configs))
        }

        updateSelection()
        #expect(selection == .missingLimit)
        configs["A"]?.limit = 1
        updateSelection()
        #expect(selection == .all)
        configs["B"]?.limit = nil
        updateSelection()
        #expect(selection == .all)
    }

    @Test func availableFilterOptionsOmitsZeroCountFiltersAndHidesWhenAllComplete() {
        let complete = CreditCardConfig(
            statementDay: 15,
            limit: 500_000,
            annualFee: 0,
            annualFeeRenewalDate: 20_260_315
        )
        let missingLimit = CreditCardConfig(
            statementDay: 15,
            limit: nil,
            annualFee: 9500,
            annualFeeRenewalDate: 20_260_315
        )
        let cycle = CreditCardCycle(statementDay: 15)

        let allCompleteCards = [(account: account("Complete"), cycle: cycle)]
        let allCompleteOptions = CreditCardsSettingsView.availableFilterOptions(
            for: allCompleteCards,
            configs: ["Complete": complete]
        )
        #expect(allCompleteOptions.isEmpty)

        let mixedCards = [
            (account: account("Complete"), cycle: cycle),
            (account: account("NoLimit"), cycle: cycle),
        ]
        let mixedOptions = CreditCardsSettingsView.availableFilterOptions(
            for: mixedCards,
            configs: ["Complete": complete, "NoLimit": missingLimit]
        )
        #expect(mixedOptions.map(\.filter) == [.all, .anyMissing, .missingLimit])
        #expect(mixedOptions.map(\.count) == [2, 1, 1])
    }

    @Test func annualFeeFieldsSeparateNoFeeFromNotSet() {
        #expect(CreditCardEditorSheet.annualFeeFields(CreditCardConfig(statementDay: 15)).mode == .notSet)
        #expect(CreditCardEditorSheet.annualFeeFields(CreditCardConfig(statementDay: 15, annualFee: 0)).mode == .noFee)
        let paid = CreditCardEditorSheet.annualFeeFields(CreditCardConfig(statementDay: 15, annualFee: 9500))
        #expect(paid.mode == .amount)
        #expect(paid.text == "95.00")
    }

    @Test func limitTextTreatsZeroAsUnset() {
        #expect(CreditCardEditorSheet.limitText(CreditCardConfig(statementDay: 15, limit: 0)) == "")
        #expect(CreditCardEditorSheet.limitText(CreditCardConfig(statementDay: 15, limit: nil)) == "")
        #expect(CreditCardEditorSheet.limitText(CreditCardConfig(statementDay: 15, limit: 250_000)) == "2500.00")
    }

    @Test func renewalDateDecodesStoredDayDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let config = CreditCardConfig(statementDay: 15, annualFeeRenewalDate: 20_260_315)
        let decoded = CreditCardEditorSheet.renewalDate(config, calendar: calendar)
        #expect(decoded.map { calendar.dateComponents([.year, .month, .day], from: $0) }
            == DateComponents(year: 2026, month: 3, day: 15))
        #expect(CreditCardEditorSheet.renewalDate(CreditCardConfig(statementDay: 15), calendar: calendar) == nil)
    }
}
