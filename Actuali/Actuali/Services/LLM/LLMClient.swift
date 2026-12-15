import Foundation

// MARK: - Interface

/// A provider's model, asked one question. It knows nothing of the features:
/// a feature builds an `AIPrompt` from its `AIContext`, and reads the reply.
///
/// One conformance per provider, owning the model interaction, so adding a provider
/// is a new type here plus a case in `LLMProvider`.
protocol LLMClient: Sendable {
    func complete(_ prompt: AIPrompt) async throws -> AIReply

    /// Confirms the provider is available, without spending tokens. Throws the
    /// `LLMError` describing what is wrong.
    func checkAccess() async throws
}

/// One question for a model: what it is to do, what to look at, and the
/// shape its answer has to take.
struct AIPrompt: Sendable, Equatable {
    var system: String
    /// Sent before `text`, each numbered ("Image 1:") so the reply can say
    /// which ones it means. Left to count for itself, a model miscounted.
    var images: [AIImage] = []
    var text: String
    /// What the reply is called in the request, for providers that want a name.
    var schemaName: String
    /// The reply's JSON Schema, as JSON. Kept to what every provider's
    /// strict mode accepts: every property required, no nulls,
    /// `additionalProperties` false.
    var schema: Data
}

struct AIReply: Sendable, Equatable {
    var text: String
    var usage: LLMUsage
}

struct AIImage: Sendable, Equatable {
    let data: Data
    /// An IANA media type the providers accept: `image/jpeg` or `image/png`.
    let mediaType: String
}

struct LLMUsage: Sendable, Equatable {
    var inputTokens: Int
    var outputTokens: Int
    /// What the provider says the request cost, in US dollars. Only OpenRouter
    /// reports one; for the others the cost is worked out from token prices.
    var reportedCostUSD: Double?

    /// The request's cost in US dollars: the provider's own figure when it
    /// gave one, otherwise tokens at `prices`. Nil when there is neither.
    func costUSD(at prices: LLMPrices?) -> Double? {
        reportedCostUSD ?? prices.map {
            (Double(inputTokens) * $0.inputPerMillion + Double(outputTokens) * $0.outputPerMillion) / 1_000_000
        }
    }
}

// MARK: - Errors

enum LLMError: LocalizedError, Equatable {
    case unavailable(String)
    case missingAPIKey
    /// The provider rejected the API key.
    case unauthorized
    /// The provider account has no credit left.
    case insufficientCredits
    case rateLimited
    /// The model declined to answer.
    case refused
    /// The reply was cut off before it finished.
    case truncated
    case httpError(statusCode: Int, message: String?)
    case invalidResponse
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let reason): reason
        case .missingAPIKey:
            String(localized: "Add an API key in More → AI Assistant first.")
        case .unauthorized:
            String(localized: "The AI provider rejected the API key. Check it in More → AI Assistant.")
        case .insufficientCredits:
            String(localized: "The AI provider account is out of credit.")
        case .rateLimited:
            String(localized: "The AI provider is rate limiting requests. Try again in a moment.")
        case .refused:
            String(localized: "The AI model declined to read these photos.")
        case .truncated:
            String(localized: "The AI model's answer was cut off. Try fewer photos at once.")
        case .httpError(let statusCode, let message?) where !message.isEmpty:
            String(localized: "The AI provider returned an error (HTTP \(statusCode)): \(message)")
        case .httpError(let statusCode, _):
            String(localized: "The AI provider returned an unexpected response (HTTP \(statusCode)).")
        case .invalidResponse:
            String(localized: "The AI provider returned a response Actuali couldn't read.")
        case .networkError(let message):
            String(localized: "Couldn't reach the AI provider: \(message)")
        }
    }
}

// MARK: - Transport

/// The POST every provider shares: send, then turn transport failures and
/// error statuses into `LLMError`.
enum LLMTransport {
    /// A session with room for a slow model: reading several photos can take
    /// well over URLSession's default 60 seconds.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host() else { return nil }
        return "\(scheme)://\(host.lowercased()):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// A 307 or 308 can forward the entire prompt, including photos.
    final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let original = task.originalRequest?.url.flatMap(LLMTransport.origin),
                  original == request.url.flatMap(LLMTransport.origin) else { return completionHandler(nil) }
            completionHandler(request)
        }
    }

    static func jsonRequest(url: URL, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// GETs a provider's lookup endpoint for `checkAccess`.
    static func lookUp(_ url: URL, headers: [String: String], session: URLSession) async throws {
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        _ = try await send(request, session: session)
    }

    /// The response body of a successful request.
    static func send(_ request: URLRequest, session: URLSession) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw LLMError.networkError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw error(statusCode: http.statusCode, message: errorMessage(in: data))
        }
        return data
    }

    /// The error for a failed status, whether the HTTP response carried it
    /// or, as OpenRouter does mid-generation, the body of a 200.
    static func error(statusCode: Int, message: String?) -> LLMError {
        switch statusCode {
        case 401: .unauthorized
        case 402: .insufficientCredits
        case 429: .rateLimited
        default: .httpError(statusCode: statusCode, message: message)
        }
    }

    /// The `error.message` every provider here puts in an error body.
    static func errorMessage(in data: Data) -> String? {
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (body?["error"] as? [String: Any])?["message"] as? String
    }
}
