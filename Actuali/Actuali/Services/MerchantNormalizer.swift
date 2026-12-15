import Foundation

/// Strips common payment-processor prefixes and store-number suffixes from raw
/// Apple Pay / Wallet merchant strings, producing a normalized payee name.
///
/// Pure function — no I/O, no state.
enum MerchantNormalizer {
    /// A bank purchase label can wrap a processor prefix.
    private static let leadingPrefixes = try! NSRegularExpression(
        pattern: #"^(?:(?:POS PURCHASE|DEBIT CARD PURCHASE|VISA PURCHASE)\s+|(?:SQ \*|TST ?\*|SP |PAYPAL \*)\s*)+"#,
        options: .caseInsensitive
    )

    /// Trailing store-number pattern: a space, `#`, then one or more digits, to end of string.
    private static let trailingStoreNumberRegex: NSRegularExpression = // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"\s+#\d+\s*$"#, options: [])

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = leadingPrefixes.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")

        // Strip trailing store number.
        let nsRange = NSRange(s.startIndex..., in: s)
        s = trailingStoreNumberRegex.stringByReplacingMatches(
            in: s, options: [], range: nsRange, withTemplate: ""
        )

        s = s.trimmingCharacters(in: .whitespaces)
        return s.localizedCapitalized
    }
}
