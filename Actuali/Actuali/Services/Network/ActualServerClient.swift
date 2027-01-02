import Foundation
import os

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "ServerNetwork")

enum ActualServerError: LocalizedError {
    case invalidURL
    case invalidFallbackURL
    case invalidResponse
    case httpError(statusCode: Int, message: String?)
    case unauthorized
    case networkError(any Error)
    case decodingError(any Error)
    case fileNotFound
    case authProxyBlocked

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Invalid server URL")
        case .invalidFallbackURL:
            return String(localized: "Invalid fallback server URL")
        case .invalidResponse:
            return String(localized: "Invalid response from server")
        case .authProxyBlocked:
            return String(localized: "The server responded with a login page instead of data — it looks like it's behind an authentication proxy (e.g. Cloudflare Access). Add the proxy's credentials under Custom HTTP headers, then try again.")
        case .httpError(let code, let message):
            let fallbackMessage = message ?? String(localized: "Unknown error")
            return String(format: String(localized: "HTTP error %lld: %@"), Int64(code), fallbackMessage)
        case .unauthorized:
            return String(localized: "Unauthorized - please log in again")
        case .networkError(let error):
            return Self.connectionFailureMessage(for: error)
        case .decodingError(let error):
            return String(localized: "Failed to decode response: \(error.localizedDescription)")
        case .fileNotFound:
            return String(localized: "Budget file not found")
        }
    }

    /// The server reset this file's sync (upstream's `file-has-reset` and
    /// `file-has-new-key`), so it will never accept this copy again.
    var isSyncReset: Bool {
        if case .httpError(400, let reason) = self {
            return reason == "file-has-reset" || reason == "file-has-new-key"
        }
        return false
    }

    /// Whether the server couldn't be reached at all, as opposed to answering
    /// with something unusable. Callers that fall back to a degraded mode on
    /// failure use this to tell "old server" apart from "no server".
    var isConnectionFailure: Bool {
        if case .networkError = self {
            return true
        }
        return false
    }

    /// Where the troubleshooting steps for each of these live.
    private static let helpLink = "actuali.mfazz.com/support"

    /// Whether `message` reports one of the client-certificate failures, so the
    /// error alert, which only receives the text, can offer the setting. A
    /// substring test, because some callers wrap the message ("Failed to
    /// refresh data: %@").
    static func isClientCertificateFailure(_ message: String) -> Bool {
        [URLError.Code.clientCertificateRequired, .clientCertificateRejected]
            .contains { message.contains(connectionFailureMessage(for: URLError($0))) }
    }

    /// Turns a transport failure into something a non-technical user can act
    /// on. Left to itself, CFNetwork surfaces strings like "TLS Error caused
    /// the secure connection to fail" or a bare `NSURLErrorDomain error -1200`,
    /// which tell the user nothing about what to change.
    static func connectionFailureMessage(for error: any Error) -> String {
        guard let urlError = error as? URLError else {
            return String(localized: "Couldn't connect to your server: \(error.localizedDescription) See \(helpLink) for help.")
        }

        switch urlError.code {
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return String(format: String(localized: "Couldn't make a secure connection to your server — iOS doesn't trust its security certificate. This usually means the server is using its own self-signed certificate. See %@ for how to fix it."), helpLink)
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return String(format: String(localized: "Your server's security certificate has expired, so iOS blocked the connection. Renewing the certificate on the server will fix this. See %@ for help."), helpLink)
        case .appTransportSecurityRequiresSecureConnection:
            return String(format: String(localized: "Actuali can only connect over a secure address. Check that your server URL starts with https:// — see %@ for help."), helpLink)
        case .cannotFindHost, .dnsLookupFailed:
            return String(format: String(localized: "Couldn't find a server at that address. Check the server URL for typos. See %@ for help."), helpLink)
        case .cannotConnectToHost:
            return String(format: String(localized: "Couldn't reach your server. If it's only available on your home network, connect to that network and try again. See %@ for help."), helpLink)
        case .notConnectedToInternet:
            return String(localized: "Your device isn't connected to the internet. If your server is on your local network, check that Local Network access is enabled for Actuali in Settings → Privacy & Security → Local Network.")
        case .clientCertificateRequired:
            return String(format: String(localized: "Your server asks for a client certificate. Add one under \u{201C}Client certificate\u{201D} in Connection & Data, then try again. See %@ for help."), helpLink)
        case .clientCertificateRejected:
            return String(format: String(localized: "Your server didn't accept your client certificate. Check that it hasn't expired and was issued for this server, or import a new one under \u{201C}Client certificate\u{201D} in Connection & Data. See %@ for help."), helpLink)
        case .timedOut:
            return String(format: String(localized: "Your server took too long to respond. It may be offline, or blocked on this network. See %@ for help."), helpLink)
        default:
            return String(format: String(localized: "Couldn't connect to your server: %@ See %@ for help."), urlError.localizedDescription, helpLink)
        }
    }
}

struct LoginResponse: Codable, Sendable {
    let status: String
    let data: LoginData?
    let reason: String?

    struct LoginData: Codable, Sendable {
        let token: String
    }
}

/// A login method advertised by `GET /account/login-methods`, e.g. `password` or `openid`.
struct LoginMethod: Codable, Sendable, Equatable {
    let method: String
    let displayName: String?
    /// SQLite stores this as 0/1; decode tolerantly as an integer.
    let active: Int?

    var isActive: Bool {
        (active ?? 0) != 0
    }
}

struct LoginMethodsResponse: Codable, Sendable {
    let status: String
    let methods: [LoginMethod]?
}

/// Response from `POST /account/login` when `loginMethod == "openid"`. The server
/// returns the OpenID provider authorization URL under `data.returnUrl` (not a token).
struct OpenIDInitResponse: Codable, Sendable {
    let status: String
    let data: OpenIDInitData?
    let reason: String?

    struct OpenIDInitData: Codable, Sendable {
        let returnUrl: String
    }
}

struct ListFilesResponse: Codable, Sendable {
    let status: String
    let data: [RemoteFile]?

    struct RemoteFile: Codable, Sendable {
        let fileId: String
        let groupId: String?
        let name: String
        let deleted: Int
        let encryptKeyId: String?
    }
}

struct FileInfoResponse: Codable, Sendable {
    let status: String
    let data: FileInfo?

    struct FileInfo: Codable, Sendable {
        let fileId: String
        let groupId: String?
        let name: String
        let deleted: Int
        let encryptMeta: EncryptMeta?
    }

    struct EncryptMeta: Codable, Sendable {
        let keyId: String
        let algorithm: String?
        let iv: String?
        let authTag: String?
    }
}

struct KeyInfoResponse: Codable, Sendable {
    let status: String
    let data: KeyData?

    struct KeyData: Codable, Sendable {
        let id: String
        let salt: String
        let test: String?
    }
}

// MARK: - Bank sync (server-hosted)

/// An error the server's bank-sync routes (`/simplefin/*`,
/// `/enablebanking/*`) report. They answer HTTP 200 and put the failure in
/// `data`, so a status-code check alone never sees these.
struct ServerBankSyncError: Decodable, Sendable, Equatable {
    let errorType: String?
    let errorCode: String?
    let reason: String?

    /// Actual's `bank_sync_status` vocabulary for this failure — the same
    /// mapping upstream's `getBankSyncStatusFromError` applies, so an account
    /// this device failed to sync reads the same in the web UI.
    var bankSyncStatus: String {
        switch errorCode {
        case "ITEM_LOGIN_REQUIRED", "INVALID_ACCESS_TOKEN": "reauth-required"
        case "ACCOUNT_NEEDS_ATTENTION": "attention-required"
        case "RATE_LIMIT_EXCEEDED": "rate-limit-exceeded"
        case "TIMED_OUT": "timed-out"
        case "ACCOUNT_MISSING": "account-missing"
        case "NOT_CONFIGURED": "not-configured"
        default: "failed"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case errorType = "error_type"
        case errorCode = "error_code"
        case reason
    }
}

/// One account's slice of a `/simplefin/transactions` response.
struct ServerBankSyncAccountDownload: Decodable, Sendable {
    /// The account's balance *as of now*, in cents, despite the name — see
    /// upstream `processBankSyncDownload`, which calls the same field
    /// "actually the current balance".
    let startingBalance: Int?
    let transactions: Transactions?

    struct Transactions: Decodable, Sendable {
        let all: [ServerBankSyncTransaction]?
    }
}

/// The server's already-normalized transaction shape — not raw SimpleFIN.
/// The bridge's own fields have been renamed and its dates turned into
/// `YYYY-MM-DD` strings by the time they reach us.
struct ServerBankSyncTransaction: Decodable, Sendable {
    let transactionId: String?
    let date: String?
    let payeeName: String?
    let notes: String?
    let booked: Bool?
    let transactionAmount: Amount?

    struct Amount: Decodable, Sendable {
        let amount: String?
    }
}

/// One account's answer from `/enablebanking/transactions` — the download, or
/// the error the route put in `data` in its place; the route answers HTTP 200
/// either way.
enum EnableBankingDownload: Decodable, Sendable {
    case account(ServerBankSyncAccountDownload)
    case failure(ServerBankSyncError)

    init(from decoder: any Decoder) throws {
        // Error-first, as in `ServerBankSyncDownloads`: every field of the
        // error is optional, so a success body decodes as one too and only
        // counts as a failure when it names a code.
        if let possibleFailure = try? ServerBankSyncError(from: decoder), possibleFailure.errorCode != nil {
            self = .failure(possibleFailure)
        } else {
            self = try .account(ServerBankSyncAccountDownload(from: decoder))
        }
    }
}

/// A whole `/simplefin/transactions` response body. The payload is keyed by
/// account id, with `errors` alongside, so it needs dynamic-key decoding.
struct ServerBankSyncDownloads: Decodable, Sendable {
    var accounts: [String: ServerBankSyncAccountDownload] = [:]
    var errors: [String: [ServerBankSyncError]] = [:]
    /// Set when the request failed as a whole (a rejected access key, say),
    /// in which case `data` *is* the error object rather than containing one.
    var failure: ServerBankSyncError?

    init(from decoder: any Decoder) throws {
        // A whole-request failure decodes cleanly here too — every field is
        // optional — so it only counts as one when it names a code.
        let possibleFailure = try? ServerBankSyncError(from: decoder)
        failure = possibleFailure?.errorCode == nil ? nil : possibleFailure

        let container = try decoder.container(keyedBy: DynamicKey.self)
        for key in container.allKeys {
            switch key.stringValue {
            case "errors":
                errors = (try? container.decode([String: [ServerBankSyncError]].self, forKey: key)) ?? [:]
            case "error_type", "error_code", "reason", "status":
                continue
            default:
                // An account the bridge didn't return comes back as null, and
                // decoding it simply doesn't contribute an entry.
                if let download = try? container.decode(
                    ServerBankSyncAccountDownload.self, forKey: key
                ) {
                    accounts[key.stringValue] = download
                }
            }
        }
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? {
            nil
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }
}

/// Version gate for features that depend on the server's Actual release.
enum ServerVersion {
    /// payee_locations shipped in Actual 26.4.0. Writing those CRDT messages
    /// against an older server breaks its web client with invalid-schema
    /// sync errors, so suppress writes unless we know the server is new
    /// enough. Reads of already-synced rows are always safe.
    static func supportsPayeeLocations(_ version: String?) -> Bool {
        isAtLeast(version, major: 26, minor: 4)
    }

    /// account_groups and accounts.account_group_id shipped in Actual 26.9.0
    /// (loot-core migration 1787013118115). Same invalid-schema risk as
    /// payee_locations on an older server.
    static func supportsAccountGroups(_ version: String?) -> Bool {
        isAtLeast(version, major: 26, minor: 9)
    }

    /// The `account_group` condition and the `hasNoneOfTags` op arrived in
    /// Actual 27.1.0. Older clients can't load a rule that uses either.
    static func supportsActual271Conditions(_ version: String?) -> Bool {
        isAtLeast(version, major: 27, minor: 1)
    }

    private static func isAtLeast(_ version: String?, major wantMajor: Int, minor wantMinor: Int) -> Bool {
        guard let version else { return false }
        let parts = version.split(separator: ".").map { Int($0) }
        guard parts.count >= 2, let major = parts[0], let minor = parts[1] else {
            return false
        }
        return major > wantMajor || (major == wantMajor && minor >= wantMinor)
    }
}

actor ActualServerClient {
    /// Replaced, not reset, when the client certificate changes: see
    /// `setClientCertificate`.
    private var session: URLSession
    private var serverURL: URL?
    private var fallbackServerURL: URL?
    /// The primary as the user configured it, unaffected by failover swaps,
    /// so a recovery probe knows which address to check.
    private var configuredPrimaryURL: URL?
    private var token: String?

    /// User-supplied headers stamped onto every outgoing request, in order.
    /// Used to authenticate through reverse-proxy layers that sit in front of
    /// the Actual server (e.g. Cloudflare Access service tokens). Applied
    /// before the client's own headers so app headers like `X-ACTUAL-TOKEN`
    /// always take precedence.
    private var customHeaders: [(name: String, value: String)] = []

    /// The user's client certificate for mutual TLS, and the credential each
    /// request's `ClientCertificateDelegate` presents when the server or a
    /// proxy asks for one. nil sends no certificate.
    private var clientCertificate: ClientCertificate?
    private var clientCredential: URLCredential?
    private let diagnosticLog: DiagnosticLog

    /// Timeout for the `retryPrimaryIfRecovered` probe. Short so a foreground
    /// probe never blocks for the full request timeout; tests raise it because
    /// a stubbed request on a loaded runner can take longer than 5s to start.
    private let probeTimeout: TimeInterval

    /// - Parameter session: overridable so tests can drive the client through a
    ///   stub transport; production callers take the default.
    init(session: URLSession? = nil, diagnosticLog: DiagnosticLog = .shared, probeTimeout: TimeInterval = 5) {
        self.diagnosticLog = diagnosticLog
        self.probeTimeout = probeTimeout
        if let session {
            self.session = session
            return
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    // MARK: - Configuration

    func configure(serverURL: String, fallbackServerURL: String = "") async throws {
        guard let url = URL(string: serverURL) else {
            throw ActualServerError.invalidURL
        }
        // Set the primary before validating the fallback: configureSavedSession
        // swallows this method's errors with try?, and a bad fallback must not
        // leave the client without a working primary.
        let sessionID = await diagnosticLog.currentSessionID()
        self.serverURL = url
        self.configuredPrimaryURL = url
        self.fallbackServerURL = nil
        if !fallbackServerURL.isEmpty {
            guard let fallbackURL = URL(string: fallbackServerURL),
                  fallbackURL.scheme != nil,
                  fallbackURL.host != nil else {
                throw ActualServerError.invalidFallbackURL
            }
            self.fallbackServerURL = fallbackURL
        }
        await diagnosticLog.recordServerConfiguration(
            transport: url.scheme ?? "unknown",
            fallbackConfigured: self.fallbackServerURL != nil,
            sessionID: sessionID
        )
        await diagnosticLog.recordCustomHeadersConfigured(
            !customHeaders.isEmpty,
            sessionID: sessionID
        )
        // Re-recorded here like the headers: signing out clears the log, and
        // setClientCertificate skips an unchanged certificate.
        await diagnosticLog.recordClientCertificateConfigured(
            clientCredential != nil,
            sessionID: sessionID
        )
    }

    func setToken(_ token: String?) async {
        let sessionID = await diagnosticLog.currentSessionID()
        self.token = token
        await diagnosticLog.recordCredentialAvailability(
            token != nil,
            sessionID: sessionID
        )
    }

    func setCustomHeaders(_ headers: [(name: String, value: String)]) async {
        let sessionID = await diagnosticLog.currentSessionID()
        self.customHeaders = headers
        await diagnosticLog.recordCustomHeadersConfigured(
            !headers.isEmpty,
            sessionID: sessionID
        )
    }

    /// Called before every connect, so a certificate that hasn't changed is a
    /// no-op rather than a fresh import and a dropped connection pool.
    func setClientCertificate(_ certificate: ClientCertificate?) async {
        guard certificate != clientCertificate else { return }
        clientCertificate = certificate
        // Validated at import, so a nil credential here means the Keychain
        // copy no longer imports; sending none surfaces that as a
        // certificate-required error rather than failing silently.
        clientCredential = try? certificate?.credential()
        // A TLS session made with the old certificate would otherwise be
        // resumed, and the proxy would go on accepting it: `reset()` closes
        // connections but keeps that cache, so a removed or replaced
        // certificate kept working until the app was restarted. A new session
        // starts with an empty cache; in-flight requests finish on the old one.
        // ponytail: the old session is dropped, not invalidated. data(for:)
        // leaves the actor before URLSession creates its task, so invalidating
        // here could land in between and raise "Task created in a session that
        // has been invalidated". Ceiling: one idle URLSession kept per
        // certificate change; if that ever matters, create the task on the
        // actor (dataTask plus a continuation) and invalidate then.
        session = URLSession(configuration: session.configuration)
        await diagnosticLog.recordClientCertificateConfigured(
            clientCredential != nil,
            sessionID: diagnosticLog.currentSessionID()
        )
    }

    /// Build a request with the user's custom headers already applied. Callers
    /// then set method-specific headers (which override any same-named custom
    /// header) and the body.
    private func makeRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        for header in customHeaders {
            request.setValue(header.value, forHTTPHeaderField: header.name)
        }
        return request
    }

    /// Perform a request, translating transport failures into
    /// `ActualServerError.networkError` so callers surface actionable guidance
    /// instead of CFNetwork's raw description.
    private func recordNetworkResult(
        for request: URLRequest,
        path: String,
        response: URLResponse?,
        error: DiagnosticLog.NetworkError?,
        expectedStatusCodes: Set<Int> = [200],
        sessionID: DiagnosticLog.SessionID,
        startedAt: Date
    ) async {
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        let duration = max(0, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
        await diagnosticLog.recordNetworkRequest(
            method: request.httpMethod ?? "GET",
            path: path,
            statusCode: statusCode,
            error: error,
            expectedStatusCodes: expectedStatusCodes,
            durationMilliseconds: duration,
            sessionID: sessionID
        )
    }

    /// Remove user-configured server path prefixes from diagnostic paths. The
    /// report should identify the Actual endpoint without exposing a custom
    /// server address/path that may contain private routing information.
    private func diagnosticPath(for url: URL?, relativeTo baseURL: URL?) -> String {
        let path = url?.path ?? "/"
        let prefix = baseURL?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        guard !prefix.isEmpty else { return path }
        let normalizedPrefix = "/" + prefix
        guard path.hasPrefix(normalizedPrefix + "/") else { return "/" }
        return String(path.dropFirst(normalizedPrefix.count))
    }

    /// `allowsFailover` is off for a request whose failure says nothing about
    /// the address: it is then never replayed at the fallback, and the client
    /// stays on the address it was using.
    private func send(
        _ request: URLRequest,
        expectedStatusCodes: Set<Int> = [200],
        allowsFailover: Bool = true
    ) async throws -> (Data, URLResponse) {
        let requestServerURL = serverURL
        let requestFallbackURL = fallbackServerURL
        let path = diagnosticPath(for: request.url, relativeTo: requestServerURL)
        let requestSessionID = await diagnosticLog.currentSessionID()
        let startedAt = Date()

        do {
            let result = try await data(for: request)
            let error: DiagnosticLog.NetworkError? = if let response = result.1 as? HTTPURLResponse,
                                                        looksLikeAuthProxy(response, data: result.0) {
                .authProxy
            } else {
                nil
            }
            await recordNetworkResult(
                for: request,
                path: path,
                response: result.1,
                error: error,
                expectedStatusCodes: expectedStatusCodes,
                sessionID: requestSessionID,
                startedAt: startedAt
            )
            return result
        } catch let urlError as URLError where urlError.code != .cancelled {
            await recordNetworkResult(
                for: request,
                path: path,
                response: nil,
                error: DiagnosticLog.NetworkError.from(urlError.code),
                expectedStatusCodes: expectedStatusCodes,
                sessionID: requestSessionID,
                startedAt: startedAt
            )

            if allowsFailover,
               let requestFallbackURL,
               let requestURL = request.url,
               let primaryServerURL = requestServerURL,
               requestURL.host == primaryServerURL.host,
               urlError.code != .notConnectedToInternet,
               let fallbackURL = Self.fallbackRequestURL(
                   requestURL: requestURL,
                   primaryServerURL: primaryServerURL,
                   fallbackServerURL: requestFallbackURL
               ),
               fallbackURL != requestURL {
                var fallbackRequest = request
                fallbackRequest.url = fallbackURL
                let fallbackStartedAt = Date()
                do {
                    let result = try await data(for: fallbackRequest)
                    let error: DiagnosticLog.NetworkError? = if let response = result.1 as? HTTPURLResponse,
                                                                looksLikeAuthProxy(response, data: result.0) {
                        .authProxy
                    } else {
                        nil
                    }
                    await recordNetworkResult(
                        for: fallbackRequest,
                        path: path,
                        response: result.1,
                        error: error,
                        expectedStatusCodes: expectedStatusCodes,
                        sessionID: requestSessionID,
                        startedAt: fallbackStartedAt
                    )
                    if serverURL == requestServerURL {
                        serverURL = requestFallbackURL
                        fallbackServerURL = requestServerURL
                        await diagnosticLog.recordServerRoute(
                            serverURL == configuredPrimaryURL ? "primary" : "fallback",
                            sessionID: requestSessionID
                        )
                    }
                    logger.notice(
                        "Server was unreachable; switched to the configured alternate address"
                    )
                    return result
                } catch let fallbackError as URLError where fallbackError.code != .cancelled {
                    await recordNetworkResult(
                        for: fallbackRequest,
                        path: path,
                        response: nil,
                        error: DiagnosticLog.NetworkError.from(fallbackError.code),
                        expectedStatusCodes: expectedStatusCodes,
                        sessionID: requestSessionID,
                        startedAt: fallbackStartedAt
                    )
                    logger.error(
                        "Fallback address also failed: \(fallbackError.code.rawValue, privacy: .public)"
                    )
                    // A primary that is only reachable at home fails away from
                    // it; a certificate the fallback's proxy refused is then
                    // the error the user can act on.
                    let refusedCertificate = [URLError.Code.clientCertificateRequired, .clientCertificateRejected]
                        .contains(fallbackError.code)
                    throw ActualServerError.networkError(refusedCertificate ? fallbackError : urlError)
                } catch let fallbackError as URLError where fallbackError.code == .cancelled {
                    throw fallbackError
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    await recordNetworkResult(
                        for: fallbackRequest,
                        path: path,
                        response: nil,
                        error: .transport(code: (error as NSError).code),
                        expectedStatusCodes: expectedStatusCodes,
                        sessionID: requestSessionID,
                        startedAt: fallbackStartedAt
                    )
                    logger.error("Fallback address also failed")
                    throw ActualServerError.networkError(urlError)
                }
            }
            throw ActualServerError.networkError(urlError)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw urlError
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await recordNetworkResult(
                for: request,
                path: path,
                response: nil,
                error: .transport(code: (error as NSError).code),
                expectedStatusCodes: expectedStatusCodes,
                sessionID: requestSessionID,
                startedAt: startedAt
            )
            throw error
        }
    }

    /// Every request to the server goes through here, so a client certificate
    /// is presented, and its rejection reported, the same way on the primary,
    /// the fallback and the recovery probe.
    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let delegate = ClientCertificateDelegate(credential: clientCredential)
        do {
            let result = try await session.data(for: request, delegate: delegate)
            try Self.rejectClientCertificateErrorPage(result)
            return result
        } catch let error as URLError {
            throw delegate.explaining(error)
        }
    }

    /// nginx, the most common proxy for mutual TLS, completes the handshake
    /// without a valid client certificate and answers with an HTTP 400 page
    /// instead. Actual's own login also answers 400 for a wrong password, so
    /// left alone this reads as "Unauthorized". Thrown as the URLError a
    /// handshake rejection would be, so it reports and fails over like one.
    private static func rejectClientCertificateErrorPage(_ result: (Data, URLResponse)) throws(URLError) {
        guard let response = result.1 as? HTTPURLResponse, response.statusCode == 400,
              response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/html") == true
        else { return }
        let body = String(decoding: result.0, as: UTF8.self)
        if body.contains("No required SSL certificate was sent") {
            throw URLError(.clientCertificateRequired)
        }
        if body.contains("The SSL certificate error") {
            throw URLError(.clientCertificateRejected)
        }
    }

    /// After a failover, check whether the configured primary is reachable
    /// again and swap back if so. Safe to fire-and-forget on foreground: the
    /// short probe timeout never blocks callers' own requests, and a no-op
    /// when the session is already on the primary.
    func retryPrimaryIfRecovered() async {
        guard let configuredPrimaryURL,
              let current = serverURL,
              current != configuredPrimaryURL else { return }
        var request = makeRequest(configuredPrimaryURL.appendingPathComponent("/info"))
        request.timeoutInterval = probeTimeout
        // Older servers and route-stripping reverse proxies don't answer
        // /info (see fetchServerVersion), so any client-side status proves
        // the primary is reachable; 5xx means a proxy whose backend is down,
        // so stay on the fallback.
        let path = "/info"
        let probeSessionID = await diagnosticLog.currentSessionID()
        let startedAt = Date()
        do {
            let (_, response) = try await data(for: request)
            await recordNetworkResult(
                for: request,
                path: path,
                response: response,
                error: nil,
                expectedStatusCodes: Set(200..<500),
                sessionID: probeSessionID,
                startedAt: startedAt
            )
            guard let status = (response as? HTTPURLResponse)?.statusCode,
                  (200..<500).contains(status) else { return }
        } catch let urlError as URLError where urlError.code != .cancelled {
            await recordNetworkResult(
                for: request,
                path: path,
                response: nil,
                error: DiagnosticLog.NetworkError.from(urlError.code),
                expectedStatusCodes: Set(200..<500),
                sessionID: probeSessionID,
                startedAt: startedAt
            )
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            await recordNetworkResult(
                for: request,
                path: path,
                response: nil,
                error: .transport(code: (error as NSError).code),
                expectedStatusCodes: Set(200..<500),
                sessionID: probeSessionID,
                startedAt: startedAt
            )
            return
        }
        // Re-check after the await: a concurrent request may have swapped.
        if serverURL == current {
            fallbackServerURL = current
            serverURL = configuredPrimaryURL
            await diagnosticLog.recordServerRoute("primary", sessionID: probeSessionID)
            logger.notice("Primary server is reachable again; switched back to it")
        }
    }

    /// Rebase an API request from the primary server onto the fallback while
    /// preserving path prefixes on either address (for example `/actual`).
    private static func fallbackRequestURL(
        requestURL: URL,
        primaryServerURL: URL,
        fallbackServerURL: URL
    ) -> URL? {
        let primaryPath = primaryServerURL.path(percentEncoded: true)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let requestPath = requestURL.path(percentEncoded: true)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpointPath: Substring = if !primaryPath.isEmpty,
                                         requestPath == primaryPath || requestPath.hasPrefix(primaryPath + "/") {
            requestPath.dropFirst(primaryPath.count)
        } else {
            requestPath[...]
        }

        var components = URLComponents(
            url: fallbackServerURL,
            resolvingAgainstBaseURL: false
        )
        let fallbackPath = fallbackServerURL.path(percentEncoded: true)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = String(endpointPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components?.percentEncodedPath = "/" + [fallbackPath, endpoint]
            .filter { !$0.isEmpty }
            .joined(separator: "/")
        components?.percentEncodedQuery = URLComponents(
            url: requestURL,
            resolvingAgainstBaseURL: false
        )?.percentEncodedQuery
        return components?.url
    }

    /// Whether a response looks like an auth proxy's login page rather than the
    /// Actual server's JSON. Reverse proxies (Cloudflare Access, Authelia, etc.)
    /// intercept unauthenticated requests and return an HTML login page, which
    /// otherwise surfaces as a cryptic JSON decoding error. Detected by a
    /// non-JSON `Content-Type` or a redirect landing on a known Access host.
    private func looksLikeAuthProxy(_ response: HTTPURLResponse, data: Data) -> Bool {
        if let host = response.url?.host?.lowercased(),
           host.contains("cloudflareaccess.com") {
            return true
        }
        guard let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() else {
            return false
        }
        // The Actual API always answers with JSON; HTML means we hit a proxy.
        return contentType.contains("text/html") && !data.isEmpty
    }

    var isConfigured: Bool {
        serverURL != nil
    }

    // MARK: - Authentication

    func login(password: String) async throws -> String {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        let url = serverURL.appendingPathComponent("/account/login")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body = ["password": password]
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 400 {
            throw ActualServerError.unauthorized
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        if looksLikeAuthProxy(httpResponse, data: data) {
            throw ActualServerError.authProxyBlocked
        }

        let loginResponse = try JSONDecoder().decode(LoginResponse.self, from: data)

        guard loginResponse.status == "ok", let token = loginResponse.data?.token else {
            throw ActualServerError.unauthorized
        }

        await setToken(token)
        return token
    }

    /// Discover which login methods the server supports (`password`, `openid`, …)
    /// via `GET /account/login-methods`. Unauthenticated. Returns every method
    /// the server reports, including inactive ones (each carries its own
    /// `active` flag) — callers need to know a password fallback *exists* even
    /// when it isn't the active method, because the first OpenID sign-in may
    /// require it. Older servers without this endpoint (404) are treated as
    /// password-only, which is the safe default.
    func fetchLoginMethods() async throws -> [LoginMethod] {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        let url = serverURL.appendingPathComponent("/account/login-methods")
        var request = makeRequest(url)
        request.httpMethod = "GET"

        let (data, response) = try await send(request, expectedStatusCodes: [200, 404])

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        // Servers predating the login-methods endpoint only do password auth.
        if httpResponse.statusCode == 404 {
            return [LoginMethod(method: "password", displayName: "Password", active: 1)]
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        if looksLikeAuthProxy(httpResponse, data: data) {
            throw ActualServerError.authProxyBlocked
        }

        let decoded = try JSONDecoder().decode(LoginMethodsResponse.self, from: data)
        guard decoded.status == "ok", let methods = decoded.methods else {
            throw ActualServerError.invalidResponse
        }
        return methods
    }

    /// Whether an account owner has been created yet (`GET /admin/owner-created/`,
    /// which returns a bare JSON boolean). When this is `false` and the server
    /// has a password fallback, the first OpenID sign-in must supply the server
    /// password. Defaults to `true` on any failure so we don't nag the user on
    /// servers where the endpoint is unavailable.
    func fetchOwnerCreated() async -> Bool {
        guard let serverURL else { return true }
        let url = serverURL.appendingPathComponent("/admin/owner-created/")
        var request = makeRequest(url)
        request.httpMethod = "GET"

        guard let (data, response) = try? await send(
            request,
            expectedStatusCodes: [200, 404]
        ),
            let httpResponse = response as? HTTPURLResponse,
            httpResponse.statusCode == 200,
            let created = try? JSONDecoder().decode(Bool.self, from: data) else {
            return true
        }
        return created
    }

    private struct ServerInfoResponse: Decodable {
        struct Build: Decodable {
            let version: String?
        }

        let build: Build?
    }

    /// `GET /info` — the sync server's build metadata. Returns nil on any
    /// failure (older servers, reverse proxies stripping the route, etc.);
    /// callers treat nil as "capabilities unknown".
    func fetchServerVersion() async -> String? {
        guard let serverURL else { return nil }
        let url = serverURL.appendingPathComponent("/info")
        var request = makeRequest(url)
        request.httpMethod = "GET"

        guard let (data, response) = try? await send(
            request,
            expectedStatusCodes: [200, 404]
        ),
            let httpResponse = response as? HTTPURLResponse,
            httpResponse.statusCode == 200,
            let info = try? JSONDecoder().decode(ServerInfoResponse.self, from: data) else {
            return nil
        }
        return info.build?.version
    }

    /// Begin an OpenID login by POSTing to `/account/login` with
    /// `loginMethod = "openid"`. The server validates `returnURL` (see
    /// `OpenIDAuthenticator`), stores a pending request, and
    /// returns the OpenID provider's authorization URL to open in a browser.
    ///
    /// - Parameters:
    ///   - returnURL: where the server should redirect after the OP callback.
    ///     Pass `OpenIDAuthenticator.returnURL`, which passes the server's
    ///     redirect check and can be intercepted by `ASWebAuthenticationSession`.
    ///   - firstTimePassword: required only when the server also has password
    ///     auth configured and no named users exist yet (first login).
    /// - Returns: the authorization URL to present to the user.
    func beginOpenIDLogin(returnURL: String, firstTimePassword: String?) async throws -> URL {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        let url = serverURL.appendingPathComponent("/account/login")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: String] = [
            "loginMethod": "openid",
            "returnUrl": returnURL,
        ]
        if let firstTimePassword, !firstTimePassword.isEmpty {
            body["password"] = firstTimePassword
        }
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            // Surface the server's `reason` (e.g. invalid-password, invalid-return-url) when present.
            let reason = (try? JSONDecoder().decode(OpenIDInitResponse.self, from: data))?.reason
            throw ActualServerError.httpError(
                statusCode: httpResponse.statusCode,
                message: reason ?? String(data: data, encoding: .utf8)
            )
        }

        let decoded = try JSONDecoder().decode(OpenIDInitResponse.self, from: data)
        guard decoded.status == "ok",
              let urlString = decoded.data?.returnUrl,
              let authURL = URL(string: urlString) else {
            throw ActualServerError.invalidResponse
        }
        return authURL
    }

    // MARK: - Files

    func listFiles() async throws -> [ListFilesResponse.RemoteFile] {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        guard let token else {
            throw ActualServerError.unauthorized
        }

        let url = serverURL.appendingPathComponent("/sync/list-user-files")
        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        let listResponse = try JSONDecoder().decode(ListFilesResponse.self, from: data)

        guard listResponse.status == "ok", let files = listResponse.data else {
            throw ActualServerError.invalidResponse
        }

        // Filter out deleted files
        return files.filter { $0.deleted == 0 }
    }

    func downloadFile(fileId: String) async throws -> Data {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        guard let token else {
            throw ActualServerError.unauthorized
        }

        let url = serverURL.appendingPathComponent("/sync/download-user-file")
        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.setValue(fileId, forHTTPHeaderField: "X-ACTUAL-FILE-ID")

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }

        if httpResponse.statusCode == 400 || httpResponse.statusCode == 404 {
            throw ActualServerError.fileNotFound
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        return data
    }

    /// Upload a budget archive to `/sync/upload-user-file`, registering it on
    /// the server. Returns the sync group id the server assigned (a fresh one
    /// when no `X-ACTUAL-GROUP-ID` is sent, as for a newly created file).
    /// Mirrors upstream's upload (loot-core cloud-storage.ts:289) minus the
    /// encryption branch — Actuali only creates unencrypted files.
    func uploadFile(zipData: Data, fileId: String, name: String) async throws -> String {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        guard let token else {
            throw ActualServerError.unauthorized
        }

        let url = serverURL.appendingPathComponent("/sync/upload-user-file")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.setValue(fileId, forHTTPHeaderField: "X-ACTUAL-FILE-ID")
        // Upstream sends encodeURIComponent(budgetName), whose unreserved set
        // is exactly this (ASCII only — CharacterSet.alphanumerics would leave
        // non-ASCII letters unescaped and produce an invalid header value).
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
        )
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? name
        request.setValue(encodedName, forHTTPHeaderField: "X-ACTUAL-NAME")
        request.setValue("2", forHTTPHeaderField: "X-ACTUAL-FORMAT")
        request.setValue("application/encrypted-file", forHTTPHeaderField: "Content-Type")
        request.httpBody = zipData

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        struct UploadResponse: Decodable {
            let status: String
            let groupId: String?
        }
        let decoded = try JSONDecoder().decode(UploadResponse.self, from: data)
        guard decoded.status == "ok", let groupId = decoded.groupId else {
            throw ActualServerError.invalidResponse
        }
        return groupId
    }

    func getFileInfo(fileId: String) async throws -> FileInfoResponse.FileInfo {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        guard let token else {
            throw ActualServerError.unauthorized
        }

        let url = serverURL.appendingPathComponent("/sync/get-user-file-info")
        var request = makeRequest(url)
        request.httpMethod = "GET"
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.setValue(fileId, forHTTPHeaderField: "X-ACTUAL-FILE-ID")

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        let infoResponse = try JSONDecoder().decode(FileInfoResponse.self, from: data)

        guard infoResponse.status == "ok", let fileInfo = infoResponse.data else {
            throw ActualServerError.fileNotFound
        }

        return fileInfo
    }

    /// `POST /sync/delete-user-file` — marks the file deleted on the server for
    /// every client. Mirrors upstream's `removeFile` (cloud-storage.ts), which
    /// sends the token in the body; the header is our usual transport for it.
    func deleteFile(fileId: String) async throws {
        guard let serverURL else { throw ActualServerError.invalidURL }
        guard let token else { throw ActualServerError.unauthorized }

        let url = serverURL.appendingPathComponent("/sync/delete-user-file")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.httpBody = try JSONEncoder().encode(["token": token, "fileId": fileId])

        let (data, response) = try await send(request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }
        // Callers treat .fileNotFound as "already deleted" and destroy the
        // local copy, so nothing that isn't the Actual server's own answer may
        // map to it: an auth proxy's login page is named as such, and 404 —
        // which the server never sends for a missing file (it answers 400, its
        // own FIXME notwithstanding) — stays a plain HTTP error, since it
        // usually means a proxy or a stripped route.
        if looksLikeAuthProxy(httpResponse, data: data) {
            throw ActualServerError.authProxyBlocked
        }
        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }
        if httpResponse.statusCode == 400, data == Data("file-not-found".utf8) {
            throw ActualServerError.fileNotFound
        }
        guard httpResponse.statusCode == 200 else {
            throw ActualServerError.httpError(
                statusCode: httpResponse.statusCode, message: String(data: data, encoding: .utf8)
            )
        }
    }

    func getKeyInfo(fileId: String) async throws -> ServerKeyInfo {
        guard let serverURL else { throw ActualServerError.invalidURL }
        guard let token else { throw ActualServerError.unauthorized }

        let url = serverURL.appendingPathComponent("/sync/user-get-key")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.httpBody = try JSONEncoder().encode(["token": token, "fileId": fileId])

        let (data, response) = try await send(request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }
        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }
        guard httpResponse.statusCode == 200 else {
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: String(data: data, encoding: .utf8))
        }

        let decoded = try JSONDecoder().decode(KeyInfoResponse.self, from: data)
        guard decoded.status == "ok", let key = decoded.data else {
            throw ActualServerError.invalidResponse
        }
        return ServerKeyInfo(id: key.id, salt: key.salt, test: key.test)
    }

    // MARK: - Bank sync (server-hosted SimpleFIN)

    /// Whether the server has its own SimpleFIN credentials, or nil when it
    /// has no `/simplefin` routes at all (an Actual release that predates
    /// them, or a reverse proxy that strips them). Callers treat nil as "this
    /// server can't do bank sync" and fall back to the device's own key —
    /// which is why a route that isn't there and a server that can't be
    /// reached must not look the same: the latter throws.
    func simpleFINStatus(fileId: String?) async throws -> Bool? {
        let response: BankSyncStatusResponse? = try await postBankSync(
            path: "/simplefin/status", body: EmptyBody(), fileId: fileId
        )
        return response?.data?.configured
    }

    /// Every account the server's SimpleFIN connection covers, in the raw
    /// bridge shape (the route passes it through untouched).
    func simpleFINAccounts(fileId: String?) async throws -> [SimpleFINAccount] {
        guard let response: SimpleFINServerAccountsResponse = try await postBankSync(
            path: "/simplefin/accounts", body: EmptyBody(), fileId: fileId
        ) else {
            throw ActualServerError.invalidResponse
        }
        if let failure = response.data?.failure {
            throw ActualServerError.httpError(
                statusCode: 200, message: failure.reason ?? failure.errorCode
            )
        }
        return response.data?.accounts ?? []
    }

    /// Transactions for the named accounts, each from its own start date.
    /// - Parameters:
    ///   - accountIds: the provider's account ids (`accounts.account_id`).
    ///   - startDates: `YYYY-MM-DD`, one per account id and the same length —
    ///     the route rejects a mismatch.
    func simpleFINTransactions(
        accountIds: [String],
        startDates: [String],
        fileId: String?
    ) async throws -> ServerBankSyncDownloads {
        guard accountIds.count == startDates.count else {
            throw ActualServerError.invalidResponse
        }
        // Always the array form, even for one account: it keeps the response
        // shape the same, and the single-account form buries an error where
        // the account's data would be.
        let body = SimpleFINTransactionsRequest(accountId: accountIds, startDate: startDates)
        guard let response: SimpleFINTransactionsResponse = try await postBankSync(
            path: "/simplefin/transactions", body: body, fileId: fileId
        ), let data = response.data else { throw ActualServerError.invalidResponse }
        return data
    }

    /// One account's transactions from the server's Enable Banking connection
    /// (upstream `downloadEnableBankingTransactions` in
    /// `packages/loot-core/src/server/accounts/sync.ts` — one account per
    /// request). `aspspName` is the bank's name, which the server uses to drop
    /// PSU headers for banks that reject them on data calls. Nil when the
    /// server has no `/enablebanking` routes.
    func enableBankingTransactions(
        accountId: String,
        startDate: String,
        aspspName: String?
    ) async throws -> EnableBankingDownload? {
        // ponytail: no `importPending` — the server defaults to returning
        // everything and `BudgetStore.importBankSync` already drops pending rows
        // per the synced preference. Upgrade path: pass the preference through
        // to save bandwidth.
        let body = EnableBankingTransactionsRequest(
            accountId: accountId, startDate: startDate, aspspName: aspspName
        )
        // 60 s like upstream; the session default (30 s) is short for slow banks.
        guard let response: EnableBankingTransactionsResponse = try await postBankSync(
            path: "/enablebanking/transactions", body: body, fileId: nil, timeout: 60
        ) else { return nil }
        guard let data = response.data else { throw ActualServerError.invalidResponse }
        return data
    }

    /// Whether the server has Enable Banking credentials, or nil when it has
    /// no `/enablebanking` routes (an Actual release that predates them).
    func enableBankingStatus() async throws -> Bool? {
        guard let response: BankSyncStatusResponse = try await postBankSync(
            path: "/enablebanking/status", body: EmptyBody(), fileId: nil
        ) else { return nil }
        // An answer without the flag isn't a missing route: calling it one
        // would tell the person to update a server that may be current.
        guard let configured = response.data?.configured else { throw ActualServerError.invalidResponse }
        return configured
    }

    /// The banks Enable Banking offers in a country (upper-case ISO code).
    func enableBankingBanks(country: String) async throws -> [EnableBankingBank] {
        guard let response: EnableBankingBanksResponse = try await postBankSync(
            path: "/enablebanking/aspsps", body: EnableBankingBanksRequest(country: country), fileId: nil
        ) else { throw ActualServerError.invalidResponse }
        if let message = response.data?.error {
            throw EnableBankingAuthError.bankListFailed(message)
        }
        return response.data?.banks ?? []
    }

    /// The address Enable Banking sends the person back to, which has to match
    /// the one whitelisted in the Enable Banking application. Built from the
    /// configured primary, not `serverURL`: after a failover `serverURL` may be
    /// the fallback address, which is not the whitelisted one.
    func enableBankingRedirectURL() -> URL? {
        configuredPrimaryURL?.appendingPathComponent("enablebanking/auth_callback")
    }

    func enableBankingStartAuthorization(
        bank: EnableBankingBank,
        psuType: String
    ) async throws -> EnableBankingAuthorization {
        guard let redirectURL = enableBankingRedirectURL() else { throw ActualServerError.invalidURL }
        // Enable Banking only redirects to https.
        guard redirectURL.scheme == "https" else { throw EnableBankingAuthError.insecureServer }

        // Upstream's loot-core only sends a validity inside this range.
        let validity = bank.maximumConsentValidity.flatMap { (1...315_360_000).contains($0) ? $0 : nil }
        let body = EnableBankingStartRequest(
            aspsp: .init(name: bank.name, country: bank.country),
            redirectUrl: redirectURL.absoluteString,
            psuType: psuType,
            maxConsentValidity: validity,
            // False on purpose: with true the server's finish page tries to open
            // `actualbudget://`, the official app's URL scheme. This app learns
            // the outcome from `poll-auth` instead.
            returnToApp: false
        )
        guard let response: EnableBankingAuthResponse = try await postBankSync(
            path: "/enablebanking/start-auth", body: body, fileId: nil
        ), let data = response.data else { throw ActualServerError.invalidResponse }
        if let reason = data.failureReason {
            throw EnableBankingAuthError.failed(reason)
        }
        guard let url = data.url, let state = data.state else { throw ActualServerError.invalidResponse }
        return EnableBankingAuthorization(url: url, state: state)
    }

    /// Waits for the person to finish at their bank: the server holds this
    /// request open for up to 300 s, so `timeout` has to stay under the
    /// session's 300 s resource cap. No failover: a poll that dies while iOS
    /// has the app suspended doesn't mean the server is unreachable, and the
    /// caller asks again by itself.
    func enableBankingPollAuthorization(
        state: String,
        timeout: TimeInterval
    ) async throws -> [EnableBankingRemoteAccount] {
        guard let response: EnableBankingAuthResponse = try await postBankSync(
            path: "/enablebanking/poll-auth", body: EnableBankingPollRequest(state: state),
            fileId: nil, timeout: timeout, allowsFailover: false
        ), let result = response.data else { throw ActualServerError.invalidResponse }
        if let reason = result.failureReason {
            throw result.error == "Polling timed out"
                ? EnableBankingAuthError.timedOut : EnableBankingAuthError.failed(reason)
        }
        return result.accounts ?? []
    }

    private struct EnableBankingBanksRequest: Encodable {
        let country: String
    }

    /// `data` is a bare array of banks or `{aspsps: [...]}`, or `{error}`.
    private struct EnableBankingBanksResponse: Decodable {
        let data: BanksData?

        struct BanksData: Decodable {
            let banks: [EnableBankingBank]?
            let error: String?

            init(from decoder: any Decoder) throws {
                if let array = try? [EnableBankingBank](from: decoder) {
                    banks = array
                    error = nil
                    return
                }
                let container = try decoder.container(keyedBy: CodingKeys.self)
                banks = try container.decodeIfPresent([EnableBankingBank].self, forKey: .aspsps)
                error = try? container.decodeIfPresent(String.self, forKey: .error)
            }

            private enum CodingKeys: String, CodingKey { case aspsps, error }
        }
    }

    private struct EnableBankingStartRequest: Encodable {
        let aspsp: Bank
        let redirectUrl: String
        let psuType: String
        let maxConsentValidity: Int?
        let returnToApp: Bool

        struct Bank: Encodable {
            let name: String
            let country: String
        }
    }

    private struct EnableBankingPollRequest: Encodable {
        let state: String
    }

    /// What `start-auth` and `poll-auth` answer: the first with where to send
    /// the person, the second with the accounts the bank released, and either
    /// with an error in place of those.
    private struct EnableBankingAuthResponse: Decodable {
        let data: AuthData?

        struct AuthData: Decodable {
            let url: URL?
            let state: String?
            let accounts: [EnableBankingRemoteAccount]?
            let error: String?
            let errorCode: String?
            let errorType: String?

            var failureReason: String? {
                error ?? errorType ?? errorCode
            }

            private enum CodingKeys: String, CodingKey {
                case url, state, accounts, error
                case errorCode = "error_code"
                case errorType = "error_type"
            }
        }
    }

    private struct EmptyBody: Encodable {}

    private struct EnableBankingTransactionsRequest: Encodable {
        let accountId: String
        let startDate: String
        let aspspName: String?
    }

    private struct EnableBankingTransactionsResponse: Decodable {
        let data: EnableBankingDownload?
    }

    private struct SimpleFINTransactionsRequest: Encodable {
        let accountId: [String]
        let startDate: [String]
    }

    private struct BankSyncStatusResponse: Decodable {
        let data: StatusData?
        struct StatusData: Decodable { let configured: Bool? }
    }

    private struct SimpleFINServerAccountsResponse: Decodable {
        let data: AccountsData?

        struct AccountsData: Decodable {
            let accounts: [SimpleFINAccount]?
            let failure: ServerBankSyncError?

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                accounts = try? container.decodeIfPresent([SimpleFINAccount].self, forKey: .accounts)
                let possibleFailure = try? ServerBankSyncError(from: decoder)
                failure = possibleFailure?.errorCode == nil ? nil : possibleFailure
            }

            private enum CodingKeys: String, CodingKey { case accounts }
        }
    }

    private struct SimpleFINTransactionsResponse: Decodable {
        let data: ServerBankSyncDownloads?
    }

    /// Shared plumbing for the bank-sync routes. Returns nil when the route
    /// isn't there; throws for everything else. `timeout` overrides the
    /// session default for slow upstream banks. `fileId` is the budget's cloud
    /// file id: since Actual 26.11 the server uses it to pick that budget's own
    /// SimpleFIN credentials over the global ones (upstream `app-simplefin.js`).
    private func postBankSync<Response: Decodable>(
        path: String,
        body: some Encodable,
        fileId: String?,
        timeout: TimeInterval? = nil,
        allowsFailover: Bool = true
    ) async throws -> Response? {
        guard let serverURL else { throw ActualServerError.invalidURL }
        guard let token else { throw ActualServerError.unauthorized }

        var request = makeRequest(serverURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        if let timeout {
            request.timeoutInterval = timeout
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.setValue(fileId, forHTTPHeaderField: "X-ACTUAL-FILE-ID")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await send(
            request,
            expectedStatusCodes: [200, 404, 405, 501],
            allowsFailover: allowsFailover
        )
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }
        // The server answers a session it doesn't know with 401.
        if [401, 403].contains(httpResponse.statusCode) {
            throw ActualServerError.unauthorized
        }
        // The route genuinely isn't served here — not a failure, just an older
        // server. 501 covers proxies that answer unimplemented paths that way.
        if [404, 405, 501].contains(httpResponse.statusCode) {
            return nil
        }
        guard httpResponse.statusCode == 200 else {
            throw ActualServerError.httpError(
                statusCode: httpResponse.statusCode, message: String(data: data, encoding: .utf8)
            )
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw ActualServerError.decodingError(error)
        }
    }

    // MARK: - Sync

    func postSync(_ requestData: Data) async throws -> Data {
        guard let serverURL else {
            throw ActualServerError.invalidURL
        }

        guard let token else {
            throw ActualServerError.unauthorized
        }

        let url = serverURL.appendingPathComponent("/sync/sync")
        var request = makeRequest(url)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: "X-ACTUAL-TOKEN")
        request.setValue("application/actual-sync", forHTTPHeaderField: "Content-Type")
        request.httpBody = requestData

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ActualServerError.invalidResponse
        }

        if httpResponse.statusCode == 403 {
            throw ActualServerError.unauthorized
        }

        guard httpResponse.statusCode == 200 else {
            let message = String(data: data, encoding: .utf8)
            throw ActualServerError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        return data
    }
}
