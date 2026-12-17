import Testing
@testable import Actuali

struct SubscriptionsReportViewTests {
    private func named(_ name: String, scheduled: Bool) throws -> SubscriptionCandidate {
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

    @Test func onlyUnscheduledPayeesGoToAI() throws {
        let candidates = try [named("Rent", scheduled: true), named("Gym", scheduled: false),
                              named("", scheduled: false), named("City Water", scheduled: false)]
        #expect(SubscriptionsReportView.unscheduledPayeeNames(candidates) == ["City Water", "Gym"])
    }

    @Test func possibleChargesAreUnscheduledMatches() throws {
        let rent = try named("Rent", scheduled: true), gym = try named("Gym", scheduled: false)
        let water = try named("City Water", scheduled: false)
        #expect(SubscriptionsReportView.possible([rent, gym, water], matching: nil).isEmpty)
        let possible = SubscriptionsReportView.possible([rent, gym, water], matching: ["Rent", "Gym"])
        #expect(possible.map(\.id) == [gym.id])
    }

    @Test func listedChargesAreScheduledOnes() throws {
        let rent = try named("Rent", scheduled: true), gym = try named("Gym", scheduled: false)
        #expect(SubscriptionsReportView.listed([rent, gym]).map(\.id) == [rent.id])
        #expect(SubscriptionsReportView.possible([rent, gym], matching: ["Rent", "Gym"]).map(\.id) == [gym.id])
    }

    @Test func everyChargeIsListedOnce() throws {
        let rent = try named("Rent", scheduled: true), gym = try named("Gym", scheduled: false)
        let cafe = try named("Corner Cafe", scheduled: false), all = [rent, gym, cafe]
        #expect(SubscriptionsReportView.others(all, matching: nil).map(\.id) == [gym.id, cafe.id])
        for names: Set<String>? in [nil, [], ["Gym"], ["Rent", "Gym", "Corner Cafe"]] {
            let sections = [SubscriptionsReportView.possible(all, matching: names), SubscriptionsReportView.listed(all),
                            SubscriptionsReportView.others(all, matching: names)].flatMap { $0.map(\.id) }
            #expect(sections.sorted() == all.map(\.id).sorted())
        }
    }
}
