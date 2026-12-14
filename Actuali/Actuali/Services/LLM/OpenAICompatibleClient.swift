import Foundation

/// Any server with OpenAI's Chat Completions route: OpenAI itself, or a
/// server such as Ollama, LM Studio or vLLM.
struct OpenAICompatibleClient: LLMClient {
    /// The API's root, usually ending in `/v1`.
    let baseURL: URL
    /// Empty for a server that asks for none.
    let apiKey: String
    let model: String
    var session: URLSession = LLMTransport.session

    func complete(_ prompt: AIPrompt) async throws -> AIReply {
        var chat = OpenRouterClient(apiKey: apiKey, model: model, session: session)
        chat.endpoint = baseURL.appending(path: "chat/completions")
        // Servers disagree on the name of the limit, and none needs one.
        chat.maxOutputTokens = nil
        do {
            return try await chat.complete(prompt)
        } catch LLMError.httpError(let status, _) where status == 400 || status == 422 {
            // Not every server takes a JSON schema, so ask for it in words.
            chat.sendsSchema = false
            var reply = try await chat.complete(prompt)
            reply.text = Self.unfenced(reply.text)
            return reply
        }
    }

    func checkAccess() async throws {
        try await LLMTransport.lookUp(
            baseURL.appending(path: "models"),
            headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"],
            session: session
        )
    }

    /// The reply without the Markdown code fence a model may put around it.
    static func unfenced(_ text: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.hasPrefix("```") == true, lines.last == "```", lines.count > 1 else { return text }
        lines.removeFirst()
        lines.removeLast()
        return lines.joined(separator: "\n")
    }
}
