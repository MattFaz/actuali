import Foundation
import Testing
import UserNotifications
@testable import Actuali

@MainActor
struct CreditCardDueNotifierTests {
    private func makeDefaults(enabled: Bool) -> CreditCardNotificationSettings {
        let name = "CreditCardDueNotifierTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let settings = CreditCardNotificationSettings(defaults: defaults)
        settings.isEnabled = enabled
        return settings
    }

    private func account(id: String, name: String, balance: Int, closed: Bool = false) -> Account {
        Account(id: id, name: name, type: .credit, offBudget: false, closed: closed, sortOrder: 0, balance: balance)
    }

    private func fixedCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    @Test func systemPermissionCheckReturnsToMainActor() async {
        let center: any NotificationPosting = UNUserNotificationCenter.current()
        await Self.assertCallerActorIsRestored(by: center)
    }

    /// Keep the caller's isolation without an explicit MainActor hop in the
    /// test body, and keep the runtime check active in optimized builds.
    private nonisolated(nonsending) static func assertCallerActorIsRestored(by center: any NotificationPosting) async {
        _ = await center.authorizationStatus()
        MainActor.preconditionIsolated()
        // Provisional authorization exercises the real Objective-C witness
        // without presenting a permission prompt in unattended CI.
        _ = try? await center.requestAuthorization(options: [.provisional])
        MainActor.preconditionIsolated()
    }

    @Test func directSystemPermissionRequestReturnsToMainActor() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.provisional])
        MainActor.preconditionIsolated()
    }

    @Test func unchangedInputsSkipSchedulingButChangesStillSchedule() async {
        let notifier = CreditCardDueNotifier()
        let center = FakeCreditCardNotificationCenter()
        center.status = .authorized
        let settings = makeDefaults(enabled: true)
        let calendar = fixedCalendar()
        let now = calendar.date(from: DateComponents(year: 2026, month: 2, day: 20, hour: 8))!
        var card = account(id: "card1", name: "Visa", balance: -5000)
        let cycles = ["card1": CreditCardCycle(statementDay: 15)]
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.added.count == 4)
        let removals = center.removedIdentifiers
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now.addingTimeInterval(60), calendar: calendar)
        #expect(center.added.count == 4)
        #expect(center.removedIdentifiers == removals)
        #expect(center.authorizationRequests == 0)

        card.balance = -6000
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.added.count == 8)
        #expect(center.added.last?.content.body.contains("60.00") == true)
        #expect(center.authorizationRequests == 0)
        settings.isEnabled = false
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.removedIdentifiers.count == 4)
        #expect(center.authorizationRequests == 0)
    }

    @Test func dateTimeAndPermissionsInvalidateNotificationCache() async {
        let notifier = CreditCardDueNotifier()
        let center = FakeCreditCardNotificationCenter()
        let settings = makeDefaults(enabled: true)
        let calendar = fixedCalendar()
        // The seven-day reminder fires today at 9am.
        let now = calendar.date(from: DateComponents(year: 2026, month: 2, day: 23, hour: 8))!
        let card = account(id: "card1", name: "Visa", balance: -5000)
        let cycles = ["card1": CreditCardCycle(statementDay: 15)]
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.added.count == 4)
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now.addingTimeInterval(3600), calendar: calendar)
        #expect(center.added.count == 7)
        #expect(center.removedIdentifiers.count == 1)
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now.addingTimeInterval(86400), calendar: calendar)
        #expect(center.added.count == 10)
        center.status = .denied
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now.addingTimeInterval(86400), calendar: calendar)
        #expect(center.added.count == 10)
        center.status = .authorized
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now.addingTimeInterval(86400), calendar: calendar)
        #expect(center.added.count == 13)
        #expect(center.authorizationRequests == 1)
        // Deleted accounts must lose their pending reminders too.
        await notifier.scheduleNotifications(accounts: [], cycles: [:], currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.removedIdentifiers.suffix(4) == [7, 5, 3, 1].map {
            CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: $0)
        })
    }

    @Test func failedSchedulingIsRetriedWithoutRequestingAuthorizationAgain() async {
        let notifier = CreditCardDueNotifier()
        let center = FakeCreditCardNotificationCenter()
        let settings = makeDefaults(enabled: true)
        let calendar = fixedCalendar()
        let now = calendar.date(from: DateComponents(year: 2026, month: 2, day: 20, hour: 8))!
        let card = account(id: "card1", name: "Visa", balance: -5000)
        let cycles = ["card1": CreditCardCycle(statementDay: 15)]
        center.failAdds = true
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.added.isEmpty)
        center.failAdds = false
        await notifier.scheduleNotifications(accounts: [card], cycles: cycles, currencyCode: "USD",
                                             settings: settings, center: center, now: now, calendar: calendar)
        #expect(center.added.count == 4)
        #expect(center.authorizationRequests == 1)
    }

    @Test func disabledSettingRemovesPendingNotificationsAndSchedulesNothing() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -5000)
        let cycle = CreditCardCycle(statementDay: 15)

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            currencyCode: "USD",
            settings: makeDefaults(enabled: false),
            center: center
        )

        #expect(center.authorizationRequested == false)
        #expect(center.added.isEmpty)
        let expectedRemoved = [7, 5, 3, 1].map { CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: $0) }
        #expect(center.removedIdentifiers == expectedRemoved)
    }

    @Test func paidCardSchedulesNothingAndCancelsPending() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: 0)
        let cycle = CreditCardCycle(statementDay: 15)

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center
        )

        #expect(center.authorizationRequested == true)
        // iOS prompts once, so every request must carry .badge (GH #781).
        #expect(center.requestedOptions == [[.alert, .sound, .badge]])
        #expect(center.added.isEmpty)
        let expectedCancelled = [7, 5, 3, 1].map { CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: $0) }
        #expect(center.removedIdentifiers == expectedCancelled)
    }

    @Test func unpaidCardSchedulesRemindersForFutureOffsets() async {
        let cal = fixedCalendar()
        // Feb 20, 2026 at 08:00 UTC.
        // Cycle statement day 15, default 15d offset -> Statement Feb 15, due Mar 2, 2026.
        // Reminder dates:
        // 7d before: Feb 23 (future -> scheduled)
        // 5d before: Feb 25 (future -> scheduled)
        // 3d before: Feb 27 (future -> scheduled)
        // 1d before: Mar 1  (future -> scheduled)
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 20, hour: 8, minute: 0))!
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -7500)
        let cycle = CreditCardCycle(statementDay: 15)

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        #expect(center.authorizationRequested == true)
        #expect(center.added.count == 4)

        let identifiers = Set(center.added.map(\.identifier))
        #expect(identifiers.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 7)))
        #expect(identifiers.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 5)))
        #expect(identifiers.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 3)))
        #expect(identifiers.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 1)))

        // Verify content
        let request1d = center.added.first(where: { $0.identifier.hasSuffix(".1d") })!
        #expect(request1d.content.title == "Visa payment due tomorrow")
        #expect(request1d.content.body.contains("75.00"))
        #expect(request1d.content.body.contains("Current balance"))
        #expect(request1d.content.userInfo[CreditCardDueNotifier.accountIdKey] as? String == "card1")
        #expect(request1d.content.categoryIdentifier == CreditCardDueNotifier.categoryIdentifier)

        let request7d = center.added.first(where: { $0.identifier.hasSuffix(".7d") })!
        #expect(request7d.content.title == "Visa payment due in 7 days")
    }

    @Test func pastReminderDatesAreSkipped() async {
        let cal = fixedCalendar()
        // Feb 26, 2026 at 10:00 UTC.
        // Due date is Mar 2, 2026.
        // 7d before is Feb 23 09:00 -> in the past (skipped).
        // 5d before is Feb 25 09:00 -> in the past (skipped).
        // 3d before is Feb 27 09:00 -> future (scheduled).
        // 1d before is Mar 1 09:00 -> future (scheduled).
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 26, hour: 10, minute: 0))!
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -5000)
        let cycle = CreditCardCycle(statementDay: 15)

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        let scheduledOffsets = center.added.map(\.identifier)
        #expect(scheduledOffsets.count == 2)
        #expect(scheduledOffsets.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 3)))
        #expect(scheduledOffsets.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 1)))
        let removedOffsets = Set(center.removedIdentifiers)
        #expect(removedOffsets.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 7)))
        #expect(removedOffsets.contains(CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: 5)))
    }

    @Test func cardWithoutCycleCancelsPendingNotifications() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -5000)

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card], cycles: [:], currencyCode: "USD",
            settings: makeDefaults(enabled: true), center: center
        )

        let expected = [7, 5, 3, 1].map {
            CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: $0)
        }
        #expect(center.removedIdentifiers == expected)
    }

    @Test func paidStatementWithOngoingSpendSchedulesNothing() async {
        let center = FakeCreditCardNotificationCenter()
        // Card balance is -$200.00 (-20000), but statement was fully paid
        let card = account(id: "card1", name: "Visa", balance: -20000)
        let cycle = CreditCardCycle(statementDay: 15)
        let statementDue = CreditCardCycle.StatementDue(
            statementBalance: 50000,
            paymentsSince: 50000,
            pendingPaymentsSince: 0,
            remainingDue: 0,
            dueDate: cycle.upcomingDueDate()
        )

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            statementDues: ["card1": [statementDue]],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center
        )

        #expect(center.authorizationRequested == true)
        #expect(center.added.isEmpty)
        let expectedRemoved = [7, 5, 3, 1].map { CreditCardDueNotifier.requestIdentifier(accountId: "card1", offsetDays: $0) }
        #expect(center.removedIdentifiers == expectedRemoved)
    }

    @Test func unpaidStatementIncludesStatementDueInNotificationBody() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -70000)
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))
        let statementDue = CreditCardCycle.StatementDue(
            statementBalance: 50000,
            paymentsSince: 0,
            pendingPaymentsSince: 0,
            remainingDue: 50000,
            dueDate: DayDate(year: 2026, month: 3, day: 2)
        )

        let cal = fixedCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 25, hour: 8, minute: 0))!

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            statementDues: ["card1": [statementDue]],
            currencyCode: "USD",
            narrowSymbol: true,
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        #expect(!center.added.isEmpty)
        let body = center.added.first?.content.body ?? ""
        let expectedAmount = CurrencyAmountFormat.string(
            cents: 50000, currencyCode: "USD", narrowSymbol: true
        )
        #expect(body.contains(expectedAmount))
    }

    @Test func paidEarlierStatementSchedulesNextUnpaidStatement() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: -50000)
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(45))
        let dues = [
            CreditCardCycle.StatementDue(
                statementBalance: 50000,
                paymentsSince: 50000,
                pendingPaymentsSince: 0,
                remainingDue: 0,
                dueDate: DayDate(year: 2026, month: 3, day: 1)
            ),
            CreditCardCycle.StatementDue(
                statementBalance: 30000,
                paymentsSince: 0,
                pendingPaymentsSince: 0,
                remainingDue: 30000,
                dueDate: DayDate(year: 2026, month: 4, day: 1)
            ),
        ]
        let cal = fixedCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 20, hour: 8))!

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            statementDues: ["card1": dues],
            currencyCode: "USD",
            narrowSymbol: true,
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        #expect(center.added.count == 4)
        let expectedAmount = CurrencyAmountFormat.string(
            cents: 30000, currencyCode: "USD", narrowSymbol: true
        )
        #expect(center.added.first?.content.body.contains(expectedAmount) == true)
        let firstTrigger = center.added.first?.trigger as? UNCalendarNotificationTrigger
        #expect(firstTrigger?.dateComponents.month == 3)
        #expect(firstTrigger?.dateComponents.day == 25)
    }

    @Test func pendingStatementPaymentCancelsRemindersAndSchedulesNothing() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Visa", balance: 0)
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))
        let dues = [
            CreditCardCycle.StatementDue(
                statementBalance: 50000,
                paymentsSince: 0,
                pendingPaymentsSince: 50000,
                remainingDue: 50000,
                dueDate: DayDate(year: 2026, month: 3, day: 2)
            ),
        ]
        let cal = fixedCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 20, hour: 8))!

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            statementDues: ["card1": dues],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        #expect(center.added.isEmpty)
        #expect(center.removedIdentifiers.count == 4)
    }

    @Test func schedulesAnnualFeeAndAnniversaryRenewalReminders() async {
        let center = FakeCreditCardNotificationCenter()
        let card = account(id: "card1", name: "Sapphire", balance: 0)
        let cycle = CreditCardCycle(statementDay: 15, paymentDue: .daysAfter(15))
        let config = CreditCardConfig(statementDay: 15, annualFee: 9500, annualFeeRenewalDate: 20_260_320)
        let cal = fixedCalendar()
        let now = cal.date(from: DateComponents(year: 2026, month: 2, day: 1, hour: 8))!

        await CreditCardDueNotifier().scheduleNotifications(
            accounts: [card],
            cycles: ["card1": cycle],
            configs: ["card1": config],
            statementDues: ["card1": []],
            currencyCode: "USD",
            settings: makeDefaults(enabled: true),
            center: center,
            now: now,
            calendar: cal
        )

        #expect(center.added.count == 2)
        let ids = Set(center.added.map(\.identifier))
        #expect(ids == [
            CreditCardDueNotifier.renewalRequestIdentifier(accountId: "card1", offsetDays: 30),
            CreditCardDueNotifier.renewalRequestIdentifier(accountId: "card1", offsetDays: 7),
        ])
    }
}

private final class FakeCreditCardNotificationCenter: NotificationPosting, @unchecked Sendable {
    var authorizationRequested = false
    var authorizationRequests = 0
    var requestedOptions: [UNAuthorizationOptions] = []
    var failAdds = false
    var status: UNAuthorizationStatus = .notDetermined
    var added: [UNNotificationRequest] = []
    var removedIdentifiers: [String] = []

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        authorizationRequested = true
        authorizationRequests += 1
        requestedOptions.append(options)
        status = .authorized
        return true
    }

    func add(_ request: UNNotificationRequest) async throws {
        if failAdds {
            throw CocoaError(.fileWriteUnknown)
        }
        added.append(request)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        removedIdentifiers.append(contentsOf: identifiers)
    }
}
