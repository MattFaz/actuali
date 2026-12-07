import Foundation
import Synchronization
import Testing
@testable import Actuali

struct LLMPriceCatalogTests {
    /// The shape of OpenRouter's public model list.
    private static let list = Data("""
    {"data":[
      {"id":"anthropic/claude-sonnet-5.5:batch","pricing":{"prompt":"0.000001","completion":"0.000005"}},
      {"id":"anthropic/claude-sonnet-5.5","pricing":{"prompt":"0.000002","completion":"0.00001"}},
      {"id":"anthropic/claude-haiku-5.5","pricing":{"prompt":"0.0000001","completion":"0.0000005"}},
      {"id":"other/claude-sonnet-5.5","pricing":{"prompt":"0.5","completion":"0.5"}}
    ]}
    """.utf8)

    /// Anthropic's ids differ from OpenRouter's: hyphens for dots and no
    /// vendor prefix. The batch variant must not match.
    @Test(arguments: [
        ("claude-sonnet-5-5", LLMPrices(inputPerMillion: 2, outputPerMillion: 10)),
        ("claude-haiku-5-5", LLMPrices(inputPerMillion: 0.1, outputPerMillion: 0.5)),
    ])
    func findsAnAnthropicModel(_ model: String, _ expected: LLMPrices) throws {
        #expect(try LLMPriceCatalog.prices(for: model, in: Self.list) == expected)
    }

    @Test func aModelTheListLacksHasNoPrice() throws {
        #expect(try LLMPriceCatalog.prices(for: "claude-opus-9", in: Self.list) == nil)
    }

    @Test func anUnreadableListIsAnError() {
        #expect(throws: LLMError.invalidResponse) {
            try LLMPriceCatalog.prices(for: "m", in: Data("nope".utf8))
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
        model: String = "claude-sonnet-5.5",
        status: Int = 200,
        asked: AskedURLs = AskedURLs()
    ) -> URLSession {
        let body = #"{"data":[{"id":"anthropic/\#(model)","pricing":{"prompt":"\#(input)","completion":"0.00002"}}]}"#
        return StubTransport.session { request in
            asked.all.withLock { $0.append(request.url) }
            return StubTransport.Response(status: status, contentType: "application/json", body: Data(body.utf8))
        }
    }

    @Test func aLookedUpPriceReplacesTheBuiltInOne() async throws {
        let settings = try makeSettings()
        let asked = AskedURLs()

        await settings.refreshPricesIfStale(session: listSession(asked: asked))

        #expect(asked.all.withLock { $0 } == [LLMPriceCatalog.endpoint])
        #expect(settings.prices(for: .anthropic) == LLMPrices(inputPerMillion: 3, outputPerMillion: 20))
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

    @Test func aFailedLookupKeepsThePrice() async throws {
        let settings = try makeSettings()
        await settings.refreshPricesIfStale(session: listSession())

        await settings.refreshPricesIfStale(
            session: listSession(status: 500), now: Date().addingTimeInterval(2 * 86400)
        )

        #expect(settings.prices(for: .anthropic).inputPerMillion == 3)
    }

    @Test func aListWithoutTheModelLeavesTheBuiltInPrice() async throws {
        let settings = try makeSettings()

        await settings.refreshPricesIfStale(session: listSession(model: "claude-other"))

        #expect(settings.prices(for: .anthropic) == LLMProvider.anthropic.defaultPrices)
    }

    @Test func openRouterNeedsNoLookup() async throws {
        let settings = try makeSettings()
        settings.provider = .openRouter
        let asked = AskedURLs()

        await settings.refreshPricesIfStale(session: listSession(asked: asked))

        #expect(asked.all.withLock { $0.isEmpty })
    }
}
