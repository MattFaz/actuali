import Foundation
import Testing
@testable import Actuali

@MainActor
struct UnusualSpendingEvalTests {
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

    @Test(.enabled(if: !AIEval.configs(for: .unusualSpending).isEmpty))
    func explainAlerts() async throws {
        let feature = AIFeature.unusualSpending
        // Synthetic alerts, each with the reasons a sensible model may pick.
        let cases: [(String, UnusualSpending, Set<UnusualSpendingAI.Reason>)] = [
            ("airline", .init(id: "a", name: "SkyHigh Airlines", transactionDate: 20_261_203, amount: 64000, median: 21000), [.travel]),
            ("software", .init(id: "b", name: "CloudNotes Pro", transactionDate: 20_261_210, amount: 11900, median: 1000), [.renewal]),
            ("utilities", .init(id: "c", name: "Bills: Electricity", transactionDate: nil, amount: 42000, median: 18000), [.seasonal]),
            ("groceries", .init(id: "d", name: "Food: Groceries", transactionDate: nil, amount: 90000, median: 50000), [.stockingUp]),
            ("electronics", .init(id: "e", name: "Bright Electronics", transactionDate: 20_261_212, amount: 150_000, median: 4000), [.oneOff]),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (label, alert, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(spendingAlert: .init(alert)), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.completeReport(UnusualSpendingAI.prompt(context, locale: Locale(identifier: "en")), provider: config.provider)
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let reason = try UnusualSpendingAI.reason(reply.text, in: context)
                        if !expected.contains(reason) {
                            problems.append("Unexpected reason: \(reason.rawValue)")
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
