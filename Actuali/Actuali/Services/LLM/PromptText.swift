import Foundation

/// The text of a prompt, written as its structure instead of as string
/// concatenation. Lines and sections are listed in order and plain Swift
/// decides what goes in, so a prompt can be shaped any way its author
/// likes. What a template language offers is here as the language itself:
///
/// - values and expressions: string interpolation
/// - loops, with an index: `for`, `for … where`, `.enumerated()`
/// - conditions: `if`, `if let`, `else`, `switch`
/// - filters: `filter`, `sorted`, `prefix`, `joined`, `Dictionary(grouping:)`
/// - variables: `let` inside the builder
/// - partials and macros: a function returning `PromptText`, placed inline
/// - nested sections, whose headings step down a level each time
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
    /// A line, or a titled section of further parts.
    indirect enum Part: Equatable {
        case line(String)
        case section(title: String, parts: [Part])
    }

    let parts: [Part]

    init(@PromptBuilder _ content: () -> [Part]) {
        parts = content()
    }

    /// The prompt as text, without blank lines at either end. A section is
    /// a blank line, a heading and its parts; the heading is `##` at the top
    /// and one `#` deeper for each section it is inside. A section with
    /// nothing in it is left out, heading and all, so a loop over no data
    /// doesn't leave an empty heading for the model to puzzle over.
    var text: String {
        Self.lines(of: parts, depth: 0).joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static func lines(of parts: [Part], depth: Int) -> [String] {
        parts.flatMap { part -> [String] in
            switch part {
            case .line(let line):
                return [line]
            case .section(let title, let parts):
                let body = lines(of: parts, depth: depth + 1)
                return body.isEmpty ? [] : ["", String(repeating: "#", count: depth + 2) + " " + title] + body
            }
        }
    }
}

/// A titled part of a prompt. See `PromptText.text` for how it is written out.
struct PromptSection {
    let title: String
    let parts: [PromptText.Part]

    init(_ title: String, @PromptBuilder _ content: () -> [PromptText.Part]) {
        self.title = title
        parts = content()
    }
}

@resultBuilder
enum PromptBuilder {
    typealias Part = PromptText.Part

    static func buildExpression(_ line: String) -> [Part] {
        [.line(line)]
    }

    /// A value that may be missing: nothing is written when it is.
    static func buildExpression(_ line: String?) -> [Part] {
        line.map { [.line($0)] } ?? []
    }

    /// Lines made elsewhere, such as a `map` over some data.
    static func buildExpression(_ lines: [String]) -> [Part] {
        lines.map { .line($0) }
    }

    static func buildExpression(_ section: PromptSection) -> [Part] {
        [.section(title: section.title, parts: section.parts)]
    }

    /// Another prompt placed inline: a piece shared between prompts, or
    /// built by a function.
    static func buildExpression(_ text: PromptText) -> [Part] {
        text.parts
    }

    static func buildBlock(_ parts: [Part]...) -> [Part] {
        parts.flatMap(\.self)
    }

    static func buildOptional(_ part: [Part]?) -> [Part] {
        part ?? []
    }

    static func buildEither(first part: [Part]) -> [Part] {
        part
    }

    static func buildEither(second part: [Part]) -> [Part] {
        part
    }

    static func buildArray(_ parts: [[Part]]) -> [Part] {
        parts.flatMap(\.self)
    }
}
