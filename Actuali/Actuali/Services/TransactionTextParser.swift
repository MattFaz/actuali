import Foundation
import NaturalLanguage
import os

#if canImport(FoundationModels)
import FoundationModels
#endif

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "TransactionTextParser")

/// Result of parsing a bank SMS / message into transaction fields.
struct ParsedMessage: Equatable {
    var amount: Double?
    var sourceCurrencyCode: String?
    var payee: String?
    var cardHint: String?
    var date: Date?
    var isIncome: Bool
    var isTransaction: Bool = true
    var rawText: String

    func toPendingImport(originBudgetId: String? = nil) -> PendingImport {
        PendingImport(
            originBudgetId: originBudgetId,
            amount: amount,
            sourceCurrencyCode: sourceCurrencyCode,
            payee: payee,
            cardHint: cardHint,
            date: date ?? Date(),
            isIncome: isIncome,
            rawText: rawText
        )
    }
}

// MARK: - Foundation Models structured output

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
struct ExtractedTransaction {
    @Guide(description: "Whether this message reports a completed money transaction (true) rather than an OTP, promo, balance-only update, payment due reminder, statement notice, or failed/declined attempt (false)")
    var isTransaction: Bool

    @Guide(description: "The transaction amount as a positive decimal number without currency symbol, or nil if this is not a transaction")
    var amount: Double?

    @Guide(description: "The explicit ISO 4217 source currency code, if clearly present; otherwise nil")
    var sourceCurrencyCode: String?

    @Guide(description: "The merchant, store, restaurant, or recipient receiving payment (e.g. 'Coffee Shop' in 'spent from meal wallet at Coffee Shop'). Do not use the bank, card issuer, or wallet name.")
    var payee: String

    @Guide(description: "Last 4 digits of the card or account number, if mentioned")
    var cardHint: String?

    @Guide(description: "Whether money was received or credited (true) or spent or debited (false)")
    var isIncome: Bool
}
#endif

// MARK: - Parser

enum TransactionTextParser {
    /// Parse raw message text into transaction fields. Uses Foundation Models
    /// (on-device LLM) when available, falls back to NSDataDetector + NLTagger.
    static func parse(_ text: String) async -> ParsedMessage {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            // ponytail: Foundation Models availability is a runtime check —
            // model may not be downloaded yet or device may lack Apple Intelligence.
            let model = SystemLanguageModel.default
            if model.availability == .available {
                do {
                    return try await parseWithFoundationModels(text)
                } catch {
                    logger.warning("Foundation Models parse failed, falling back: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        #endif
        return parseWithFallback(text)
    }

    // MARK: - Foundation Models path

    #if canImport(FoundationModels)
    @available(iOS 26, *)
    private static func parseWithFoundationModels(_ text: String) async throws -> ParsedMessage {
        let session = LanguageModelSession(instructions: """
        Extract transaction details from bank notification text. \
        First decide if the message reports a completed transaction (isTransaction). \
        Mark isTransaction as false for OTPs, verification codes, promotional offers, balance-only updates, statement notices, payment due reminders, and failed or declined attempts. \
        When isTransaction is true, extract the positive amount without currency symbols; otherwise set amount to nil. \
        Preserve an explicit source currency code such as USD, EUR, GBP, or INR when present; use nil when absent or ambiguous. \
        Identify the merchant or payee name (the store, service, restaurant, or person receiving payment). \
        Never use the funding source, wallet provider, card issuer, or bank (e.g., wallet, bank account, card brand) as the merchant. \
        In phrases like 'spent from [Wallet/Bank] ... at [Merchant]', the merchant is the entity after 'at' or 'to', not the wallet or bank. \
        If a card or account number's last 4 digits are mentioned, extract them. \
        Determine if money was received (income/credit/refund/deposit/cashback) or spent (debit/payment).
        """)
        let response = try await session.respond(
            to: text,
            generating: ExtractedTransaction.self
        )
        let extracted = response.content
        guard extracted.isTransaction else {
            // Keep deterministic fields so callers that queue anyway (like
            // Share Sheet imports) still get an amount and payee.
            var parsed = parseWithFallback(text)
            parsed.isTransaction = false
            return parsed
        }
        guard let amount = extracted.amount, amount > 0 else {
            // Classified as a transaction but missing an amount: fall back to regex.
            return parseWithFallback(text)
        }
        let date = dateMatch(in: text)?.date
        let payee = resolvePayee(extracted.payee, in: text, isIncome: extracted.isIncome)
        let cardHint = resolveCardHint(extracted.cardHint, in: text)
        return ParsedMessage(
            amount: amount,
            sourceCurrencyCode: normalizeCurrencyCode(extracted.sourceCurrencyCode),
            payee: payee,
            cardHint: cardHint,
            date: date,
            isIncome: extracted.isIncome,
            isTransaction: true,
            rawText: text
        )
    }
    #endif

    // MARK: - Fallback path (NSDataDetector + NLTagger + AmountParser)

    /// Deterministic fallback parser using regex, NSDataDetector, and NLTagger.
    /// Internal so unit tests can test this path directly.
    static func parseWithFallback(_ text: String) -> ParsedMessage {
        let lower = text.lowercased()
        let isIncome = lower.contains("credited")
            || lower.contains("received")
            || lower.contains("refund")
            || lower.contains("deposited")
            || lower.contains("cashback")
            || lower.contains("reversal")
            || lower.contains("reversed")
        let markedAmount = extractMarkedAmount(from: text)
        let amount = markedAmount ?? AmountParser.parse(text).flatMap { $0 > 0 ? $0 : nil }
        // Fallback stays free of hidden keyword rules; user-editable exclude
        // presets run in MessageImportFilter before parsing.
        let isTransaction = (markedAmount ?? 0) > 0

        return ParsedMessage(
            amount: amount,
            sourceCurrencyCode: extractCurrencyCode(from: text),
            payee: extractMerchant(from: text),
            cardHint: extractCardHint(from: text),
            date: dateMatch(in: text)?.date,
            isIncome: isIncome,
            isTransaction: isTransaction,
            rawText: text
        )
    }

    // MARK: - Extraction helpers

    private static func normalizeCurrencyCode(_ value: String?) -> String? {
        guard let value else { return nil }
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 3,
              code.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }),
              Locale.Currency.isoCurrencies.contains(where: { $0.identifier == code }) else {
            return nil
        }
        return code
    }

    /// Returns only currencies identified without relying on an ambiguous symbol.
    private static func extractCurrencyCode(from text: String) -> String? {
        let leadingPattern = #"(?<!\p{L})[\(\[]?([A-Za-z]{3})(?!\p{L})[\)\]]?\s*[.:=,;\-]?\s*(?=\d)"#
        if let code = currencyCode(in: text, matching: leadingPattern) {
            return code
        }

        let trailingPattern = #"\d[\d,]*(?:\.\d{1,2})?\s*[.:=,;\-]?\s*(?<!\p{L})([A-Za-z]{3})(?!\p{L})"#
        if let code = currencyCode(in: text, matching: trailingPattern) {
            return code
        }
        if text.contains("€") {
            return "EUR"
        }
        if text.contains("£") {
            return "GBP"
        }
        if text.contains("₹") {
            return "INR"
        }
        return nil
    }

    private static func currencyCode(in text: String, matching pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let candidate = String(text[range])
            if let code = normalizeCurrencyCode(candidate), isExplicitCurrencyCode(candidate) {
                return code
            }
        }
        return nil
    }

    /// Lowercase ISO codes overlap ordinary prose ("all", "try", "pen").
    private static func isExplicitCurrencyCode(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    /// Extract currency amount requiring an explicit currency symbol or ISO code.
    /// Avoids falsely capturing masked card, account, or bare reference numbers.
    /// When multiple amounts exist (e.g. transaction amount followed by credit limit
    /// or balance), selects the earliest one.
    static func extractMarkedAmount(from text: String) -> Double? {
        // (pattern, amount group, ISO code group when the marker is a code)
        let patterns: [(String, Int, Int?)] = [
            (#"(?:[\$€£₹]|\brs\.?)\s*(\d[\d,]*(?:\.\d{1,2})?)"#, 1, nil),
            (#"(\d[\d,]*(?:\.\d{1,2})?)\s*(?:[\$€£₹]|\brs\b)"#, 1, nil),
            (#"(?<!\p{L})[\(\[]?([A-Za-z]{3})(?!\p{L})[\)\]]?\s*[.:=,;\-]?\s*(\d[\d,]*(?:\.\d{1,2})?)"#, 2, 1),
            (#"(\d[\d,]*(?:\.\d{1,2})?)\s*[.:=,;\-]?\s*(?<!\p{L})([A-Za-z]{3})(?!\p{L})"#, 1, 2),
        ]
        let full = NSRange(text.startIndex..., in: text)
        var earliest: (start: String.Index, amount: Double)?

        for (pattern, amountGroup, codeGroup) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for match in regex.matches(in: text, range: full) {
                guard let amountRange = Range(match.range(at: amountGroup), in: text),
                      let amount = AmountParser.parse(String(text[amountRange])) else { continue }
                if let codeGroup, let codeRange = Range(match.range(at: codeGroup), in: text) {
                    let code = String(text[codeRange])
                    guard normalizeCurrencyCode(code) != nil, isExplicitCurrencyCode(code) else { continue }
                }
                // A trailing ISO match can mistake a card suffix or date for the amount.
                if codeGroup == 2 {
                    let prefix = String(text[..<amountRange.lowerBound])
                    let isReferenceNumber = prefix.range(
                        of: #"\b(?:card|account|a/c|acct|ending|xx|x{2,})\b[^\d]*$"#,
                        options: [.regularExpression, .caseInsensitive]
                    ) != nil
                    let isDate = prefix.range(
                        of: #"\d{1,4}[-/.]\d{1,4}[-/.]$"#,
                        options: .regularExpression
                    ) != nil
                    if isReferenceNumber || isDate {
                        continue
                    }
                }
                if earliest == nil || amountRange.lowerBound < earliest!.start {
                    earliest = (amountRange.lowerBound, amount)
                }
            }
        }

        return earliest?.amount
    }

    /// Extract the last 4 digits of a card / account number.
    private static func extractCardHint(from text: String) -> String? {
        // ponytail: simple pattern covering "card ending 1234", "XX9876",
        // "A/C ...4321", "account number 4321", "a/c no 1234". Only filler words
        // and masking may sit between keyword and digits, so "Account balance
        // 1234.56" isn't a hint; the tail rejects longer runs and amounts.
        let pattern = #"(?:card|account|a/c|acct|ending|x{2,})(?:\s*(?:no\.?|number|with|in|#))*[^\dA-Za-z]{0,6}(\d{4})(?![.,]?\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    /// Keeps the model's card hint only when the text contains it; otherwise
    /// falls back to the regex. On-device models can transpose digits
    /// (XX6419 -> "1964"), but the regex is rougher than a grounded model answer.
    static func resolveCardHint(_ candidate: String?, in text: String) -> String? {
        if let candidate = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
           !candidate.isEmpty, text.localizedCaseInsensitiveContains(candidate) {
            return candidate
        }
        return extractCardHint(from: text)
    }

    /// Extract the first date found via NSDataDetector.
    static func dateMatch(in text: String) -> NSTextCheckingResult? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
            return nil
        }
        return detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    // ponytail: When spending money, "from [Wallet/Bank]" indicates the funding source.
    // If an extraction mistakenly captures the funding wallet/bank as the payee instead of
    // the merchant after "at/to", recover the actual merchant from the notification text.
    private static func resolvePayee(_ candidate: String?, in text: String, isIncome: Bool) -> String? {
        guard let candidate else { return extractMerchant(from: text) }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".,;:-")))
        guard !trimmed.isEmpty else { return extractMerchant(from: text) }

        if !isIncome {
            let words = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            let escapedWords = words.map { NSRegularExpression.escapedPattern(for: $0) }
            let candidatePattern = escapedWords.joined(separator: #"\s+"#)
            let pattern = #"\b(?:spent|debited|paid|withdrawn)\s+from\s+"# + candidatePattern
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                return extractMerchant(from: text)
            }
        }

        return trimmed
    }

    /// Extract a merchant / payee name.
    private static func extractMerchant(from text: String) -> String? {
        // Keyword-based extraction for common bank SMS patterns with word boundaries.
        // Rejects "from" to avoid capturing funding sources (e.g. "paid from Wallet").
        // Trailing dates act as delimiters, so hyphens can remain valid in merchant names.
        let pattern = #"\b(?:at|to|paid|merchant|vpa)\s+(?!from\b)([A-Za-z0-9\s&'.-]+?)(?:\s+(?:on|using|via|for|with|card|ref|\d{1,4}[-/.]\d{1,2}[-/.]\d{2,4}|\.|\,)|$)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            let candidate = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".,;:-")))
            if isValidMerchantCandidate(candidate) {
                return candidate
            }
        }

        // NLTagger fallback: find the first organization outside a debit funding source.
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: String?
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            if tag == .organizationName {
                let prefix = String(text[..<range.lowerBound])
                let isDebitFundingSource = prefix.range(
                    of: #"\b(?:spent|debited|paid|withdrawn)\s+from\s*$"#,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil
                if isDebitFundingSource {
                    return true
                }
                let candidate = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".,;:-")))
                if isValidMerchantCandidate(candidate) {
                    found = candidate
                    return false
                }
            }
            return true
        }
        return found
    }

    private static func isValidMerchantCandidate(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        let lower = candidate.lowercased()
        // Reject candidates that are just numbers or card/account references
        let isCardReference = lower.starts(with: "card") || lower.starts(with: "a/c") || lower.starts(with: "acct")
        let isOnlyDigitsOrPunct = candidate.allSatisfy { $0.isNumber || $0.isWhitespace || $0.isPunctuation }
        return !isCardReference && !isOnlyDigitsOrPunct
    }
}
