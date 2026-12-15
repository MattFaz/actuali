import Foundation

/// OpenRouter, asked through its Chat Completions route. It reports what
/// each request cost.
struct OpenRouterClient: LLMClient {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    static let keyEndpoint = URL(string: "https://openrouter.ai/api/v1/key")!

    /// Room for `ReceiptPrompt.maxPhotos` photos of long orders. It has to be sent: without a
    /// limit OpenRouter prices the request at the model's maximum output and
    /// refuses it on an account with little credit.
    static let maxOutputTokens = 8000

    let apiKey: String
    let model: String
    var session: URLSession = LLMTransport.session
    /// Overridden for other servers with the same route.
    var endpoint = Self.endpoint
    var maxOutputTokens: Int? = Self.maxOutputTokens
    /// False describes the reply's shape in the instructions instead.
    var sendsSchema = true

    func complete(_ prompt: AIPrompt) async throws -> AIReply {
        let imageParts: [[String: Any]] = prompt.images.enumerated().flatMap { index, image -> [[String: Any]] in
            let url = "data:\(image.mediaType);base64,\(image.data.base64EncodedString())"
            let imageURL: [String: Any] = ["url": url]
            return [["type": "text", "text": "Image \(index + 1):"], ["type": "image_url", "image_url": imageURL]]
        }
        let textPart: [String: Any] = ["type": "text", "text": prompt.text]
        let system = sendsSchema ? prompt.system : prompt.system
            + "\nReply with only a JSON object matching this JSON Schema:\n"
            + String(decoding: prompt.schema, as: UTF8.self)
        let systemMessage: [String: Any] = ["role": "system", "content": system]
        let userMessage: [String: Any] = ["role": "user", "content": imageParts + [textPart]]
        let jsonSchema: [String: Any] = try [
            "name": prompt.schemaName,
            "strict": true,
            "schema": JSONSerialization.jsonObject(with: prompt.schema),
        ]
        let responseFormat: [String: Any] = ["type": "json_schema", "json_schema": jsonSchema]
        var body: [String: Any] = ["model": model, "messages": [systemMessage, userMessage]]
        body["max_tokens"] = maxOutputTokens
        if sendsSchema {
            body["response_format"] = responseFormat
        }
        let data = try await LLMTransport.send(
            LLMTransport.jsonRequest(
                url: endpoint,
                headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"],
                body: body
            ),
            session: session
        )

        guard let completion = try? JSONDecoder().decode(Completion.self, from: data) else {
            throw LLMError.invalidResponse
        }
        // OpenRouter reports a failure during generation with HTTP 200 and an
        // error in the body, at the top level or on the choice.
        if let error = completion.error ?? completion.choices?.first?.error {
            throw LLMTransport.error(statusCode: error.code ?? 200, message: error.message)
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
        return AIReply(
            text: text,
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
