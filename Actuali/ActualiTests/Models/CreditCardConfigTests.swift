import Foundation
import Testing
@testable import Actuali

struct CreditCardConfigTests {
    @Test func encodesAndDecodesJSON() throws {
        let config = CreditCardConfig(
            statementDay: 18,
            dueOffsetDays: 25,
            limit: 500_000
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CreditCardConfig.self, from: data)

        #expect(decoded.statementDay == 18)
        #expect(decoded.dueOffsetDays == 25)
        #expect(decoded.limit == 500_000)
    }

    @Test func decodesWithDefaultDueOffsetAndNoLimit() throws {
        let json = """
        {
            "statementDay": 15
        }
        """

        let data = try #require(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(CreditCardConfig.self, from: data)
        #expect(decoded.statementDay == 15)
        #expect(decoded.dueOffsetDays == CreditCardCycle.defaultDueOffsetDays)
        #expect(decoded.dueDay == nil)
        #expect(decoded.paymentDue == .daysAfter(CreditCardCycle.defaultDueOffsetDays))
        #expect(decoded.limit == nil)
    }

    @Test func encodesAndDecodesJSONWithDueDay() throws {
        let config = CreditCardConfig(
            statementDay: 15,
            dueOffsetDays: CreditCardCycle.defaultDueOffsetDays,
            dueDay: 1,
            limit: nil
        )

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(CreditCardConfig.self, from: data)

        #expect(decoded.statementDay == 15)
        #expect(decoded.dueDay == 1)
        #expect(decoded.paymentDue == .dayOfMonth(1))
        #expect(decoded.limit == nil)
        #expect(decoded.annualFee == nil)
        #expect(decoded.annualFeeRenewalDate == nil)
        #expect(decoded.annualFeeScheduleId == nil)
    }

    @Test func encodesAndDecodesAnnualFeeNoFeeAndSchedule() throws {
        let ltf = CreditCardConfig(
            statementDay: 10,
            annualFee: 0,
            annualFeeRenewalDate: 20_260_115
        )
        let ltfDecoded = try JSONDecoder().decode(CreditCardConfig.self, from: JSONEncoder().encode(ltf))
        #expect(ltfDecoded.annualFee == 0)
        #expect(ltfDecoded.isNoAnnualFee == true)
        #expect(ltfDecoded.annualFeeRenewalDate == 20_260_115)

        let paid = CreditCardConfig(
            statementDay: 10,
            annualFee: 9500,
            annualFeeRenewalDate: 20_260_115,
            annualFeeScheduleId: "sch-1"
        )
        let paidDecoded = try JSONDecoder().decode(CreditCardConfig.self, from: JSONEncoder().encode(paid))
        #expect(paidDecoded.annualFee == 9500)
        #expect(paidDecoded.isNoAnnualFee == false)
        #expect(paidDecoded.annualFeeScheduleId == "sch-1")
    }
}
