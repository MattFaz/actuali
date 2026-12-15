import Foundation

/// Claude through Anthropic's Messages API.
struct AnthropicClient: LLMClient {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let modelsEndpoint = URL(string: "https://api.anthropic.com/v1/models")!

    let apiKey: String
    let model: String
    var session: URLSession = LLMTransport.session

    func complete(_ prompt: AIPrompt) async throws -> AIReply {
        let imageBlocks: [[String: Any]] = prompt.images.enumerated().flatMap { index, image -> [[String: Any]] in
            let source: [String: Any] = [
                "type": "base64",
                "media_type": image.mediaType,
                "data": image.data.base64EncodedString(),
            ]
            return [["type": "text", "text": "Image \(index + 1):"], ["type": "image", "source": source]]
        }
        let textBlock: [String: Any] = ["type": "text", "text": prompt.text]
        let message: [String: Any] = ["role": "user", "content": imageBlocks + [textBlock]]
        let format: [String: Any] = try ["type": "json_schema", "schema": JSONSerialization.jsonObject(with: prompt.schema)]
        let outputConfig: [String: Any] = ["format": format]
        // Thinking and effort are left at the model's defaults.
        var headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": prompt.system,
            "messages": [message],
            "output_config": outputConfig,
        ]
        // A request the model's safety checks decline is retried on another
        // model instead of failing.
        if ClaudeModel(rawValue: model)?.hasRefusalFallback == true {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        let data = try await LLMTransport.send(
            LLMTransport.jsonRequest(
                url: Self.endpoint,
                headers: headers,
                body: body
            ),
            session: session
        )

        guard let reply = try? JSONDecoder().decode(Message.self, from: data) else {
            throw LLMError.invalidResponse
        }
        switch reply.stopReason {
        case "refusal": throw LLMError.refused
        case "max_tokens": throw LLMError.truncated
        default: break
        }
        var usage = LLMUsage(inputTokens: reply.usage.inputTokens, outputTokens: reply.usage.outputTokens)
        if let served = reply.model, served != model {
            usage.reportedCostUSD = usage.costUSD(at: LLMProvider.anthropic.prices(for: served))
        }
        return AIReply(text: reply.content.compactMap(\.text).joined(), usage: usage)
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            Self.modelsEndpoint.appending(path: model),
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

        let model: String?
        let content: [Block]
        let stopReason: String?
        let usage: Usage

        private enum CodingKeys: String, CodingKey {
            case model, content, usage
            case stopReason = "stop_reason"
        }
    }
}
