import Foundation
import Testing
@testable import Actuali

/// A user whose server is unreachable only ever sees the message these tests
/// pin down, so each case asserts the wording actually names the cause and
/// points somewhere they can act on it.
struct ServerConnectionErrorTests {
    private static let helpLink = "actuali.mfazz.com/support"

    /// Drives a real `login` through a transport that answers with `handler`,
    /// and returns the error the app would see.
    private func loginFailure(_ handler: @escaping StubTransport.Handler) async -> (any Error)? {
        let client = ActualServerClient(session: StubTransport.session(handler))

        do {
            try await client.configure(serverURL: "https://budget.example.com")
            _ = try await client.login(password: "hunter2")
            Issue.record("Expected login to throw")
            return nil
        } catch {
            return error
        }
    }

    private func loginFailure(_ code: URLError.Code) async -> (any Error)? {
        await loginFailure { _ in throw URLError(code) }
    }

    /// The message the app would show for a login that fails with `code`.
    private func loginFailureMessage(_ code: URLError.Code) async -> String {
        await loginFailure(code)?.localizedDescription ?? ""
    }

    @Test func untrustedCertificateNamesTheCertificateAndLinksToHelp() async {
        let message = await loginFailureMessage(.secureConnectionFailed)
        #expect(message.localizedCaseInsensitiveContains("certificate"))
        #expect(message.contains(Self.helpLink))
    }

    @Test(arguments: [
        (URLError.Code.clientCertificateRequired, "asks for a client certificate"),
        (.clientCertificateRejected, "didn't accept your client certificate"),
    ])
    func clientCertificateFailurePointsToTheSetting(code: URLError.Code, expected: String) async {
        let message = await loginFailureMessage(code)
        #expect(message.localizedCaseInsensitiveContains(expected))
        #expect(message.contains(Self.helpLink))
    }

    /// The error alert only gets the message, and offers the certificate
    /// setting for exactly these two.
    @Test func recognizesClientCertificateMessages() async {
        #expect(await ActualServerError.isClientCertificateFailure(loginFailureMessage(.clientCertificateRequired)))
        #expect(await ActualServerError.isClientCertificateFailure(loginFailureMessage(.clientCertificateRejected)))
        #expect(await !ActualServerError.isClientCertificateFailure(loginFailureMessage(.secureConnectionFailed)))
        #expect(!ActualServerError.isClientCertificateFailure(ActualServerError.unauthorized.localizedDescription))
    }

    /// A failed sync shows the error's own description in Connection & Data,
    /// which offers the setting there.
    @Test func recognizesClientCertificateMessagesFromSync() {
        for code in [URLError.Code.clientCertificateRequired, .clientCertificateRejected] {
            let message = ActualServerError.networkError(URLError(code)).localizedDescription
            #expect(ActualServerError.isClientCertificateFailure(message))
        }
    }

    /// Some screens wrap the message ("Failed to refresh data: %@"); the alert
    /// must still offer the setting there.
    @Test func recognizesClientCertificateMessagesInsideAWrapper() async {
        let message = await loginFailureMessage(.clientCertificateRejected)
        let wrapped = String(format: String(localized: "Failed to refresh data: %@"), message)

        #expect(ActualServerError.isClientCertificateFailure(wrapped))
    }

    /// nginx's own wording for its two client-certificate failures, which it
    /// sends as an HTTP 400 page after completing the handshake.
    @Test(arguments: [
        ("No required SSL certificate was sent", "asks for a client certificate"),
        ("The SSL certificate error", "didn't accept your client certificate"),
    ])
    func nginxCertificatePageIsNotReportedAsWrongPassword(title: String, expected: String) async {
        let page = "<html>\r\n<head><title>400 \(title)</title></head>\r\n<body>\r\n<center><h1>400 Bad Request</h1></center>\r\n<center>\(title)</center>\r\n<hr><center>nginx</center>\r\n</body>\r\n</html>\r\n"
        let message = await loginFailure { _ in
            .init(status: 400, contentType: "text/html", body: Data(page.utf8))
        }?.localizedDescription ?? ""

        #expect(message.localizedCaseInsensitiveContains(expected))
        #expect(message.contains(Self.helpLink))
    }

    /// Actual itself answers a wrong password with 400 too; that must still say so.
    @Test func actualsOwnBadRequestIsStillAWrongPassword() async {
        let error = await loginFailure { _ in
            .init(status: 400, contentType: "application/json", body: Data(#"{"status":"error","reason":"invalid-password"}"#.utf8))
        }

        guard case .unauthorized = error as? ActualServerError else {
            Issue.record("Expected .unauthorized, got \(String(describing: error))")
            return
        }
    }

    @Test func expiredCertificateSaysItExpired() async {
        let message = await loginFailureMessage(.serverCertificateHasBadDate)
        #expect(message.localizedCaseInsensitiveContains("expired"))
        #expect(message.contains(Self.helpLink))
    }

    @Test func plainHTTPTellsTheUserToUseHTTPS() async {
        let message = await loginFailureMessage(.appTransportSecurityRequiresSecureConnection)
        #expect(message.contains("https://"))
    }

    @Test func unreachableHostMentionsTheLocalNetwork() async {
        let message = await loginFailureMessage(.cannotConnectToHost)
        #expect(message.localizedCaseInsensitiveContains("network"))
        #expect(message.contains(Self.helpLink))
    }

    @Test func missingHostAsksTheUserToCheckTheURL() async {
        let message = await loginFailureMessage(.cannotFindHost)
        #expect(message.localizedCaseInsensitiveContains("address"))
        #expect(message.contains(Self.helpLink))
        // Guards against matching "URL" inside a leaked "NSURLErrorDomain".
        #expect(!message.contains("NSURLErrorDomain"))
    }

    @Test func offlineDeviceBlamesTheInternetConnectionNotTheServerAndHintsLocalNetworkAccess() async {
        let message = await loginFailureMessage(.notConnectedToInternet)
        #expect(message.localizedCaseInsensitiveContains("internet"))
        #expect(message.localizedCaseInsensitiveContains("local network"))
    }

    /// Codes we don't map by hand still get the "couldn't connect" framing and
    /// the help link rather than a bare system string.
    @Test func unrecognisedTransportFailureStillOffersHelp() async {
        let message = await loginFailureMessage(.unknown)
        #expect(message.localizedCaseInsensitiveContains("connect"))
        #expect(message.contains(Self.helpLink))
    }

    /// Cancellation is ordinary control flow — a superseded refresh, a screen
    /// the user left — so it must reach callers untouched rather than being
    /// dressed up as a connection failure the user should worry about.
    @Test func cancellationIsNotReportedAsAConnectionFailure() async {
        let error = await loginFailure(.cancelled)
        #expect(!(error is ActualServerError))
        #expect((error as? URLError)?.code == .cancelled)
    }

    /// Server-side rejections must keep their existing wording — the friendly
    /// transport messages only apply to connection failures.
    @Test func httpErrorsKeepTheirExistingMessage() {
        let error = ActualServerError.httpError(statusCode: 403, message: "Forbidden")
        #expect(error.localizedDescription == "HTTP error 403: Forbidden")
    }

    /// Local servers need this purpose string so iOS can ask for local network access.
    @Test func localNetworkUsageDescriptionIsPresent() {
        let text = Bundle.main.object(
            forInfoDictionaryKey: "NSLocalNetworkUsageDescription"
        ) as? String
        #expect(text?.isEmpty == false)
    }
}
