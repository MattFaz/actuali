import Foundation
import Synchronization
import Testing
@testable import Actuali

/// The fixtures are a test-only client certificate ("Actuali Test Client",
/// valid to 2126) from a throwaway CA, all exported with the password
/// "actuali": `client-certificate` as OpenSSL 3+ writes it by default (AES),
/// `-legacy` with the older 3DES algorithms, `-leaf-only` without the CA
/// (OpenSSL `-legacy`), and `-no-key` without its private key.
enum ClientCertificateFixture {
    private final class BundleToken {}

    static func data(_ name: String = "client-certificate") throws -> Data {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "p12"))
        return try Data(contentsOf: url)
    }

    static func certificate(_ name: String = "client-certificate") throws -> ClientCertificate {
        try ClientCertificate(pkcs12: data(name), password: "actuali")
    }
}

struct ClientCertificateTests {
    @Test(arguments: ["client-certificate", "client-certificate-legacy"])
    func importsIdentityAndReadsItsDetails(fixtureName: String) throws {
        let certificate = try ClientCertificateFixture.certificate(fixtureName)

        #expect(certificate.name == "Actuali Test Client")
        let expiresAt = try #require(certificate.expiresAt)
        #expect(Calendar(identifier: .gregorian).component(.year, from: expiresAt) >= 2125)
    }

    @Test func credentialPresentsIdentityWithItsIssuerButNotItself() throws {
        let credential = try ClientCertificateFixture.certificate().credential()

        #expect(credential.identity != nil)
        // Never cached in the shared storage, where it could outlive removal.
        #expect(credential.persistence == URLCredential.Persistence.none)
        // The chain holds only the CA: URLCredential adds the identity's own
        // certificate, and sending it twice upsets some TLS stacks.
        #expect(credential.certificates.count == 1)
    }

    @Test func credentialPresentsIdentityWithoutIntermediates() throws {
        let credential = try ClientCertificateFixture.certificate("client-certificate-leaf-only").credential()

        #expect(credential.identity != nil)
        #expect(credential.certificates.isEmpty)
    }

    @Test func wrongPasswordIsReportedAsSuch() throws {
        let data = try ClientCertificateFixture.data()
        #expect(throws: ClientCertificateError.wrongPassword) {
            try ClientCertificate(pkcs12: data, password: "not-the-password")
        }
    }

    @Test func fileWithoutPrivateKeyIsRejected() {
        #expect(throws: ClientCertificateError.noPrivateKey) {
            try ClientCertificateFixture.certificate("client-certificate-no-key")
        }
    }

    @Test func nonCertificateFileIsRejected() {
        #expect(throws: ClientCertificateError.unreadable) {
            try ClientCertificate(pkcs12: Data("-----BEGIN NOTHING-----".utf8), password: "actuali")
        }
    }

    /// The Keychain copy is JSON; what comes back must still present the same identity.
    @Test func survivesPersistenceRoundTrip() throws {
        let certificate = try ClientCertificateFixture.certificate()

        let restored = try JSONDecoder().decode(ClientCertificate.self, from: JSONEncoder().encode(certificate))

        #expect(restored == certificate)
        #expect(try restored.credential().identity != nil)
    }

    // MARK: - Challenge handling

    private final class IgnoringSender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    /// How `delegate` answers a challenge of `authenticationMethod`.
    private func respond(
        _ delegate: ClientCertificateDelegate,
        to authenticationMethod: String,
        host: String = "budget.example.com",
        port: Int = 443,
        requestURL: String = "https://budget.example.com"
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let challenge = URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(
                host: host,
                port: port,
                protocol: NSURLProtectionSpaceHTTPS,
                realm: nil,
                authenticationMethod: authenticationMethod
            ),
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: IgnoringSender()
        )
        return await delegate.urlSession(
            .shared,
            task: URLSession.shared.dataTask(with: URL(string: requestURL)!),
            didReceive: challenge
        )
    }

    /// With a certificate the client-certificate challenge gets it; without
    /// one it is left to the system, exactly as before this feature existed.
    @Test(arguments: [true, false])
    func answersClientCertificateChallenge(hasCertificate: Bool) async throws {
        let credential = try hasCertificate ? ClientCertificateFixture.certificate().credential() : nil

        let (disposition, answered) = await respond(
            ClientCertificateDelegate(credential: credential),
            to: NSURLAuthenticationMethodClientCertificate
        )

        #expect(disposition == (hasCertificate ? .useCredential : .performDefaultHandling))
        #expect(answered === credential)
    }

    @Test(arguments: [
        ("https://budget.example.com", "login.example.com", 443, false),
        ("https://budget.example.com", "budget.example.com", 8443, false),
        ("http://budget.example.com", "budget.example.com", 443, false),
        ("https://BUDGET.example.com:8443", "budget.example.com", 8443, true),
    ])
    func limitsIdentityToOriginalOrigin(requestURL: String, host: String, port: Int, allowed: Bool) async throws {
        let credential = try ClientCertificateFixture.certificate().credential()
        let delegate = ClientCertificateDelegate(credential: credential)
        let (disposition, answer) = await respond(
            delegate, to: NSURLAuthenticationMethodClientCertificate,
            host: host, port: port, requestURL: requestURL
        )

        #expect(disposition == (allowed ? .useCredential : .performDefaultHandling))
        #expect(answer === (allowed ? credential : nil))
        #expect(delegate.explaining(URLError(.networkConnectionLost)).code == (allowed ? .clientCertificateRejected : .networkConnectionLost))
    }

    /// Adding a certificate must never change how the server itself is verified.
    @Test(arguments: [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodHTTPBasic])
    func leavesOtherChallengesToTheSystem(authenticationMethod: String) async throws {
        let delegate = try ClientCertificateDelegate(credential: ClientCertificateFixture.certificate().credential())

        let (disposition, answered) = await respond(delegate, to: authenticationMethod)

        #expect(disposition == .performDefaultHandling)
        #expect(answered == nil)
    }

    // MARK: - Explaining failures

    /// What a request through a delegate would fail with, after the server
    /// optionally asked for a certificate and the connection then failed with `code`.
    private func failure(
        _ code: URLError.Code,
        credential: URLCredential?,
        askedForCertificate: Bool
    ) async -> URLError.Code {
        let delegate = ClientCertificateDelegate(credential: credential)
        if askedForCertificate {
            _ = await respond(delegate, to: NSURLAuthenticationMethodClientCertificate)
        }
        return delegate.explaining(URLError(code)).code
    }

    /// Caddy, Traefik and the like reject during the handshake, which iOS
    /// reports as a dropped connection.
    @Test(arguments: [URLError.Code.networkConnectionLost, .secureConnectionFailed])
    func handshakeRejectionAfterAskingIsACertificateError(code: URLError.Code) async throws {
        let credential = try ClientCertificateFixture.certificate().credential()

        #expect(await failure(code, credential: nil, askedForCertificate: true) == .clientCertificateRequired)
        #expect(await failure(code, credential: credential, askedForCertificate: true) == .clientCertificateRejected)
    }

    @Test func failuresUnrelatedToTheCertificateAreLeftAlone() async throws {
        let credential = try ClientCertificateFixture.certificate().credential()

        // Never asked: a dropped connection is just that.
        #expect(await failure(.networkConnectionLost, credential: credential, askedForCertificate: false) == .networkConnectionLost)
        // Asked, but the failure isn't how TLS rejections surface.
        #expect(await failure(.timedOut, credential: credential, askedForCertificate: true) == .timedOut)
        #expect(await failure(.cannotFindHost, credential: nil, askedForCertificate: true) == .cannotFindHost)
    }

    // MARK: - Changing certificate

    /// A certificate change swaps in a new URLSession (so no TLS session made
    /// with the old identity is resumed); it must carry over the configured
    /// transport, timeouts and headers rather than fall back to defaults.
    @Test func changingCertificateKeepsTheSessionConfiguration() async throws {
        let requests = Mutex(0)
        let client = ActualServerClient(session: StubTransport.session { _ in
            requests.withLock { $0 += 1 }
            return .init(contentType: "application/json", body: Data(#"{"status":"ok","data":{"token":"t"}}"#.utf8))
        })
        try await client.configure(serverURL: "https://budget.example.com")

        try await client.setClientCertificate(ClientCertificateFixture.certificate())
        #expect(try await client.login(password: "hunter2") == "t")
        await client.setClientCertificate(nil)
        #expect(try await client.login(password: "hunter2") == "t")

        #expect(requests.withLock { $0 } == 2)
    }
}
