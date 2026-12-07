import Foundation

/// Published token prices. Anthropic doesn't serve its price list through
/// its API, so they are read from OpenRouter's public model list,
/// which carries the providers' own list prices and needs no key.
enum LLMPriceCatalog {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/models")!
    /// How long a looked-up price is trusted before it is fetched again.
    static let maxAge: TimeInterval = 24 * 60 * 60

    /// The vendor prefix Anthropic's models carry in the list.
    private static let prefix = "anthropic/"

    /// The list prices of `model`, or nil when the list doesn't have it.
    static func fetchPrices(for model: String, session: URLSession = LLMTransport.session) async throws -> LLMPrices? {
        try await prices(for: model, in: LLMTransport.send(URLRequest(url: endpoint), session: session))
    }

    static func prices(for model: String, in data: Data) throws -> LLMPrices? {
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw LLMError.invalidResponse
        }
        let wanted = normalized(model)
        return list.data.lazy
            // Variants after a colon (":batch") are priced differently.
            .filter { $0.id.hasPrefix(prefix) && !$0.id.contains(":") }
            .first { normalized($0.id.dropFirst(prefix.count)) == wanted }
            .flatMap(\.prices)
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
        }

        let data: [Model]
    }
}
