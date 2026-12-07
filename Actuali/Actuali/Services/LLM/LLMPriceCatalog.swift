import Foundation

/// Published token prices. Neither Anthropic nor OpenAI serves its price list
/// through its API, so they are read from OpenRouter's public model list,
/// which carries the providers' own list prices and needs no key.
enum LLMPriceCatalog {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/models")!
    /// How long a looked-up price is trusted before it is fetched again.
    static let maxAge: TimeInterval = 24 * 60 * 60

    /// The list prices of `model`, or nil when the list doesn't have it.
    static func fetchPrices(
        for model: String,
        provider: LLMProvider,
        session: URLSession = LLMTransport.session
    ) async throws -> LLMPrices? {
        try await prices(for: model, provider: provider, in: LLMTransport.send(URLRequest(url: endpoint), session: session))
    }

    static func prices(for model: String, provider: LLMProvider, in data: Data) throws -> LLMPrices? {
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw LLMError.invalidResponse
        }
        let prefix = provider.catalogPrefix
        let wanted = normalized(model)
        // A dated snapshot ("claude-opus-5-5-20260921") costs what its alias does.
        let undated = wanted.replacing(/-\d{8}$/, with: "")
        func find(_ name: String) -> LLMPrices? {
            list.data.lazy
                // Variants after a colon (":batch") are priced differently.
                .filter { $0.id.hasPrefix(prefix) && !$0.id.contains(":") }
                .first { [$0.id, $0.canonicalSlug ?? ""].contains { normalized($0.dropFirst(prefix.count)) == name } }
                .flatMap(\.prices)
        }
        return find(wanted) ?? find(undated)
    }

    /// OpenRouter writes versions with dots where Anthropic's ids use hyphens.
    private static func normalized(_ name: some StringProtocol) -> String {
        name.lowercased().replacing(".", with: "-")
    }

    private struct ModelList: Decodable {
        struct Model: Decodable {
            struct Pricing: Decodable {
                /// US dollars per token, as decimal strings.
                let prompt: String
                let completion: String
            }

            let id: String
            let canonicalSlug: String?
            let pricing: Pricing?

            var prices: LLMPrices? {
                guard let input = pricing.flatMap({ Double($0.prompt) }),
                      let output = pricing.flatMap({ Double($0.completion) }) else { return nil }
                return LLMPrices(inputPerMillion: perMillion(input), outputPerMillion: perMillion(output))
            }

            /// Rounded so "0.000004" becomes 4 rather than 4.000000000000001.
            private func perMillion(_ perToken: Double) -> Double {
                (perToken * 1_000_000 * 10000).rounded() / 10000
            }

            private enum CodingKeys: String, CodingKey {
                case id, pricing
                case canonicalSlug = "canonical_slug"
            }
        }

        let data: [Model]
    }
}

private extension LLMProvider {
    /// The vendor prefix this provider's models carry in OpenRouter's list.
    var catalogPrefix: String {
        switch self {
        case .anthropic: "anthropic/"
        case .openAI: "openai/"
        case .openRouter: ""
        }
    }
}
