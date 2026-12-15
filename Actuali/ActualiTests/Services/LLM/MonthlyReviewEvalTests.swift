import Foundation
import Testing
@testable import Actuali

@MainActor
struct MonthlyReviewEvalTests {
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

    @Test(.enabled(if: !AIEval.configs(for: .monthlyReview).isEmpty))
    func summarizeCashFlow() async throws {
        let feature = AIFeature.monthlyReview
        let cases = [(500, "surplus"), (-500, "deficit")]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (amount, expected) in cases {
                let row = Transaction(id: "demo", accountId: "demo", date: 20_260_102, amount: amount, cleared: true, reconciled: false, isParent: false, tombstone: false)
                let review = MonthlyReview(month: "2026-01", transactions: [row], offBudgetAccountIds: [], categories: [])
                let context = AIContext(access: .init(feature: feature), provided: .init(monthlyTrends: .init(review)), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.complete(MonthlyReviewAI.prompt(context, locale: Locale(identifier: "en")))
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try MonthlyReviewAI.summary(reply.text)
                        if !result.localizedCaseInsensitiveContains(expected) {
                            problems.append("Check wording for \(expected): \(result)")
                        }
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                    readings.append(.init(config: config, caseName: expected, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
