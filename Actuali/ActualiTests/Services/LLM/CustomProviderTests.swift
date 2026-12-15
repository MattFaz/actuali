import Foundation
import Testing
@testable import Actuali

struct CustomProviderTests {
    private func makeSettings() throws -> LLMSettings {
        let defaults = try #require(UserDefaults(suiteName: "test.llm.custom.\(UUID().uuidString)"))
        return LLMSettings(defaults: defaults, keychainPrefix: "llm-test-\(UUID().uuidString).")
    }

    @Test func aTypedModelReplacesEveryFeaturesOwn() throws {
        let settings = try makeSettings()
        for feature in AIFeature.allCases {
            #expect(settings.model(for: feature, provider: .anthropic) == feature.model(for: .anthropic))
        }
        settings.setModelName(" claude-haiku-5-5 ", for: .anthropic)
        for feature in AIFeature.allCases {
            #expect(settings.model(for: feature, provider: .anthropic) == "claude-haiku-5-5")
            #expect(settings.model(for: feature, provider: .openRouter) == feature.model(for: .openRouter))
            #expect(settings.referenceCost(for: feature, provider: .anthropic)
                < feature.referenceCost(for: .anthropic))
        }
        settings.setModelName("", for: .anthropic)
        #expect(settings.model(for: .receiptImport, provider: .anthropic) == "claude-sonnet-5-5")
    }

    @Test func aModelWithNoKnownPriceShowsNoEstimate() throws {
        let settings = try makeSettings()
        #expect(settings.hasCostEstimate(for: .receiptImport, provider: .anthropic))
        settings.setModelName("claude-next", for: .anthropic)
        #expect(settings.model(for: .receiptImport, provider: .anthropic) == "claude-next")
        #expect(!settings.hasCostEstimate(for: .receiptImport, provider: .anthropic))
    }

    @Test func unpricedOpenRouterRequestsDoNotBorrowTheDefaultPrice() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let settings = LLMSettings(defaults: defaults)
        settings.setModelName("other/model", for: .openRouter)
        let log = LLMUsageLog(feature: .receiptImport, provider: .openRouter, defaults: defaults)
        log.record(LLMUsage(inputTokens: 1, outputTokens: 2), uses: 1)
        #expect(!settings.hasCostEstimate(for: .receiptImport, provider: .openRouter))
        log.record(LLMUsage(inputTokens: 2, outputTokens: 3, reportedCostUSD: 0.01), uses: 1)
        #expect(settings.hasCostEstimate(for: .receiptImport, provider: .openRouter))
        #expect(log.month().uses == 2)
        #expect(log.estimatedCostPerUse() == 0.01)
    }

    @Test func everyOfferedClaudeModelHasAPrice() {
        for model in ClaudeModel.allCases {
            #expect(LLMProvider.anthropic.prices(for: model.rawValue) != nil)
        }
    }

    @Test func aCustomServerNeedsAnAddressAndAModelButNoKey() throws {
        let settings = try makeSettings()
        settings.isEnabled = true
        settings.provider = .openAICompatible
        #expect(!settings.isConfigured)
        #expect(throws: LLMError.self) { try settings.makeClient(for: .receiptImport) }

        settings.setModelName("llama", for: .openAICompatible)
        for address in ["", "llm.example/v1", "ftp://llm.example/v1", "https://", "https://trusted.example@other.example/v1"] {
            settings.customURL = address
            #expect(!settings.isConfigured, "\(address)")
        }
        settings.customURL = "http://192.168.1.10:11434/v1"
        #expect(settings.isConfigured)
        #expect(try settings.makeClient(for: .receiptImport) is OpenAICompatibleClient)
    }

    @Test func keyAndConsentStayWithTheServerTheyWereGivenTo() throws {
        let settings = try makeSettings()
        settings.customURL = "https://one.example/v1"
        try settings.setAPIKey("secret", for: .openAICompatible)
        settings.recordConsent(to: .openAICompatible)
        #expect(settings.recipientName(for: .openAICompatible) == "one.example")

        for address in ["https://two.example/v1", "http://one.example/v1", "https://one.example:8443/v1"] {
            settings.customURL = address
            #expect(settings.apiKey(for: .openAICompatible).isEmpty, "\(address)")
            #expect(!settings.hasConsented(to: .openAICompatible), "\(address)")
        }
        settings.customURL = "https://one.example/openai/v1"
        #expect(settings.apiKey(for: .openAICompatible) == "secret")
        #expect(settings.hasConsented(to: .openAICompatible))
        try settings.setAPIKey("", for: .openAICompatible)
    }

    @Test func aCodeFenceAroundTheReplyIsRemoved() {
        #expect(OpenAICompatibleClient.unfenced("```json\n{\"a\":1}\n```") == "{\"a\":1}")
        #expect(OpenAICompatibleClient.unfenced("{\"a\":1}") == "{\"a\":1}")
    }
}
