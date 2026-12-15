import Foundation
import Testing
@testable import Actuali

@MainActor
struct PayeeCleanupEvalTests {
    private struct Budget: AIBudgetData {
        func aiAccounts() -> [AINamedItem] {
            [.init(id: "card", name: "Apple Card"), .init(id: "bank", name: "Chase Checking")]
        }

        func aiPayees(for description: String, feature: AIFeature) -> [String] {
            let names = (1...35).map { "Store \($0)" } + ["Starbucks", "Whole Foods Market", "Amazon"]
            return BudgetStore.entryPayees(names.map { Payee(id: $0, name: $0) }, for: description, feature: feature)
        }

        func aiCategories() -> [AICategory] {
            [.init(id: "meal", name: "Lifestyle: Dining Out"), .init(id: "food", name: "Essentials: Groceries"), .init(id: "gas", name: "Travel: Fuel")]
        }
    }

    @Test(.enabled(if: !AIEval.configs(for: .payeeCleanup).isEmpty))
    func matchMerchants() async throws {
        let feature = AIFeature.payeeCleanup
        let cases: [(String, String?)] = [
            ("POS PURCHASE SQ *WHOLE FDS #123", "Whole Foods Market"),
            ("TST *STARBUCKS #42", "Starbucks"),
            ("AMZN MKTP US*2H4LK", "Amazon"),
            ("NORTHSIDE PHARMACY", nil),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (label, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(transactionDescription: label), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(PayeeCleanupAI.prompt(context, locale: Locale(identifier: "en")))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try PayeeCleanupAI.match(reply.text, in: context)
                        if result.name != expected {
                            problems.append("Unexpected payee")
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
