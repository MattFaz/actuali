import Foundation

/// The AI services Actuali can send receipt photos to. Each needs the user's
/// own API key; nothing is sent to any of them until one is configured.
enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openRouter

    var id: String {
        rawValue
    }

    /// Brand names, so not localized.
    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        }
    }

    /// List prices of Anthropic's model in US dollars per million tokens, as
    /// published in December 2026. Used until `LLMPriceCatalog` has looked
    /// them up; OpenRouter reports each request's cost itself.
    var defaultPrices: LLMPrices {
        switch self {
        case .anthropic: LLMPrices(inputPerMillion: 2, outputPerMillion: 10)
        case .openRouter: LLMPrices(inputPerMillion: 0, outputPerMillion: 0)
        }
    }

    /// The models this provider's client uses, shown in settings. They are
    /// fixed: one good choice per provider instead of a field to fill in.
    var modelNames: String {
        switch self {
        case .anthropic: AnthropicClient.model
        case .openRouter: "\(OpenRouterClient.extractionModel) + \(OpenRouterClient.decisionModel)"
        }
    }

    /// Whether responses carry the request's cost, making token prices moot.
    var reportsCost: Bool {
        self == .openRouter
    }

    func makeAnalyzer(apiKey: String) -> any ReceiptAnalyzer {
        switch self {
        case .anthropic: AnthropicClient(apiKey: apiKey)
        case .openRouter: OpenRouterClient(apiKey: apiKey)
        }
    }
}

/// US dollars per million tokens.
struct LLMPrices: Sendable, Equatable {
    var inputPerMillion: Double
    var outputPerMillion: Double
}

/// The user's AI provider setup. The provider lives in `UserDefaults`; API
/// keys live in the Keychain, one per provider, so switching back and forth
/// doesn't lose one. Which models a provider uses is not a setting.
struct LLMSettings {
    static let providerKey = "llm.provider"

    private let defaults: UserDefaults
    private let keychainPrefix: String

    /// - Parameter keychainPrefix: overridable so tests don't touch real keys.
    init(defaults: UserDefaults = .standard, keychainPrefix: String = "llm.apiKey.") {
        self.defaults = defaults
        self.keychainPrefix = keychainPrefix
    }

    var provider: LLMProvider {
        get { defaults.string(forKey: Self.providerKey).flatMap(LLMProvider.init(rawValue:)) ?? .anthropic }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.providerKey) }
    }

    /// The prices to cost a request with: the looked-up list price when there
    /// is one, otherwise the built-in one.
    func prices(for provider: LLMProvider) -> LLMPrices {
        lookedUpPrices(for: provider) ?? provider.defaultPrices
    }

    private func priceLookup(for provider: LLMProvider) -> [String: Any]? {
        defaults.dictionary(forKey: "llm.priceLookup.\(provider.rawValue)")
    }

    /// The list price `LLMPriceCatalog` last found, if it found one.
    func lookedUpPrices(for provider: LLMProvider) -> LLMPrices? {
        let lookup = priceLookup(for: provider)
        guard let input = lookup?["input"] as? Double, let output = lookup?["output"] as? Double else { return nil }
        return LLMPrices(inputPerMillion: input, outputPerMillion: output)
    }

    /// Looks Anthropic's prices up again once they are a day old. A lookup
    /// that finds nothing is remembered too, so it isn't repeated all day; a
    /// failed one keeps what was there and is retried next time.
    @MainActor
    func refreshPricesIfStale(session: URLSession = LLMTransport.session, now: Date = Date()) async {
        guard provider == .anthropic else { return }
        if let at = priceLookup(for: .anthropic)?["at"] as? Double,
           now.timeIntervalSince1970 - at < LLMPriceCatalog.maxAge {
            return
        }
        let found: LLMPrices?
        do {
            found = try await LLMPriceCatalog.fetchPrices(for: AnthropicClient.model, session: session)
        } catch {
            return
        }
        var lookup: [String: Any] = ["at": now.timeIntervalSince1970]
        lookup["input"] = found?.inputPerMillion
        lookup["output"] = found?.outputPerMillion
        defaults.set(lookup, forKey: "llm.priceLookup.anthropic")
    }

    private func keychainKey(for provider: LLMProvider) -> String {
        keychainPrefix + provider.rawValue
    }

    func apiKey(for provider: LLMProvider) -> String {
        Keychain.get(for: keychainKey(for: provider)) ?? ""
    }

    /// Stores the key, or removes it when `apiKey` is blank.
    func setAPIKey(_ apiKey: String, for provider: LLMProvider) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try Keychain.remove(for: keychainKey(for: provider))
        } else {
            try Keychain.set(trimmed, for: keychainKey(for: provider))
        }
    }

    /// Whether a key is set, so the AI features can be offered.
    var isConfigured: Bool {
        (try? makeAnalyzer()) != nil
    }

    /// The analyzer for the selected provider, or the reason there isn't one.
    func makeAnalyzer() throws -> any ReceiptAnalyzer {
        let selected = provider
        let key = apiKey(for: selected)
        guard !key.isEmpty else { throw LLMError.missingAPIKey }
        return selected.makeAnalyzer(apiKey: key)
    }
}

/// What the AI features have used, totalled per calendar month, so settings
/// can show what they cost. Device-local: it never syncs.
struct LLMUsageLog {
    struct Month: Codable, Equatable {
        var requests = 0
        var images = 0
        var inputTokens = 0
        var outputTokens = 0
        var costUSD = 0.0

        var averageCostPerImage: Double? {
            images > 0 ? costUSD / Double(images) : nil
        }
    }

    static let key = "llm.usageByMonth"

    /// A phone screenshot plus the prompt and category list comes to roughly
    /// this many input tokens per photo, and the answer (the model's thinking
    /// included) to roughly this many output tokens. Only used for an
    /// estimate before any real usage has been recorded.
    static let assumedInputTokensPerImage = 3000
    static let assumedOutputTokensPerImage = 1000

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func month(containing date: Date = Date(), calendar: Calendar = .current) -> Month {
        months()[Self.monthKey(for: date, calendar: calendar)] ?? Month()
    }

    func record(
        _ usage: LLMUsage,
        imageCount: Int,
        prices: LLMPrices,
        date: Date = Date(),
        calendar: Calendar = .current
    ) {
        var months = months()
        let key = Self.monthKey(for: date, calendar: calendar)
        var month = months[key] ?? Month()
        month.requests += 1
        month.images += imageCount
        month.inputTokens += usage.inputTokens
        month.outputTokens += usage.outputTokens
        month.costUSD += usage.costUSD(
            inputPricePerMillion: prices.inputPerMillion,
            outputPricePerMillion: prices.outputPerMillion
        )
        months[key] = month
        if let data = try? JSONEncoder().encode(months) {
            defaults.set(data, forKey: Self.key)
        }
    }

    /// What one more photo is likely to cost: this month's average once there
    /// is one, otherwise the assumed token counts at the given prices.
    func estimatedCostPerImage(
        prices: LLMPrices,
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> Double {
        month(containing: date, calendar: calendar).averageCostPerImage
            ?? LLMUsage(
                inputTokens: Self.assumedInputTokensPerImage,
                outputTokens: Self.assumedOutputTokensPerImage
            ).costUSD(
                inputPricePerMillion: prices.inputPerMillion,
                outputPricePerMillion: prices.outputPerMillion
            )
    }

    static func monthKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    private func months() -> [String: Month] {
        guard let data = defaults.data(forKey: Self.key) else { return [:] }
        return (try? JSONDecoder().decode([String: Month].self, from: data)) ?? [:]
    }
}
