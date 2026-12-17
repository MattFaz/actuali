import AppIntents
import Foundation
import Vision

enum SharedTransaction {
    struct Unreadable: LocalizedError, CustomLocalizedStringResourceConvertible {
        var errorDescription: String? {
            String(localized: localizedStringResource)
        }

        var localizedStringResource: LocalizedStringResource {
            LocalizedStringResource("No transaction text found. Share the message or a clearer screenshot.")
        }
    }

    @concurrent
    static func recognize(_ data: Data) async throws -> String {
        var request = RecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        let lines: [RecognizedTextObservation]
        do {
            lines = try await request.perform(on: data)
        } catch {
            try Task.checkCancellation()
            throw Unreadable()
        }
        let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !text.isEmpty else { throw Unreadable() }
        return text
    }

    @concurrent
    static func parse(_ text: String) async throws -> ParsedMessage {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw Unreadable() }

        // Vision can put the price on the line following its label.
        let labels = body.matches(of: /(?i)\b(?:amount paid|total paid|paid today|amount charged)\b\s*[:=-]?\s*([^\r\n]+)/)
            + body.matches(of: /(?i)\b(?:grand total|order total|booking total|total(?: amount| price)?)\b\s*[:=-]?\s*([^\r\n]+)/)
        let confirmation = body.contains(/(?i)\b(?:order|booking|reservation|confirmation)\b/)
        var parsed = TransactionTextParser.parseWithFallback(body)
        // The editor copies rawText into synced notes. Keep the document out of the queue.
        parsed.rawText = ""
        let currencyMarker = /(?i)\$|\brs\.?\s*\d/
        if !labels.isEmpty {
            parsed.amount = nil
            for label in labels {
                let price = String(label.1).trimmingCharacters(in: .whitespaces)
                let currency = TransactionTextParser.parseWithFallback(price).sourceCurrencyCode
                let marked = currency != nil || price.contains(currencyMarker)
                // Skip prose like “with Visa ending 1234”. Once a price appears,
                // an ambiguous deposit must never fall through to the full cost.
                guard marked || price.first?.isNumber == true else { continue }
                guard marked || price.wholeMatch(of: /\d[\d.,'\u{2019}\u{202F}\u{00A0}]*/) != nil,
                      let amount = AmountParser.parse(price) else { throw Unreadable() }
                parsed.amount = amount
                // Only bare totals inherit the document currency. A dollar
                // sign on the total may represent a different currency.
                if marked {
                    parsed.sourceCurrencyCode = currency
                }
                break
            }
        } else if parsed.sourceCurrencyCode == nil, !body.contains(currencyMarker) {
            // A lone booking reference or card suffix is not an amount.
            throw Unreadable()
        }
        if confirmation || !labels.isEmpty {
            // "Order received" and refund policies don't indicate an incoming payment.
            parsed.isIncome = body.contains(/(?i)\b(?:refund(?:ed)?|payment received|credited)\b(?!\s+polic(?:y|ies)\b)/)
        }
        if let merchant = body.firstMatch(of: /(?im)^[ \t]*(?:merchant|hotel|property|sold by|paid to|payee|booking at|order from)[: \t]+([^\r\n]+)/) {
            parsed.payee = String(merchant.1).trimmingCharacters(in: .whitespaces)
        } else if let sender = body.firstMatch(of: /(?im)^from:[ \t]*([^<@\r\n]+)</) {
            parsed.payee = String(sender.1).trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "\"")))
        }
        guard let amount = parsed.amount, let cents = Transaction.cents(fromDollars: amount), cents > 0 else {
            throw Unreadable()
        }
        return parsed
    }
}
