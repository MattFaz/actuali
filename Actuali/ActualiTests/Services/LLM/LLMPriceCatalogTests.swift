import Foundation
import Synchronization
import Testing
@testable import Actuali

struct LLMPriceCatalogTests {
    /// The shape of OpenRouter's public model list.
    private static let list = Data("""
    {"data":[
      {"id":"anthropic/claude-opus-5.5:batch","canonical_slug":"anthropic/claude-opus-5.5-20260921",
       "pricing":{"prompt":"0.000002","completion":"0.00001"}},
      {"id":"anthropic/claude-opus-5.5","canonical_slug":"anthropic/claude-opus-5.5-20260921",
       "pricing":{"prompt":"0.000004","completion":"0.00002"}},
      {"id":"anthropic/claude-haiku-5.5","canonical_slug":"anthropic/claude-haiku-5.5-20261007",
       "pricing":{"prompt":"0.0000001","completion":"0.0000005"}},
      {"id":"openai/gpt-5.6-terra","canonical_slug":"openai/gpt-5.6-terra-20260709",
       "pricing":{"prompt":"0.000002","completion":"0.000012"}},
      {"id":"other/claude-opus-5.5","pricing":{"prompt":"0.5","completion":"0.5"}}
    ]}
    """.utf8)

    /// Provider ids differ from OpenRouter's: hyphens for dots, no vendor
    /// prefix, sometimes a snapshot date. The batch variant must not match.
    @Test(arguments: [
        ("claude-opus-5-5", LLMProvider.anthropic, LLMPrices(inputPerMillion: 4, outputPerMillion: 20)),
        ("claude-opus-5-5-20260921", .anthropic, LLMPrices(inputPerMillion: 4, outputPerMillion: 20)),
        ("claude-haiku-5-5-20990101", .anthropic, LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5)),
        ("gpt-5.6-terra", .openAI, LLMPrices(inputPerMillion: 2, outputPerMillion: 12)),
    ])
    func findsAProvidersModel(_ model: String, _ provider: LLMProvider, _ expected: LLMPrices) throws {
        #expect(try LLMPriceCatalog.prices(for: model, provider: provider, in: Self.list) == expected)
    }

    @Test(arguments: [("claude-opus-9", LLMProvider.anthropic), ("claude-opus-5-5", .openAI)])
    func aModelTheListLacksHasNoPrice(_ model: String, _ provider: LLMProvider) throws {
        #expect(try LLMPriceCatalog.prices(for: model, provider: provider, in: Self.list) == nil)
    }

    @Test func anUnreadableListIsAnError() {
        #expect(throws: LLMError.invalidResponse) {
            try LLMPriceCatalog.prices(for: "m", provider: .anthropic, in: Data("nope".utf8))
        }
    }
}

private final class AskedURLs: Sendable {
    let all = Mutex<[URL?]>([])
}

@MainActor
struct LLMPriceRefreshTests {
    private func makeSettings() throws -> LLMSettings {
        let defaults = try #require(UserDefaults(suiteName: "test.llm.prices.\(UUID().uuidString)"))
        return LLMSettings(defaults: defaults, keychainPrefix: "llm-test-\(UUID().uuidString).")
    }

    /// A stand-in for OpenRouter's list, noting each URL asked for.
    private func listSession(
        input: String = "0.000003",
        status: Int = 200,
        asked: AskedURLs = AskedURLs()
    ) -> URLSession {
        let body = #"{"data":[{"id":"anthropic/claude-opus-5.5","pricing":{"prompt":"\#(input)","completion":"0.00002"}}]}"#
        return StubTransport.session { request in
            asked.all.withLock { $0.append(request.url) }
            return StubTransport.Response(status: status, contentType: "application/json", body: Data(body.utf8))
        }
    }

    @Test func aLookedUpPriceReplacesTheTypedOne() async throws {
        let settings = try makeSettings()
        settings.setPrices(LLMPrices(inputPerMillion: 1, outputPerMillion: 1), for: .anthropic)
        let asked = AskedURLs()

        await settings.refreshPricesIfStale(session: listSession(asked: asked))

        #expect(asked.all.withLock { $0 } == [LLMPriceCatalog.endpoint])
        #expect(settings.prices(for: .anthropic) == LLMPrices(inputPerMillion: 3, outputPerMillion: 20))
        #expect(settings.manualPrices(for: .anthropic) == LLMPrices(inputPerMillion: 1, outputPerMillion: 1))
    }

    @Test func aPriceIsLookedUpAgainOnlyAfterADay() async throws {
        let settings = try makeSettings()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await settings.refreshPricesIfStale(session: listSession(), now: start)

        await settings.refreshPricesIfStale(
            session: listSession(input: "0.000005"), now: start.addingTimeInterval(23 * 3600)
        )
        #expect(settings.prices(for: .anthropic).inputPerMillion == 3)

        await settings.refreshPricesIfStale(
            session: listSession(input: "0.000005"), now: start.addingTimeInterval(25 * 3600)
        )
        #expect(settings.prices(for: .anthropic).inputPerMillion == 5)
    }

    /// A price belongs to the model it was looked up for.
    @Test func changingTheModelDropsItsLookedUpPrice() async throws {
        let settings = try makeSettings()
        await settings.refreshPricesIfStale(session: listSession())

        settings.setModel("claude-something-else", for: .anthropic)

        #expect(settings.lookedUpPrices(for: .anthropic) == nil)
        #expect(settings.prices(for: .anthropic) == LLMProvider.anthropic.defaultPrices)
    }

    @Test func aFailedLookupKeepsThePriceAndAnUnknownModelFallsBackToTyping() async throws {
        let settings = try makeSettings()
        await settings.refreshPricesIfStale(session: listSession())
        await settings.refreshPricesIfStale(
            session: listSession(status: 500), now: Date().addingTimeInterval(2 * 86400)
        )
        #expect(settings.prices(for: .anthropic).inputPerMillion == 3)

        settings.setModel("claude-unlisted", for: .anthropic)
        await settings.refreshPricesIfStale(session: listSession())
        #expect(settings.lookedUpPrices(for: .anthropic) == nil)
    }

    @Test func openRouterNeedsNoLookup() async throws {
        let settings = try makeSettings()
        settings.provider = .openRouter
        settings.setModel("moonshotai/kimi", for: .openRouter)
        let asked = AskedURLs()

        await settings.refreshPricesIfStale(session: listSession(asked: asked))

        #expect(asked.all.withLock { $0.isEmpty })
    }
}
