import Foundation
import FoundationModels
import Synchronization
import Testing
@testable import Actuali

/// The requests one client sent, body included.
private final class CapturedRequests: Sendable {
    let all = Mutex<[(request: URLRequest, body: Data)]>([])

    func first() throws -> (request: URLRequest, body: [String: Any]) {
        let sent = try #require(all.withLock { $0.first })
        let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        return (sent.request, body)
    }
}

private let categories = [AICategory(id: "cat-food", name: "Everyday: Groceries")]
private let images = [
    AIImage(data: Data("first".utf8), mediaType: "image/jpeg"),
    AIImage(data: Data("second".utf8), mediaType: "image/png"),
]
private let ordersJSON = #"{"orders":[{"payee":"Amazon","date":"2026-12-05","total":12.99,"items":[{"name":"Olive oil","amount":12.99,"category_id":"cat-food"}]}]}"#
private let expectedOrders = [ReceiptOrder(
    payee: "Amazon",
    date: 20_261_205,
    totalCents: 1299,
    items: [ReceiptItem(name: "Olive oil", amountCents: 1299, categoryId: "cat-food")]
)]

/// A question as a feature would ask it. The clients know nothing of
/// receipts: they send what they are given.
private let prompt = AIPrompt(
    system: "Read the receipts.",
    images: images,
    text: "Extract the orders.",
    schemaName: "receipt_orders",
    schema: Data(#"{"type":"object"}"#.utf8)
)

/// The budget as a context sees it, counting how often it is asked.
@MainActor
private final class StubBudget: AIBudgetData {
    var categories: [AICategory]
    private(set) var reads = 0

    init(_ categories: [AICategory]) {
        self.categories = categories
    }

    func aiAccounts() -> [AINamedItem] {
        reads += 1
        return [.init(id: "checking", name: "Private Checking")]
    }

    func aiPayees(for _: String, feature _: AIFeature) -> [String] {
        reads += 1
        return ["Private Merchant"]
    }

    func aiCategories() -> [AICategory] {
        reads += 1
        return categories
    }
}

/// A client that answers with a canned reply and keeps what it was asked.
private final class StubClient: LLMClient {
    let reply: AIReply
    let asked = Mutex<[AIPrompt]>([])

    init(_ text: String) {
        reply = AIReply(text: text, usage: LLMUsage(inputTokens: 10, outputTokens: 5))
    }

    func complete(_ prompt: AIPrompt) async throws -> AIReply {
        asked.withLock { $0.append(prompt) }
        return reply
    }

    func checkAccess() async throws {}
}

private func stubSession(
    status: Int = 200,
    body: String,
    captured: CapturedRequests = CapturedRequests()
) -> URLSession {
    StubTransport.session { request in
        captured.all.withLock { $0.append((request, request.bodyData)) }
        return StubTransport.Response(status: status, contentType: "application/json", body: Data(body.utf8))
    }
}

/// `value` as a JSON string literal, quotes included.
private func jsonString(_ value: String) throws -> String {
    try #require(String(data: JSONEncoder().encode(value), encoding: .utf8))
}

struct AnthropicClientTests {
    private func response(stopReason: String = "end_turn", text: String = ordersJSON) throws -> String {
        // A thinking block precedes the answer on current models and carries
        // no `text`.
        try #"{"content":[{"type":"thinking","thinking":""},{"type":"text","text":\#(jsonString(text))}],"stop_reason":"\#(stopReason)","usage":{"input_tokens":2900,"output_tokens":850}}"#
    }

    @Test func sendsImagesPromptAndSchemaToTheMessagesAPI() async throws {
        let captured = CapturedRequests()
        let client = try AnthropicClient(apiKey: "sk-test", model: "claude-sonnet-5-5",
                                         session: stubSession(body: response(), captured: captured))

        _ = try await client.complete(prompt)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["system"] as? String == "Read the receipts.")

        let message = try #require((body["messages"] as? [[String: Any]])?.first)
        let content = try #require(message["content"] as? [[String: Any]])
        // Each image follows its number, which the reply uses to say which
        // images show an order.
        #expect(content.map { $0["type"] as? String } == ["text", "image", "text", "image", "text"])
        #expect(content[2]["text"] as? String == "Image 2:")
        let source = try #require(content[3]["source"] as? [String: String])
        #expect(source == [
            "type": "base64",
            "media_type": "image/png",
            "data": Data("second".utf8).base64EncodedString(),
        ])
        #expect(content[4]["text"] as? String == "Extract the orders.")

        let format = try #require((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["schema"] as? [String: String] == ["type": "object"])
    }

    @Test func returnsTheReplyAndTokenUsage() async throws {
        let client = try AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: stubSession(body: response()))

        let analysis = try await client.complete(prompt)

        #expect(analysis.text == ordersJSON)
        #expect(analysis.usage == LLMUsage(inputTokens: 2900, outputTokens: 850))
    }

    @Test(arguments: [("refusal", LLMError.refused), ("max_tokens", LLMError.truncated)])
    func aStopReasonThatIsNotAnAnswerIsAnError(_ stopReason: String, _ expected: LLMError) async throws {
        let client = try AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: stubSession(body: response(stopReason: stopReason, text: "")))

        await #expect(throws: expected) {
            _ = try await client.complete(prompt)
        }
    }

    @Test(arguments: [
        (401, LLMError.unauthorized),
        (402, LLMError.insufficientCredits),
        (429, LLMError.rateLimited),
        (400, LLMError.httpError(statusCode: 400, message: "model: not found")),
    ])
    func anErrorStatusMapsToItsError(_ status: Int, _ expected: LLMError) async {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"model: not found"}}"#
        let client = AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: stubSession(status: status, body: body))

        await #expect(throws: expected) {
            _ = try await client.complete(prompt)
        }
    }

    @Test func aBodyThatIsNotAMessageIsAnInvalidResponse() async {
        let client = AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: stubSession(body: "<html>"))

        await #expect(throws: LLMError.invalidResponse) {
            _ = try await client.complete(prompt)
        }
    }

    @Test func aTransportFailureIsANetworkError() async {
        let session = StubTransport.session { _ in throw URLError(.notConnectedToInternet) }
        let client = AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: session)

        do {
            _ = try await client.complete(prompt)
            Issue.record("expected a network error")
        } catch LLMError.networkError {
            // Expected: the message is the system's, so only the case matters.
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}

/// "Test Connection": each provider is asked about the key through a lookup
/// that sends no photo and spends no tokens.
struct LLMClientAccessCheckTests {
    @Test func anthropicLooksItsModelUpWithTheKey() async throws {
        let captured = CapturedRequests()
        let client = AnthropicClient(apiKey: "sk-test", model: "claude-sonnet-5-5",
                                     session: stubSession(body: #"{"type":"model","id":"claude-sonnet-5-5"}"#, captured: captured))

        try await client.checkAccess()

        let request = try #require(captured.all.withLock { $0.first?.request })
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models/claude-sonnet-5-5")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }

    @Test func openRouterAsksAboutTheKey() async throws {
        let captured = CapturedRequests()
        let client = OpenRouterClient(apiKey: "sk-or-test", model: "openai/gpt-6-luna", session: stubSession(body: #"{"data":{"label":"test"}}"#, captured: captured))

        try await client.checkAccess()

        let request = try #require(captured.all.withLock { $0.first?.request })
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
    }

    @Test func aRejectedKeyIsReported() async {
        let anthropic = AnthropicClient(apiKey: "k", model: "claude-sonnet-5-5", session: stubSession(status: 401, body: "{}"))
        let openRouter = OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(status: 401, body: "{}"))

        await #expect(throws: LLMError.unauthorized) { try await anthropic.checkAccess() }
        await #expect(throws: LLMError.unauthorized) { try await openRouter.checkAccess() }
    }
}

struct OpenRouterClientTests {
    private func response(
        content: String = ordersJSON,
        finishReason: String = "stop",
        refusal: String? = nil,
        usage: String = #"{"prompt_tokens":3100,"completion_tokens":400,"cost":0.0042}"#
    ) throws -> String {
        let refusalJSON = try refusal.map(jsonString) ?? "null"
        return try #"{"choices":[{"message":{"content":\#(jsonString(content)),"refusal":\#(refusalJSON)},"finish_reason":"\#(finishReason)"}],"usage":\#(usage)}"#
    }

    @Test func sendsNumberedImagesPromptAndStrictSchemaInOneRequest() async throws {
        let captured = CapturedRequests()
        let client = try OpenRouterClient(apiKey: "sk-or-test", model: "openai/gpt-6-luna", session: stubSession(body: response(), captured: captured))

        _ = try await client.complete(prompt)

        #expect(captured.all.withLock { $0.count } == 1)
        let (sent, body) = try captured.first()
        #expect(sent.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
        #expect(body["model"] as? String == "openai/gpt-6-luna")
        // Without a limit OpenRouter refuses the request on a low balance.
        #expect(body["max_tokens"] as? Int == 8000)

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] as? String == "Read the receipts.")
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image_url", "text", "image_url", "text"])
        #expect(content[2]["text"] as? String == "Image 2:")
        #expect(content[3]["image_url"] as? [String: String] == [
            "url": "data:image/png;base64,\(Data("second".utf8).base64EncodedString())",
        ])
        #expect(content[4]["text"] as? String == "Extract the orders.")

        let format = try #require(body["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let jsonSchema = try #require(format["json_schema"] as? [String: Any])
        #expect(jsonSchema["strict"] as? Bool == true)
        #expect(jsonSchema["name"] as? String == "receipt_orders")
        #expect(jsonSchema["schema"] as? [String: String] == ["type": "object"])
    }

    @Test func returnsTheReplyAndTheCostOpenRouterCharged() async throws {
        let client = try OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(body: response()))

        let analysis = try await client.complete(prompt)

        #expect(analysis.text == ordersJSON)
        #expect(analysis.usage == LLMUsage(inputTokens: 3100, outputTokens: 400, reportedCostUSD: 0.0042))
    }

    @Test func aRefusalIsAnError() async throws {
        let client = try OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(body: response(refusal: "I can't help with that.")))

        await #expect(throws: LLMError.refused) { _ = try await client.complete(prompt) }
    }

    @Test func anAnswerCutOffAtTheTokenLimitIsAnError() async throws {
        let client = try OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(body: response(finishReason: "length")))

        await #expect(throws: LLMError.truncated) { _ = try await client.complete(prompt) }
    }

    /// OpenRouter answers 200 when the model it routed to fails mid-request.
    @Test func anErrorInsideASuccessfulResponseIsAnError() async {
        let body = #"{"error":{"code":502,"message":"Provider returned error"}}"#
        let client = OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(body: body))

        await #expect(throws: LLMError.httpError(statusCode: 502, message: "Provider returned error")) {
            _ = try await client.complete(prompt)
        }
    }

    /// Credit running out mid-request reads as it does from a 402 status.
    @Test func anOutOfCreditErrorInsideASuccessfulResponseSaysSo() async {
        let body = #"{"error":{"code":402,"message":"Insufficient credits"}}"#
        let client = OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(body: body))

        await #expect(throws: LLMError.insufficientCredits) { _ = try await client.complete(prompt) }
    }

    /// A string error `code` must not break reading the message.
    @Test func anErrorStatusCarriesTheProvidersMessage() async {
        let body = #"{"error":{"message":"The model does not exist","type":"invalid_request_error","code":"model_not_found"}}"#
        let client = OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(status: 404, body: body))

        await #expect(throws: LLMError.httpError(statusCode: 404, message: "The model does not exist")) {
            _ = try await client.complete(prompt)
        }
    }

    @Test(arguments: [(401, LLMError.unauthorized), (402, LLMError.insufficientCredits), (429, LLMError.rateLimited)])
    func accountProblemsAreNamed(_ status: Int, _ expected: LLMError) async {
        let client = OpenRouterClient(apiKey: "k", model: "openai/gpt-6-luna", session: stubSession(status: status, body: "{}"))

        await #expect(throws: expected) { _ = try await client.complete(prompt) }
    }
}

/// From what the user allows to what a provider is sent: the context is the
/// only way data reaches a feature, and it carries only what is allowed.
@MainActor
struct AIContextTests {
    @Test(arguments: LLMProvider.allCases)
    func ruleReviewOnlySharesTheSelectedPair(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden])
        let access = AIDataAccess(feature: .ruleSuggestions)
        let provided = AIProvided(rulePair: .init(payee: "Blue Bottle Coffee", category: "Cafes"),
                                  question: "Secret question", transactionDescription: "Secret note", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .rulePair, count: 1)])
        let prompt = try RuleSuggestionAI.prompt(context, locale: .current)
        let text = try await requestText(prompt, provider: provider)
        #expect(prompt.images.isEmpty)
        #expect(text.contains("Blue Bottle Coffee") && text.contains("Cafes"))
        for secret in ["Secret question", "Secret note", "Private Merchant", "Private Checking", "Surprise Party"] {
            #expect(!text.contains(secret))
        }
        let other = AIContext(access: .init(feature: .smartInbox), provided: provided, budget: budget)
        #expect(other.rulePair == nil)
        #expect(throws: LLMError.invalidResponse) { try RuleSuggestionAI.prompt(other, locale: .current) }
        let result = try RuleSuggestionAI.review(#"{"scope":"mixed","reason":"Check for other purchases."}"#, in: context)
        #expect(result.scope == .mixed)
        for reply in ["{}", #"{"scope":"save","reason":"OK"}"#, #"{"scope":"mixed","reason":" "}"#] {
            #expect(throws: LLMError.invalidResponse) { try RuleSuggestionAI.review(reply, in: context) }
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func cleanupRanksAbbreviationsBeyondTheFirstThirty(_ provider: LLMProvider) async throws {
        let (database, path) = try await makeTestDatabase(TestSchema.core)
        defer { cleanup(path) }
        let store = try await makeTestStore(database: database)
        let access = AIDataAccess(feature: .payeeCleanup)
        let provided = AIProvided(transactionDescription: "AMZN MKTP US*2H4LK")
        store.payees = [Payee(id: "raw", name: provided.transactionDescription)]
        let empty = AIContext(access: access, provided: provided, budget: store)
        #expect(throws: PayeeCleanupAI.MatchError.noCandidates) {
            try PayeeCleanupAI.prompt(empty, locale: .current)
        }
        // Fixed-width numbers keep one name from matching a substring of another.
        let stores = (10...49).map { Payee(id: String($0), name: "Store \($0)") }
        store.payees += stores
        let fallback = AIContext(access: access, provided: provided, budget: store)
        #expect(fallback.payees.count == 30)
        store.payees.append(Payee(id: "amazon", name: "Amazon"))
        let context = AIContext(access: access, provided: provided, budget: store)
        #expect(context.payees.count == 30)
        #expect(context.payees.first == "Amazon")
        let text = try await requestText(PayeeCleanupAI.prompt(context, locale: .current), provider: provider)
        #expect(text.contains("Amazon"))
        for store in stores {
            #expect(text.contains(store.name) == context.payees.contains(store.name))
        }
        #expect(BudgetStore.entryPayees(store.payees, for: "AMZN MKTP") == [provided.transactionDescription])
        #expect(BudgetStore.entryPayees(store.payees.filter { $0.id != "raw" }, for: "AMZN MKTP").isEmpty)
    }

    @Test(arguments: LLMProvider.allCases)
    func payeeCleanupOnlySharesLabelAndNames(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden] + categories)
        let access = AIDataAccess(feature: .payeeCleanup)
        let provided = AIProvided(question: "Secret question", transactionDescription: "SQ *PRVT MRCHNT", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 1)
        let prompt = try PayeeCleanupAI.prompt(context, locale: .current)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("SQ *PRVT MRCHNT"))
        #expect(text.contains("Private Merchant"))
        #expect(prompt.images.isEmpty)
        for secret in ["Private Checking", "Secret question", "cat-secret", "Groceries"] {
            #expect(!text.contains(secret))
        }
        #expect(try PayeeCleanupAI.match(#"{"choice":"1"}"#, in: context).name == "Private Merchant")
        #expect(try PayeeCleanupAI.match(#"{"choice":"none"}"#, in: context).name == nil)
        for reply in ["{}", #"{"choice":"2"}"#, #"{"choice":"0"}"#, #"{"choice":"New Payee"}"#] {
            #expect(throws: LLMError.invalidResponse) { try PayeeCleanupAI.match(reply, in: context) }
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func recurringTransactionsShareOnlyBoundedPayeeNames(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden])
        let access = AIDataAccess(feature: .recurringTransactions)
        let names = (1...30).map { "Service \($0)" } + ["Excluded"]
        let provided = AIProvided(recurringPayees: names, question: "Secret question", transactionDescription: "Private", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .recurringPayees, count: 30)])
        let prompt = try RecurringAI.prompt(context, locale: .current)
        #expect(prompt.images.isEmpty)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("Service 30"))
        for secret in ["Excluded", "Private", "Secret", "cat-secret"] {
            #expect(!text.contains(secret))
        }
        let other = AIContext(access: .init(feature: .smartInbox), provided: provided, budget: budget)
        #expect(other.recurringPayees.isEmpty)
        #expect(throws: LLMError.invalidResponse) { try RecurringAI.prompt(other, locale: .current) }
        #expect(try RecurringAI.recurringPayees(#"{"recurring":[2,30]}"#, in: context) == ["Service 2", "Service 30"])
        #expect(try RecurringAI.recurringPayees(#"{"recurring":[]}"#, in: context).isEmpty)
        for reply in ["{}", #"{"recurring":[0]}"#, #"{"recurring":[31]}"#, #"{"recurring":["Other"]}"#, #"{"subscriptions":[1]}"#] {
            #expect(throws: LLMError.invalidResponse) { try RecurringAI.recurringPayees(reply, in: context) }
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func unusualSpendingSharesOnlyTheAlertNameAndMultiple(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden])
        let access = AIDataAccess(feature: .unusualSpending)
        let alert = UnusualSpending(id: "transaction.tx-secret", name: "Qantas", transactionDate: 20_261_203, amount: 98765, median: 32100)
        let provided = AIProvided(recurringPayees: ["Payee secret"], spendingAlert: .init(alert), question: "Secret question",
                                  transactionDescription: "Private", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .spendingAlert, count: 1)])
        let prompt = try UnusualSpendingAI.prompt(context, locale: .current)
        #expect(prompt.images.isEmpty)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("Qantas") && text.contains("One purchase was 3.1 times"))
        for secret in ["98765", "987.65", "32100", "321.00", "20261203", "tx-secret", "Payee secret", "Private", "Secret", "cat-secret"] {
            #expect(!text.contains(secret))
        }
        let other = AIContext(access: .init(feature: .recurringTransactions), provided: provided, budget: budget)
        #expect(other.spendingAlert == nil)
        #expect(throws: LLMError.invalidResponse) { try UnusualSpendingAI.prompt(other, locale: .current) }
        #expect(try UnusualSpendingAI.reason(#"{"reason":"travel"}"#, in: context) == .travel)
        for reply in ["{}", #"{"reason":""}"#, #"{"reason":"Travel"}"#, #"{"reason":"You spent $987"}"#] {
            #expect(throws: LLMError.invalidResponse) { try UnusualSpendingAI.reason(reply, in: context) }
        }
        #expect(throws: LLMError.invalidResponse) { try UnusualSpendingAI.reason(#"{"reason":"travel"}"#, in: other) }
        let category = AIContext(access: access, provided: .init(spendingAlert: .init(UnusualSpending(
            id: "x", name: "Bills: Electricity", transactionDate: nil, amount: 3000, median: 1000
        ))), budget: budget)
        #expect(try UnusualSpendingAI.prompt(category, locale: .current).text == #"Category: "Bills: Electricity". This month's spending is 3.0 times a typical month."#)
    }

    @Test func inboxRestrictsModelToAvailableSuggestions() throws {
        for counts: [SmartInboxAI.Kind: Int] in [[.rule: 10], [.category: 2, .priceRise: 1, .duplicate: 0]] {
            let context = AIContext(access: .init(feature: .smartInbox), provided: .init(inboxCounts: counts), budget: StubBudget([]))
            let prompt = try SmartInboxAI.prompt(context, locale: .current)
            let schema = try JSONSerialization.jsonObject(with: prompt.schema) as? [String: Any]
            let properties = schema?["properties"] as? [String: [String: Any]]
            let choices = try #require(properties?["first"]?["enum"] as? [String])
            #expect(Set(choices) == Set(counts.filter { $0.value > 0 }.keys.map(\.rawValue)))
            #expect(!prompt.text.contains("duplicate"))
            #expect(!prompt.system.contains("duplicate"))
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func inboxOnlySharesSuggestionCounts(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden] + categories)
        let access = AIDataAccess(feature: .smartInbox)
        let provided = AIProvided(inboxCounts: [.rule: 3, .duplicate: 1], question: "Secret question", transactionDescription: "Private", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .inboxCounts, count: 2)])
        let prompt = try SmartInboxAI.prompt(context, locale: Locale(identifier: "de_CH@currency=CHF"))
        #expect(prompt.images.isEmpty)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("Response language: de"))
        #expect(!text.contains("de_CH"))
        #expect(!text.contains("CHF"))
        #expect(text.contains("duplicate: 1"))
        #expect(text.contains("rule: 3"))
        for secret in ["Private", "Secret", "cat-secret"] {
            #expect(!text.contains(secret))
        }
        let other = AIContext(access: .init(feature: .monthlyReview), provided: provided, budget: budget)
        #expect(other.inboxCounts.isEmpty)
        #expect(throws: LLMError.invalidResponse) { try SmartInboxAI.prompt(other, locale: .current) }
        #expect(try SmartInboxAI.priority(#"{"first":"rule","reason":"Check repeat purchases."}"#, in: context).first == .rule)
        for reply in ["{}", #"{"first":"delete","reason":"x"}"#, #"{"first":"category","reason":"x"}"#, #"{"first":"rule","reason":" "}"#] {
            #expect(throws: LLMError.invalidResponse) { try SmartInboxAI.priority(reply, in: context) }
        }
    }

    @Test func monthlyReviewHasOneComparisonPeriod() throws {
        let rows = [20_260_101, 20_251_201].map { date in
            Transaction(id: String(date), accountId: "demo", date: date, amount: 100, cleared: true, reconciled: false, isParent: false, tombstone: false)
        }
        for month in [1, 2] {
            let review = MonthlyReview(month: "2026-01", today: .init(year: 2026, month: month, day: 3), transactions: rows, offBudgetAccountIds: [], categories: [])
            let context = AIContext(access: .init(feature: .monthlyReview), provided: .init(monthlyTrends: .init(review)), budget: StubBudget([]))
            let text = try MonthlyReviewAI.prompt(context, locale: .current).text
            #expect(text.contains("previous calendar month") == (month == 2))
            #expect(text.contains("same elapsed days") == (month == 1))
            #expect(text.contains("month-to-date") == (month == 1))
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func monthlyReviewSendsTrendsOnly(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden] + categories)
        let access = AIDataAccess(feature: .monthlyReview)
        let row = Transaction(id: "secret", accountId: "Private", date: 20_260_102, amount: -123_456,
                              payeeName: "Surprise Party", categoryName: "Private", notes: "Secret notes",
                              cleared: true, reconciled: false, isParent: false, tombstone: false)
        let review = MonthlyReview(month: "2026-01", transactions: [row], offBudgetAccountIds: [], categories: [])
        let provided = AIProvided(monthlyTrends: .init(review), question: "Secret question", transactionDescription: "Private", photos: images)
        let context = AIContext(access: access, provided: provided, budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .monthlyTrends, count: 1)])
        let prompt = try MonthlyReviewAI.prompt(context, locale: Locale(identifier: "en"))
        #expect(prompt.images.isEmpty)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("deficit"))
        #expect(!text.contains("Compared with the previous calendar month"))
        for secret in ["123456", "Surprise Party", "Private", "Secret", "cat-secret", "2026-01"] {
            #expect(!text.contains(secret))
        }
        let other = AIContext(access: .init(feature: .askActuali), provided: provided, budget: budget)
        #expect(other.monthlyTrends == nil)
        #expect(throws: LLMError.invalidResponse) { try MonthlyReviewAI.prompt(other, locale: .current) }
    }

    private func cloudClient(_ provider: LLMProvider, session: URLSession) throws -> any LLMClient {
        switch provider {
        case .anthropic: AnthropicClient(apiKey: "k", model: "m", session: session)
        case .openRouter: OpenRouterClient(apiKey: "k", model: "m", session: session)
        case .openAICompatible: try OpenAICompatibleClient(
                baseURL: #require(URL(string: "https://llm.example/v1")), apiKey: "", model: "m", session: session
            )
        case .appleIntelligence: throw LLMError.invalidResponse
        }
    }

    private func requestText(_ prompt: AIPrompt, provider: LLMProvider) async throws -> String {
        let captured = CapturedRequests()
        let session = stubSession(body: "{}", captured: captured)
        let text: String
        if provider.isOnDevice {
            if #available(iOS 26, *) {
                _ = try JSONDecoder().decode(GenerationSchema.self, from: prompt.schema)
            }
            text = prompt.system + prompt.text + String(decoding: prompt.schema, as: UTF8.self)
        } else {
            let client = try cloudClient(provider, session: session)
            _ = try? await client.complete(prompt)
            text = try String(decoding: #require(captured.all.withLock { $0.first?.body }), as: UTF8.self)
        }
        return text
    }

    @Test func recentQuestionsAloneKeepLocalAnswers() {
        let feature = AIFeature.askActuali
        let withheld = Set(feature.optional.filter { $0 != .recentQuestions })
        let access = AIDataAccess(feature: feature, withheld: withheld)
        #expect(access.allows(.recentQuestions))
        #expect(!access.allowsReportData)
        #expect(!AIDataAccess(feature: feature, withheld: Set(feature.optional)).allowsReportData)
        #expect(AIDataAccess(feature: feature, withheld: withheld.subtracting([.cashFlow])).allowsReportData)
        let source = AIReport(currency: "AUD", period: "January", current: [], previous: [], questions: ["Earlier"])
        let context = AIContext(access: access, provided: .init(), budget: StubBudget([]), report: source)
        #expect(!context.reportText.contains("AUD"))
    }

    @Test(arguments: LLMProvider.allCases)
    func reportCurrencyIsSeparateFromNamesAndAbsentFromLookup(_ provider: LLMProvider) async throws {
        let row = Transaction(id: "t", accountId: "a", date: 20_260_102, amount: -500, payeeName: "Café",
                              cleared: true, reconciled: false, isParent: false, tombstone: false)
        var source = AIReport(currency: "AUD", period: "January", current: [row], previous: [])
        let access = AIDataAccess(feature: .askActuali, withheld: [.cashFlow])
        let context = AIContext(access: access, provided: .init(), budget: StubBudget([]), report: source)
        #expect(context.reportText.hasPrefix("Currency AUD\nreportPayees:"))
        #expect(context.report[.reportPayees] == [String(reflecting: "Café")])
        let answer = try await requestText(AskActualiAI.answerPrompt(context, locale: .current), provider: provider)
        #expect(answer.contains("Currency AUD"))
        source.planning = true
        let plan = AIContext(access: access, provided: .init(), budget: StubBudget([]), report: source)
        let lookup = try await requestText(AskActualiAI.lookupPrompt(plan, today: .today()), provider: provider)
        #expect(!lookup.contains("AUD"))
    }

    @Test func reportDefinitionsDiscloseHistoryAndEstimateBothRequests() throws {
        let chat = AIFeature.askActuali
        #expect(chat.definition.optional.contains { $0.data == .recentQuestions && !$0.note.isEmpty })
        #expect(!AIFeature.monthlyReview.optional.contains(.recentQuestions))
        for (feature, input, output) in [(chat, 2200, 400), (.monthlyReview, 1500, 300)] {
            let prices = try #require(LLMProvider.anthropic.prices(for: feature.model(for: .anthropic)))
            let usage = LLMUsage(inputTokens: input, outputTokens: output)
            let cost = try #require(usage.costUSD(at: prices))
            #expect(abs(feature.referenceCost(for: .anthropic) - cost) < 0.0000001)
            #expect(abs(feature.referenceCost(for: .openRouter) - cost / 20) < 0.0000001)
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func reportRetryIsLocalOnly(_ provider: LLMProvider) async throws {
        actor ColdClient: LLMClient {
            var calls = 0
            func checkAccess() async throws {}
            func complete(_: AIPrompt) async throws -> AIReply {
                calls += 1
                if calls == 1 {
                    throw LLMError.invalidResponse
                }
                return AIReply(text: "ready", usage: .init(inputTokens: 1, outputTokens: 1))
            }
        }
        let client = ColdClient()
        if provider.isOnDevice {
            let reply = try await client.completeReport(prompt, provider: provider)
            #expect(reply.text == "ready")
            #expect(await client.calls == 2)
        } else {
            await #expect(throws: LLMError.invalidResponse) {
                try await client.completeReport(prompt, provider: provider)
            }
            #expect(await client.calls == 1)
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func reportPermissionsApplyToEveryRequest(_ provider: LLMProvider) async throws {
        let row = Transaction(id: "PrivateID", accountId: "PrivateBank", date: 20_260_102, amount: -12345,
                              payeeName: "PrivateMerchant", categoryName: "PrivateDining", notes: "PrivateNotes",
                              cleared: true, reconciled: false, isParent: false, tombstone: false)
        let review = MonthlyReview(month: "2026-01", transactions: [row], offBudgetAccountIds: [], categories: [])
        let report = AIReport(currency: "AUD", period: "January", current: [row], previous: [],
                              balances: [998_877], questions: ["PrivateHistory"])
        let budget = StubBudget([])
        for feature in [AIFeature.askActuali, .monthlyReview] {
            let access = AIDataAccess(feature: feature, withheld: [.reportCategories, .reportPayees, .recentQuestions, .balances])
            let provided = AIProvided(monthlyTrends: .init(review), question: "Where did my money go?")
            let limited = AIContext(access: access, provided: provided, budget: budget, report: report)
            let prompts = try feature == .askActuali
                ? [AskActualiAI.lookupPrompt(limited, today: .today()), AskActualiAI.answerPrompt(limited, locale: .current)]
                : [MonthlyReviewAI.prompt(limited, locale: .current)]
            for prompt in prompts {
                let text = try await requestText(prompt, provider: provider)
                #expect(!text.contains("Private"))
                #expect(!text.contains("9988.77"))
                #expect(text.contains("123.45") == (prompt.schemaName != "report_lookup"))
            }
            let full = AIContext(access: .init(feature: feature), provided: provided, budget: budget, report: report)
            #expect(full.reportText.contains("PrivateDining"))
            #expect(full.reportText.contains("PrivateMerchant"))
            #expect(full.reportText.contains("PrivateHistory") == (feature == .askActuali))
            #expect(!full.reportText.contains("PrivateNotes"))
            #expect(!full.reportText.contains("PrivateID"))
            #expect(!full.reportText.contains("PrivateBank"))
            let names = AIContext(access: .init(feature: feature, withheld: [.reportTransactions, .cashFlow, .balances]),
                                  provided: provided, budget: budget, report: report)
            #expect(!names.reportText.contains("123.45"))
            #expect(!names.reportText.contains("20260102"))
        }
    }

    @Test(arguments: LLMProvider.allCases)
    func askSendsOnlyCurrentQuestion(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden] + categories)
        let access = AIDataAccess(feature: .askActuali)
        let context = AIContext(access: access, provided: .init(question: "How did lunch compare?", transactionDescription: "Private", photos: images), budget: budget)
        #expect(budget.reads == 0)
        #expect(AIManifest(access: access, context: context).lines == [.init(data: .question, count: 1)])
        let prompt = AskActualiAI.prompt(context)
        #expect(prompt.images.isEmpty)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("How did lunch compare?"))
        #expect(!text.contains("Private"))
        #expect(!text.contains("Surprise Party"))
        #expect(!text.contains("cat-secret"))
    }

    @Test(arguments: LLMProvider.allCases)
    func withheldEntryNamesStayLocal(_ provider: LLMProvider) async throws {
        let budget = StubBudget([hidden] + categories)
        let access = AIDataAccess(feature: .transactionEntry, withheld: [.accountNames, .payeeNames, .categoryNames])
        let context = AIContext(access: access, provided: AIProvided(transactionDescription: "10 shopping"), budget: budget)
        #expect(budget.reads == 0)
        let prompt = TransactionEntryAI.prompt(context)
        let text = try await requestText(prompt, provider: provider)
        #expect(text.contains("10 shopping"))
        #expect(!text.contains("Private"))
        #expect(!text.contains("Groceries"))
        #expect(!text.contains("Surprise Party"))
        #expect(!text.contains("cat-secret"))
    }

    @Test func entryManifestListsAllPreparedNames() {
        let access = AIDataAccess(feature: .transactionEntry)
        let context = AIContext(access: access, provided: .init(transactionDescription: "40 shopping"), budget: StubBudget(categories + [hidden]))
        #expect(AIManifest(access: access, context: context).lines == [
            .init(data: .transactionDescription, count: 1), .init(data: .categoryNames, count: 2),
            .init(data: .payeeNames, count: 1), .init(data: .accountNames, count: 1),
        ])
    }

    @Test func entryManifestOmitsEmptyAndWithheldLists() {
        let access = AIDataAccess(feature: .transactionEntry, withheld: [.accountNames])
        let context = AIContext(access: access, provided: .init(transactionDescription: "30 shopping"), budget: StubBudget([]))
        #expect(AIManifest(access: access, context: context).lines == [
            .init(data: .transactionDescription, count: 1), .init(data: .payeeNames, count: 1),
        ])
    }

    @Test func oneItemSplitKeepsItsMatchAndBlankEditorRow() throws {
        let text = "100 at Costco split 100 for weekly shop"
        let context = AIContext(access: .init(feature: .transactionEntry), provided: .init(transactionDescription: text), budget: StubBudget(categories))
        let draft = TransactionTextParser.draft(text, accounts: [], categories: [])
        let result = try TransactionEntryAI.applying(#"{"account":0,"payee":0,"categories":[1]}"#, context: context, to: draft)
        #expect(result.splitLines.map(\.categoryId) == ["cat-food", nil])
        #expect(result.splitLines.map(\.amount) == ["100.00", ""])
    }

    @Test func matchingRespectsTheDraftAndValidatesIndexes() throws {
        let text = "30 at P M using debit split 20 food and 10 coffee"
        let context = AIContext(access: .init(feature: .transactionEntry), provided: AIProvided(transactionDescription: text), budget: StubBudget(categories))
        let draft = TransactionTextParser.draft(text, accounts: [], categories: [])
        let reply = #"{"account":1,"payee":1,"categories":[1,999],"amount":900}"#
        let result = try TransactionEntryAI.applying(reply, context: context, to: draft)
        #expect(result.payee == "Private Merchant")
        #expect(result.accountId == "checking")
        #expect(result.amountCents == 3000)
        #expect(result.splitLines.map(\.categoryId) == ["cat-food", nil])
        #expect(result.splitLines.map(\.amount) == ["20.00", "10.00"])
        let bad = #"{"account":-1,"payee":99,"categories":[1]}"#
        #expect(try TransactionEntryAI.applying(bad, context: context, to: draft) == draft)
    }

    private let hidden = AICategory(id: "cat-secret", name: "Hidden: Surprise Party")
    private let open = AIDataAccess(feature: .receiptImport)
    private let closed = AIDataAccess(feature: .receiptImport, withheld: [.categoryNames, .chosenPhotos])

    /// A feature may send what it declared, less what the user switched
    /// off. What it must have can't be switched off.
    @Test func accessIsWhatTheFeatureDeclaredLessWhatIsWithheld() {
        #expect(open.allows(.chosenPhotos) && open.allows(.categoryNames))
        #expect(closed.allows(.chosenPhotos))
        #expect(!closed.allows(.categoryNames))
        #expect(open.sharing(.categoryNames, "names") == "names")
        #expect(closed.sharing(.categoryNames, "names") == nil)
    }

    /// Settings and the checks both follow from the declaration, so every
    /// feature has to say what it sends, each piece once.
    @Test(arguments: AIFeature.allCases)
    func everyFeatureDeclaresItsData(_ feature: AIFeature) {
        #expect(!(feature.required + feature.optional).isEmpty)
        #expect(Set(feature.required).isDisjoint(with: feature.optional))
        #expect(!feature.title.isEmpty && !feature.note.isEmpty)
        // Every switch the user can turn off says what turning it off does.
        #expect(feature.optional.allSatisfy { feature.note(for: $0) != nil })
    }

    /// Data that is switched off isn't in the context, and the budget isn't
    /// even asked for it.
    @Test func aContextHoldsOnlyWhatIsAllowed() {
        let budget = StubBudget([hidden])

        let allowed = AIContext(access: open, provided: AIProvided(photos: images), budget: budget)
        #expect(allowed.photos == images)
        #expect(allowed.categories == [hidden])
        #expect(budget.reads == 1)

        let withheld = AIContext(access: closed, provided: AIProvided(photos: images), budget: budget)
        #expect(withheld.photos == images)
        #expect(withheld.categories.isEmpty)
        #expect(budget.reads == 1)
    }

    /// What a request carries can be told before it is built, for showing
    /// the user.
    @Test func theManifestCountsWhatIsSent() {
        let budget = StubBudget([hidden, AICategory(id: "cat-food", name: "Everyday: Groceries")])
        let counts: [AIData: Int] = [.chosenPhotos: 2, .categoryNames: 2]

        let preview = AIManifest(access: open, counts: counts)
        #expect(preview.lines == [
            AIManifest.Line(data: .chosenPhotos, count: 2), AIManifest.Line(data: .categoryNames, count: 2),
        ])

        let withheld = AIManifest(access: closed, counts: counts)
        #expect(withheld.lines == [AIManifest.Line(data: .chosenPhotos, count: 2)])
        #expect(AIManifest(access: open, counts: [.chosenPhotos: 0]).lines.isEmpty)
    }

    /// Add from Photos, end to end over a stand-in client: the prompt is
    /// made from the context, and the reply comes back as orders.
    @Test func theReceiptReaderAsksWithTheContextAndReadsTheReply() async throws {
        let client = StubClient(ordersJSON)
        let context = AIContext(access: open, provided: AIProvided(photos: images), budget: StubBudget(categories))

        let analysis = try await ReceiptReader.read(context, with: client)

        #expect(analysis.orders == expectedOrders)
        #expect(analysis.usage == LLMUsage(inputTokens: 10, outputTokens: 5))
        let asked = try #require(client.asked.withLock { $0.first })
        #expect(asked.system == ReceiptPrompt.system)
        #expect(asked.images == images)
        #expect(asked.text == ReceiptPrompt.userText(categories: categories))
        #expect(asked.schemaName == "receipt_orders")
        let schema = try #require(JSONSerialization.jsonObject(with: asked.schema) as? [String: Any])
        #expect(schema["type"] as? String == "object")
    }

    /// End to end: with category names off, neither a name nor an id is in
    /// what either provider is sent.
    @Test(arguments: LLMProvider.allCases)
    func withheldCategoryNamesAreInNoRequest(_ provider: LLMProvider) async throws {
        let captured = CapturedRequests()
        let context = AIContext(access: closed, provided: AIProvided(photos: images), budget: StubBudget([hidden]))
        if provider.isOnDevice {
            let prompt = try ReceiptPrompt.prompt(for: context)
            #expect(prompt.images == images)
            #expect(!prompt.text.contains("Surprise Party"))
            #expect(!String(decoding: prompt.schema, as: UTF8.self).contains("cat-secret"))
            if #available(iOS 26, *) {
                _ = try JSONDecoder().decode(GenerationSchema.self, from: prompt.schema)
            }
            return
        }
        let client = try cloudClient(provider, session: stubSession(body: "{}", captured: captured))
        _ = try? await ReceiptReader.read(context, with: client)

        let sent = try #require(captured.all.withLock { $0.first?.body })
        let text = String(decoding: sent, as: UTF8.self)
        #expect(!text.contains("Surprise Party"))
        #expect(!text.contains("cat-secret"))
        #expect(text.contains(Data("first".utf8).base64EncodedString()))
    }
}

struct OpenAICompatibleClientTests {
    private let answer = #"{"choices":[{"message":{"content":"{}"},"finish_reason":"stop"}]}"#

    private func client(_ session: URLSession) throws -> OpenAICompatibleClient {
        let base = try #require(URL(string: "http://llm.example:11434/v1"))
        return OpenAICompatibleClient(baseURL: base, apiKey: "", model: "llama", session: session)
    }

    @Test func redirectsStayOnTheConsentedServer() async throws {
        let session = LLMTransport.session
        let policy = try #require(session.delegate as? LLMTransport.RedirectPolicy)
        let url = try #require(URL(string: "https://one.example/v1/chat/completions"))
        let task = session.dataTask(with: url)
        defer { task.cancel() }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
        for target in ["https://two.example", "http://one.example", "https://one.example:8443", "https://ONE.example:443/new"] {
            let request = try URLRequest(url: #require(URL(string: target)))
            let next: URLRequest? = await withCheckedContinuation { continuation in
                policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) {
                    continuation.resume(returning: $0)
                }
            }
            #expect((next != nil) == target.hasSuffix("/new"))
        }
    }

    @Test func asksTheServerWithoutAKeyOrATokenLimit() async throws {
        let captured = CapturedRequests()
        _ = try await client(stubSession(body: answer, captured: captured)).complete(prompt)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "http://llm.example:11434/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(body["model"] as? String == "llama")
        #expect(body["max_tokens"] == nil)
        #expect(body["response_format"] != nil)
    }

    @Test func schemaRetryReturnsUnfencedJSON() async throws {
        let session = StubTransport.session { request in
            let body = try JSONSerialization.jsonObject(with: request.bodyData) as? [String: Any]
            if body?["response_format"] != nil {
                return .init(status: 422)
            }
            let answer = #"{"choices":[{"message":{"content":"```json\n{}\n```"}}]}"#
            return .init(body: Data(answer.utf8))
        }
        let reply = try await client(session).complete(prompt)
        #expect(reply.text == "{}")
    }

    @Test func aServerThatRejectsTheSchemaIsAskedInWords() async throws {
        let captured = CapturedRequests()
        let session = stubSession(status: 400, body: "{}", captured: captured)
        await #expect(throws: LLMError.self) { try await client(session).complete(prompt) }

        let sent = captured.all.withLock { $0 }
        #expect(sent.count == 2)
        let retry = try #require(JSONSerialization.jsonObject(with: sent[1].body) as? [String: Any])
        #expect(retry["response_format"] == nil)
        let system = (retry["messages"] as? [[String: Any]])?.first?["content"] as? String
        #expect(system?.contains("JSON Schema") == true)
    }
}

struct ClaudeRefusalFallbackTests {
    @Test func fallbackUsesTheServingModelsPrice() async throws {
        let body = #"{"model":"claude-opus-5-5","content":[],"stop_reason":"end_turn","usage":{"input_tokens":1000,"output_tokens":100}}"#
        let client = AnthropicClient(apiKey: "k", model: ClaudeModel.sonnet.rawValue, session: stubSession(body: body))
        let reply = try await client.complete(prompt)
        #expect(reply.usage.costUSD(at: LLMProvider.anthropic.prices(for: client.model)) == 0.006)
    }

    @Test(arguments: ClaudeModel.allCases)
    func isRequestedForModelsThatHaveOne(_ model: ClaudeModel) async throws {
        let captured = CapturedRequests()
        let client = AnthropicClient(apiKey: "k", model: model.rawValue, session: stubSession(body: "{}", captured: captured))
        _ = try? await client.complete(prompt)

        let (request, body) = try captured.first()
        #expect((body["fallbacks"] as? String == "default") == model.hasRefusalFallback)
        #expect((request.value(forHTTPHeaderField: "anthropic-beta") != nil) == model.hasRefusalFallback)
    }
}
