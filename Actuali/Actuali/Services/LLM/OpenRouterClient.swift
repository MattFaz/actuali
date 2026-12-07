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

/// OpenRouter's extraction and decision models: one reads what each photo
/// shows, the other says which photos continue one another and picks a
/// category for each item. Cheap and fast, and every answer comes with a
/// probability.
///
/// ponytail: a long order is read a screenshot at a time and stitched here
/// (`ReceiptOrder.merging`), because the extraction model repeats and drops
/// items when handed several images at once. An item cut by a screenshot's
/// edge can come back with its neighbour's price; a chat model reads the
/// whole order in one go and doesn't have that problem.
private enum OrderExtraction {
    // Both routes are alpha: OpenRouter may still change their shape.
    static let extractionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/extractions")!
    static let decisionsEndpoint = URL(string: "https://openrouter.ai/api/alpha/decisions")!
    /// The most options a decision question takes.
    static let maxCategories = 255
    /// Below this the category is left for the user to pick, and two photos
    /// are taken to show different orders.
    static let minimumProbability = 0.5
    /// Requests in flight at once. The decision model's free tier rate
    /// limits a burst.
    static let maxConcurrentRequests = 3

    /// What one photo shows, which may be only part of an order.
    private struct Piece: Sendable {
        var order: ReceiptOrder
        /// What kind of business the merchant is, to help categorise.
        var business: String
        var usage: LLMUsage
    }

    static func analyze(
        apiKey: String,
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption],
        session: URLSession
    ) async throws -> ReceiptAnalysis {
        var usage = LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0)
        let pieces = try await inOrder(images.count) { index in
            try await extract(images[index], index: index, apiKey: apiKey, session: session)
        }
        // The decision model is free, so it is the one more likely to be
        // rate limited. When it fails, each photo stays its own order and
        // the orders stay uncategorised, so the extractions that were
        // already paid for aren't lost.
        var continues = [Bool](repeating: false, count: max(images.count - 1, 0))
        if images.count > 1, let (answers, cost) = try? await continuations(images, apiKey: apiKey, session: session) {
            continues = answers
            usage.add(cost)
        }
        var orders: [Piece] = []
        for (index, piece) in pieces.enumerated() {
            usage.add(piece.usage)
            if index > 0, continues[index - 1], var last = orders.popLast() {
                last.order = last.order.merging(piece.order)
                if last.business.isEmpty {
                    last.business = piece.business
                }
                orders.append(last)
            } else {
                orders.append(piece)
            }
        }
        // A photo that isn't an order has no total.
        orders = orders.filter { $0.order.totalCents > 0 }.map { piece in
            var piece = piece
            // A card slip lists no items. The kind of business stands in for
            // them, so the order still gets a category.
            if piece.order.items.isEmpty, !piece.business.isEmpty {
                piece.order.items = [
                    ReceiptItem(name: piece.business, amountCents: piece.order.totalCents, categoryId: nil),
                ]
            }
            return piece
        }
        let categorised = try await inOrder(orders.count) { [orders] index -> (ReceiptOrder, LLMUsage?) in
            let piece = orders[index]
            guard !piece.order.items.isEmpty, !categories.isEmpty else { return (piece.order, nil) }
            do {
                return try await categorise(
                    piece.order, business: piece.business, categories: categories, apiKey: apiKey, session: session
                )
            } catch is LLMError {
                return (piece.order, nil)
            }
        }
        for (_, cost) in categorised {
            if let cost {
                usage.add(cost)
            }
        }
        return ReceiptAnalysis(orders: categorised.map(\.0), usage: usage)
    }

    /// `work` for each index, a few at a time, results in index order.
    private static func inOrder<Result: Sendable>(
        _ count: Int,
        _ work: @escaping @Sendable (Int) async throws -> Result
    ) async throws -> [Result] {
        try await withThrowingTaskGroup(of: (Int, Result).self) { group in
            var results: [(Int, Result)] = []
            for index in 0..<count {
                if index >= maxConcurrentRequests, let finished = try await group.next() {
                    results.append(finished)
                }
                group.addTask { try await (index, work(index)) }
            }
            for try await finished in group {
                results.append(finished)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// For each photo but the last, whether the next one continues the same
    /// order: a long order page captured in several screenshots.
    private static func continuations(
        _ images: [ReceiptImage],
        apiKey: String,
        session: URLSession
    ) async throws -> ([Bool], LLMUsage) {
        var state: [Any] = []
        for (index, image) in images.enumerated() {
            let url = "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"
            let imageURL: [String: Any] = ["url": url]
            let part: [String: Any] = ["type": "image_url", "image_url": imageURL]
            state.append("Image \(index + 1):")
            state.append(part)
        }
        let criteria: [String: Any] = [
            "true": "Both show parts of one and the same order",
            "false": "They show different orders or receipts",
        ]
        var questions: [String: Any] = [:]
        for index in 0..<(images.count - 1) {
            let question: [String: Any] = [
                "type": "noul",
                "instructions": "Are image \(index + 1) and image \(index + 2) screenshots of the same single order or receipt, one continuing the other?",
                "criteria": criteria,
            ]
            questions["same\(index)"] = question
        }
        let body: [String: Any] = [
            "model": OpenRouterClient.decisionModel + ":free",
            "state": state,
            "questions": questions,
        ]
        let reply: Reply<[String: Decision]> = try await post(
            body, to: decisionsEndpoint, apiKey: apiKey, session: session
        )
        let answers = (0..<(images.count - 1)).map { reply.answers["same\($0)"]?.noul ?? 0 >= minimumProbability }
        return (answers, reply.usage.total)
    }

    /// What one photo shows. Its total is 0 when the photo shows none.
    private static func extract(
        _ image: ReceiptImage,
        index: Int,
        apiKey: String,
        session: URLSession
    ) async throws -> Piece {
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
            date: reply.answers.date?.value.flatMap(ReceiptPrompt.day(fromPrinted:)),
            totalCents: reply.answers.total?.value.flatMap(Transaction.cents(fromDollars:)) ?? 0,
            items: items,
            tipCents: reply.answers.tip?.value.flatMap(Transaction.cents(fromDollars:)),
            photoIndexes: [index]
        )
        return Piece(order: order, business: reply.answers.business?.value ?? "", usage: reply.usage.total)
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
        let reply: Reply<[String: Decision]> = try await post(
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

    /// A decision: a choice among options, or how likely a yes is. A refusal
    /// carries none of the keys.
    private struct Decision: Decodable {
        let choice: String?
        let probabilities: [String: Double]?
        let noul: Double?
    }
}

private extension LLMUsage {
    mutating func add(_ other: LLMUsage) {
        inputTokens += other.inputTokens
        outputTokens += other.outputTokens
        reportedCostUSD = (reportedCostUSD ?? 0) + (other.reportedCostUSD ?? 0)
    }
}
