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
            ("How much did I spend last month?", .spending(.init(period: .previous))),
            ("What did I spend last month?", .spending(.init(period: .previous))),
            ("what did i spend last month", .spending(.init(period: .previous))),
            ("What have I spent this month?", .spending(.init(period: .current))),
            ("Total spending last month", .spending(.init(period: .previous))),
            ("Show me my expenses for last month", .spending(.init(period: .previous))),
            ("How much did I spend compared to last month?", .spending(.init(period: .comparison))),
            ("How much did I spend in March?", nil),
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
            let question = "How much went to North Market this year?"
            let today = DayDate(year: 2026, month: 4, day: 10)
            let row = Transaction(id: "demo", accountId: "demo", date: 20_260_402, amount: -4250, payeeName: "North Market",
                                  cleared: true, reconciled: false, isParent: false, tombstone: false)
            let account = Account(id: "demo", name: "Bank", type: .checking, offBudget: false, closed: false, sortOrder: 0, balance: 0)
            let snapshot = AskActuali.Snapshot(today: today, transactions: [row], accounts: [account], bills: [], transfers: [])
            var source = try await snapshot.report(for: ReportLookup(), access: .init(feature: feature), currency: "AUD", questions: [])
            source.planning = true
            let rich = AIContext(access: .init(feature: feature), provided: .init(question: question), budget: Budget(), report: source)
            for _ in 1...AIEval.runs {
                let start = Date()
                var problems: [String] = []
                var cost: Double?
                do {
                    let plan = try await client.completeReport(AskActualiAI.lookupPrompt(rich, today: today), provider: config.provider)
                    let lookup = try JSONDecoder().decode(ReportLookup.self, from: Data(plan.text.utf8))
                    if lookup.includePlanning || lookup.start != "2026-01-01" || lookup.end != today.iso || !lookup.payee.localizedStandardContains("Market") {
                        problems.append("Wrong year-to-date merchant lookup \(plan.text)")
                    }
                    let selected = try await snapshot.report(for: lookup, access: .init(feature: feature), currency: "AUD", questions: [])
                    if selected.spending.amount != 4250 {
                        problems.append("Wrong source total for \(plan.text)")
                    }
                    let facts = AIContext(access: .init(feature: feature), provided: .init(question: question), budget: Budget(), report: selected)
                    let reply = try await client.completeReport(AskActualiAI.answerPrompt(facts, locale: Locale(identifier: "en")), provider: config.provider)
                    let answer = try AskActualiAI.answer(reply.text)
                    if !answer.contains("42.5") {
                        problems.append("Missing local spending total in \(answer) for \(plan.text)")
                    }
                    let prices = config.provider.prices(for: config.model)
                    if let first = plan.usage.costUSD(at: prices), let second = reply.usage.costUSD(at: prices) {
                        cost = first + second
                    }
                } catch { problems.append(error.localizedDescription) }
                readings.append(.init(config: config, caseName: question, problems: problems, seconds: Date().timeIntervalSince(start), costUSD: cost))
            }
            for (text, expected) in cases {
                let context = AIContext(access: .init(feature: feature), provided: .init(question: text), budget: Budget())
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var problems: [String] = []
                    var cost: Double?
                    do {
                        let reply = try await client.completeReport(AskActualiAI.prompt(context, provider: config.provider, after: nil), provider: config.provider)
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
