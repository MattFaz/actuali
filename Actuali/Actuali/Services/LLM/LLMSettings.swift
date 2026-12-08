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

    /// List prices in US dollars per million tokens, as published in December
    /// 2026, for costing a request from its token counts. OpenRouter reports
    /// each request's cost itself.
    var prices: LLMPrices {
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
        case .openRouter: OpenRouterClient.model
        }
    }

    /// What one photo cost, in US dollars, with this provider in December
    /// 2026: Anthropic on a four-item order screenshot (1179 x 2556 px,
    /// twelve categories), OpenRouter averaged over five small test photos.
    /// Shown until the user's own photos give a real average.
    var referenceCostPerImage: Double {
        switch self {
        case .anthropic: 0.014
        case .openRouter: 0.0001
        }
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

    /// What `feature` may send: its declared data, less what the user
    /// switched off.
    func access(for feature: AIFeature) -> AIDataAccess {
        AIDataAccess(feature: feature, withheld: Set(feature.optional.filter {
            defaults.object(forKey: Self.sharingKey($0, feature)) as? Bool == false
        }))
    }

    /// Switches one of a feature's optional pieces of data on or off.
    func setShared(_ shared: Bool, _ data: AIData, for feature: AIFeature) {
        defaults.set(shared, forKey: Self.sharingKey(data, feature))
    }

    private static func sharingKey(_ data: AIData, _ feature: AIFeature) -> String {
        "llm.share.\(feature.rawValue).\(data.rawValue)"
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
/// can show what they cost. Each provider has its own log, so switching
/// providers doesn't mix their averages. Device-local: it never syncs.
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

    let provider: LLMProvider
    private let defaults: UserDefaults

    init(provider: LLMProvider, defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
    }

    private var key: String {
        "llm.usageByMonth.\(provider.rawValue)"
    }

    func month(containing date: Date = Date(), calendar: Calendar = .current) -> Month {
        months()[Self.monthKey(for: date, calendar: calendar)] ?? Month()
    }

    func record(
        _ usage: LLMUsage,
        imageCount: Int,
        date: Date = Date(),
        calendar: Calendar = .current
    ) {
        var months = months()
        let monthKey = Self.monthKey(for: date, calendar: calendar)
        var month = months[monthKey] ?? Month()
        month.requests += 1
        month.images += imageCount
        month.inputTokens += usage.inputTokens
        month.outputTokens += usage.outputTokens
        month.costUSD += usage.costUSD(
            inputPricePerMillion: provider.prices.inputPerMillion,
            outputPricePerMillion: provider.prices.outputPerMillion
        )
        months[monthKey] = month
        if let data = try? JSONEncoder().encode(months) {
            defaults.set(data, forKey: key)
        }
    }

    /// What one more photo is likely to cost: this month's average once there
    /// is one, otherwise what the provider cost us in testing.
    func estimatedCostPerImage(
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> Double {
        month(containing: date, calendar: calendar).averageCostPerImage ?? provider.referenceCostPerImage
    }

    static func monthKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    private func months() -> [String: Month] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Month].self, from: data)) ?? [:]
    }
}
