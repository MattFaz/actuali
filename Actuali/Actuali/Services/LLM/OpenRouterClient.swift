import Foundation

/// OpenRouter, which reports what each request cost. Its default is a pair
/// of small purpose-built models (`OrderExtraction`); any other model name is
/// a vision chat model, asked through Chat Completions.
struct OpenRouterClient: ReceiptAnalyzer {
    /// Reads the fields of an order off a photo.
    static let extractionModel = "cloudflare/clairic"
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    static let keyEndpoint = URL(string: "https://openrouter.ai/api/v1/key")!
    /// The public model list, narrowed to models that accept images.
    static let imageModelsEndpoint = URL(string: "https://openrouter.ai/api/v1/models?input_modalities=image")!

    let apiKey: String
    let model: String
    var session: URLSession = LLMTransport.session

    func analyze(
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption]
    ) async throws -> ReceiptAnalysis {
        guard model != Self.extractionModel else {
            return try await OrderExtraction.analyze(
                apiKey: apiKey, images: images, categories: categories, session: session
            )
        }
        return try await ChatCompletions.analyze(
            url: Self.endpoint, apiKey: apiKey, model: model,
            images: images, categories: categories, session: session
        )
    }
}

extension OpenRouterClient {
    /// The key and the model are separate lookups here: OpenRouter's model
    /// list is public, so only the key endpoint says whether the key works.
    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.keyEndpoint, headers: ["Authorization": "Bearer \(apiKey)"], session: session
        )
        // The extraction model isn't a chat model, so it isn't in that list.
        guard model != Self.extractionModel else { return }
        let data = try await LLMTransport.lookUp(Self.imageModelsEndpoint, headers: [:], session: session)
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw LLMError.invalidResponse
        }
        // A routing suffix (`:nitro`, `:floor`) picks among a model's hosts
        // and isn't listed; variants that are listed (`:free`) match whole.
        let base = model.split(separator: ":").first.map(String.init) ?? model
        guard list.data.contains(where: { $0.id == model || $0.id == base }) else {
            throw LLMError.modelUnavailable
        }
    }

    private struct ModelList: Decodable {
        struct Model: Decodable {
            let id: String
        }

        let data: [Model]
    }
}

/// The Chat Completions wire format OpenRouter serves for every model.
private enum ChatCompletions {
    static func analyze(
        url: URL,
        apiKey: String,
        model: String,
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption],
        session: URLSession
    ) async throws -> ReceiptAnalysis {
        let textPart: [String: Any] = ["type": "text", "text": ReceiptPrompt.userText(categories: categories)]
        let imageParts: [[String: Any]] = images.map { image in
            let url = "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"
            let imageURL: [String: Any] = ["url": url]
            return ["type": "image_url", "image_url": imageURL]
        }
        let systemMessage: [String: Any] = ["role": "system", "content": ReceiptPrompt.system]
        let userMessage: [String: Any] = ["role": "user", "content": [textPart] + imageParts]
        let jsonSchema: [String: Any] = [
            "name": "receipt_orders",
            "strict": true,
            "schema": ReceiptPrompt.schema(categories: categories),
        ]
        let responseFormat: [String: Any] = ["type": "json_schema", "json_schema": jsonSchema]
        // No output-token limit is sent: which of `max_tokens` and
        // `max_completion_tokens` a model accepts depends on who serves it.
        let body: [String: Any] = [
            "model": model,
            "messages": [systemMessage, userMessage],
            "response_format": responseFormat,
        ]
        let request = try LLMTransport.jsonRequest(
            url: url, headers: ["Authorization": "Bearer \(apiKey)"], body: body
        )
        let data = try await LLMTransport.send(request, session: session)

        guard let completion = try? JSONDecoder().decode(Completion.self, from: data) else {
            throw LLMError.invalidResponse
        }
        // OpenRouter reports a failure during generation with HTTP 200 and an
        // error in the body, at the top level or on the choice.
        if let error = completion.error ?? completion.choices?.first?.error {
            throw LLMError.httpError(statusCode: error.code ?? 200, message: error.message)
        }
        guard let choice = completion.choices?.first else {
            throw LLMError.invalidResponse
        }
        if choice.message?.refusal?.isEmpty == false {
            throw LLMError.refused
        }
        if choice.finishReason == "length" {
            throw LLMError.truncated
        }
        guard let text = choice.message?.content else {
            throw LLMError.invalidResponse
        }
        return try ReceiptAnalysis(
            orders: ReceiptPrompt.decode(text, categories: categories),
            usage: LLMUsage(
                inputTokens: completion.usage?.promptTokens ?? 0,
                outputTokens: completion.usage?.completionTokens ?? 0,
                reportedCostUSD: completion.usage?.cost
            )
        )
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
                let refusal: String?
            }

            let message: Message?
            let finishReason: String?
            let error: APIError?

            private enum CodingKeys: String, CodingKey {
                case message, error
                case finishReason = "finish_reason"
            }
        }

        struct Usage: Decodable {
            let promptTokens: Int?
            let completionTokens: Int?
            /// OpenRouter only: what the request cost, in US dollars.
            let cost: Double?

            private enum CodingKeys: String, CodingKey {
                case cost
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
            }
        }

        struct APIError: Decodable {
            let code: Int?
            let message: String?

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                // Some upstream providers send a string code; only a number
                // is an HTTP status worth keeping.
                code = try? container.decodeIfPresent(Int.self, forKey: .code)
                message = try? container.decodeIfPresent(String.self, forKey: .message)
            }

            private enum CodingKeys: String, CodingKey {
                case code, message
            }
        }

        let choices: [Choice]?
        let usage: Usage?
        let error: APIError?
    }
}

/// OpenRouter's extraction and decision models: one reads the order off each
/// photo, the other picks a category for each item it found. Far cheaper and
/// faster than a chat model, and every category comes with a probability.
///
/// ponytail: one order per photo. A long order captured in several
/// screenshots comes back as several orders; a chat model can stitch them.
private enum OrderExtraction {
    // Both routes are alpha: OpenRouter may still change their shape.
    static let extractionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/extractions")!
    static let decisionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/decisions")!
    static let decisionModel = "perplexity/pplx-decider-flash-v1.3:free"
    /// The most options a decision question takes.
    static let maxCategories = 255
    /// Below this the category is left for the user to pick.
    static let minimumProbability = 0.5

    static func analyze(
        apiKey: String,
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption],
        session: URLSession
    ) async throws -> ReceiptAnalysis {
        let results = try await withThrowingTaskGroup(of: (Int, ReceiptOrder?, LLMUsage).self) { group in
            for (index, image) in images.enumerated() {
                group.addTask {
                    var (order, usage) = try await extract(image, apiKey: apiKey, session: session)
                    if let found = order, !found.items.isEmpty, !categories.isEmpty {
                        let (categorised, cost) = try await categorise(
                            found, categories: categories, apiKey: apiKey, session: session
                        )
                        order = categorised
                        usage.add(cost)
                    }
                    return (index, order, usage)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        var usage = LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0)
        for result in results {
            usage.add(result.2)
        }
        return ReceiptAnalysis(orders: results.sorted { $0.0 < $1.0 }.compactMap(\.1), usage: usage)
    }

    /// The order on one photo, or nil when it shows no total.
    private static func extract(
        _ image: ReceiptImage,
        apiKey: String,
        session: URLSession
    ) async throws -> (ReceiptOrder?, LLMUsage) {
        let asset: [String: Any] = [
            "type": "image",
            "format": image.mediaType == "image/png" ? "png" : "jpeg",
            "data_base64": image.data.base64EncodedString(),
        ]
        let fields: [String: Any] = [
            "merchant": ["type": "text", "instructions": "The merchant the order or receipt is from"],
            "date": ["type": "date", "instructions": "The date the order was placed or the receipt issued"],
            "total": [
                "type": "number", "decimals": 2,
                "instructions": "The grand total actually charged, tax and shipping included",
            ],
            "item_names": [
                "type": "list", "items": "text",
                "instructions": "The name of every purchased item, in the order listed",
            ],
            "item_prices": [
                "type": "list", "items": "number", "decimals": 2,
                "instructions": "The listed price of every purchased item, in the same order as the names",
            ],
        ]
        let body: [String: Any] = [
            "model": OpenRouterClient.extractionModel,
            "assets": ["photo": asset],
            "fields": fields,
        ]
        let reply: Reply<Extracted> = try await post(body, to: extractionsEndpoint, apiKey: apiKey, session: session)
        guard let total = reply.answers.total?.value.flatMap(Transaction.cents(fromDollars:)) else {
            return (nil, reply.usage.total)
        }
        let names = reply.answers.itemNames?.value ?? []
        let prices = reply.answers.itemPrices?.value ?? []
        // The two lists are parallel; a name the model gave no price for is
        // dropped rather than guessed at.
        let items = zip(names, prices).compactMap { name, price in
            price.flatMap(Transaction.cents(fromDollars:)).map {
                ReceiptItem(name: name ?? "", amountCents: $0, categoryId: nil)
            }
        }
        let order = ReceiptOrder(
            payee: reply.answers.merchant?.value ?? "",
            date: reply.answers.date?.value.flatMap(ReceiptPrompt.day(from:)),
            totalCents: total,
            items: items
        )
        return (order, reply.usage.total)
    }

    private static func categorise(
        _ order: ReceiptOrder,
        categories: [ReceiptCategoryOption],
        apiKey: String,
        session: URLSession
    ) async throws -> (ReceiptOrder, LLMUsage) {
        // ponytail: a budget with more categories than a question takes only
        // offers the first 255; split into two rounds if that ever matters.
        let offered = categories.prefix(maxCategories)
        let criteria = Dictionary(offered.map { ($0.id, $0.name) }) { first, _ in first }
        var questions: [String: Any] = [:]
        for (index, item) in order.items.enumerated() {
            let question: [String: Any] = [
                "type": "choice",
                "instructions": "Which budget category fits item \(index + 1): \(item.name)?",
                "criteria": criteria,
            ]
            questions["item\(index)"] = question
        }
        let list = order.items.enumerated().map { "\($0 + 1). \($1.name)" }.joined(separator: "\n")
        let body: [String: Any] = [
            "model": decisionModel,
            "state": "Items bought from \(order.payee):\n\(list)",
            "questions": questions,
        ]
        let reply: Reply<[String: Choice]> = try await post(
            body, to: decisionsEndpoint, apiKey: apiKey, session: session
        )
        var order = order
        for index in order.items.indices {
            guard let answer = reply.answers["item\(index)"], let choice = answer.choice,
                  criteria[choice] != nil,
                  answer.probabilities?[choice] ?? 1 >= minimumProbability else { continue }
            order.items[index].categoryId = choice
        }
        return (order, reply.usage.total)
    }

    private static func post<Answers: Decodable>(
        _ body: [String: Any],
        to url: URL,
        apiKey: String,
        session: URLSession
    ) async throws -> Reply<Answers> {
        let request = try LLMTransport.jsonRequest(
            url: url, headers: ["Authorization": "Bearer \(apiKey)"], body: body
        )
        let data = try await LLMTransport.send(request, session: session)
        guard let reply = try? JSONDecoder().decode(Reply<Answers>.self, from: data) else {
            throw LLMError.invalidResponse
        }
        return reply
    }

    private struct Reply<Answers: Decodable>: Decodable {
        struct Usage: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?
            let cost: Double?

            var total: LLMUsage {
                LLMUsage(inputTokens: inputTokens ?? 0, outputTokens: outputTokens ?? 0, reportedCostUSD: cost ?? 0)
            }

            private enum CodingKeys: String, CodingKey {
                case cost
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
            }
        }

        let answers: Answers
        let usage: Usage
    }

    /// A field's answer; `value` is null when the photo doesn't show it.
    private struct Field<Value: Decodable>: Decodable {
        let value: Value?
    }

    private struct Extracted: Decodable {
        let merchant: Field<String>?
        let date: Field<String>?
        let total: Field<Double>?
        let itemNames: Field<[String?]>?
        let itemPrices: Field<[Double?]>?

        private enum CodingKeys: String, CodingKey {
            case merchant, date, total
            case itemNames = "item_names"
            case itemPrices = "item_prices"
        }
    }

    /// A decision; a refusal carries neither key.
    private struct Choice: Decodable {
        let choice: String?
        let probabilities: [String: Double]?
    }
}

private extension LLMUsage {
    mutating func add(_ other: LLMUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        reportedCostUSD = (reportedCostUSD ?? 0) + (other.reportedCostUSD ?? 0)
    }
}
