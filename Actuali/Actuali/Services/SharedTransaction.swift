import Foundation
import Vision

enum SharedTransaction {
    struct Unreadable: LocalizedError {
        var errorDescription: String? {
            String(localized: "No transaction text found. Share the message or a clearer screenshot.")
        }
    }

    @concurrent
    static func recognize(_ data: Data) async throws -> String {
        var request = RecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        let lines = try await request.perform(on: data)
        let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !text.isEmpty else { throw Unreadable() }
        return text
    }

    @concurrent
    static func parse(_ text: String) async throws -> ParsedMessage {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw Unreadable() }

        // Vision can put the price on the line following its label.
        let total = body.firstMatch(of: /(?i)\b(?:amount paid|total paid|paid today|amount charged)\b\s*[:=-]?\s*([^\r\n]+)/)
            ?? body.firstMatch(of: /(?i)\b(?:grand total|order total|booking total|total(?: amount| price)?)\b\s*[:=-]?\s*([^\r\n]+)/)
        let confirmation = body.contains(/(?i)\b(?:order|booking|reservation|confirmation)\b/)
        var parsed = TransactionTextParser.parseWithFallback(body)
        // The editor copies rawText into synced notes. Keep the document out of the queue.
        parsed.rawText = ""
        let currencyMarker = /(?i)\$|\brs\.?\s*\d/
        if let total {
            let price = String(total.1)
            let payment = TransactionTextParser.parseWithFallback(price)
            // A reference number or points balance after “Total” is not a price.
            guard payment.sourceCurrencyCode != nil || price.contains(currencyMarker) ||
                price.wholeMatch(of: /\s*\d[\d.,'\u{2019}\u{202F}\u{00A0}]*\s*/) != nil else {
                throw Unreadable()
            }
            parsed.amount = AmountParser.parse(price)
            parsed.sourceCurrencyCode = payment.sourceCurrencyCode
        } else if parsed.sourceCurrencyCode == nil, !body.contains(currencyMarker) {
            // A lone booking reference or card suffix is not an amount.
            throw Unreadable()
        }
        if confirmation || total != nil {
            // "Order received" and refund policies don't indicate an incoming payment.
            parsed.isIncome = body.contains(/(?i)\b(?:refund issued|refunded|payment received|credited)\b/)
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
