import Foundation

/// The AI services Actuali can send receipt photos to. Each needs the user's
/// own API key; nothing is sent to any of them until one is configured.
enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openAI
    case openRouter

    var id: String {
        rawValue
    }

    /// Brand names, so not localized.
    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .openRouter: "OpenRouter"
        }
    }

    /// The model a new setup starts on. OpenRouter has none: which of its
    /// models to use is the reason to pick it.
    var defaultModel: String {
        switch self {
        case .anthropic: "claude-opus-5-5"
        case .openAI: "gpt-5.6-terra"
        case .openRouter: ""
        }
    }

    /// List prices of `defaultModel` in US dollars per million tokens, as
    /// published in December 2026. Used until `LLMPriceCatalog` has looked the
    /// model up; OpenRouter reports each request's cost itself.
    var defaultPrices: LLMPrices {
        switch self {
        case .anthropic: LLMPrices(inputPerMillion: 4, outputPerMillion: 20)
        case .openAI: LLMPrices(inputPerMillion: 2, outputPerMillion: 12)
        case .openRouter: LLMPrices(inputPerMillion: 0, outputPerMillion: 0)
        }
    }

    /// Whether responses carry the request's cost, making token prices moot.
    var reportsCost: Bool {
        self == .openRouter
    }

    func makeAnalyzer(apiKey: String, model: String) -> any ReceiptAnalyzer {
        switch self {
        case .anthropic: AnthropicClient(apiKey: apiKey, model: model)
        case .openAI: OpenAIClient(apiKey: apiKey, model: model)
        case .openRouter: OpenRouterClient(apiKey: apiKey, model: model)
        }
    }
}

/// US dollars per million tokens.
struct LLMPrices: Sendable, Equatable {
    var inputPerMillion: Double
    var outputPerMillion: Double
}

/// The user's AI provider setup. The provider, model and prices live in
/// `UserDefaults`; API keys live in the Keychain. Model, prices and key are
/// kept per provider so switching back and forth doesn't lose a setup.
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

    func model(for provider: LLMProvider) -> String {
        defaults.string(forKey: "llm.model.\(provider.rawValue)") ?? provider.defaultModel
    }

    func setModel(_ model: String, for provider: LLMProvider) {
        defaults.set(model.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "llm.model.\(provider.rawValue)")
    }

    /// The prices to cost a request with: the looked-up list price of the
    /// current model when there is one, otherwise what the user typed.
    func prices(for provider: LLMProvider) -> LLMPrices {
        lookedUpPrices(for: provider) ?? manualPrices(for: provider)
    }

    func manualPrices(for provider: LLMProvider) -> LLMPrices {
        let fallback = provider.defaultPrices
        return LLMPrices(
            inputPerMillion: defaults.object(forKey: "llm.inputPrice.\(provider.rawValue)") as? Double
                ?? fallback.inputPerMillion,
            outputPerMillion: defaults.object(forKey: "llm.outputPrice.\(provider.rawValue)") as? Double
                ?? fallback.outputPerMillion
        )
    }

    /// The last price lookup for the provider's current model. A lookup that
    /// found nothing is remembered too, so it isn't repeated all day.
    private func priceLookup(for provider: LLMProvider) -> [String: Any]? {
        let lookup = defaults.dictionary(forKey: "llm.priceLookup.\(provider.rawValue)")
        return lookup?["model"] as? String == model(for: provider) ? lookup : nil
    }

    /// The current model's list price from `LLMPriceCatalog`, if it had one.
    func lookedUpPrices(for provider: LLMProvider) -> LLMPrices? {
        let lookup = priceLookup(for: provider)
        guard let input = lookup?["input"] as? Double, let output = lookup?["output"] as? Double else { return nil }
        return LLMPrices(inputPerMillion: input, outputPerMillion: output)
    }

    func setLookedUpPrices(_ prices: LLMPrices?, for provider: LLMProvider, now: Date = Date()) {
        var lookup: [String: Any] = ["model": model(for: provider), "at": now.timeIntervalSince1970]
        lookup["input"] = prices?.inputPerMillion
        lookup["output"] = prices?.outputPerMillion
        defaults.set(lookup, forKey: "llm.priceLookup.\(provider.rawValue)")
    }

    /// Looks the selected provider's prices up again once they are a day old.
    /// A failed lookup keeps what was there and is retried next time.
    @MainActor
    func refreshPricesIfStale(session: URLSession = LLMTransport.session, now: Date = Date()) async {
        let selected = provider
        let name = model(for: selected)
        guard !selected.reportsCost, !name.isEmpty else { return }
        if let at = priceLookup(for: selected)?["at"] as? Double,
           now.timeIntervalSince1970 - at < LLMPriceCatalog.maxAge {
            return
        }
        guard let found = try? await LLMPriceCatalog.fetchPrices(for: name, provider: selected, session: session),
              model(for: selected) == name else { return }
        setLookedUpPrices(found, for: selected, now: now)
    }

    func setPrices(_ prices: LLMPrices, for provider: LLMProvider) {
        defaults.set(prices.inputPerMillion, forKey: "llm.inputPrice.\(provider.rawValue)")
        defaults.set(prices.outputPerMillion, forKey: "llm.outputPrice.\(provider.rawValue)")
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

    /// Whether a key and a model are set, so the AI features can be offered.
    var isConfigured: Bool {
        (try? makeAnalyzer()) != nil
    }

    /// The analyzer for the selected provider, or the reason there isn't one.
    func makeAnalyzer() throws -> any ReceiptAnalyzer {
        let selected = provider
        let key = apiKey(for: selected)
        guard !key.isEmpty else { throw LLMError.missingAPIKey }
        let name = model(for: selected)
        guard !name.isEmpty else { throw LLMError.missingModel }
        return selected.makeAnalyzer(apiKey: key, model: name)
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
