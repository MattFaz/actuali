import Foundation

struct CurrencyOption: Identifiable, Sendable {
    let symbol: String
    let code: String
    var id: String {
        code
    }
}

/// Every currency in Actual's loot-core currencies list, plus a few
/// user-requested extras Actual lacks (AMD, BDT, NOK, NZD, VND, ZAR). Sorted by
/// code. Display-only — all budget math is currency-agnostic integer
/// cents, and rendering uses the system formatter for the ISO code.
let currencyOptions = [
    CurrencyOption(symbol: "د.إ", code: "AED"),
    CurrencyOption(symbol: "֏", code: "AMD"),
    CurrencyOption(symbol: "Arg$", code: "ARS"),
    CurrencyOption(symbol: "A$", code: "AUD"),
    CurrencyOption(symbol: "৳", code: "BDT"),
    CurrencyOption(symbol: "R$", code: "BRL"),
    CurrencyOption(symbol: "Br", code: "BYN"),
    CurrencyOption(symbol: "C$", code: "CAD"),
    CurrencyOption(symbol: "Fr", code: "CHF"),
    CurrencyOption(symbol: "CLP$", code: "CLP"),
    CurrencyOption(symbol: "CN¥", code: "CNY"),
    CurrencyOption(symbol: "Col$", code: "COP"),
    CurrencyOption(symbol: "₡", code: "CRC"),
    CurrencyOption(symbol: "Kč", code: "CZK"),
    CurrencyOption(symbol: "kr", code: "DKK"),
    CurrencyOption(symbol: "RD$", code: "DOP"),
    CurrencyOption(symbol: "ج.م", code: "EGP"),
    CurrencyOption(symbol: "€", code: "EUR"),
    CurrencyOption(symbol: "£", code: "GBP"),
    CurrencyOption(symbol: "Q", code: "GTQ"),
    CurrencyOption(symbol: "HK$", code: "HKD"),
    CurrencyOption(symbol: "Ft", code: "HUF"),
    CurrencyOption(symbol: "Rp", code: "IDR"),
    CurrencyOption(symbol: "₪", code: "ILS"),
    CurrencyOption(symbol: "₹", code: "INR"),
    CurrencyOption(symbol: "﷼", code: "IRR"),
    CurrencyOption(symbol: "J$", code: "JMD"),
    CurrencyOption(symbol: "¥", code: "JPY"),
    CurrencyOption(symbol: "₩", code: "KRW"),
    CurrencyOption(symbol: "Rs.", code: "LKR"),
    CurrencyOption(symbol: "L", code: "MDL"),
    CurrencyOption(symbol: "ден", code: "MKD"),
    CurrencyOption(symbol: "MX$", code: "MXN"),
    CurrencyOption(symbol: "RM", code: "MYR"),
    CurrencyOption(symbol: "kr", code: "NOK"),
    CurrencyOption(symbol: "NZ$", code: "NZD"),
    CurrencyOption(symbol: "S/", code: "PEN"),
    CurrencyOption(symbol: "₱", code: "PHP"),
    CurrencyOption(symbol: "Rs.", code: "PKR"),
    CurrencyOption(symbol: "zł", code: "PLN"),
    CurrencyOption(symbol: "ر.ق", code: "QAR"),
    CurrencyOption(symbol: "lei", code: "RON"),
    CurrencyOption(symbol: "дин", code: "RSD"),
    CurrencyOption(symbol: "₽", code: "RUB"),
    CurrencyOption(symbol: "ر.س", code: "SAR"),
    CurrencyOption(symbol: "kr", code: "SEK"),
    CurrencyOption(symbol: "S$", code: "SGD"),
    CurrencyOption(symbol: "฿", code: "THB"),
    CurrencyOption(symbol: "₺", code: "TRY"),
    CurrencyOption(symbol: "NT$", code: "TWD"),
    CurrencyOption(symbol: "₴", code: "UAH"),
    CurrencyOption(symbol: "$", code: "USD"),
    CurrencyOption(symbol: "$U", code: "UYU"),
    CurrencyOption(symbol: "UZS", code: "UZS"),
    CurrencyOption(symbol: "₫", code: "VND"),
    CurrencyOption(symbol: "R", code: "ZAR"),
]

/// Number formats supported by Actual's synced `numberFormat` preference.
enum ActualNumberFormat: String, CaseIterable, Identifiable, Sendable {
    case commaDot = "comma-dot"
    case dotComma = "dot-comma"
    case spaceComma = "space-comma"
    case apostropheDot = "apostrophe-dot"
    case commaDotIn = "comma-dot-in"

    var id: String {
        rawValue
    }

    var example: String {
        switch self {
        case .commaDot:
            "1,000.33"
        case .dotComma:
            "1.000,33"
        case .spaceComma:
            "1\u{202F}000,33"
        case .apostropheDot:
            "1\u{2019}000.33"
        case .commaDotIn:
            "10,00,000.33"
        }
    }

    var groupingSeparator: String {
        switch self {
        case .commaDot, .commaDotIn:
            ","
        case .dotComma:
            "."
        case .spaceComma:
            "\u{202F}"
        case .apostropheDot:
            "\u{2019}"
        }
    }

    var decimalSeparator: String {
        switch self {
        case .commaDot, .apostropheDot, .commaDotIn:
            "."
        case .dotComma, .spaceComma:
            ","
        }
    }

    private var locale: Locale {
        switch self {
        case .commaDot:
            Locale(identifier: "en_US")
        case .dotComma:
            Locale(identifier: "de_DE")
        case .spaceComma:
            Locale(identifier: "fr_FR")
        case .apostropheDot:
            Locale(identifier: "de_CH")
        case .commaDotIn:
            Locale(identifier: "en_IN")
        }
    }

    fileprivate func normalize(_ string: String) -> String {
        switch self {
        case .spaceComma:
            string.replacingOccurrences(
                of: "\u{00A0}",
                with: "\u{202F}"
            )
        case .apostropheDot:
            string.replacingOccurrences(
                of: "'",
                with: "\u{2019}"
            )
        default:
            string
        }
    }

    fileprivate func numberFormatter(
        currencyCode: String,
        wholeUnits: Bool
    ) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.currencySymbol = ""
        formatter.internationalCurrencySymbol = ""

        if wholeUnits {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 0
        }

        return formatter
    }

    private static let formatterCache = FormatterCache<NumberFormatter>()

    private func cachedString(
        from number: NSNumber,
        currencyCode: String?,
        wholeUnits: Bool
    ) -> String {
        let key = "\(rawValue)|\(currencyCode ?? "")|\(wholeUnits)"

        let formatter = Self.formatterCache.value(key) {
            if let currencyCode {
                return numberFormatter(
                    currencyCode: currencyCode,
                    wholeUnits: wholeUnits
                )
            }

            let formatter = NumberFormatter()
            formatter.locale = locale
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = wholeUnits ? 0 : 2
            formatter.maximumFractionDigits = wholeUnits ? 0 : 2

            return formatter
        }

        return formatter.string(from: number) ?? ""
    }

    func format(
        number: NSNumber,
        wholeUnits: Bool,
        currencyCode: String?
    ) -> String {
        if currencyCode == nil, number.doubleValue == 0 {
            return wholeUnits
                ? "0"
                : "0\(decimalSeparator)00"
        }

        return normalize(
            cachedString(
                from: number,
                currencyCode: currencyCode,
                wholeUnits: wholeUnits
            )
        )
    }
}

enum CurrencyAmountFormat {
    /// Half-up (away from zero) in integer cents, shared by every whole-unit display.
    /// Quotient and remainder avoid overflowing on Int.min.
    static func roundedToWholeUnits(_ cents: Int) -> Int {
        let units = cents / 100
        let remainder = cents % 100
        let roundedUnits: Int
        if remainder >= 50 {
            roundedUnits = units + 1
        } else if remainder <= -50 {
            roundedUnits = units - 1
        } else {
            roundedUnits = units
        }
        return roundedUnits * 100
    }

    /// - Parameters:
    ///   - cents: Signed amount in cents (e.g., 1050 = $10.50).
    ///   - currencyCode: ISO code; empty means no currency — amounts render
    ///     as plain numbers, matching Actual's defaultCurrencyCode convention.
    ///   - narrowSymbol: Use the narrow symbol ("$" instead of "NZ$"/"US$"),
    ///     the Settings "Symbol Only" option (GH #83).
    ///   - wholeUnits: Round to whole units, for compact chart annotations
    ///     where cents add noise.
    ///   - numberFormat: Actual's synced number format preference.
    static func string(
        cents: Int,
        currencyCode: String,
        narrowSymbol: Bool,
        wholeUnits: Bool = false,
        numberFormat: ActualNumberFormat = .commaDot,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        // Use Actual's half-away-from-zero rounding at every whole-unit boundary.
        // ponytail: keep displayed amounts and their status colors on one rounding rule.
        let amount = Double(wholeUnits ? roundedToWholeUnits(cents) : cents) / 100.0

        guard !currencyCode.isEmpty else {
            return numberFormat.format(
                number: NSNumber(value: amount),
                wholeUnits: wholeUnits,
                currencyCode: nil
            )
        }

        var style = FloatingPointFormatStyle<Double>.Currency(
            code: currencyCode,
            locale: locale
        )

        if narrowSymbol {
            style = style.presentation(.narrow)
        }

        if wholeUnits {
            style = style.precision(.fractionLength(0))
        }

        let currencyString = amount.formatted(style)

        let numericString = numberFormat
            .format(
                number: NSNumber(value: abs(amount)),
                wholeUnits: wholeUnits,
                currencyCode: currencyCode
            )
            .trimmingCharacters(in: CharacterSet.decimalDigits.inverted)

        return replacingNumericPart(
            in: currencyString,
            with: numericString
        )
    }

    /// Abbreviated amount for chart axes ("$400K", "$1.25M"), where a full
    /// figure costs more width than a phone chart can spare. The locale picks
    /// the abbreviation; the decimal mark follows Actual's number format.
    /// `headline` is for one number on its own ("$72.8K"): with no neighbour
    /// to tell it from, three significant digits read better than an axis
    /// tick's precision.
    static func compactString(
        units: Double,
        currencyCode: String,
        narrowSymbol: Bool,
        numberFormat: ActualNumberFormat,
        locale: Locale,
        headline: Bool = false
    ) -> String {
        // Fraction digits on the abbreviated value, not significant digits:
        // three significant digits round 250.5K to "250K", so on a narrow
        // range neighbouring ticks would share a label.
        // ponytail: three digits, fixed rather than derived from the tick step,
        // which one axis label can't see. Ticks closer than 0.1% of the
        // magnitude still collide; pass the chart's value range into
        // ReportCurrencyYAxis if that shows up.
        let precision: NumberFormatStyleConfiguration.Precision = headline ? .significantDigits(1...3) : .fractionLength(0...3)
        let formatted = currencyCode.isEmpty
            ? units.formatted(
                .number.locale(locale).notation(.compactName).precision(precision)
            )
            : units.formatted(
                .currency(code: currencyCode).locale(locale)
                    .presentation(narrowSymbol ? .narrow : .standard)
                    .notation(.compactName).precision(precision)
            )
        // Only between the digits, so a "." inside a currency symbol survives.
        guard let first = formatted.firstIndex(where: \.isWholeNumber),
              let last = formatted.lastIndex(where: \.isWholeNumber)
        else { return formatted }
        // Both separators, in one pass so a swapped pair can't apply twice:
        // a language with no short form for thousands (German) writes
        // "100.000", and that "." is grouping.
        // ponytail: a separator swap, so comma-dot-in keeps western 3-digit
        // groups here rather than lakh/crore. Format the mantissa with
        // numberFormat and re-attach the suffix if that matters.
        let localeDecimal = locale.decimalSeparator ?? "."
        let localeGrouping = locale.groupingSeparator ?? ","
        let digits = formatted[first...last].map { character -> String in
            switch String(character) {
            case localeDecimal: numberFormat.decimalSeparator
            case localeGrouping: numberFormat.groupingSeparator
            default: String(character)
            }
        }.joined()
        return formatted.replacingCharacters(in: first...last, with: digits)
    }

    /// Split a formatted currency string around its numeric span, preserving
    /// locale-specific symbol placement and spacing.
    static func symbolAffixes(in formatted: String) -> (prefix: String, suffix: String) {
        guard let firstDigit = formatted.firstIndex(where: { $0.isWholeNumber }),
              let lastDigit = formatted.lastIndex(where: { $0.isWholeNumber })
        else { return ("", "") }
        return (
            String(formatted[..<firstDigit]),
            String(formatted[formatted.index(after: lastDigit)...])
        )
    }

    private static func replacingNumericPart(
        in currencyString: String,
        with numericString: String
    ) -> String {
        let scalars = Array(currencyString.unicodeScalars)

        guard
            let firstDigit = scalars.firstIndex(
                where: { CharacterSet.decimalDigits.contains($0) }
            ),
            let lastDigit = scalars.lastIndex(
                where: { CharacterSet.decimalDigits.contains($0) }
            )
        else {
            return currencyString
        }

        let prefix = String(
            String.UnicodeScalarView(
                scalars[..<firstDigit]
            )
        )

        let suffix = String(
            String.UnicodeScalarView(
                scalars[(lastDigit + 1)...]
            )
        )

        return prefix + numericString + suffix
    }
}

/// Shared get-or-create cache for locale-keyed formatters (currency, date,
/// bundles), so call sites don't rebuild one per redraw. Keys must be
/// namespaced per call site: two sites may use the same locale yet configure
/// their cached objects differently, and must freeze a runtime locale to its
/// identifier so a cached entry can't drift when .autoupdatingCurrent follows
/// a system language change. The NSLock serializes every access to the
/// non-Sendable value dictionary, so sharing across actors is safe; handing
/// the cached value out is safe because NumberFormatter, DateFormatter and
/// Bundle use is thread-safe on iOS 7+.
final class FormatterCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value] = [:]

    func value(_ key: String, make: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }

        if let cached = values[key] {
            return cached
        }

        let made = make()
        values[key] = made
        return made
    }
}
