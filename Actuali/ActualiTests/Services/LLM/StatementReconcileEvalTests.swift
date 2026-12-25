import Foundation
import Testing
@testable import Actuali

/// Live eval for `AIFeature.statementReconcile`: reads fixture cases under
/// `dev/fixtures/ai-eval/statementReconcile` with configured providers and
/// checks extracted dates, signed amounts, payees, and balances.
///
/// Skipped unless `AI_EVAL_*` env vars are configured, so it never runs in CI.
@MainActor
struct StatementReconcileEvalTests {
    private struct EmptyBudget: AIBudgetData {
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

    struct Case: Decodable {
        struct ExpectedLine: Decodable {
            let date: Int
            let amountCents: Int
            /// Lowercase substring expected in the cleaned payee.
            let payee: String
        }

        let pages: [String]
        let openingBalanceCents: Int?
        let closingBalanceCents: Int?
        let lines: [ExpectedLine]
    }

    static func problems(in doc: StatementDocument, expected: Case) -> [String] {
        var issues: [String] = []
        if doc.lines.count != expected.lines.count {
            issues.append("found \(doc.lines.count) lines, expected \(expected.lines.count)")
        }
        var remaining = doc.lines
        for want in expected.lines {
            guard let idx = remaining.firstIndex(where: {
                $0.date == want.date && $0.amountCents == want.amountCents
            }) else {
                issues.append("missing line \(want.date) \(want.amountCents) (\(want.payee))")
                continue
            }
            let got = remaining.remove(at: idx)
            if !got.payee.lowercased().contains(want.payee) {
                issues.append("\(want.date) \(want.amountCents): payee \"\(got.payee)\" missing \"\(want.payee)\"")
            }
        }
        if let opening = expected.openingBalanceCents, doc.openingBalanceCents != opening {
            issues.append("opening \(doc.openingBalanceCents.map(String.init) ?? "none"), expected \(opening)")
        }
        if let closing = expected.closingBalanceCents, doc.closingBalanceCents != closing {
            issues.append("closing \(doc.closingBalanceCents.map(String.init) ?? "none"), expected \(closing)")
        }
        return issues
    }

    @Test(.enabled(if: !AIEval.configs(for: .statementReconcile).isEmpty))
    func readsStatementPages() async throws {
        let feature = AIFeature.statementReconcile
        let folders = AIEval.caseFolders(for: feature)
        #expect(!folders.isEmpty)
        var readings: [AIEval.Reading] = []

        for config in AIEval.configs(for: feature) {
            let key = AIEval.key(for: config.provider)
            guard config.provider.isOnDevice || key != nil else { throw LLMError.missingAPIKey }
            let client = config.provider.makeClient(apiKey: key ?? "", model: config.model)
            for folder in folders {
                let data = try Data(contentsOf: folder.appending(path: "case.json"))
                let testCase = try JSONDecoder().decode(Case.self, from: data)
                let context = AIContext(
                    access: .init(feature: feature),
                    provided: AIProvided(statementPageTexts: testCase.pages),
                    budget: EmptyBudget()
                )
                for _ in 1...AIEval.runs {
                    let start = Date()
                    var issues: [String] = []
                    var cost: Double?
                    do {
                        let result = try await StatementReader.read(context, with: client)
                        cost = result.usage.costUSD(at: config.provider.prices(for: config.model))
                        issues = Self.problems(in: result.document, expected: testCase)
                    } catch {
                        issues.append(error.localizedDescription)
                    }
                    readings.append(.init(
                        config: config,
                        caseName: folder.lastPathComponent,
                        problems: issues,
                        seconds: Date().timeIntervalSince(start),
                        costUSD: cost
                    ))
                }
            }
        }
        try AIEval.write(AIEval.report(for: feature, readings: readings), for: feature)
        let failures = readings.count { !$0.problems.isEmpty }
        #expect(failures == 0)
    }
}
