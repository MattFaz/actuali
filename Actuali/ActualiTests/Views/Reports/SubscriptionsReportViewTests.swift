import Testing
@testable import Actuali

struct SubscriptionsReportViewTests {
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
}
