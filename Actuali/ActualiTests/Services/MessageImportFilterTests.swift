import Foundation
import Testing
@testable import Actuali

struct MessageImportFilterTests {
    @Test func classifiesRealAndNoiseMessagesWithDefaultPresets() throws {
        let suiteName = "MessageImportPresetsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = MessageImportFilterSettings(defaults: defaults)
        #expect(settings.excludeTerms == MessageImportFilterSettings.defaultExcludeTerms)

        #expect(MessageImportFilter.skipReason(for: "Card ending 4321: $18.50 at Starbucks", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "INR 1,200.00 debited from A/c XX1234. Avl bal INR 9,000.00. Do not share OTP.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "ALERT: INR 150.00 charged on card 4321. Available credit limit Rs 50,000.00", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "Rs 500.00 spent at Store. Never share OTP.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "Auto-debit of Rs 999.00 on 15 Jan. Avl bal Rs 10,000", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "Rs 1,200.00 paid to HDFC Card. Next payment due on 15 Feb.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "Payment of $250.00 received. Minimum due is now $0.00.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "Rs 5,000 paid to SBI Card. Reminder: enable autopay.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "$40.00 spent at Target. Never share your security code.", settings: settings) == nil)
        #expect(MessageImportFilter.skipReason(for: "$40.00 spent at Target. We will never ask for your verification code.", settings: settings) == nil)

        #expect(MessageImportFilter.skipReason(for: "Your OTP is 482910", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "OTP: 482910 for Rs 500 at Amazon", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "482910 is your verification code", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Your txn of Rs 500 at Amazon failed", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Card declined for $25.00 at Cafe", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Your bill is due: Rs 5,000.00 on 15 Jan", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Your statement is ready. Total due Rs 12,450.00", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Credit limit increased to Rs 2,00,000 on card XX1234", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "Pre-approved loan of Rs 5,00,000 available now", settings: settings) == .excludedTerm)
        #expect(MessageImportFilter.skipReason(for: "123456", settings: settings) == .notTransaction)
        #expect(MessageImportFilter.skipReason(for: "ok see you at 5", settings: settings) == .notTransaction)

        // Clearing the exclude list persists empty and does not restore defaults.
        settings.excludeTerms = []
        #expect(settings.excludeTerms.isEmpty)
        #expect(MessageImportFilter.skipReason(for: "Your txn of Rs 500 at Amazon failed", settings: settings) == nil)
    }

    @Test func normalizesFilterTerms() {
        let normalized = MessageImportFilterSettings.normalize(["  INR ", "", "inr", "   ", "HDFC", "hdfc  "])
        #expect(normalized == ["INR", "HDFC"])
    }

    @Test func appliesExcludeIncludeAndAmountPrecedence() throws {
        let suiteName = "MessageImportFilterTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = MessageImportFilterSettings(defaults: defaults)
        settings.includeTerms = ["INR", "Card"]
        settings.excludeTerms = ["reward points"]

        // Exclude always wins even when include term matches.
        #expect(
            MessageImportFilter.skipReason(
                for: "INR 500.00 reward points redeemed on Card XX1234",
                settings: settings
            ) == .excludedTerm
        )
        // Non-empty include acts as an allowlist.
        #expect(
            MessageImportFilter.skipReason(
                for: "Paid $12.50 at Cafe",
                settings: settings
            ) == .missingIncludeTerm
        )
        // Matching include still requires a currency-marked amount.
        #expect(
            MessageImportFilter.skipReason(
                for: "Card alert: login from new device",
                settings: settings
            ) == .notTransaction
        )
        // Matching include and clean transaction passes.
        #expect(
            MessageImportFilter.skipReason(
                for: "INR 500.00 debited from A/c XX9876 to SWIGGY",
                settings: settings
            ) == nil
        )
        // Empty include allows all messages through to the amount check.
        settings.includeTerms = []
        #expect(
            MessageImportFilter.skipReason(
                for: "Paid $12.50 at Cafe",
                settings: settings
            ) == nil
        )
    }
}
