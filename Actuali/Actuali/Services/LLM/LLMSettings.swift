import Foundation

/// The AI services Actuali can send receipt photos to. Only cloud providers need a key.
enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openRouter
    case appleIntelligence

    var isOnDevice: Bool {
        self == .appleIntelligence
    }

    var id: String {
        rawValue
    }

    /// Brand names, so not localized.
    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openRouter: "OpenRouter"
        case .appleIntelligence: "Apple Intelligence"
        }
    }

    /// List prices of `model` in US dollars per million tokens, as published
    /// in December 2026, for costing a request from its token counts. Nil
    /// for a model not listed, and for OpenRouter, which reports each
    /// request's cost itself.
    func prices(for model: String) -> LLMPrices? {
        guard self == .anthropic else { return nil }
        return switch model {
        case "claude-opus-5-5": LLMPrices(inputPerMillion: 4, outputPerMillion: 20)
        case "claude-sonnet-5-5": LLMPrices(inputPerMillion: 2, outputPerMillion: 10)
        case "claude-haiku-5-5": LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5)
        default: nil
        }
    }

    func makeClient(apiKey: String, model: String) -> any LLMClient {
        switch self {
        case .anthropic: AnthropicClient(apiKey: apiKey, model: model)
        case .appleIntelligence: AppleIntelligenceClient()
        case .openRouter: OpenRouterClient(apiKey: apiKey, model: model)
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
/// doesn't lose one. Which model a feature uses is not a setting
/// (`AIFeature.model`).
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
    func access(for feature: AIFeature, provider: LLMProvider? = nil) -> AIDataAccess {
        let local = (provider ?? self.provider).isOnDevice
        return AIDataAccess(feature: feature, withheld: Set(feature.optional.filter {
            let key = Self.sharingKey($0, feature)
            // Inherit existing restrictions, but never let a local opt-in expand cloud access.
            if local, let allowed = defaults.object(forKey: key + ".local") as? Bool {
                return !allowed
            }
            return defaults.object(forKey: key) as? Bool == false
        }))
    }

    /// Switches one of a feature's optional pieces of data on or off.
    func setShared(_ shared: Bool, _ data: AIData, for feature: AIFeature, provider: LLMProvider? = nil) {
        let local = (provider ?? self.provider).isOnDevice
        defaults.set(shared, forKey: Self.sharingKey(data, feature) + (local ? ".local" : ""))
    }

    private static func sharingKey(_ data: AIData, _ feature: AIFeature) -> String {
        "llm.share.\(feature.rawValue).\(data.rawValue)"
    }

    /// Whether the user agreed to send their data to `provider`. App Store
    /// guideline 5.1.2(i) asks for explicit permission before personal data
    /// first goes to a third-party AI, naming who gets it, so this is asked
    /// once per provider rather than once for all.
    func hasConsented(to provider: LLMProvider) -> Bool {
        provider.isOnDevice || defaults.bool(forKey: Self.consentKey(provider))
    }

    func recordConsent(to provider: LLMProvider) {
        defaults.set(true, forKey: Self.consentKey(provider))
    }

    private static func consentKey(_ provider: LLMProvider) -> String {
        "llm.consent.\(provider.rawValue)"
    }

    private func keychainKey(for provider: LLMProvider) -> String {
        keychainPrefix + provider.rawValue
    }

    func apiKey(for provider: LLMProvider) -> String {
        guard !provider.isOnDevice else { return "" }
        return Keychain.get(for: keychainKey(for: provider)) ?? ""
    }

    /// Stores the key, or removes it when `apiKey` is blank.
    func setAPIKey(_ apiKey: String, for provider: LLMProvider) throws {
        guard !provider.isOnDevice else { return }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try Keychain.remove(for: keychainKey(for: provider))
        } else {
            try Keychain.set(trimmed, for: keychainKey(for: provider))
        }
    }

    /// Whether the selected provider can be offered.
    var isConfigured: Bool {
        provider.isOnDevice ? AppleIntelligenceClient.unavailableReason == nil : !apiKey(for: provider).isEmpty
    }

    /// The client for `feature` on the selected provider, or the reason
    /// there isn't one.
    func makeClient(for feature: AIFeature, provider: LLMProvider? = nil) throws -> any LLMClient {
        let selected = provider ?? self.provider
        let key = apiKey(for: selected)
        guard selected.isOnDevice || !key.isEmpty else { throw LLMError.missingAPIKey }
        return selected.makeClient(apiKey: key, model: feature.model(for: selected))
    }
}

/// What the AI features have used, totalled per calendar month, so settings
/// can show what they cost. Each feature has its own log with each provider,
/// so neither another feature nor a switch of provider skews an average.
/// Device-local: it never syncs.
struct LLMUsageLog {
    struct Month: Codable, Equatable {
        /// How many times the feature was used, counted in its own unit:
        /// photos for Add from Photos.
        var uses = 0
        var inputTokens = 0
        var outputTokens = 0
        var costUSD = 0.0

        var averageCostPerUse: Double? {
            uses > 0 ? costUSD / Double(uses) : nil
        }
    }

    let feature: AIFeature
    let provider: LLMProvider
    private let defaults: UserDefaults

    init(feature: AIFeature, provider: LLMProvider, defaults: UserDefaults = .standard) {
        self.feature = feature
        self.provider = provider
        self.defaults = defaults
    }

    private var key: String {
        "llm.usageByMonth.\(feature.rawValue).\(provider.rawValue)"
    }

    func month(containing date: Date = Date(), calendar: Calendar = .current) -> Month {
        months()[Self.monthKey(for: date, calendar: calendar)] ?? Month()
    }

    func record(
        _ usage: LLMUsage,
        uses: Int,
        date: Date = Date(),
        calendar: Calendar = .current
    ) {
        var months = months()
        let monthKey = Self.monthKey(for: date, calendar: calendar)
        var month = months[monthKey] ?? Month()
        month.uses += uses
        month.inputTokens += usage.inputTokens
        month.outputTokens += usage.outputTokens
        // With no cost reported and no prices to work one out, the reference
        // stands in. Counting the uses at $0 would pull the per-photo estimate to $0.
        month.costUSD += usage.costUSD(at: provider.prices(for: feature.model(for: provider)))
            ?? feature.referenceCost(for: provider) * Double(uses)
        months[monthKey] = month
        if let data = try? JSONEncoder().encode(months) {
            defaults.set(data, forKey: key)
        }
    }

    /// What one more use is likely to cost: this month's average once there
    /// is one, otherwise what the feature cost us with this provider in
    /// testing.
    func estimatedCostPerUse(
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> Double {
        month(containing: date, calendar: calendar).averageCostPerUse ?? feature.referenceCost(for: provider)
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
