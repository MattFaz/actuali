import Foundation

/// Synced configuration for a credit card account, persisted in Actual's `preferences` table.
/// Stored under the key `actuali:credit_card:<accountId>` as a JSON string.
struct CreditCardConfig: Codable, Equatable, Hashable, Sendable {
    var statementDay: Int
    var dueOffsetDays: Int = CreditCardCycle.defaultDueOffsetDays
    var dueDay: Int? = nil
    var limit: Int? = nil
    /// Annual fee in cents: `nil` = not set, `0` = No Annual Fee (LTF), `> 0` = annual fee amount.
    var annualFee: Int? = nil
    /// Card anniversary / annual fee renewal date (`YYYYMMDD`).
    var annualFeeRenewalDate: Int? = nil
    /// Linked yearly schedule ID when "Add to Scheduled Transactions" is enabled.
    var annualFeeScheduleId: String? = nil
}

extension CreditCardConfig {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statementDay = try container.decode(Int.self, forKey: .statementDay)
        dueOffsetDays = try container.decodeIfPresent(Int.self, forKey: .dueOffsetDays) ?? CreditCardCycle.defaultDueOffsetDays
        dueDay = try container.decodeIfPresent(Int.self, forKey: .dueDay)
        if let dueDay, !(1...31).contains(dueDay) {
            throw DecodingError.dataCorruptedError(forKey: .dueDay, in: container, debugDescription: "dueDay must be between 1 and 31")
        }
        limit = try container.decodeIfPresent(Int.self, forKey: .limit)
        annualFee = try container.decodeIfPresent(Int.self, forKey: .annualFee)
        if let annualFee, annualFee < 0 {
            throw DecodingError.dataCorruptedError(forKey: .annualFee, in: container, debugDescription: "annualFee must be non-negative")
        }
        annualFeeRenewalDate = try container.decodeIfPresent(Int.self, forKey: .annualFeeRenewalDate)
        if let annualFeeRenewalDate, DayDate(yyyymmdd: annualFeeRenewalDate) == nil {
            throw DecodingError.dataCorruptedError(forKey: .annualFeeRenewalDate, in: container, debugDescription: "annualFeeRenewalDate must be a valid YYYYMMDD date")
        }
        annualFeeScheduleId = try container.decodeIfPresent(String.self, forKey: .annualFeeScheduleId)
    }

    var isNoAnnualFee: Bool {
        annualFee == 0
    }

    var paymentDue: CreditCardCycle.PaymentDue {
        if let dueDay {
            return .dayOfMonth(dueDay)
        }
        return .daysAfter(dueOffsetDays)
    }
}
