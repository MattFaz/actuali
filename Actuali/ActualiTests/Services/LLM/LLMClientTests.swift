import Foundation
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

private let categories = [ReceiptCategoryOption(id: "cat-food", name: "Everyday: Groceries")]
private let images = [
    ReceiptImage(data: Data("first".utf8), mediaType: "image/jpeg"),
    ReceiptImage(data: Data("second".utf8), mediaType: "image/png"),
]
private let ordersJSON = #"{"orders":[{"payee":"Amazon","date":"2026-12-05","total":12.99,"items":[{"name":"Olive oil","amount":12.99,"category_id":"cat-food"}]}]}"#
private let expectedOrders = [ReceiptOrder(
    payee: "Amazon",
    date: 20_261_205,
    totalCents: 1299,
    items: [ReceiptItem(name: "Olive oil", amountCents: 1299, categoryId: "cat-food")]
)]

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
        let client = try AnthropicClient(
            apiKey: "sk-test", model: "claude-haiku-5-5",
            session: stubSession(body: response(), captured: captured)
        )

        _ = try await client.analyze(images: images, categories: categories)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(body["model"] as? String == "claude-haiku-5-5")
        #expect(body["system"] as? String == ReceiptPrompt.system)

        let message = try #require((body["messages"] as? [[String: Any]])?.first)
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "image", "text"])
        let source = try #require(content[1]["source"] as? [String: String])
        #expect(source == [
            "type": "base64",
            "media_type": "image/png",
            "data": Data("second".utf8).base64EncodedString(),
        ])
        #expect(content[2]["text"] as? String == ReceiptPrompt.userText(categories: categories))

        let format = try #require((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["schema"] is [String: Any])
    }

    @Test func returnsTheOrdersAndTokenUsage() async throws {
        let client = try AnthropicClient(apiKey: "k", model: "m", session: stubSession(body: response()))

        let analysis = try await client.analyze(images: images, categories: categories)

        #expect(analysis.orders == expectedOrders)
        #expect(analysis.usage == LLMUsage(inputTokens: 2900, outputTokens: 850))
    }

    @Test(arguments: [("refusal", LLMError.refused), ("max_tokens", LLMError.truncated)])
    func aStopReasonThatIsNotAnAnswerIsAnError(_ stopReason: String, _ expected: LLMError) async throws {
        let client = try AnthropicClient(
            apiKey: "k", model: "m", session: stubSession(body: response(stopReason: stopReason, text: ""))
        )

        await #expect(throws: expected) {
            _ = try await client.analyze(images: images, categories: categories)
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
        let client = AnthropicClient(apiKey: "k", model: "m", session: stubSession(status: status, body: body))

        await #expect(throws: expected) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func aBodyThatIsNotAMessageIsAnInvalidResponse() async {
        let client = AnthropicClient(apiKey: "k", model: "m", session: stubSession(body: "<html>"))

        await #expect(throws: LLMError.invalidResponse) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func aTransportFailureIsANetworkError() async {
        let session = StubTransport.session { _ in throw URLError(.notConnectedToInternet) }
        let client = AnthropicClient(apiKey: "k", model: "m", session: session)

        do {
            _ = try await client.analyze(images: images, categories: categories)
            Issue.record("expected a network error")
        } catch LLMError.networkError {
            // Expected: the message is the system's, so only the case matters.
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}

struct ChatCompletionsClientTests {
    private func response(
        content: String = ordersJSON,
        finishReason: String = "stop",
        refusal: String? = nil,
        usage: String = #"{"prompt_tokens":3100,"completion_tokens":400}"#
    ) throws -> String {
        let refusalJSON = try refusal.map(jsonString) ?? "null"
        return try #"{"choices":[{"message":{"content":\#(jsonString(content)),"refusal":\#(refusalJSON)},"finish_reason":"\#(finishReason)"}],"usage":\#(usage)}"#
    }

    @Test func sendsImagesPromptAndStrictSchema() async throws {
        let captured = CapturedRequests()
        let client = try OpenRouterClient(
            apiKey: "sk-test", model: "moonshotai/kimi",
            session: stubSession(body: response(), captured: captured)
        )

        _ = try await client.analyze(images: images, categories: categories)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(body["model"] as? String == "moonshotai/kimi")

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user"])
        #expect(messages[0]["content"] as? String == ReceiptPrompt.system)
        let content = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["text", "image_url", "image_url"])
        #expect(content[2]["image_url"] as? [String: String] == [
            "url": "data:image/png;base64,\(Data("second".utf8).base64EncodedString())",
        ])

        let format = try #require(body["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let jsonSchema = try #require(format["json_schema"] as? [String: Any])
        #expect(jsonSchema["strict"] as? Bool == true)
        #expect(jsonSchema["schema"] is [String: Any])
    }

    @Test func returnsTheOrdersAndTokenUsage() async throws {
        let client = try OpenRouterClient(apiKey: "k", model: "m", session: stubSession(body: response()))

        let analysis = try await client.analyze(images: images, categories: categories)

        #expect(analysis.orders == expectedOrders)
        #expect(analysis.usage == LLMUsage(inputTokens: 3100, outputTokens: 400))
    }

    @Test func reportsTheCostOpenRouterCharged() async throws {
        let captured = CapturedRequests()
        let usage = #"{"prompt_tokens":3100,"completion_tokens":400,"cost":0.0042}"#
        let client = try OpenRouterClient(
            apiKey: "sk-or-test", model: "moonshotai/kimi",
            session: stubSession(body: response(usage: usage), captured: captured)
        )

        let analysis = try await client.analyze(images: images, categories: categories)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
        #expect(body["model"] as? String == "moonshotai/kimi")
        #expect(analysis.orders == expectedOrders)
        #expect(analysis.usage == LLMUsage(inputTokens: 3100, outputTokens: 400, reportedCostUSD: 0.0042))
    }

    @Test func aRefusalIsAnError() async throws {
        let client = try OpenRouterClient(
            apiKey: "k", model: "m", session: stubSession(body: response(refusal: "I can't help with that."))
        )

        await #expect(throws: LLMError.refused) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func anAnswerCutOffAtTheTokenLimitIsAnError() async throws {
        let client = try OpenRouterClient(
            apiKey: "k", model: "m", session: stubSession(body: response(finishReason: "length"))
        )

        await #expect(throws: LLMError.truncated) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    /// OpenRouter answers 200 when the model it routed to fails mid-request.
    @Test func openRouterErrorInsideASuccessfulResponseIsAnError() async {
        let body = #"{"error":{"code":502,"message":"Provider returned error"}}"#
        let client = OpenRouterClient(apiKey: "k", model: "m", session: stubSession(body: body))

        await #expect(throws: LLMError.httpError(statusCode: 502, message: "Provider returned error")) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    /// A string error `code` must not break reading the message.
    @Test func anErrorStatusCarriesTheProvidersMessage() async {
        let body = #"{"error":{"message":"The model does not exist","type":"invalid_request_error","code":"model_not_found"}}"#
        let client = OpenRouterClient(apiKey: "k", model: "m", session: stubSession(status: 404, body: body))

        await #expect(throws: LLMError.httpError(statusCode: 404, message: "The model does not exist")) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func anInvalidKeyIsUnauthorized() async {
        let client = OpenRouterClient(apiKey: "k", model: "m", session: stubSession(status: 401, body: "{}"))

        await #expect(throws: LLMError.unauthorized) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }
}

/// "Test Connection": each provider is asked about the key and the model
/// through a lookup that sends no photo and spends no tokens.
struct LLMClientAccessCheckTests {
    @Test func anthropicLooksTheModelUpWithTheKey() async throws {
        let captured = CapturedRequests()
        let client = AnthropicClient(
            apiKey: "sk-test", model: "claude-haiku-5-5",
            session: stubSession(body: #"{"type":"model","id":"claude-haiku-5-5"}"#, captured: captured)
        )

        try await client.checkAccess()

        let request = try #require(captured.all.withLock { $0.first?.request })
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models/claude-haiku-5-5")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }

    @Test(arguments: [(401, LLMError.unauthorized), (404, LLMError.modelUnavailable)])
    func aRejectedKeyOrUnknownModelIsReported(_ status: Int, _ expected: LLMError) async {
        let body = #"{"type":"error","error":{"type":"not_found_error","message":"nope"}}"#
        let anthropic = AnthropicClient(apiKey: "k", model: "m", session: stubSession(status: status, body: body))

        await #expect(throws: expected) { try await anthropic.checkAccess() }
    }

    /// OpenRouter's model list is public, so the key is checked on its own
    /// endpoint and the model against the list of image-capable models.
    private func openRouterSession(keyStatus: Int = 200, captured: CapturedRequests = CapturedRequests()) -> URLSession {
        StubTransport.session { request in
            captured.all.withLock { $0.append((request, request.bodyData)) }
            let isKeyLookup = request.url?.path == "/api/v1/key"
            let body = isKeyLookup
                ? #"{"data":{"label":"test"}}"#
                : #"{"data":[{"id":"moonshotai/kimi"},{"id":"vendor/free-model:free"}]}"#
            return StubTransport.Response(
                status: isKeyLookup ? keyStatus : 200, contentType: "application/json", body: Data(body.utf8)
            )
        }
    }

    @Test func openRouterChecksTheKeyThenTheImageCapableModelList() async throws {
        let captured = CapturedRequests()
        let client = OpenRouterClient(
            apiKey: "sk-or-test", model: "moonshotai/kimi", session: openRouterSession(captured: captured)
        )

        try await client.checkAccess()

        let requests = captured.all.withLock { $0.map(\.request) }
        #expect(requests.map(\.url?.absoluteString) == [
            "https://openrouter.ai/api/v1/key",
            "https://openrouter.ai/api/v1/models?input_modalities=image",
        ])
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
    }

    /// `:nitro` only picks among a model's hosts, so it isn't in the list;
    /// `:free` is a listed variant and must match as written.
    @Test(arguments: [
        ("moonshotai/kimi:nitro", true),
        ("vendor/free-model:free", true),
        ("vendor/text-only", false),
        ("moonshotai/kimi-typo", false),
    ])
    func openRouterAcceptsOnlyListedModels(_ model: String, _ accepted: Bool) async {
        let client = OpenRouterClient(apiKey: "k", model: model, session: openRouterSession())

        if accepted {
            await #expect(throws: Never.self) { try await client.checkAccess() }
        } else {
            await #expect(throws: LLMError.modelUnavailable) { try await client.checkAccess() }
        }
    }

    @Test func openRouterReportsARejectedKey() async {
        let client = OpenRouterClient(apiKey: "k", model: "moonshotai/kimi", session: openRouterSession(keyStatus: 401))

        await #expect(throws: LLMError.unauthorized) { try await client.checkAccess() }
    }
}

/// OpenRouter's default: an extraction model reads each photo, then a
/// decision model picks each item's category.
struct OpenRouterOrderExtractionTests {
    private static let extraction = #"""
    {"answers":{
      "merchant":{"type":"text","value":"amazon"},
      "date":{"type":"date","value":"2026-12-03"},
      "total":{"type":"number","value":130.09},
      "item_names":{"type":"list","value":["Almond Butter","USB-C Charger","Mystery Box"]},
      "item_prices":{"type":"list","value":[23.98,35.99,12.49]}},
     "usage":{"input_tokens":5824,"output_tokens":210,"cost":0.0005}}
    """#
    private static let decisions = #"""
    {"answers":{
      "item0":{"type":"choice","choice":"cat-food","probabilities":{"cat-food":0.99,"cat-tech":0.01}},
      "item1":{"type":"choice","choice":"cat-tech","probabilities":{"cat-food":0.02,"cat-tech":0.98}},
      "item2":{"type":"choice","choice":"cat-food","probabilities":{"cat-food":0.45,"cat-tech":0.55}}},
     "usage":{"input_tokens":480,"output_tokens":5,"cost":0.0001}}
    """#
    private static let offered = [
        ReceiptCategoryOption(id: "cat-food", name: "Everyday: Groceries"),
        ReceiptCategoryOption(id: "cat-tech", name: "Shopping: Electronics"),
    ]

    private func session(extraction: String = extraction, captured: CapturedRequests = CapturedRequests()) -> URLSession {
        StubTransport.session { request in
            captured.all.withLock { $0.append((request, request.bodyData)) }
            let body = request.url?.path == "/api/alpha/extractions" ? extraction : Self.decisions
            return StubTransport.Response(status: 200, contentType: "application/json", body: Data(body.utf8))
        }
    }

    private func client(_ session: URLSession) -> OpenRouterClient {
        OpenRouterClient(apiKey: "sk-or-test", model: OpenRouterClient.extractionModel, session: session)
    }

    private func bodies(_ captured: CapturedRequests) throws -> [String: [String: Any]] {
        try captured.all.withLock { requests in
            try Dictionary(uniqueKeysWithValues: requests.map { sent in
                try (
                    #require(sent.request.url?.lastPathComponent),
                    #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
                )
            })
        }
    }

    @Test func readsTheOrderThenCategorisesItsItems() async throws {
        let captured = CapturedRequests()

        let analysis = try await client(session(captured: captured))
            .analyze(images: [images[0]], categories: Self.offered)

        // The third item's best category is under even odds, so it is left open.
        #expect(analysis.orders == [ReceiptOrder(payee: "amazon", date: 20_261_203, totalCents: 13009, items: [
            ReceiptItem(name: "Almond Butter", amountCents: 2398, categoryId: "cat-food"),
            ReceiptItem(name: "USB-C Charger", amountCents: 3599, categoryId: "cat-tech"),
            ReceiptItem(name: "Mystery Box", amountCents: 1249, categoryId: nil),
        ])])
        #expect(analysis.usage.inputTokens == 6304)
        #expect(try abs(#require(analysis.usage.reportedCostUSD) - 0.0006) < 1e-9)

        let sent = try bodies(captured)
        let extraction = try #require(sent["extractions"])
        #expect(extraction["model"] as? String == "cloudflare/clairic")
        let photo = try #require((extraction["assets"] as? [String: [String: String]])?["photo"])
        #expect(photo == ["type": "image", "format": "jpeg", "data_base64": Data("first".utf8).base64EncodedString()])
        #expect((extraction["fields"] as? [String: Any])?.keys.sorted()
            == ["date", "item_names", "item_prices", "merchant", "total"])

        let decision = try #require(sent["decisions"])
        #expect(decision["model"] as? String == "perplexity/pplx-decider-flash-v1.3:free")
        #expect(decision["state"] as? String == "Items bought from amazon:\n1. Almond Butter\n2. USB-C Charger\n3. Mystery Box")
        let question = try #require((decision["questions"] as? [String: [String: Any]])?["item1"])
        #expect(question["type"] as? String == "choice")
        #expect(question["instructions"] as? String == "Which budget category fits item 2: USB-C Charger?")
        #expect(question["criteria"] as? [String: String]
            == ["cat-food": "Everyday: Groceries", "cat-tech": "Shopping: Electronics"])
        #expect(captured.all.withLock { $0.allSatisfy {
            $0.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test"
        } })
    }

    @Test func eachPhotoIsItsOwnOrderInTheOrderGiven() async throws {
        let analysis = try await client(session()).analyze(images: images, categories: Self.offered)

        #expect(analysis.orders.count == 2)
        #expect(try abs(#require(analysis.usage.reportedCostUSD) - 0.0012) < 1e-9)
    }

    /// A photo that isn't an order has no total; nothing is categorised.
    @Test func aPhotoWithoutATotalYieldsNoOrder() async throws {
        let captured = CapturedRequests()
        let blank = #"{"answers":{"merchant":{"value":null},"total":{"value":null}},"usage":{"cost":0.0005}}"#

        let analysis = try await client(session(extraction: blank, captured: captured))
            .analyze(images: [images[0]], categories: Self.offered)

        #expect(analysis.orders.isEmpty)
        #expect(captured.all.withLock { $0.count } == 1)
    }

    /// The extraction model isn't in the chat-model list, so only the key is checked.
    @Test func checkingAccessOnlyChecksTheKey() async throws {
        let captured = CapturedRequests()

        try await client(stubSession(body: #"{"data":{"label":"test"}}"#, captured: captured)).checkAccess()

        #expect(captured.all.withLock { $0.map(\.request.url?.path) } == ["/api/v1/key"])
    }
}
