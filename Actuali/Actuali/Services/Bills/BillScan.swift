import Foundation
import Vision

struct BillScan {
    let merchant: String
    let cents: Int
    let dueDate: Date

    @concurrent
    static func read(_ photo: Data) async throws -> BillScan? {
        guard let image = await ReceiptImagePreparer.prepare(photo) else { return nil }
        var request = RecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        let observations = try await request.perform(on: image.data)
        return parse(observations.compactMap { $0.topCandidates(1).first?.string })
    }

    static func parse(_ lines: [String], locale: Locale = .current) -> BillScan? {
        let lines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

        // Vision may return a label and its value as separate observations.
        func value(_ labels: [String]) -> String? {
            for label in labels {
                for (index, line) in lines.enumerated() where line.lowercased().hasPrefix(label) {
                    let rest = line.dropFirst(label.count)
                    guard rest.isEmpty || rest.first == ":" || rest.first?.isWhitespace == true else { continue }
                    let value = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":")))
                    if !value.isEmpty {
                        return value
                    }
                    if index + 1 < lines.count {
                        return lines[index + 1]
                    }
                }
            }
            return nil
        }

        let balances = [
            "total amount due", "amount due", "balance due", "total due", "amount payable", "total to pay",
            "zu zahlen", "importe a pagar", "net à payer", "totale da pagare", "te betalen", "valor a pagar",
            "invoice total", "grand total", "gesamtbetrag", "totale", "totaal", "total",
        ]
        let dueDates = [
            "payment due date", "due date", "payment due", "pay by", "due by", "due",
            "fällig am", "fecha de vencimiento", "date d’échéance", "date d'échéance",
            "scadenza", "vervaldatum", "vencimento",
        ]
        guard let amount = value(balances),
              amount.wholeMatch(of: /(?:\p{Sc}|[A-Z]{3})?\s*(?:\d{1,3}(?:[.,'’\u{202F}\u{00A0}]\d{3})+|\d+)(?:[.,]\d{1,2})?\s*(?:\p{Sc}|[A-Z]{3})?/) != nil,
              let dollars = AmountParser.parse(amount),
              let cents = Transaction.cents(fromDollars: dollars), cents > 0,
              let date = value(dueDates),
              let dueDate = parseDate(date, locale: locale) else { return nil }

        // "From" can introduce a billing period instead of the issuer.
        let issuer = value(["merchant", "supplier", "vendor"])
            ?? value(["from"]).flatMap { $0.contains(/\d{4}/) ? nil : $0 }
        guard let merchant = issuer ?? lines.first(where: {
            $0.contains(where: \.isLetter) && !$0.contains(/\d{4}/)
                && !$0.lowercased().starts(with: /(?:tax invoice|invoice|bill|from|statement|date|due|amount|total|balance|payment|pay by|rechnung|factura|facture|fattura|factuur|fatura)\b/)
        }), merchant.contains(where: \.isLetter) else { return nil }
        return BillScan(merchant: merchant, cents: cents, dueDate: dueDate)
    }

    private static func parseDate(_ text: String, locale: Locale) -> Date? {
        let calendar = Calendar(identifier: .gregorian)
        if text.wholeMatch(of: #/(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}[./-]\d{1,2}[./-]\d{4})/#) != nil {
            let parts = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let iso = text.starts(with: /\d{4}/)
            let local = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: locale) ?? "d/M/y"
            let monthFirst = local.hasPrefix("M")
            let components = DateComponents(
                calendar: calendar, year: iso ? parts[0] : parts[2],
                month: iso || !monthFirst ? parts[1] : parts[0],
                day: iso ? parts[2] : parts[monthFirst ? 1 : 0]
            )
            return components.isValidDate ? components.date : nil
        }
        guard text.contains(/\b\d{4}\b/), text.contains(where: \.isLetter) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.isLenient = false
        for format in ["d MMM yyyy", "MMM d, yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) {
                return date
            }
        }
        return nil
    }
}
