import Foundation

/// Persists user-configured include and exclude terms for automated message
/// imports (`ImportTransactionMessageIntent`). Exclude terms start seeded with
/// common non-transaction presets so users can inspect, edit, or delete any of
/// them directly instead of fighting hidden hardcoded rules.
struct MessageImportFilterSettings: Sendable {
    static let includeTermsKey = "messageImportIncludeTerms"
    static let excludeTermsKey = "messageImportExcludeTerms"

    /// Default exclude terms returned only before the user has saved a custom
    /// list (so clearing the list to `[]` stays empty). Avoids broad phrases
    /// like "payment due", "due on", "minimum due", and "reminder" that also
    /// appear in completed card payment confirmations, and bare "security code"
    /// or "verification code", which banks use in "never share" footers.
    static let defaultExcludeTerms: [String] = [
        "declined",
        "failed",
        "unsuccessful",
        "bill is due",
        "statement is ready",
        "statement generated",
        "auto-debit reminder",
        "credit limit increased",
        "pre-approved loan",
        "cashback offer",
        "verification code is",
        "is your verification code",
        "security code is",
        "is your security code",
        "one-time password is",
        "otp is",
        "otp:",
        "otp for",
    ]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var includeTerms: [String] {
        get { Self.normalize(defaults.stringArray(forKey: Self.includeTermsKey) ?? []) }
        nonmutating set { defaults.set(Self.normalize(newValue), forKey: Self.includeTermsKey) }
    }

    var excludeTerms: [String] {
        get {
            guard let stored = defaults.stringArray(forKey: Self.excludeTermsKey) else {
                return Self.defaultExcludeTerms
            }
            return Self.normalize(stored)
        }
        nonmutating set { defaults.set(Self.normalize(newValue), forKey: Self.excludeTermsKey) }
    }

    /// Trims whitespace, drops blank lines, and deduplicates case-insensitively
    /// while preserving the user's original casing and order.
    static func normalize(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// Pure, fast pre-filter for automated SMS/message imports. Runs before
/// opening SQLite or invoking Foundation Models so non-matching messages exit
/// immediately in the background.
enum MessageImportFilter {
    enum SkipReason: Equatable, Sendable {
        case excludedTerm
        case missingIncludeTerm
        case notTransaction
    }

    /// Returns a skip reason if the message should be ignored, or `nil` if it
    /// should proceed to full parsing.
    ///
    /// Precedence:
    /// 1. Exclude list always wins (seeded with editable presets, never hidden).
    /// 2. Non-empty include list acts as an allowlist.
    /// 3. Require a currency-marked amount > 0 so chat/bare numbers don't
    ///    wake SQLite or Foundation Models.
    ///
    /// ponytail: Messages without a currency symbol or ISO code are skipped
    /// before Foundation Models sees them; balance-only SMS with a currency
    /// amount rely on Foundation Models (iOS 26+) or user exclude terms.
    static func skipReason(
        for text: String,
        settings: MessageImportFilterSettings = MessageImportFilterSettings()
    ) -> SkipReason? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .notTransaction }

        if settings.excludeTerms.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return .excludedTerm
        }

        let includes = settings.includeTerms
        if !includes.isEmpty, !includes.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return .missingIncludeTerm
        }

        guard let amount = TransactionTextParser.extractMarkedAmount(from: trimmed), amount > 0 else {
            return .notTransaction
        }

        return nil
    }
}
