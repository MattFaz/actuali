import Foundation

/// OpenRouter, asked through its Chat Completions route. It reports what
/// each request cost.
struct OpenRouterClient: ReceiptAnalyzer {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    static let keyEndpoint = URL(string: "https://openrouter.ai/api/v1/key")!

    /// The cheapest model that grouped, read and categorised our test photos
    /// without a mistake, for about a hundredth of a cent a photo.
    static let model = "openai/gpt-6-luna"
    /// Room for ten photos of long orders. It has to be sent: without a
    /// limit OpenRouter prices the request at the model's maximum output and
    /// refuses it on an account with little credit.
    static let maxOutputTokens = 8000

    let apiKey: String
    var session: URLSession = LLMTransport.session

    func analyze(_ request: ReceiptRequest) async throws -> ReceiptAnalysis {
        // Each image is numbered so an order can say which ones show it.
        let imageParts: [[String: Any]] = request.images.enumerated().flatMap { index, image -> [[String: Any]] in
            let url = "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"
            let imageURL: [String: Any] = ["url": url]
            return [["type": "text", "text": "Image \(index + 1):"], ["type": "image_url", "image_url": imageURL]]
        }
        let textPart: [String: Any] = ["type": "text", "text": ReceiptPrompt.userText(categories: request.categories)]
        let systemMessage: [String: Any] = ["role": "system", "content": ReceiptPrompt.system]
        let userMessage: [String: Any] = ["role": "user", "content": imageParts + [textPart]]
        let jsonSchema: [String: Any] = [
            "name": "receipt_orders",
            "strict": true,
            "schema": ReceiptPrompt.schema(categories: request.categories),
        ]
        let responseFormat: [String: Any] = ["type": "json_schema", "json_schema": jsonSchema]
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": Self.maxOutputTokens,
            "messages": [systemMessage, userMessage],
            "response_format": responseFormat,
        ]
        let data = try await LLMTransport.send(
            LLMTransport.jsonRequest(url: Self.endpoint, headers: ["Authorization": "Bearer \(apiKey)"], body: body),
            session: session
        )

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
            orders: ReceiptPrompt.decode(text, categories: request.categories),
            usage: LLMUsage(
                inputTokens: completion.usage?.promptTokens ?? 0,
                outputTokens: completion.usage?.completionTokens ?? 0,
                reportedCostUSD: completion.usage?.cost
            )
        )
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.keyEndpoint, headers: ["Authorization": "Bearer \(apiKey)"], session: session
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
            /// What the request cost, in US dollars.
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
