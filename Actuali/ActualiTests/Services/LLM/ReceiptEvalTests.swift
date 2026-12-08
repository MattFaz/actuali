import Foundation
import Testing
@testable import Actuali

/// Reads the photos in `dev/fixtures/receipt-eval` with the real providers
/// and compares what comes back with the known answers. For checking a model
/// before switching to it; see the README there.
///
/// Skipped unless a provider key is in the environment, so it never runs in
/// CI or in an ordinary test run: it needs the network and costs money.
struct ReceiptEvalTests {
    struct Case: Decodable {
        struct Category: Decodable {
            let id: String
            let name: String
        }

        struct Order: Decodable {
            struct Item: Decodable {
                let cents: Int
                let category: String?
            }

            /// A word the payee has to contain, in lower case.
            let payee: String
            let date: Int?
            let total: Int
            let images: [Int]
            let items: [Item]
        }

        let images: [String]
        let categories: [Category]
        let orders: [Order]
    }

    /// The share of items whose category has to be right. Not all of them:
    /// some items fit more than one category.
    static let categoryPassMark = 0.8

    private static let environment = ProcessInfo.processInfo.environment
    static let keys: [LLMProvider: String] = [
        .anthropic: environment["RECEIPT_EVAL_ANTHROPIC_KEY"],
        .openRouter: environment["RECEIPT_EVAL_OPENROUTER_KEY"],
    ].compactMapValues { $0?.isEmpty == false ? $0 : nil }

    /// `dev/fixtures/receipt-eval`, found from this file: tests run in the
    /// simulator, which reads the Mac's disk.
    private static var fixtures: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            root.deleteLastPathComponent()
        }
        return root.appending(path: "dev/fixtures/receipt-eval")
    }

    /// Every folder holding a `case.json`, the private `local` ones included.
    private static func caseFolders() -> [URL] {
        let files = FileManager.default.enumerator(at: fixtures, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        return files.filter { $0.lastPathComponent == "case.json" }
            .map { $0.deletingLastPathComponent() }
            .sorted { $0.path < $1.path }
    }

    /// What is wrong with a reading, in words. Empty when it passes.
    static func problems(in orders: [ReceiptOrder], expected: [Case.Order]) -> [String] {
        var problems: [String] = []
        if orders.count != expected.count {
            problems.append("found \(orders.count) orders, expected \(expected.count)")
        }
        var remaining = orders
        var items = 0
        var categorised = 0
        for want in expected {
            // Two orders can share a total, so the photos decide between them.
            guard let index = remaining.firstIndex(where: {
                $0.totalCents == want.total && Set($0.photoIndexes) == Set(want.images)
            }) ?? remaining.firstIndex(where: { $0.totalCents == want.total }) else {
                problems.append("no order totalling \(want.total) (\(want.payee))")
                continue
            }
            let got = remaining.remove(at: index)
            let name = "\(want.payee) \(want.total)"
            if !got.payee.lowercased().contains(want.payee) {
                problems.append("\(name): payee read as \"\(got.payee)\"")
            }
            if got.date != want.date {
                problems.append("\(name): date \(got.date.map(String.init) ?? "none"), expected \(want.date.map(String.init) ?? "none")")
            }
            if Set(got.photoIndexes) != Set(want.images) {
                problems.append("\(name): photos \(got.photoIndexes.sorted()), expected \(want.images.sorted())")
            }
            if got.items.map(\.amountCents).sorted() != want.items.map(\.cents).sorted() {
                problems.append("\(name): item prices \(got.items.map(\.amountCents).sorted()), expected \(want.items.map(\.cents).sorted())")
            }
            // Prices pair an item with its answer; equal prices are
            // interchangeable for this count.
            var answers = want.items
            for item in got.items {
                guard let match = answers.firstIndex(where: { $0.cents == item.amountCents && $0.category == item.categoryId })
                    ?? answers.firstIndex(where: { $0.cents == item.amountCents }) else { continue }
                items += 1
                categorised += answers.remove(at: match).category == item.categoryId ? 1 : 0
            }
        }
        if items > 0, Double(categorised) / Double(items) < categoryPassMark {
            problems.append("only \(categorised) of \(items) items categorised as expected")
        }
        return problems
    }

    @Test(.enabled(if: !keys.isEmpty), arguments: LLMProvider.allCases.filter { keys[$0] != nil })
    func theProviderReadsEveryCase(_ provider: LLMProvider) async throws {
        let analyzer = try provider.makeAnalyzer(apiKey: #require(Self.keys[provider]))
        let runs = Self.environment["RECEIPT_EVAL_RUNS"].flatMap(Int.init) ?? 3
        let folders = Self.caseFolders()
        try #require(!folders.isEmpty, "no cases found in \(Self.fixtures.path)")

        for folder in folders {
            let test = try JSONDecoder().decode(Case.self, from: Data(contentsOf: folder.appending(path: "case.json")))
            let images = try test.images.map { name in
                try ReceiptImage(
                    data: Data(contentsOf: folder.appending(path: name)),
                    mediaType: name.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg"
                )
            }
            let request = ReceiptRequest(
                images: images,
                categories: test.categories.map { ReceiptCategoryOption(id: $0.id, name: $0.name) },
                access: AIDataAccess(feature: .receiptImport)
            )
            for run in 1...runs {
                let started = Date()
                let analysis = try await analyzer.analyze(request)
                let problems = Self.problems(in: analysis.orders, expected: test.orders)
                let cost = analysis.usage.costUSD(
                    inputPricePerMillion: provider.prices.inputPerMillion,
                    outputPricePerMillion: provider.prices.outputPerMillion
                )
                let seconds = Date().timeIntervalSince(started)
                print(String(
                    format: "receipt-eval %@ %@ run %d: %@ in %.1fs for $%.4f",
                    provider.modelNames, folder.lastPathComponent, run, problems.isEmpty ? "PASS" : "FAIL", seconds, cost
                ))
                #expect(problems.isEmpty, "\(provider.modelNames), \(folder.lastPathComponent), run \(run): \(problems.joined(separator: "; "))")
            }
        }
    }

    /// The scoring itself, which needs no key: a reading that got a total,
    /// the grouping and the categories wrong is told so.
    @Test func aWrongReadingIsReportedInWords() {
        let expected = [
            Case.Order(payee: "amazon", date: 20_261_203, total: 5000, images: [0, 1], items: [
                .init(cents: 3000, category: "baby"), .init(cents: 1500, category: "pets"),
            ]),
        ]
        let right = ReceiptOrder(payee: "Amazon.com", date: 20_261_203, totalCents: 5000, items: [
            ReceiptItem(name: "Dog toy", amountCents: 1500, categoryId: "pets"),
            ReceiptItem(name: "Diapers", amountCents: 3000, categoryId: "baby"),
        ], photoIndexes: [1, 0])
        var wrong = right
        wrong.date = 20_260_312
        wrong.photoIndexes = [0]
        wrong.items[0].amountCents = 1400
        wrong.items[1].categoryId = nil

        #expect(Self.problems(in: [right], expected: expected).isEmpty)
        #expect(Self.problems(in: [wrong], expected: expected) == [
            "amazon 5000: date 20260312, expected 20261203",
            "amazon 5000: photos [0], expected [0, 1]",
            "amazon 5000: item prices [1400, 3000], expected [1500, 3000]",
            "only 0 of 1 items categorised as expected",
        ])
        #expect(Self.problems(in: [], expected: expected) == [
            "found 0 orders, expected 1", "no order totalling 5000 (amazon)",
        ])
    }
}
