import Foundation

/// OpenAI's models through its Chat Completions API.
struct OpenAIClient: ReceiptAnalyzer {
    static let endpoint = URL(string: "https://api.openai.com/v1/chat/completions")!
    static let modelsEndpoint = URL(string: "https://api.openai.com/v1/models")!

    let apiKey: String
    let model: String
    var session: URLSession = LLMTransport.session

    func analyze(
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption]
    ) async throws -> ReceiptAnalysis {
        try await ChatCompletions.analyze(
            url: Self.endpoint, apiKey: apiKey, model: model,
            images: images, categories: categories, session: session
        )
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.modelsEndpoint.appending(path: model),
            headers: ["Authorization": "Bearer \(apiKey)"],
            session: session
        )
    }
}

/// Any model OpenRouter routes to. It speaks the Chat Completions format and
/// additionally reports what each request cost.
struct OpenRouterClient: ReceiptAnalyzer {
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
        try await ChatCompletions.analyze(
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

/// The Chat Completions wire format OpenAI defined and OpenRouter serves too.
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
        // No output-token limit is sent: OpenAI's reasoning models reject
        // `max_tokens` and other providers reject `max_completion_tokens`.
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
                // OpenAI sends a string code, OpenRouter a number; only the
                // number is an HTTP status worth keeping.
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
