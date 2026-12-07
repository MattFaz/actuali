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
            apiKey: "sk-test",
            session: stubSession(body: response(), captured: captured)
        )

        _ = try await client.analyze(images: images, categories: categories)

        let (request, body) = try captured.first()
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["system"] as? String == ReceiptPrompt.system)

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
        #expect(content[4]["text"] as? String == ReceiptPrompt.userText(categories: categories))

        let format = try #require((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["schema"] is [String: Any])
    }

    @Test func returnsTheOrdersAndTokenUsage() async throws {
        let client = try AnthropicClient(apiKey: "k", session: stubSession(body: response()))

        let analysis = try await client.analyze(images: images, categories: categories)

        #expect(analysis.orders == expectedOrders)
        #expect(analysis.usage == LLMUsage(inputTokens: 2900, outputTokens: 850))
    }

    @Test(arguments: [("refusal", LLMError.refused), ("max_tokens", LLMError.truncated)])
    func aStopReasonThatIsNotAnAnswerIsAnError(_ stopReason: String, _ expected: LLMError) async throws {
        let client = try AnthropicClient(
            apiKey: "k", session: stubSession(body: response(stopReason: stopReason, text: ""))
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
        let client = AnthropicClient(apiKey: "k", session: stubSession(status: status, body: body))

        await #expect(throws: expected) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func aBodyThatIsNotAMessageIsAnInvalidResponse() async {
        let client = AnthropicClient(apiKey: "k", session: stubSession(body: "<html>"))

        await #expect(throws: LLMError.invalidResponse) {
            _ = try await client.analyze(images: images, categories: categories)
        }
    }

    @Test func aTransportFailureIsANetworkError() async {
        let session = StubTransport.session { _ in throw URLError(.notConnectedToInternet) }
        let client = AnthropicClient(apiKey: "k", session: session)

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

/// "Test Connection": each provider is asked about the key through a lookup
/// that sends no photo and spends no tokens.
struct LLMClientAccessCheckTests {
    @Test func anthropicLooksItsModelUpWithTheKey() async throws {
        let captured = CapturedRequests()
        let client = AnthropicClient(
            apiKey: "sk-test",
            session: stubSession(body: #"{"type":"model","id":"claude-sonnet-5-5"}"#, captured: captured)
        )

        try await client.checkAccess()

        let request = try #require(captured.all.withLock { $0.first?.request })
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/models/claude-sonnet-5-5")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    }

    @Test func openRouterAsksAboutTheKey() async throws {
        let captured = CapturedRequests()
        let client = OpenRouterClient(
            apiKey: "sk-or-test", session: stubSession(body: #"{"data":{"label":"test"}}"#, captured: captured)
        )

        try await client.checkAccess()

        let request = try #require(captured.all.withLock { $0.first?.request })
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-or-test")
    }

    @Test func aRejectedKeyIsReported() async {
        let anthropic = AnthropicClient(apiKey: "k", session: stubSession(status: 401, body: "{}"))
        let openRouter = OpenRouterClient(apiKey: "k", session: stubSession(status: 401, body: "{}"))

        await #expect(throws: LLMError.unauthorized) { try await anthropic.checkAccess() }
        await #expect(throws: LLMError.unauthorized) { try await openRouter.checkAccess() }
    }
}

/// OpenRouter: an extraction model reads each photo, then a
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
        OpenRouterClient(apiKey: "sk-or-test", session: session)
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
        ], photoIndexes: [0])])
        #expect(analysis.usage.inputTokens == 6304)
        #expect(try abs(#require(analysis.usage.reportedCostUSD) - 0.0006) < 1e-9)

        let sent = try bodies(captured)
        let extraction = try #require(sent["extractions"])
        #expect(extraction["model"] as? String == "cloudflare/clairic")
        let photo = try #require((extraction["assets"] as? [String: [String: String]])?["photo"])
        #expect(photo == ["type": "image", "format": "jpeg", "data_base64": Data("first".utf8).base64EncodedString()])
        #expect((extraction["fields"] as? [String: Any])?.keys.sorted()
            == ["business", "date", "item_names", "item_prices", "merchant", "tip", "total"])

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

    /// The stand-in decision model doesn't say the photos continue one
    /// another, so each stays its own order. Its answer is one more request.
    @Test func photosOfDifferentOrdersStayApartInTheOrderGiven() async throws {
        let analysis = try await client(session()).analyze(images: images, categories: Self.offered)

        #expect(analysis.orders.map(\.photoIndexes) == [[0], [1]])
        #expect(try abs(#require(analysis.usage.reportedCostUSD) - 0.0013) < 1e-9)
    }

    /// A long order captured in two screenshots is one order: the second
    /// photo's items follow the first's, the one both show counted once, and
    /// the total comes from the photo that shows it.
    @Test func screenshotsOfOneLongOrderAreStitchedTogether() async throws {
        let captured = CapturedRequests()
        let pieces = [
            #"{"answers":{"merchant":{"value":"amazon"},"date":{"value":"2026-12-03"},"total":{"value":null},"item_names":{"value":["Diapers","Charger"]},"item_prices":{"value":[47.99,35.99]}},"usage":{"cost":0.0005}}"#,
            #"{"answers":{"merchant":{"value":"Amazon.com"},"total":{"value":109.03},"item_names":{"value":["Charger","Dog Toy"]},"item_prices":{"value":[11.0,12.49]}},"usage":{"cost":0.0005}}"#,
            #"{"answers":{"merchant":{"value":"Sushi Garden"},"total":{"value":71.24},"item_names":{"value":["Dragon Roll"]},"item_prices":{"value":[16.5]}},"usage":{"cost":0.0005}}"#,
        ]
        let session = StubTransport.session { request in
            captured.all.withLock { $0.append((request, request.bodyData)) }
            let sent = (try? JSONSerialization.jsonObject(with: request.bodyData)) as? [String: Any]
            let body: String = if let photo = (sent?["assets"] as? [String: [String: String]])?["photo"]?["data_base64"],
                                  let index = (0..<3).first(where: { Data("photo \($0)".utf8).base64EncodedString() == photo }) {
                pieces[index]
            } else if (sent?["questions"] as? [String: Any])?["same0"] != nil {
                #"{"answers":{"same0":{"noul":0.96},"same1":{"noul":0.01}},"usage":{"cost":0}}"#
            } else {
                #"{"answers":{},"usage":{"cost":0}}"#
            }
            return StubTransport.Response(status: 200, contentType: "application/json", body: Data(body.utf8))
        }
        let photos = (0..<3).map { ReceiptImage(data: Data("photo \($0)".utf8), mediaType: "image/jpeg") }

        let analysis = try await client(session).analyze(images: photos, categories: Self.offered)

        #expect(analysis.orders == [
            ReceiptOrder(payee: "amazon", date: 20_261_203, totalCents: 10903, items: [
                ReceiptItem(name: "Diapers", amountCents: 4799, categoryId: nil),
                ReceiptItem(name: "Charger", amountCents: 3599, categoryId: nil),
                ReceiptItem(name: "Dog Toy", amountCents: 1249, categoryId: nil),
            ], photoIndexes: [0, 1]),
            ReceiptOrder(payee: "Sushi Garden", date: nil, totalCents: 7124, items: [
                ReceiptItem(name: "Dragon Roll", amountCents: 1650, categoryId: nil),
            ], photoIndexes: [2]),
        ])

        let asked = try #require(captured.all.withLock { requests in
            requests.compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
                .first { ($0["questions"] as? [String: Any])?["same0"] != nil }
        })
        #expect(asked["model"] as? String == "perplexity/pplx-decider-flash-v1.3:free")
        let state = try #require(asked["state"] as? [Any])
        #expect(state.count == 6)
        #expect(state[2] as? String == "Image 2:")
        #expect(((state[3] as? [String: Any])?["image_url"] as? [String: String])?["url"]
            == "data:image/jpeg;base64,\(Data("photo 1".utf8).base64EncodedString())")
        let questions = try #require(asked["questions"] as? [String: [String: Any]])
        #expect(questions.keys.sorted() == ["same0", "same1"])
        #expect(questions["same1"]?["type"] as? String == "noul")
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

    /// A card slip lists no items: the kind of business stands in for them
    /// so the order still gets a category, and the tip is kept apart so the
    /// order can match a charge still pending without it.
    @Test func aSlipWithoutItemsIsCategorisedByTheKindOfBusiness() async throws {
        let captured = CapturedRequests()
        let slip = #"""
        {"answers":{
          "merchant":{"value":"Seasons 52"},"business":{"value":"restaurant"},
          "date":{"value":"December 5, 2026"},"total":{"value":237.98},"tip":{"value":39.66},
          "item_names":{"value":[]},"item_prices":{"value":[198.32,39.66]}},
         "usage":{"cost":0.0006}}
        """#
        let decision = #"""
        {"answers":{"item0":{"choice":"cat-food","probabilities":{"cat-food":0.99}}},"usage":{"cost":0}}
        """#
        let session = StubTransport.session { request in
            captured.all.withLock { $0.append((request, request.bodyData)) }
            let body = request.url?.path == "/api/alpha/extractions" ? slip : decision
            return StubTransport.Response(status: 200, contentType: "application/json", body: Data(body.utf8))
        }

        let analysis = try await client(session).analyze(images: [images[0]], categories: Self.offered)

        #expect(analysis.orders == [ReceiptOrder(
            payee: "Seasons 52", date: 20_261_205, totalCents: 23798,
            items: [ReceiptItem(name: "restaurant", amountCents: 23798, categoryId: "cat-food")],
            tipCents: 3966, photoIndexes: [0]
        )])
        let asked = try #require(bodies(captured)["decisions"])
        #expect(asked["state"] as? String == "Items bought from Seasons 52 (restaurant):\n1. restaurant")
    }

    /// When the free decision model is rate limited, the order is still
    /// returned for the user to categorise, and the extraction's cost counts.
    @Test func aFailedDecisionLeavesTheOrderUncategorised() async throws {
        let limited = StubTransport.session { request in
            request.url?.path == "/api/alpha/extractions"
                ? StubTransport.Response(status: 200, contentType: "application/json", body: Data(Self.extraction.utf8))
                : StubTransport.Response(status: 429)
        }

        let analysis = try await client(limited).analyze(images: [images[0]], categories: Self.offered)

        let order = try #require(analysis.orders.first)
        #expect(order.totalCents == 13009)
        #expect(order.items.map(\.name) == ["Almond Butter", "USB-C Charger", "Mystery Box"])
        #expect(order.items.allSatisfy { $0.categoryId == nil })
        #expect(try abs(#require(analysis.usage.reportedCostUSD) - 0.0005) < 1e-9)
    }

    /// Ten photos at once would be twenty requests in a burst, so only three
    /// requests are in flight at a time. Every photo still returns its order.
    @Test func onlyAFewRequestsAreInFlightAtOnce() async throws {
        let counts = Mutex((inFlight: 0, peak: 0))
        let session = StubTransport.session { request in
            counts.withLock { $0.inFlight += 1; $0.peak = max($0.peak, $0.inFlight) }
            // Long enough for unthrottled requests to overlap.
            Thread.sleep(forTimeInterval: 0.02)
            counts.withLock { $0.inFlight -= 1 }
            let body = request.url?.path == "/api/alpha/extractions" ? Self.extraction : Self.decisions
            return StubTransport.Response(status: 200, contentType: "application/json", body: Data(body.utf8))
        }
        let photos = (0..<7).map { ReceiptImage(data: Data("photo \($0)".utf8), mediaType: "image/jpeg") }

        let analysis = try await client(session).analyze(images: photos, categories: Self.offered)

        #expect(analysis.orders.count == 7)
        #expect(counts.withLock { $0.peak } <= 3)
    }
}
