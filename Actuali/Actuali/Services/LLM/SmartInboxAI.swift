import Foundation

enum SmartInboxAI {
    enum Kind: String, Codable, CaseIterable {
        case duplicate, priceRise, category, payee, rule

        var description: String {
            switch self {
            case .duplicate: "possible repeated charge"
            case .priceRise: "increased scheduled payment"
            case .category: "missing category"
            case .payee: "merchant name match"
            case .rule: "suggested rule to automatically assign a category to a payee. Check whether purchases from that payee consistently belong in the same category"
            }
        }
    }

    struct Priority: Decodable {
        let first: Kind
        let reason: String
    }

    static func prompt(_ context: AIContext, locale: Locale) throws -> AIPrompt {
        let available = Kind.allCases.filter { context.inboxCounts[$0, default: 0] > 0 }
        guard !available.isEmpty else { throw LLMError.invalidResponse }
        let choices = try String(decoding: JSONEncoder().encode(available), as: UTF8.self)
        return AIPrompt(
            system: """
            Help someone triage their budget inbox. Pick one listed type to review first, weighing potential money errors against repetitive work.
            Use only types with a supplied count. In reason, name the chosen task in everyday language and explain what to check and why in one short sentence in the requested language.
            Focus on the suggested bookkeeping task. Do not give spending advice. Suggestions are unverified. Never claim a charge is wrong or recommend merging, deleting or saving. No numbers, invented details or markdown.
            """,
            images: [], text: PromptText {
                "Response language: \(locale.language.languageCode?.identifier ?? "en")"
                for kind in available {
                    if let count = context.inboxCounts[kind] {
                        "\(kind.rawValue): \(count) (\(kind.description))"
                    }
                }
            }.text,
            schemaName: "inbox_priority",
            schema: Data(#"{"type":"object","properties":{"first":{"type":"string","enum":\#(choices)},"reason":{"type":"string"}},"required":["first","reason"],"additionalProperties":false}"#.utf8)
        )
    }

    static func priority(_ text: String, in context: AIContext) throws -> Priority {
        guard let result = try? JSONDecoder().decode(Priority.self, from: Data(text.utf8)),
              context.inboxCounts[result.first, default: 0] > 0,
              !result.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              result.reason.count <= 400 else { throw LLMError.invalidResponse }
        return result
    }
}

extension SmartInboxItem {
    var kind: SmartInboxAI.Kind {
        switch suggestion {
        case .category: .category
        case .payee: .payee
        case .duplicate: .duplicate
        case .priceRise: .priceRise
        case .rule: .rule
        }
    }
}
