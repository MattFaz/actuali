import Foundation
import Testing
@testable import Actuali

@MainActor
struct RuleSuggestionEvalTests {
    private struct Budget: AIBudgetData {
        func aiAccounts() -> [AINamedItem] {
            []
        }

        func aiPayees(for _: String, feature _: AIFeature) -> [String] {
            []
        }

        func aiCategories() -> [AICategory] {
            []
        }
    }

    @Test(.enabled(if: !AIEval.configs(for: .ruleSuggestions).isEmpty))
    func reviewRuleScope() async throws {
        let feature = AIFeature.ruleSuggestions
        let cases: [(String, String, RuleSuggestionAI.Review.Scope)] = [
            ("Blue Bottle Coffee", "Coffee", .consistent),
            ("Amazon", "Pet supplies", .mixed),
            ("City Water Utility", "Water bills", .consistent),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (label, category, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(rulePair: .init(payee: label, category: category)), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(RuleSuggestionAI.prompt(context, locale: Locale(identifier: "en")))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try RuleSuggestionAI.review(reply.text, in: context)
                        if result.scope != expected {
                            problems.append("Unexpected rule scope")
                        }
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                    readings.append(.init(config: config, caseName: label, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
