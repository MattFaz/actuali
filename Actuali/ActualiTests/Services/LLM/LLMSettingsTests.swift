import Foundation
import Testing
@testable import Actuali

struct LLMSettingsTests {
    private func makeSettings(enabled: Bool = true) throws -> LLMSettings {
        let defaults = try #require(UserDefaults(suiteName: "test.llm.settings.\(UUID().uuidString)"))
        let settings = LLMSettings(defaults: defaults, keychainPrefix: "llm-test-\(UUID().uuidString).")
        if enabled {
            settings.isEnabled = true
        }
        return settings
    }

    @Test func onDeviceNeedsNoKeyAndGrantsNoCloudConsent() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        try settings.setAPIKey("keep", for: .anthropic)
        settings.provider = .appleIntelligence
        try settings.setAPIKey("ignored", for: .appleIntelligence)
        #expect(settings.apiKey(for: .appleIntelligence).isEmpty)
        #expect(settings.hasConsented(to: .appleIntelligence))
        #expect(!settings.hasConsented(to: .anthropic))
        #expect(settings.isConfigured == (AppleIntelligenceClient.unavailableReason == nil))
        #expect(try settings.makeClient(for: .receiptImport) is AppleIntelligenceClient)
        #expect(settings.apiKey(for: .anthropic) == "keep")
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let log = LLMUsageLog(feature: .receiptImport, provider: .appleIntelligence, defaults: defaults)
        log.record(LLMUsage(inputTokens: 10, outputTokens: 5), uses: 2)
        #expect(log.month().uses == 2)
        #expect(log.estimatedCostPerUse() == 0)
        settings.provider = .anthropic
        #expect(try settings.makeClient(for: .receiptImport, provider: .appleIntelligence) is AppleIntelligenceClient)
    }

    @Test func allowingLocalCategoriesDoesNotEnableCloudSharing() throws {
        let settings = try makeSettings()
        settings.setShared(false, .categoryNames, for: .receiptImport)
        settings.provider = .appleIntelligence
        #expect(!settings.access(for: .receiptImport).allows(.categoryNames))
        settings.setShared(true, .categoryNames, for: .receiptImport)
        #expect(settings.access(for: .receiptImport).allows(.categoryNames))
        settings.provider = .openRouter
        #expect(!settings.access(for: .receiptImport).allows(.categoryNames))
        #expect(settings.access(for: .receiptImport, provider: .appleIntelligence).allows(.categoryNames))
    }

    @Test func appleAccessReflectsRuntimeAvailability() async throws {
        let client = AppleIntelligenceClient()
        if let reason = AppleIntelligenceClient.unavailableReason {
            await #expect(throws: LLMError.unavailable(reason)) { try await client.checkAccess() }
        } else {
            try await client.checkAccess()
        }
    }

    private func clearKeys(_ settings: LLMSettings) {
        for provider in LLMProvider.allCases {
            try? settings.setAPIKey("", for: provider)
        }
    }

    /// Asked once per provider: agreeing to send to one says nothing about
    /// another.
    @Test func consentIsRecordedPerProvider() throws {
        let settings = try makeSettings()

        #expect(!settings.hasConsented(to: .anthropic))
        settings.recordConsent(to: .anthropic)

        #expect(settings.hasConsented(to: .anthropic))
        #expect(!settings.hasConsented(to: .openRouter))
    }

    /// The AI features are opt-in, and so is who gets the data.
    @Test func startsSwitchedOffWithNoProvider() throws {
        let settings = try makeSettings(enabled: false)

        #expect(!settings.isEnabled)
        #expect(settings.provider == nil)
        #expect(!settings.isConfigured)
    }

    /// A key alone, as someone had who never touched the provider picker,
    /// doesn't choose a provider for them.
    @Test func switchingOnDoesNotPickAProvider() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        try settings.setAPIKey("sk-ant-1", for: .anthropic)

        #expect(settings.provider == nil)
        #expect(!settings.isConfigured)
        #expect(throws: LLMError.self) { _ = try settings.makeClient(for: .receiptImport) }
        #expect(throws: LLMError.self) { _ = try settings.makeClient(for: .receiptImport, provider: .anthropic) }
    }

    /// Nothing can be sent while the switch is off, not even by a screen
    /// that was opened before and names its provider. The setup is kept.
    @Test func switchingOffStopsRequestsAndKeepsTheSetup() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        settings.provider = .anthropic
        try settings.setAPIKey("sk-ant-1", for: .anthropic)
        #expect(settings.isConfigured)

        let otherWindow = settings
        #expect(otherWindow.enabledProvider == .anthropic)
        settings.isEnabled = false
        #expect(otherWindow.enabledProvider == nil)
        #expect(!settings.isConfigured)
        for provider in LLMProvider.allCases {
            #expect(throws: LLMError.self) { _ = try settings.makeClient(for: .receiptImport, provider: provider) }
        }

        settings.isEnabled = true
        #expect(settings.provider == .anthropic)
        #expect(settings.isConfigured)
    }

    /// Switching provider and back must not lose the other provider's key.
    @Test func aKeyIsKeptPerProvider() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }

        settings.provider = .openRouter
        try settings.setAPIKey(" sk-or-1 ", for: .openRouter)
        try settings.setAPIKey("sk-ant-1", for: .anthropic)

        #expect(settings.provider == .openRouter)
        #expect(settings.apiKey(for: .openRouter) == "sk-or-1")
        #expect(settings.apiKey(for: .anthropic) == "sk-ant-1")
    }

    @Test func clearingTheKeyFieldRemovesTheStoredKey() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        try settings.setAPIKey("sk-1", for: .openRouter)

        try settings.setAPIKey("   ", for: .openRouter)

        #expect(settings.apiKey(for: .openRouter).isEmpty)
    }

    @Test func makeClientNeedsAKey() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        settings.provider = .anthropic

        #expect(throws: LLMError.missingAPIKey) { _ = try settings.makeClient(for: .receiptImport) }
        #expect(!settings.isConfigured)

        try settings.setAPIKey("sk-ant-1", for: .anthropic)
        #expect(try settings.makeClient(for: .receiptImport) is AnthropicClient)
        #expect(settings.isConfigured)

        settings.provider = .openRouter
        #expect(!settings.isConfigured)
        try settings.setAPIKey("sk-or-1", for: .openRouter)
        #expect(try settings.makeClient(for: .receiptImport) is OpenRouterClient)
    }

    /// A feature's optional data is shared until the user says otherwise,
    /// and the choice sticks.
    @Test func sharingStartsOnAndIsRememberedPerFeature() throws {
        let settings = try makeSettings()
        #expect(settings.access(for: .receiptImport) == AIDataAccess(feature: .receiptImport))

        settings.setShared(false, .categoryNames, for: .receiptImport)
        #expect(!settings.access(for: .receiptImport).allows(.categoryNames))
        #expect(settings.access(for: .receiptImport).allows(.chosenPhotos))

        settings.setShared(true, .categoryNames, for: .receiptImport)
        #expect(settings.access(for: .receiptImport).allows(.categoryNames))
    }

    /// Settings names the models so the user knows what reads their photos.
    @Test func eachProviderNamesItsModels() {
        #expect(AIFeature.receiptImport.model(for: .anthropic) == "claude-sonnet-5-5")
        #expect(AIFeature.receiptImport.model(for: .openRouter) == "openai/gpt-6-luna")
        // The feature's Anthropic model has to be one whose price is known,
        // or its requests would be costed at nothing.
        #expect(LLMProvider.anthropic.prices(for: "claude-sonnet-5-5") == LLMPrices(inputPerMillion: 2, outputPerMillion: 10))
        #expect(LLMProvider.anthropic.prices(for: "claude-unknown") == nil)
        #expect(LLMProvider.openRouter.prices(for: "openai/gpt-6-luna") == nil)
    }
}

struct LLMUsageLogTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "test.llm.usage.\(UUID().uuidString)"))
    }

    private func makeLog(_ provider: LLMProvider = .anthropic) throws -> LLMUsageLog {
        try LLMUsageLog(feature: .receiptImport, provider: provider, defaults: makeDefaults())
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    /// 3,000 input tokens at $4 per million plus 1,000 output at $20 is 3.2 cents.
    @Test func entryCostBeforeFirstRequest() throws {
        let defaults = try makeDefaults()
        let feature = AIFeature.transactionEntry
        #expect(LLMUsageLog(feature: feature, provider: .anthropic, defaults: defaults).estimatedCostPerUse() == 0.002)
        #expect(LLMUsageLog(feature: feature, provider: .openRouter, defaults: defaults).estimatedCostPerUse() == 0.0001)
        #expect(LLMUsageLog(feature: feature, provider: .appleIntelligence, defaults: defaults).estimatedCostPerUse() == 0)
    }

    @Test func costIsTokensAtThePricesPerMillion() throws {
        let usage = LLMUsage(inputTokens: 3000, outputTokens: 1000)

        let cost = try #require(usage.costUSD(at: LLMPrices(inputPerMillion: 4, outputPerMillion: 20)))

        #expect(abs(cost - 0.032) < 1e-12)
        // Tokens alone say nothing about cost.
        #expect(usage.costUSD(at: nil) == nil)
    }

    @Test func aProviderReportedCostWinsOverTokenPrices() {
        let usage = LLMUsage(inputTokens: 3000, outputTokens: 1000, reportedCostUSD: 0.0042)

        #expect(usage.costUSD(at: LLMPrices(inputPerMillion: 4, outputPerMillion: 20)) == 0.0042)
        #expect(usage.costUSD(at: nil) == 0.0042)
    }

    @Test func recordsAddUpWithinAMonthAndStayOutOfTheNext() throws {
        let log = try makeLog()
        let december = try date(2026, 12, 7)

        log.record(
            LLMUsage(inputTokens: 3000, outputTokens: 1000),
            uses: 1, date: december, calendar: calendar
        )
        try log.record(
            LLMUsage(inputTokens: 6000, outputTokens: 2000, reportedCostUSD: 0.01),
            uses: 3, date: date(2026, 12, 20), calendar: calendar
        )
        try log.record(
            LLMUsage(inputTokens: 1, outputTokens: 1),
            uses: 1, date: date(2027, 1, 1), calendar: calendar
        )

        let month = log.month(containing: december, calendar: calendar)
        #expect(month.uses == 4)
        #expect(month.inputTokens == 9000)
        #expect(month.outputTokens == 3000)
        // 3,000 input tokens at Anthropic's $2 per million plus 1,000 output
        // at $10 is 1.6 cents, then the 1 cent the provider reported.
        #expect(abs(month.costUSD - 0.026) < 1e-12)
        #expect(try log.month(containing: date(2027, 1, 15), calendar: calendar).uses == 1)
        #expect(try log.month(containing: date(2026, 11, 15), calendar: calendar) == LLMUsageLog.Month())
    }

    /// Before any real usage the estimate is what the provider cost in
    /// testing; after, what photos actually cost this month.
    @Test func estimatePerPhotoMovesFromTheReferenceToTheMonthsAverage() throws {
        let log = try makeLog()
        let today = try date(2026, 12, 7)

        #expect(log.estimatedCostPerUse(date: today, calendar: calendar) == 0.014)
        #expect(try makeLog(.openRouter).estimatedCostPerUse(date: today, calendar: calendar) == 0.0001)

        log.record(
            LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0.05),
            uses: 5, date: today, calendar: calendar
        )

        let measured = log.estimatedCostPerUse(date: today, calendar: calendar)
        #expect(abs(measured - 0.01) < 1e-12)
    }

    /// OpenRouter can leave the cost out. The photos then count at the
    /// reference cost, not at $0.
    @Test func aUseWithNoKnownCostCountsAtTheReference() throws {
        let log = try makeLog(.openRouter)
        let today = try date(2026, 12, 7)

        log.record(LLMUsage(inputTokens: 1000, outputTokens: 100), uses: 2, date: today, calendar: calendar)

        #expect(abs(log.month(containing: today, calendar: calendar).costUSD - 0.0002) < 1e-12)
        #expect(abs(log.estimatedCostPerUse(date: today, calendar: calendar) - 0.0001) < 1e-12)
    }

    /// Switching providers doesn't carry one provider's photos or average
    /// over to the other.
    @Test func eachProviderKeepsItsOwnMonth() throws {
        let defaults = try makeDefaults()
        let anthropic = LLMUsageLog(feature: .receiptImport, provider: .anthropic, defaults: defaults)
        let openRouter = LLMUsageLog(feature: .receiptImport, provider: .openRouter, defaults: defaults)
        let today = try date(2026, 12, 7)

        anthropic.record(
            LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0.05),
            uses: 5, date: today, calendar: calendar
        )

        #expect(anthropic.month(containing: today, calendar: calendar).uses == 5)
        #expect(openRouter.month(containing: today, calendar: calendar) == LLMUsageLog.Month())
        #expect(openRouter.estimatedCostPerUse(date: today, calendar: calendar) == 0.0001)
    }
}
