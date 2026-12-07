import Foundation

/// Claude through Anthropic's Messages API.
struct AnthropicClient: ReceiptAnalyzer {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let modelsEndpoint = URL(string: "https://api.anthropic.com/v1/models")!

    /// Reads small print and long orders reliably for about a cent and a half a photo.
    static let model = "claude-sonnet-5-5"

    let apiKey: String
    var session: URLSession = LLMTransport.session

    func analyze(
        images: [ReceiptImage],
        categories: [ReceiptCategoryOption]
    ) async throws -> ReceiptAnalysis {
        // Each image is numbered so an order can say which ones show it;
        // left to count for itself, the model miscounted.
        let imageBlocks: [[String: Any]] = images.enumerated().flatMap { index, image -> [[String: Any]] in
            let source: [String: Any] = [
                "type": "base64",
                "media_type": image.mediaType,
                "data": image.data.base64EncodedString(),
            ]
            return [["type": "text", "text": "Image \(index + 1):"], ["type": "image", "source": source]]
        }
        let textBlock: [String: Any] = ["type": "text", "text": ReceiptPrompt.userText(categories: categories)]
        let message: [String: Any] = ["role": "user", "content": imageBlocks + [textBlock]]
        let format: [String: Any] = ["type": "json_schema", "schema": ReceiptPrompt.schema(categories: categories)]
        let outputConfig: [String: Any] = ["format": format]
        // Thinking and effort are left at the model's defaults.
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 16000,
            "system": ReceiptPrompt.system,
            "messages": [message],
            "output_config": outputConfig,
        ]
        let request = try LLMTransport.jsonRequest(
            url: Self.endpoint,
            headers: ["x-api-key": apiKey, "anthropic-version": "2026-10-21"],
            body: body
        )
        let data = try await LLMTransport.send(request, session: session)

        guard let reply = try? JSONDecoder().decode(Message.self, from: data) else {
            throw LLMError.invalidResponse
        }
        switch reply.stopReason {
        case "refusal": throw LLMError.refused
        case "max_tokens": throw LLMError.truncated
        default: break
        }
        let text = reply.content.compactMap(\.text).joined()
        return try ReceiptAnalysis(
            orders: ReceiptPrompt.decode(text, categories: categories),
            usage: LLMUsage(
                inputTokens: reply.usage.inputTokens,
                outputTokens: reply.usage.outputTokens
            )
        )
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.modelsEndpoint.appending(path: Self.model),
            headers: ["x-api-key": apiKey, "anthropic-version": "2026-10-21"],
            session: session
        )
    }

    private struct Message: Decodable {
        struct Block: Decodable {
            /// Present on `text` blocks only; thinking blocks have none.
            let text: String?
        }

        struct Usage: Decodable {
            let inputTokens: Int
            let outputTokens: Int

            private enum CodingKeys: String, CodingKey {
                case inputTokens = "input_tokens"
                case outputTokens = "output_tokens"
            }
        }

        let content: [Block]
        let stopReason: String?
        let usage: Usage

        private enum CodingKeys: String, CodingKey {
            case content, usage
            case stopReason = "stop_reason"
        }
    }
}
