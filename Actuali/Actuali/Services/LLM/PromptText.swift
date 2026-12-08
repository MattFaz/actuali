import Foundation

/// The text of a prompt, written as its structure instead of as string
/// concatenation. Lines and sections are listed in order, and plain Swift
/// decides what goes in: `for` over the context's data, `filter` to narrow
/// it, `if` to leave a part out.
///
///     PromptText {
///         "Suggest a category for each transaction."
///         for account in context.accounts {
///             PromptSection("Transactions in \(account.name)") {
///                 for transaction in transactions(in: account).filter(\.needsCategory) {
///                     "\(transaction.id) | \(transaction.date) | \(transaction.amount)"
///                 }
///             }
///         }
///     }.text
///
/// The data still comes only from an `AIContext`; this is how it is laid out.
struct PromptText: Equatable {
    let lines: [String]

    init(@PromptBuilder _ content: () -> [String]) {
        lines = content()
    }

    /// The lines joined, without blank lines at either end.
    var text: String {
        lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
}

/// A titled part of a prompt: a blank line, a `## Title` heading, then its
/// lines. A section with nothing in it is left out, heading and all, so a
/// loop over no data doesn't leave an empty heading for the model to puzzle
/// over.
struct PromptSection {
    let lines: [String]

    init(_ title: String, @PromptBuilder _ content: () -> [String]) {
        let body = content()
        lines = body.isEmpty ? [] : ["", "## \(title)"] + body
    }
}

@resultBuilder
enum PromptBuilder {
    static func buildExpression(_ line: String) -> [String] {
        [line]
    }

    static func buildExpression(_ section: PromptSection) -> [String] {
        section.lines
    }

    static func buildBlock(_ parts: [String]...) -> [String] {
        parts.flatMap(\.self)
    }

    static func buildOptional(_ part: [String]?) -> [String] {
        part ?? []
    }

    static func buildEither(first part: [String]) -> [String] {
        part
    }

    static func buildEither(second part: [String]) -> [String] {
        part
    }

    static func buildArray(_ parts: [[String]]) -> [String] {
        parts.flatMap(\.self)
    }
}
