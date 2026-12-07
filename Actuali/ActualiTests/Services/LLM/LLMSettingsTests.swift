import Foundation
import Testing
@testable import Actuali

struct LLMSettingsTests {
    private func makeSettings() throws -> LLMSettings {
        let defaults = try #require(UserDefaults(suiteName: "test.llm.settings.\(UUID().uuidString)"))
        return LLMSettings(defaults: defaults, keychainPrefix: "llm-test-\(UUID().uuidString).")
    }

    private func clearKeys(_ settings: LLMSettings) {
        for provider in LLMProvider.allCases {
            try? settings.setAPIKey("", for: provider)
        }
    }

    @Test func startsOnAnthropicWithEachProvidersDefaults() throws {
        let settings = try makeSettings()

        #expect(settings.provider == .anthropic)
        #expect(settings.model(for: .anthropic) == "claude-opus-5-5")
        #expect(settings.prices(for: .anthropic) == LLMPrices(inputPerMillion: 4, outputPerMillion: 20))
        #expect(settings.model(for: .openRouter).isEmpty)
        #expect(settings.apiKey(for: .anthropic).isEmpty)
    }

    /// Switching provider and back must not lose the other provider's setup.
    @Test func modelPricesAndKeyAreKeptPerProvider() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }

        settings.provider = .openRouter
        settings.setModel("  moonshotai/kimi \n", for: .openRouter)
        settings.setPrices(LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5), for: .anthropic)
        try settings.setAPIKey(" sk-or-1 ", for: .openRouter)
        try settings.setAPIKey("sk-ant-1", for: .anthropic)

        #expect(settings.provider == .openRouter)
        #expect(settings.model(for: .openRouter) == "moonshotai/kimi")
        #expect(settings.model(for: .anthropic) == "claude-opus-5-5")
        #expect(settings.prices(for: .anthropic) == LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5))
        #expect(settings.prices(for: .openAI) == LLMProvider.openAI.defaultPrices)
        #expect(settings.apiKey(for: .openRouter) == "sk-or-1")
        #expect(settings.apiKey(for: .anthropic) == "sk-ant-1")
    }

    @Test func clearingTheKeyFieldRemovesTheStoredKey() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }
        try settings.setAPIKey("sk-1", for: .openAI)

        try settings.setAPIKey("   ", for: .openAI)

        #expect(settings.apiKey(for: .openAI).isEmpty)
    }

    @Test func makeAnalyzerNeedsAKeyAndAModel() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }

        #expect(throws: LLMError.missingAPIKey) { _ = try settings.makeAnalyzer() }
        #expect(!settings.isConfigured)

        settings.provider = .openRouter
        try settings.setAPIKey("sk-or-1", for: .openRouter)
        #expect(throws: LLMError.missingModel) { _ = try settings.makeAnalyzer() }

        settings.setModel("moonshotai/kimi", for: .openRouter)
        #expect(try settings.makeAnalyzer() is OpenRouterClient)
        #expect(settings.isConfigured)
    }

    @Test func eachProviderMakesItsOwnClient() {
        #expect(LLMProvider.anthropic.makeAnalyzer(apiKey: "k", model: "m") is AnthropicClient)
        #expect(LLMProvider.openAI.makeAnalyzer(apiKey: "k", model: "m") is OpenAIClient)
        #expect(LLMProvider.openRouter.makeAnalyzer(apiKey: "k", model: "m") is OpenRouterClient)
    }
}

struct LLMUsageLogTests {
    private let prices = LLMPrices(inputPerMillion: 4, outputPerMillion: 20)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func makeLog() throws -> LLMUsageLog {
        try LLMUsageLog(defaults: #require(UserDefaults(suiteName: "test.llm.usage.\(UUID().uuidString)")))
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    /// 3,000 input tokens at $4 per million plus 1,000 output at $20 is 3.2 cents.
    @Test func costIsTokensAtThePricesPerMillion() {
        let usage = LLMUsage(inputTokens: 3000, outputTokens: 1000)

        let cost = usage.costUSD(inputPricePerMillion: 4, outputPricePerMillion: 20)

        #expect(abs(cost - 0.032) < 1e-12)
    }

    @Test func aProviderReportedCostWinsOverTokenPrices() {
        let usage = LLMUsage(inputTokens: 3000, outputTokens: 1000, reportedCostUSD: 0.0042)

        #expect(usage.costUSD(inputPricePerMillion: 4, outputPricePerMillion: 20) == 0.0042)
    }

    @Test func recordsAddUpWithinAMonthAndStayOutOfTheNext() throws {
        let log = try makeLog()
        let december = try date(2026, 12, 7)

        log.record(
            LLMUsage(inputTokens: 3000, outputTokens: 1000),
            imageCount: 1, prices: prices, date: december, calendar: calendar
        )
        try log.record(
            LLMUsage(inputTokens: 6000, outputTokens: 2000, reportedCostUSD: 0.01),
            imageCount: 3, prices: prices, date: date(2026, 12, 20), calendar: calendar
        )
        try log.record(
            LLMUsage(inputTokens: 1, outputTokens: 1),
            imageCount: 1, prices: prices, date: date(2027, 1, 1), calendar: calendar
        )

        let month = log.month(containing: december, calendar: calendar)
        #expect(month.requests == 2)
        #expect(month.images == 4)
        #expect(month.inputTokens == 9000)
        #expect(month.outputTokens == 3000)
        #expect(abs(month.costUSD - 0.042) < 1e-12)
        #expect(try log.month(containing: date(2027, 1, 15), calendar: calendar).images == 1)
        #expect(try log.month(containing: date(2026, 11, 15), calendar: calendar) == LLMUsageLog.Month())
    }

    /// Before any real usage the estimate comes from assumed token counts;
    /// after, from what photos actually cost this month.
    @Test func estimatePerPhotoMovesFromTheAssumptionToTheMonthsAverage() throws {
        let log = try makeLog()
        let today = try date(2026, 12, 7)

        let assumed = log.estimatedCostPerImage(prices: prices, date: today, calendar: calendar)
        #expect(abs(assumed - 0.032) < 1e-12)

        log.record(
            LLMUsage(inputTokens: 0, outputTokens: 0, reportedCostUSD: 0.05),
            imageCount: 5, prices: prices, date: today, calendar: calendar
        )

        let measured = log.estimatedCostPerImage(prices: prices, date: today, calendar: calendar)
        #expect(abs(measured - 0.01) < 1e-12)
    }
}
