import Foundation
import FoundationModels
import ImageIO
import Vision

struct AppleIntelligenceClient: LLMClient {
    /// Also lets the eval compare the iOS 26 path on newer systems.
    var useOCR = false

    static var unavailableReason: String? {
        guard #available(iOS 26, *) else {
            return String(localized: "Apple Intelligence requires iOS 26 or later.")
        }
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return model.supportsLocale() ? nil : String(localized: "Apple Intelligence doesn’t support the current language.")
        case .unavailable(.appleIntelligenceNotEnabled):
            return String(localized: "Turn on Apple Intelligence in Settings.")
        case .unavailable(.modelNotReady):
            return String(localized: "Apple Intelligence is still getting ready. Try again later.")
        default:
            return String(localized: "Apple Intelligence is unavailable on this device.")
        }
    }

    func checkAccess() async throws {
        if let reason = Self.unavailableReason {
            throw LLMError.unavailable(reason)
        }
    }

    func complete(_ prompt: AIPrompt) async throws -> AIReply {
        try await checkAccess()
        guard #available(iOS 26, *) else { throw LLMError.invalidResponse }
        let schema = try JSONDecoder().decode(GenerationSchema.self, from: prompt.schema)
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: prompt.system)
        let input = try await input(for: prompt)
        #if canImport(FoundationModels, _version: 2)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        let response = try await session.respond(to: input, schema: schema, options: options)
        var usage = LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0)
        #if canImport(FoundationModels, _version: 2)
        if #available(iOS 27, *) {
            usage.inputTokens = response.usage.input.totalTokenCount
            usage.outputTokens = response.usage.output.totalTokenCount
        }
        #endif
        return AIReply(text: response.content.jsonString, usage: usage)
    }

    @available(iOS 26, *)
    func input(for prompt: AIPrompt) async throws -> Prompt {
        var parts: [Prompt] = []
        for (index, image) in prompt.images.enumerated() {
            try Task.checkCancellation()
            parts.append(Prompt("Image \(index + 1):"))
            #if canImport(FoundationModels, _version: 2)
            if #available(iOS 27, *), !useOCR {
                guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
                      let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw LLMError.invalidResponse
                }
                parts.append(Prompt(Attachment(decoded)))
                continue
            }
            #endif
            let lines = try await RecognizeTextRequest().perform(on: image.data)
            let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            guard !text.isEmpty else { throw LLMError.invalidResponse }
            parts.append(Prompt(text))
        }
        parts.append(Prompt(prompt.text))
        return Prompt(parts)
    }
}
