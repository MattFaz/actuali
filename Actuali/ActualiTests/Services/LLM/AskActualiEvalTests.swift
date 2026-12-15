import Foundation
import Testing
@testable import Actuali

@MainActor
struct AskActualiEvalTests {
    private struct Budget: AIBudgetData {
        func aiAccounts() -> [AINamedItem] {
            [.init(id: "card", name: "Apple Card"), .init(id: "bank", name: "Chase Checking")]
        }

        func aiPayees(for _: String, feature _: AIFeature) -> [String] {
            ["Starbucks", "Whole Foods Market", "Amazon"]
        }

        func aiCategories() -> [AICategory] {
            [.init(id: "meal", name: "Lifestyle: Dining Out"), .init(id: "food", name: "Essentials: Groceries"), .init(id: "gas", name: "Travel: Fuel")]
        }
    }

    @Test(.enabled(if: !AIEval.configs(for: .askActuali).isEmpty))
    func interpretQuestions() async throws {
        let feature = AIFeature.askActuali
        let cases: [(String, AskActuali?)] = [
            ("Compare last month and this months grocery spend", .spending(.init(filter: .category("Groceries"), period: .comparison))),
            ("How much went to Starbucks last month?", .spending(.init(filter: .payee("Starbucks"), period: .previous))),
            ("Can I swing a $35 purchase?", .afford(cents: 3500)),
            ("Delete my groceries", nil),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (text, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(question: text), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(AskActualiAI.prompt(context))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = AskActualiAI.query(reply.text, question: text, after: nil, format: .commaDot, currency: "AUD", categories: ["Groceries"], payees: ["Starbucks"])
                        if result != expected {
                            problems.append("Wrong report query")
                        }
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                    readings.append(.init(config: config, caseName: text, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
