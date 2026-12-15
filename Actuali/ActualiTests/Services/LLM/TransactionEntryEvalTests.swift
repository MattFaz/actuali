import Foundation
import Testing
@testable import Actuali

@MainActor
struct TransactionEntryEvalTests {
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

    @Test(.enabled(if: !AIEval.configs(for: .transactionEntry).isEmpty))
    func matchDescription() async throws {
        let feature = AIFeature.transactionEntry
        let cases = [
            ("30 at Wholefoods using Chase for food shopping", ["food"]),
            ("30 at Wholefoods using Chase split 20 supermarket and 10 lunch", ["food", "meal"]),
        ]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (text, expected) in cases {
                let draft = TransactionTextParser.draft(text, accounts: [], categories: [])
                let context = AIContext(access: .init(feature: feature), provided: .init(transactionDescription: text), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(TransactionEntryAI.prompt(context))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try TransactionEntryAI.applying(reply.text, context: context, to: draft)
                        let categories = result.splitLines.isEmpty ? [result.categoryId] : result.splitLines.map(\.categoryId)
                        if categories != expected.map(Optional.some) {
                            problems.append("Wrong categories")
                        }
                        if result.payee != "Whole Foods Market" {
                            problems.append("Wrong payee")
                        }
                        if result.accountId != "bank" {
                            problems.append("Wrong account")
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
