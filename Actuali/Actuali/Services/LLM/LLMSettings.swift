import Foundation

/// The AI services Actuali can send receipt photos to. Only cloud providers need a key.
enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openRouter
    case openAICompatible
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
        case .openAICompatible: "OpenAI Compatible"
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
        case "claude-fable-5-2": LLMPrices(inputPerMillion: 8, outputPerMillion: 40)
        case "claude-opus-5-5": LLMPrices(inputPerMillion: 4, outputPerMillion: 20)
        case "claude-sonnet-5-5": LLMPrices(inputPerMillion: 2, outputPerMillion: 10)
        case "claude-haiku-5-5": LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5)
        default: nil
        }
    }

    /// - Parameter baseURL: the server, for `openAICompatible`.
    func makeClient(apiKey: String, model: String, baseURL: URL? = nil) -> any LLMClient {
        switch self {
        case .anthropic: AnthropicClient(apiKey: apiKey, model: model)
        case .appleIntelligence: AppleIntelligenceClient()
        case .openRouter: OpenRouterClient(apiKey: apiKey, model: model)
        // `LLMSettings.makeClient` has checked the address; an empty one
        // fails as unreachable.
        case .openAICompatible:
            OpenAICompatibleClient(baseURL: baseURL ?? URL(filePath: "/"), apiKey: apiKey, model: model)
        }
    }
}

/// The Claude models offered with an Anthropic key.
enum ClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case haiku = "claude-haiku-5-5"
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"
    case fable = "claude-fable-5-2"

    var id: String {
        rawValue
    }

    /// Product names, so not localized.
    var displayName: String {
        switch self {
        case .haiku: "Claude Haiku 5.5"
        case .sonnet: "Claude Sonnet 5.5"
        case .opus: "Claude Opus 5.5"
        case .fable: "Claude Fable 5.2"
        }
    }

    /// Haiku has no server-side refusal fallback.
    var hasRefusalFallback: Bool {
        self != .haiku
    }
}

/// US dollars per million tokens.
struct LLMPrices: Sendable, Equatable {
    var inputPerMillion: Double
    var outputPerMillion: Double
}

/// The user's AI provider setup. The provider lives in `UserDefaults`; API
/// keys live in the Keychain, one per provider, so switching back and forth
/// doesn't lose one. A feature uses its own model (`AIFeature.model`) unless
/// the user names another for the provider.
struct LLMSettings {
    static let enabledKey = "llm.enabled"
    static let providerKey = "llm.provider"
    static let customURLKey = "llm.custom.baseURL"

    private let defaults: UserDefaults
    private let keychainPrefix: String

    /// - Parameter keychainPrefix: overridable so tests don't touch real keys.
    init(defaults: UserDefaults = .standard, keychainPrefix: String = "llm.apiKey.") {
        self.defaults = defaults
        self.keychainPrefix = keychainPrefix
    }

    /// Whether the user switched the AI features on. Off until they do, and
    /// while it is off no client can be made.
    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// The provider the user picked. There is no default, so nobody ends up
    /// with one they didn't choose.
    var provider: LLMProvider? {
        get { defaults.string(forKey: Self.providerKey).flatMap(LLMProvider.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.providerKey) }
    }

    /// The model typed for `provider`, for every feature. Empty uses each
    /// feature's own.
    func modelName(for provider: LLMProvider) -> String {
        defaults.string(forKey: Self.modelKey(provider)) ?? ""
    }

    func setModelName(_ name: String, for provider: LLMProvider) {
        defaults.set(name, forKey: Self.modelKey(provider))
    }

    private static func modelKey(_ provider: LLMProvider) -> String {
        "llm.model.\(provider.rawValue)"
    }

    /// The OpenAI-compatible server's address, as typed.
    var customURL: String {
        get { defaults.string(forKey: Self.customURLKey) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Self.customURLKey) }
    }

    /// `customURL` as an address that can be asked, or nil.
    var customBaseURL: URL? {
        guard let url = URL(string: customURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil, url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// Which server a custom key and consent belong to, so neither follows
    /// an edit of the address to a different one.
    private var customOrigin: String {
        customBaseURL.flatMap(LLMTransport.origin) ?? ""
    }

    /// The model `feature` asks of `provider`.
    func model(for feature: AIFeature, provider: LLMProvider) -> String {
        let typed = modelName(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        return provider.isOnDevice || typed.isEmpty ? feature.model(for: provider) : typed
    }

    /// The cost of a use before there is an average. Another Claude model is
    /// scaled from the feature's own by price.
    func referenceCost(for feature: AIFeature, provider: LLMProvider) -> Double {
        let reference = feature.referenceCost(for: provider)
        guard let chosen = provider.prices(for: model(for: feature, provider: provider)),
              let usual = provider.prices(for: feature.model(for: provider)) else { return reference }
        return reference * chosen.inputPerMillion / usual.inputPerMillion
    }

    /// Whether a cost can be shown for `feature`. A model whose price isn't
    /// known would otherwise show the usual model's.
    func hasCostEstimate(for feature: AIFeature, provider: LLMProvider) -> Bool {
        let model = model(for: feature, provider: provider)
        return switch provider {
        case .anthropic: provider.prices(for: model) != nil
        // OpenRouter reports what each request cost, once there is one.
        case .openRouter:
            model == feature.model(for: provider)
                || LLMUsageLog(feature: feature, provider: provider, defaults: defaults).month().averageCostPerUse != nil
        case .openAICompatible: false
        case .appleIntelligence: true
        }
    }

    /// Who receives what is sent: a custom provider is named by its host.
    func recipientName(for provider: LLMProvider) -> String {
        provider == .openAICompatible ? customBaseURL?.host() ?? provider.displayName : provider.displayName
    }

    /// What `feature` may send: its declared data, less what the user
    /// switched off.
    func access(for feature: AIFeature, provider: LLMProvider? = nil) -> AIDataAccess {
        let local = (provider ?? self.provider)?.isOnDevice == true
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
        let local = (provider ?? self.provider)?.isOnDevice == true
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
        provider.isOnDevice || defaults.bool(forKey: consentKey(provider))
    }

    func recordConsent(to provider: LLMProvider) {
        defaults.set(true, forKey: consentKey(provider))
    }

    private func consentKey(_ provider: LLMProvider) -> String {
        "llm.consent." + account(for: provider)
    }

    private func account(for provider: LLMProvider) -> String {
        provider == .openAICompatible ? "\(provider.rawValue).\(customOrigin)" : provider.rawValue
    }

    private func keychainKey(for provider: LLMProvider) -> String {
        keychainPrefix + account(for: provider)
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

    /// Recheck before sending when work can outlive a settings change in another window.
    var enabledProvider: LLMProvider? {
        isEnabled ? provider : nil
    }

    /// Whether the AI features are on and the selected provider can be offered.
    var isConfigured: Bool {
        guard let provider = enabledProvider else { return false }
        return switch provider {
        case .appleIntelligence: AppleIntelligenceClient.unavailableReason == nil
        // A key is optional: a server on the local network often has none.
        case .openAICompatible: customBaseURL != nil && !model(for: .receiptImport, provider: provider).isEmpty
        case .anthropic, .openRouter: !apiKey(for: provider).isEmpty
        }
    }

    /// The client for `feature` on the selected provider, or the reason
    /// there isn't one.
    func makeClient(for feature: AIFeature, provider: LLMProvider? = nil) throws -> any LLMClient {
        guard let configured = enabledProvider else {
            throw LLMError.unavailable(String(localized: "Turn on the AI Assistant and choose a provider in More → AI Assistant first."))
        }
        let selected = provider ?? configured
        let key = apiKey(for: selected)
        let model = model(for: feature, provider: selected)
        if selected == .openAICompatible {
            guard customBaseURL != nil, !model.isEmpty else {
                throw LLMError.unavailable(String(localized: "Add a server address and model in More → AI Assistant first."))
            }
        } else if !selected.isOnDevice, key.isEmpty {
            throw LLMError.missingAPIKey
        }
        return selected.makeClient(apiKey: key, model: model, baseURL: customBaseURL)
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
        // Optional for usage saved before model selection.
        var unpricedUses: Int?

        var averageCostPerUse: Double? {
            let priced = uses - (unpricedUses ?? 0)
            return priced > 0 ? costUSD / Double(priced) : nil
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

    private var settings: LLMSettings {
        LLMSettings(defaults: defaults)
    }

    private var key: String {
        let key = "llm.usageByMonth.\(feature.rawValue).\(provider.rawValue)"
        let model = settings.model(for: feature, provider: provider)
        return provider.isOnDevice || model == feature.model(for: provider) ? key : "\(key).\(model)"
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
        let model = settings.model(for: feature, provider: provider)
        if let cost = usage.costUSD(at: provider.prices(for: model)) {
            month.costUSD += cost
        } else if model == feature.model(for: provider) {
            month.costUSD += feature.referenceCost(for: provider) * Double(uses)
        } else {
            month.unpricedUses = (month.unpricedUses ?? 0) + uses
        }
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
        month(containing: date, calendar: calendar).averageCostPerUse
            ?? settings.referenceCost(for: feature, provider: provider)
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
