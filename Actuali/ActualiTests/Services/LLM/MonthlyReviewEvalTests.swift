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
        let cases = [(500, "surplus", false), (-500, "deficit", false), (-4250, "deficit", true)]
        var readings: [AIEval.Reading] = []
        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for (amount, expected, detailed) in cases {
                let row = Transaction(id: "demo", accountId: "demo", date: 20_260_102, amount: amount, payeeName: "North Market", categoryName: "Groceries", cleared: true, reconciled: false, isParent: false, tombstone: false)
                let review = MonthlyReview(month: "2026-01", transactions: [row], offBudgetAccountIds: [], categories: [])
                let source = AIReport(currency: "AUD", period: "2026-01", current: [row], previous: [])
                let context = AIContext(access: .init(feature: feature), provided: .init(monthlyTrends: .init(review)), budget: Budget(), report: detailed ? source : nil)
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.completeReport(MonthlyReviewAI.prompt(context, locale: Locale(identifier: "en")), provider: config.provider)
                        cost = reply.usage.costUSD(at: config.provider.prices(for: config.model))
                        let result = try MonthlyReviewAI.summary(reply.text, detailed: detailed)
                        if detailed, !result.contains("42.50"), !result.contains("42.5") {
                            problems.append("Missing actual amount")
                        }
                        if !result.localizedCaseInsensitiveContains(expected) {
                            problems.append("Check wording for \(expected): \(result)")
                        }
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                    readings.append(.init(config: config, caseName: detailed ? "Detailed deficit" : expected, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
