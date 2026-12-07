import Foundation

/// OpenRouter, which reports what each request cost. It reads orders with a
/// pair of small purpose-built models rather than a chat model.
struct OpenRouterClient: ReceiptAnalyzer {
    /// Reads the fields of an order off a photo.
    static let extractionModel = "cloudflare/clairic"
    /// Picks a category for each item. The free variant is the one served.
    static let decisionModel = "perplexity/pplx-decider-flash-v1.3"
    static let keyEndpoint = URL(string: "https://openrouter.ai/api/v1/key")!

    let apiKey: String
    var session: URLSession = LLMTransport.session

    func analyze(
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption]
    ) async throws -> ReceiptAnalysis {
        try await OrderExtraction.analyze(
            apiKey: apiKey, images: images, categories: categories, session: session
        )
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.keyEndpoint, headers: ["Authorization": "Bearer \(apiKey)"], session: session
        )
    }
}

/// OpenRouter's extraction and decision models: one reads the order off each
/// photo, the other picks a category for each item it found. Cheap and fast,
/// and every category comes with a probability.
///
/// ponytail: one order per photo. A long order captured in several
/// screenshots comes back as several orders; a chat model could stitch them.
private enum OrderExtraction {
    // Both routes are alpha: OpenRouter may still change their shape.
    static let extractionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/extractions")!
    static let decisionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/decisions")!
    /// The most options a decision question takes.
    static let maxCategories = 255
    /// Below this the category is left for the user to pick.
    static let minimumProbability = 0.5
    /// Photos read at once. Each is two requests, and the decision model's
    /// free tier rate limits a burst of ten.
    static let maxConcurrentPhotos = 3

    static func analyze(
        apiKey: String,
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption],
        session: URLSession
    ) async throws -> ReceiptAnalysis {
        let results = try await withThrowingTaskGroup(of: (Int, ReceiptOrder?, LLMUsage).self) { group in
            var results: [(Int, ReceiptOrder?, LLMUsage)] = []
            for (index, image) in images.enumerated() {
                if index >= maxConcurrentPhotos, let finished = try await group.next() {
                    results.append(finished)
                }
                group.addTask {
                    let (order, usage) = try await read(
                        image, categories: categories, apiKey: apiKey, session: session
                    )
                    return (index, order, usage)
                }
            }
            for try await finished in group {
                results.append(finished)
            }
            return results
        }
        var usage = LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0)
        for result in results {
            usage.add(result.2)
        }
        return ReceiptAnalysis(orders: results.sorted { $0.0 < $1.0 }.compactMap(\.1), usage: usage)
    }

    /// One photo's order, categorised when the decision model answers. The
    /// decision model is free, so it is the one more likely to be rate
    /// limited. When it fails, the order is returned uncategorised so the
    /// extraction that was already paid for isn't lost.
    private static func read(
        _ image: ReceiptImage,
        categories: [ReceiptCategoryOption],
        apiKey: String,
        session: URLSession
    ) async throws -> (ReceiptOrder?, LLMUsage) {
        var (order, usage, business) = try await extract(image, apiKey: apiKey, session: session)
        guard let found = order, !found.items.isEmpty, !categories.isEmpty else { return (order, usage) }
        do {
            let (categorised, cost) = try await categorise(
                found, business: business, categories: categories, apiKey: apiKey, session: session
            )
            order = categorised
            usage.add(cost)
        } catch is LLMError {}
        return (order, usage)
    }

    /// The order on one photo, or nil when it shows no total.
    private static func extract(
        _ image: ReceiptImage,
        apiKey: String,
        session: URLSession
    ) async throws -> (ReceiptOrder?, LLMUsage, business: String) {
        let asset: [String: Any] = [
            "type": "image",
            "format": image.mediaType == "image/png" ? "png" : "jpeg",
            "data_base64": image.data.base64EncodedString(),
        ]
        let fields: [String: Any] = [
            "merchant": ["type": "text", "instructions": "The merchant the order or receipt is from"],
            "business": [
                "type": "text",
                "instructions": "What kind of business the merchant is, in a few words, such as restaurant or pharmacy",
            ],
            // The model reads the printed date correctly as text but has
            // returned the wrong day from its date type ("12/05" as the 15th).
            "date": ["type": "text", "instructions": "The date the order was placed or the receipt issued, exactly as printed"],
            "tip": [
                "type": "number", "decimals": 2,
                "instructions": "The tip or gratuity included in the total, handwritten ones too",
            ],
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
            return (nil, reply.usage.total, "")
        }
        let names = reply.answers.itemNames?.value ?? []
        let prices = reply.answers.itemPrices?.value ?? []
        // The two lists are parallel; a name the model gave no price for is
        // dropped rather than guessed at.
        var items = zip(names, prices).compactMap { name, price in
            price.flatMap(Transaction.cents(fromDollars:)).map {
                ReceiptItem(name: name ?? "", amountCents: $0, categoryId: nil)
            }
        }
        let payee = reply.answers.merchant?.value ?? ""
        let business = reply.answers.business?.value ?? ""
        // A card slip lists no items. The kind of business stands in for
        // them, so the order still gets a category.
        if items.isEmpty, !business.isEmpty {
            items = [ReceiptItem(name: business, amountCents: total, categoryId: nil)]
        }
        let order = ReceiptOrder(
            payee: payee,
            date: reply.answers.date?.value.flatMap(ReceiptPrompt.day(fromPrinted:)),
            totalCents: total,
            items: items,
            tipCents: reply.answers.tip?.value.flatMap(Transaction.cents(fromDollars:))
        )
        return (order, reply.usage.total, business)
    }

    private static func categorise(
        _ order: ReceiptOrder,
        business: String,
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
            "model": OpenRouterClient.decisionModel + ":free",
            "state": "Items bought from \(business.isEmpty ? order.payee : "\(order.payee) (\(business))"):\n\(list)",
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
        let business: Field<String>?
        let date: Field<String>?
        let total: Field<Double>?
        let tip: Field<Double>?
        let itemNames: Field<[String?]>?
        let itemPrices: Field<[Double?]>?

        private enum CodingKeys: String, CodingKey {
            case merchant, business, date, total, tip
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
