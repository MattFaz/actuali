import Foundation
import Testing
@testable import Actuali

@MainActor
struct SmartInboxEvalTests {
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

    @Test(.enabled(if: !AIEval.configs(for: .smartInbox).isEmpty))
    func choosePriority() async throws {
        let feature = AIFeature.smartInbox
        let cases: [([SmartInboxAI.Kind: Int], SmartInboxAI.Kind)] = [
            ([.rule: 17], .rule),
            ([.duplicate: 1, .rule: 5], .duplicate),
            ([.priceRise: 2], .priceRise),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (counts, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(inboxCounts: counts), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(SmartInboxAI.prompt(context, locale: Locale(identifier: "en")))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try SmartInboxAI.priority(reply.text, in: context)
                        if result.first != expected {
                            problems.append("Unexpected priority")
                        }
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                    readings.append(.init(config: config, caseName: expected.rawValue, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
