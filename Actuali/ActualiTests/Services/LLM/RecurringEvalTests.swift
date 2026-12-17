import Foundation
import Testing
@testable import Actuali

@MainActor
struct RecurringEvalTests {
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

    @Test(.enabled(if: !AIEval.configs(for: .recurringTransactions).isEmpty))
    func identifyRecurringTransactions() async throws {
        let feature = AIFeature.recurringTransactions
        let cases: [(String, [String], Set<String>)] = [
            ("bills", ["City Water", "Netflix", "Grocery Mart"], ["City Water", "Netflix"]),
            ("shopping", ["Corner Cafe", "Shell Fuel", "Takeaway Pizza"], []),
            ("loans", ["Home loan", "Car insurance", "Bright Electronics"], ["Home loan", "Car insurance"]),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (label, names, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(recurringPayees: names), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.completeReport(RecurringAI.prompt(context, locale: Locale(identifier: "en")), provider: config.provider)
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try RecurringAI.recurringPayees(reply.text, in: context)
                        if result != expected {
                            problems.append("Unexpected recurring payees: \(result.sorted())")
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
