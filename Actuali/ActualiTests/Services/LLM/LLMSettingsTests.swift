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

    @Test func startsOnAnthropicWithNoKey() throws {
        let settings = try makeSettings()

        #expect(settings.provider == .anthropic)
        #expect(settings.prices(for: .anthropic) == LLMPrices(inputPerMillion: 2, outputPerMillion: 10))
        #expect(settings.apiKey(for: .anthropic).isEmpty)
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

    @Test func makeAnalyzerNeedsAKey() throws {
        let settings = try makeSettings()
        defer { clearKeys(settings) }

        #expect(throws: LLMError.missingAPIKey) { _ = try settings.makeAnalyzer() }
        #expect(!settings.isConfigured)

        try settings.setAPIKey("sk-ant-1", for: .anthropic)
        #expect(try settings.makeAnalyzer() is AnthropicClient)
        #expect(settings.isConfigured)

        settings.provider = .openRouter
        #expect(!settings.isConfigured)
        try settings.setAPIKey("sk-or-1", for: .openRouter)
        #expect(try settings.makeAnalyzer() is OpenRouterClient)
    }

    /// Settings names the models so the user knows what reads their photos.
    @Test func eachProviderNamesItsModels() {
        #expect(LLMProvider.anthropic.modelNames == "claude-sonnet-5-5")
        #expect(LLMProvider.openRouter.modelNames == "cloudflare/clairic + perplexity/pplx-decider-flash-v1.3")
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
