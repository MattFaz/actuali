import Foundation
import Testing
@testable import Actuali

struct StatementReaderTests {
    @MainActor
    private struct StubBudgetData: AIBudgetData {
        func aiCategories() -> [AICategory] {
            [AICategory(id: "cat-1", name: "SECRET_CATEGORY")]
        }

        func aiAccounts() -> [AINamedItem] {
            [AINamedItem(id: "acct-1", name: "SECRET_ACCOUNT")]
        }

        func aiPayees(for description: String, feature: AIFeature) -> [String] {
            ["SECRET_PAYEE"]
        }
    }

    private struct CapturingClient: LLMClient {
        let replyText: String
        let onPrompt: @Sendable (AIPrompt) -> Void

        func checkAccess() async throws {}

        func complete(_ prompt: AIPrompt) async throws -> AIReply {
            onPrompt(prompt)
            return AIReply(text: replyText, usage: LLMUsage(inputTokens: 100, outputTokens: 50))
        }
    }

    private actor SequenceClient: LLMClient {
        private var replies: [String]

        init(_ replies: [String]) {
            self.replies = replies
        }

        func checkAccess() async throws {}

        func complete(_ prompt: AIPrompt) async throws -> AIReply {
            AIReply(text: replies.removeFirst(), usage: LLMUsage(inputTokens: 10, outputTokens: 10))
        }
    }

    @Test func chunksLongPagesRespectingLineLimitAndRepeatingHeader() {
        let page = (1...60).map { "line \($0)" }.joined(separator: "\n")
        let chunks = StatementReader.textChunks(from: [page], maxLines: 25)
        #expect(chunks.count == 3)
        #expect(chunks[0].components(separatedBy: "\n").count == 25)
        let lastLines = chunks[2].components(separatedBy: "\n")
        #expect(lastLines.prefix(3) == ["line 1", "line 2", "line 3"])
        #expect(lastLines.count == 13)
    }

    @Test(arguments: ["04/%d/2026", "04/%d", "%d Apr", "Apr %d"])
    func repeatsOnlyTheColumnNamesNeverATransaction(dateFormat: String) {
        let rows = (10...29).map { String(format: dateFormat, $0) + " Shop 5.00" }
        let first = (["My Bank", "Date Description Withdrawal"] + rows).joined(separator: "\n")
        let second = rows.joined(separator: "\n")
        let chunks = StatementReader.textChunks(from: [first, second], maxLines: 15)
        let all = chunks.joined(separator: "\n").components(separatedBy: "\n")

        #expect(all.count { $0.contains("Shop") } == rows.count * 2)
        // Page two prints no column names, so it takes page one's.
        #expect(chunks.allSatisfy { $0.contains("Date Description Withdrawal") })
    }

    @Test @MainActor func readsACardBalanceAsMoneyOwed() async throws {
        let json = """
        {
          "is_credit_card": true,
          "opening_balance": 100.00, "has_opening_balance": true,
          "closing_balance": 150.00, "has_closing_balance": true,
          "transactions": [
            {"date": "2026-04-01", "payee": "Shop", "description": "Shop", "amount": -50.00,
             "reference": "", "balance": 0, "has_balance": false}
          ]
        }
        """
        let context = AIContext(
            access: AIDataAccess(feature: .statementReconcile),
            provided: AIProvided(statementPageTexts: ["01/04/2026 Shop 50.00"]),
            budget: StubBudgetData()
        )
        let document = try await StatementReader.read(context, with: CapturingClient(replyText: json) { _ in }).document
        #expect(document.closingBalanceCents == -15000)
        #expect(document.validation.status == .passed)
    }

    @Test @MainActor func capsTextPagesSentToAI() async throws {
        let json = """
        {
          "is_credit_card": false,
          "opening_balance": 0,
          "has_opening_balance": false,
          "closing_balance": 0,
          "has_closing_balance": false,
          "transactions": [
            {
              "date": "2026-04-01",
              "payee": "Shop",
              "description": "Shop",
              "amount": -10.00,
              "reference": "",
              "balance": 0,
              "has_balance": false
            }
          ]
        }
        """
        nonisolated(unsafe) var callCount = 0
        let client = CapturingClient(replyText: json) { _ in callCount += 1 }
        let pages = (1...10).map { "01/04/2026 Page \($0) Shop -10.00" }
        let context = AIContext(
            access: AIDataAccess(feature: .statementReconcile),
            provided: AIProvided(statementPageTexts: pages),
            budget: StubBudgetData()
        )
        let result = try await StatementReader.read(context, with: client)
        #expect(callCount == StatementReader.maxTextPages)
        #expect(result.pagesProcessed == StatementReader.maxTextPages)
        #expect(result.document.validation.issues.first?.contains("4") == true)
    }

    @Test @MainActor func neverSendsBudgetDataInStatementPrompt() async throws {
        let json = """
        {
          "is_credit_card": false,
          "opening_balance": 1000.00,
          "has_opening_balance": true,
          "closing_balance": 900.00,
          "has_closing_balance": true,
          "transactions": [
            {
              "date": "2026-04-01",
              "payee": "Swiggy",
              "description": "UPI SWIGGY 412345678901",
              "amount": -100.00,
              "reference": "412345678901",
              "balance": 900.00,
              "has_balance": true
            }
          ]
        }
        """
        nonisolated(unsafe) var capturedPrompt: AIPrompt?
        let client = CapturingClient(replyText: json) { capturedPrompt = $0 }
        let context = AIContext(
            access: AIDataAccess(feature: .statementReconcile),
            provided: AIProvided(statementPageTexts: ["01/04/2026 UPI SWIGGY -100.00 900.00"]),
            budget: StubBudgetData()
        )
        let manifest = AIManifest(access: AIDataAccess(feature: .statementReconcile), context: context)
        #expect(manifest.lines.count == 1)
        #expect(manifest.lines[0].data == .statementPages)

        let result = try await StatementReader.read(context, with: client)
        #expect(result.document.lines.count == 1)
        #expect(result.document.lines[0].amountCents == -10000)
        #expect(result.document.validation.status == .passed)

        let body = try #require(capturedPrompt?.text)
        #expect(!body.contains("SECRET_CATEGORY"))
        #expect(!body.contains("SECRET_ACCOUNT"))
        #expect(!body.contains("SECRET_PAYEE"))
    }

    @Test func skipsTrailingUndatedBoilerplatePagesAndPrefersTableHeader() {
        let page1 = """
        PAYMENT SUMMARY
        01/04/2026 - 30/04/2026
        DATE  TRANSACTION DETAILS  AMOUNT
        02/04/2026  ACME MART  50.00 Dr
        """
        let page2 = """
        05/04/2026  CAFE  12.00 Dr
        """
        let page3 = """
        Schedule of charges
        Call 1800-22-4444
        3.75% from 11 July to 20th July (10 days) 123.29
        123.29
        25th Sep  Purchase  5000
        1st Oct  Joining Fees  1000
        """
        let chunks = StatementReader.textChunks(from: [page1, page2, page3], maxLines: 2)
        #expect(!chunks.isEmpty)
        #expect(chunks.allSatisfy { !$0.contains("Schedule of charges") && !$0.contains("Joining Fees") })
        #expect(chunks.last?.contains("DATE  TRANSACTION DETAILS  AMOUNT") == true)
        #expect(chunks.last?.contains("PAYMENT SUMMARY") == false)
    }

    /// A page that is wrongly taken for boilerplate loses its transactions without a word.
    @Test(arguments: [
        "14 March 2026  CAFE  12.00",
        "14 March  CAFE  12.00",
        "14.03.  14.03.  CAFE  12.00",
        "2  14/03/2026  CAFE  12.00",
        "VISA 1234  14 Mar 2026  CAFE  12.00",
    ])
    func keepsLaterPagesHoweverTheirRowsPrintTheDate(row: String) {
        let first = "01/03/2026 - 31/03/2026\nDate  Description  Amount\n\(row)"
        let chunks = StatementReader.textChunks(from: [first, row])
        #expect(chunks.count == 2)
        #expect(chunks.last?.hasSuffix(row) == true)
    }

    @Test(arguments: ["%d March", "%d.03."])
    func neverRepeatsARowWithALessCommonDate(dateFormat: String) {
        let rows = (10...29).map { String(format: dateFormat, $0) + " Shop 5.00" }
        let chunks = StatementReader.textChunks(from: [rows.joined(separator: "\n")], maxLines: 5)
        let all = chunks.joined(separator: "\n").components(separatedBy: "\n")
        #expect(all.count == rows.count)
    }

    @Test func repeatsTheTableHeaderNotTheDueDateStrip() {
        let page = """
        Payment Due Date  Total Amount Due  Minimum Amount Due
        20/04/2026  250.00  25.00
        Date  Description  Debit  Credit
        02/04/2026  ACME MART  50.00
        03/04/2026  CAFE  12.00
        """
        let chunks = StatementReader.textChunks(from: [page], maxLines: 4)
        #expect(chunks.last == "Date  Description  Debit  Credit\n03/04/2026  CAFE  12.00")
    }

    @Test @MainActor func emptyTrailingChunkDoesNotOverwriteClosingBalance() async throws {
        let firstReply = """
        {
          "is_credit_card": true,
          "opening_balance": 0, "has_opening_balance": false,
          "closing_balance": 60.00, "has_closing_balance": true,
          "transactions": [
            {"date": "2026-04-01", "payee": "Shop", "description": "Shop", "amount": -50.00,
             "reference": "", "balance": 0, "has_balance": false}
          ]
        }
        """
        let secondReply = """
        {
          "is_credit_card": true,
          "opening_balance": 0, "has_opening_balance": false,
          "closing_balance": 8813.65, "has_closing_balance": true,
          "transactions": []
        }
        """
        let twoPageContext = AIContext(
            access: AIDataAccess(feature: .statementReconcile),
            provided: AIProvided(statementPageTexts: ["01/04/2026 Shop 50.00", "02/04/2026 Cafe 10.00"]),
            budget: StubBudgetData()
        )
        let doc = try await StatementReader.read(twoPageContext, with: SequenceClient([firstReply, secondReply])).document
        #expect(doc.closingBalanceCents == -6000)
    }

    /// A long account summary can print the two balances in different chunks.
    @Test @MainActor func readsTheOpeningBalanceFromAChunkAfterTheClosingBalance() async throws {
        func reply(opening: String?, closing: String?, transactions: String = "") -> String {
            """
            {
              "is_credit_card": false,
              "opening_balance": \(opening ?? "0"), "has_opening_balance": \(opening != nil),
              "closing_balance": \(closing ?? "0"), "has_closing_balance": \(closing != nil),
              "transactions": [\(transactions)]
            }
            """
        }
        let shop = """
        {"date": "2026-04-01", "payee": "Shop", "description": "Shop", "amount": -50.00,
         "reference": "", "balance": 0, "has_balance": false}
        """
        let context = AIContext(
            access: AIDataAccess(feature: .statementReconcile),
            provided: AIProvided(statementPageTexts: ["Closing 50.00", "Opening 100.00", "01/04/2026 Shop 50.00"]),
            budget: StubBudgetData()
        )
        let client = SequenceClient([
            reply(opening: nil, closing: "50.00"),
            reply(opening: "100.00", closing: nil),
            reply(opening: nil, closing: nil, transactions: shop),
        ])
        let document = try await StatementReader.read(context, with: client).document
        #expect(document.openingBalanceCents == 10000)
        #expect(document.validation.status == .passed)
    }
}
