import Foundation
import Testing
@testable import Actuali

struct TransactionTextParserTests {
    // MARK: - Deterministic Fallback Parser Tests

    @Test func parsesIndianUPIMessage() {
        let text = "A/c XX9876 debited by Rs.500.00 on 20-08-26 to SWIGGY via UPI"
        let result = TransactionTextParser.parseWithFallback(text)
        #expect(result.amount == 500.00)
        #expect(result.sourceCurrencyCode == nil)
        #expect(result.cardHint == "9876")
        #expect(result.isIncome == false)
        #expect(result.payee == "SWIGGY")
    }

    @Test func parsesUSCreditCardMessage() {
        let text = "Card ending 4321: $18.50 at Starbucks"
        let result = TransactionTextParser.parseWithFallback(text)
        #expect(result.amount == 18.50)
        #expect(result.sourceCurrencyCode == nil)
        #expect(result.cardHint == "4321")
        #expect(result.isIncome == false)
        #expect(result.payee == "Starbucks")
    }

    @Test func parsesWalletDebitMessage() {
        let text = "Rs. 250.00 spent from Sample  Meal wallet, card no.xx1234 on 01-01-2026 12:00:00 at Sample Diner . Avl bal Rs.5000.00. Not you call 18000000000"
        let result = TransactionTextParser.parseWithFallback(text)
        #expect(result.amount == 250.00)
        #expect(result.cardHint == "1234")
        #expect(result.isIncome == false)
        #expect(result.payee == "Sample Diner")
    }

    @Test func parsesCardAlertMessageWithLimitAndBalance() {
        let text = "ALERT: INR 150.00 is spent on your SampleCard ending 4321 at Quick-mart Payments on 01-01-2026. Available credit limit is Rs 100,000.00, Current outstanding is Rs 150.00. Not you?  Call 18000000 (toll-free)"
        let result = TransactionTextParser.parseWithFallback(text)
        #expect(result.amount == 150.00)
        #expect(result.sourceCurrencyCode == "INR")
        #expect(result.cardHint == "4321")
        #expect(result.isIncome == false)
        #expect(result.payee == "Quick-mart Payments")
    }

    @Test func doesNotTreatCardSuffixAsAmountBeforeCurrencyCode() {
        let text = "Card ending 4321: USD 25.50 at Store"
        #expect(TransactionTextParser.parseWithFallback(text).amount == 25.50)
    }

    @Test func doesNotTreatDateAsAmountBeforeCurrencyCode() {
        let text = "Purchase on 01-01-2026: USD 25.50 at Store"
        #expect(TransactionTextParser.parseWithFallback(text).amount == 25.50)
    }

    @Test func doesNotUseFundingWalletAsPayee() {
        let withoutMerchant = "Rs.500.00 paid from Sample Meal wallet on 01-01-2026"
        #expect(TransactionTextParser.parseWithFallback(withoutMerchant).payee == nil)

        let recognizedWallet = "INR 500.00 paid from Amazon Pay Balance on 01-01-2026"
        #expect(TransactionTextParser.parseWithFallback(recognizedWallet).payee == nil)

        let withMerchant = "Rs.500.00 paid from Sample Meal wallet at Coffee Shop on 01-01-2026"
        #expect(TransactionTextParser.parseWithFallback(withMerchant).payee == "Coffee Shop")
    }

    @Test func doesNotIncludeBareTrailingDateInMerchant() {
        let text = "Paid $18.50 to Amazon 12-01-2026"
        #expect(TransactionTextParser.parseWithFallback(text).payee == "Amazon")
    }

    @Test func parsesNumericHyphenatedMerchant() {
        let text = "Paid $4.50 at 7-Eleven"
        #expect(TransactionTextParser.parseWithFallback(text).payee == "7-Eleven")
    }

    @Test func parsesRefundAsIncomeAndDoesNotCaptureCardAsMerchant() {
        let text = "Refund of $25.00 from Amazon credited to card 5555"
        let result = TransactionTextParser.parseWithFallback(text)
        #expect(result.amount == 25.0)
        #expect(result.isIncome == true)
        #expect(result.cardHint == "5555")
        // "card 5555" must NOT be extracted as payee
        #expect(result.payee != "card 5555")
    }

    @Test func emptyTextReturnsNils() {
        let result = TransactionTextParser.parseWithFallback("")
        #expect(result.amount == nil)
        #expect(result.payee == nil)
        #expect(result.cardHint == nil)
    }

    @Test func toPendingImportPreservesFields() {
        let text = "Paid $10 at Coffee Shop using card ending 1234"
        let parsed = TransactionTextParser.parseWithFallback(text)
        let pending = parsed.toPendingImport()
        #expect(pending.rawText == text)
        #expect(pending.cardHint == "1234")
        #expect(pending.amount == 10.0)
        #expect(pending.sourceCurrencyCode == nil)
    }

    @Test func preservesConfidentSourceCurrency() {
        let parsed = TransactionTextParser.parseWithFallback("Paid EUR 100.00 at Bakery")
        #expect(parsed.sourceCurrencyCode == "EUR")
        #expect(parsed.toPendingImport().sourceCurrencyCode == "EUR")
    }

    @Test func preservesExplicitIndianCurrencyCode() {
        #expect(TransactionTextParser.parseWithFallback("Paid INR 100 at Store").sourceCurrencyCode == "INR")
    }

    @Test func preservesAdditionalExplicitIsoCurrencyCodes() {
        #expect(TransactionTextParser.parseWithFallback("Paid CAD 100 at Store").sourceCurrencyCode == "CAD")
        #expect(TransactionTextParser.parseWithFallback("Paid AUD 100 at Store").sourceCurrencyCode == "AUD")
        #expect(TransactionTextParser.parseWithFallback("Paid JPY 100 at Store").sourceCurrencyCode == "JPY")
        #expect(TransactionTextParser.parseWithFallback("Paid CHF 100 at Store").sourceCurrencyCode == "CHF")
    }

    @Test func extractsAmountAdjacentToAnyExplicitIsoCurrencyCode() {
        let leading = TransactionTextParser.parseWithFallback(
            "Card ending 4321 was charged (CAD): 25.50 at Store"
        )
        let trailing = TransactionTextParser.parseWithFallback(
            "Card ending 4321 was charged 19.75 CHF at Store"
        )

        #expect(leading.amount == 25.50)
        #expect(leading.sourceCurrencyCode == "CAD")
        #expect(trailing.amount == 19.75)
        #expect(trailing.sourceCurrencyCode == "CHF")
    }

    @Test func requiresUppercaseExplicitIsoCurrencyCode() {
        #expect(TransactionTextParser.parseWithFallback("Paid cad 100 at Store").sourceCurrencyCode == nil)
    }

    @Test func doesNotTreatTitleCaseProseAsLeadingCurrencyCode() {
        let parsed = TransactionTextParser.parseWithFallback("Try 100 at Store")
        #expect(parsed.sourceCurrencyCode == nil)
        #expect(parsed.amount == 100)
        #expect(parsed.payee == "Store")
        #expect(parsed.rawText == "Try 100 at Store")
    }

    @Test func acceptsUppercaseTurkishLiraInLeadingPosition() {
        #expect(TransactionTextParser.parseWithFallback("TRY 100 at Store").sourceCurrencyCode == "TRY")
    }

    @Test func acceptsTurkishLiraInTrailingPosition() {
        #expect(TransactionTextParser.parseWithFallback("100 TRY at Store").sourceCurrencyCode == "TRY")
    }

    @Test func rejectsLowercaseCurrencyCodeInTrailingPosition() {
        #expect(TransactionTextParser.parseWithFallback("100 try at Store").sourceCurrencyCode == nil)
    }

    @Test func doesNotTreatTitleCaseProseAsTrailingCurrencyCode() {
        #expect(TransactionTextParser.parseWithFallback("100 Try at Store").sourceCurrencyCode == nil)
    }

    @Test func acceptsPunctuationAroundExplicitCurrencyCode() {
        #expect(TransactionTextParser.parseWithFallback("Paid (CAD): 100 at Store").sourceCurrencyCode == "CAD")
        #expect(TransactionTextParser.parseWithFallback("Paid 100, CAD. at Store").sourceCurrencyCode == "CAD")
    }

    @Test func rejectsUnknownCurrencyCode() {
        #expect(TransactionTextParser.parseWithFallback("Paid XYZ 100 at Store").sourceCurrencyCode == nil)
    }

    @Test func doesNotTreatThreeLetterProseAsCurrency() {
        #expect(TransactionTextParser.parseWithFallback("Paid the 100 at Store").sourceCurrencyCode == nil)
    }

    @Test func toPendingImportPreservesOriginBudgetId() {
        let pending = TransactionTextParser.parseWithFallback("Paid $10 at Coffee")
            .toPendingImport(originBudgetId: "budget-a")

        #expect(pending.originBudgetId == "budget-a")
    }

    @Test func resolvesCardHintOverridingHallucinatedDigits() {
        let text = "Rs 1,234.00 spent on Sample Bank Card XX6419 on 01-01-2026 at Coffee Shop."
        // LLM returned transposed "1964"; resolveCardHint must pick "6419" from the text
        let hint = TransactionTextParser.resolveCardHint("1964", in: text)
        #expect(hint == "6419")
    }

    @Test func resolvesCardHintAcceptingGroundedCandidateWhenRegexMisses() {
        let text = "Transaction approved on device 9988 for purchase"
        let hint = TransactionTextParser.resolveCardHint("9988", in: text)
        #expect(hint == "9988")
    }

    @Test func rejectsHallucinatedCardHintNotInText() {
        let text = "Paid $15 at Store"
        let hint = TransactionTextParser.resolveCardHint("1234", in: text)
        #expect(hint == nil)
    }

    @Test func parsesAccountKeywordCardHint() {
        let text = "Account ending 1234 charged USD 20.00 at Store"
        #expect(TransactionTextParser.parseWithFallback(text).cardHint == "1234")
    }

    @Test func doesNotTreatReferenceNumberAsCardHint() {
        let text = "Rs 500 spent on card. Ref no 987654321. A/C XX6419 on 01-01-2026"
        #expect(TransactionTextParser.parseWithFallback(text).cardHint == "6419")
    }

    @Test func doesNotTreatBalanceOrAmountAsCardHint() {
        let balance = "Account balance 1234.56. Card XX6419 debited USD 20 at Coffee Shop"
        #expect(TransactionTextParser.parseWithFallback(balance).cardHint == "6419")

        let amount = "Card txn of Rs.2500.00 at Amazon on 12-01-26 using Card XX6419"
        #expect(TransactionTextParser.parseWithFallback(amount).cardHint == "6419")
    }

    @Test func parsesCardHintAfterFillerWords() {
        #expect(TransactionTextParser.parseWithFallback("Card ending with 1234 used").cardHint == "1234")
        #expect(TransactionTextParser.parseWithFallback("Account number 4321 debited").cardHint == "4321")
    }

    @Test func keepsGroundedModelCardHintOverRegex() {
        // The regex takes the first keyword match (1111); the model's answer is in the text, so it wins.
        let text = "Card XX1111 was replaced. Rs 500 charged on card XX6419"
        #expect(TransactionTextParser.resolveCardHint("6419", in: text) == "6419")
    }

    @Test func keepsGroundedNonNumericCardHint() {
        // Mapping keywords are free text, so a bank name the text contains still routes.
        let text = "HSBC: Rs 500 spent at Store"
        #expect(TransactionTextParser.resolveCardHint("HSBC", in: text) == "HSBC")
    }
}

extension TransactionTextParserTests {
    @Test func lowercaseProseIsNotCurrency() {
        let parsed = TransactionTextParser.parseWithFallback("Debited 500 all accounts on 12 Jan")
        #expect(parsed.sourceCurrencyCode == nil)
    }

    @Test func expandsFallbackIncomeKeywords() {
        for word in ["deposited", "cashback", "reversal", "reversed"] {
            let parsed = TransactionTextParser.parseWithFallback("INR 250.00 \(word) to A/c XX1234")
            #expect(parsed.isIncome == true, "Expected isIncome for '\(word)'")
            #expect(parsed.isTransaction == true)
        }
    }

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

    @Test func fallbackMarksOnlyCurrencyMarkedAmountsAsTransactions() {
        #expect(TransactionTextParser.parseWithFallback("Card ending 4321: $18.50 at Starbucks").isTransaction == true)
        #expect(TransactionTextParser.parseWithFallback("123456").isTransaction == false)
        #expect(TransactionTextParser.parseWithFallback("ok see you at 5").isTransaction == false)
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
