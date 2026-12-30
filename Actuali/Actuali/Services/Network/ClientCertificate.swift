import Foundation
import Security
import Synchronization

/// A client certificate presented when the server, or a reverse proxy in front
/// of it, asks for one (mutual TLS).
///
/// Kept as the imported PKCS #12 file and its password rather than as a
/// Keychain identity: one Keychain item instead of a certificate and a private
/// key whose lifetimes would have to be kept in step, and re-importing it when
/// the client is configured is cheap. `name` and `expiresAt` are read once at
/// import so the settings screen never has to decrypt the file to draw itself.
struct ClientCertificate: Codable, Equatable, Sendable {
    let pkcs12: Data
    let password: String
    let name: String
    let expiresAt: Date?

    /// Validates the file by importing it, so a wrong password or a file
    /// without a private key is reported when it's chosen, not on the next
    /// connection attempt.
    init(pkcs12: Data, password: String) throws(ClientCertificateError) {
        let identity = try Self.importIdentity(pkcs12, password: password)
        self.pkcs12 = pkcs12
        self.password = password
        name = SecCertificateCopySubjectSummary(identity.certificate) as String? ?? ""
        expiresAt = SecCertificateCopyNotValidAfterDate(identity.certificate) as Date?
    }

    /// The identity and its intermediates, as URLSession presents them. Not
    /// persisted: the delegate answers every challenge itself, and a copy in
    /// the shared credential storage could outlive a removed certificate.
    func credential() throws(ClientCertificateError) -> URLCredential {
        let identity = try Self.importIdentity(pkcs12, password: password)
        return URLCredential(
            identity: identity.identity,
            // URLCredential expects nil when the file only contains the leaf.
            certificates: identity.intermediates.isEmpty ? nil : identity.intermediates,
            persistence: .none
        )
    }

    private static func importIdentity(
        _ pkcs12: Data,
        password: String
    ) throws(ClientCertificateError) -> (identity: SecIdentity, certificate: SecCertificate, intermediates: [SecCertificate]) {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        switch SecPKCS12Import(pkcs12 as CFData, options, &items) {
        case errSecSuccess:
            break
        case errSecAuthFailed, errSecPkcs12VerifyFailure:
            throw .wrongPassword
        default:
            throw .unreadable
        }
        guard let entry = (items as? [[String: Any]])?.first,
              let identityRef = entry[kSecImportItemIdentity as String],
              CFGetTypeID(identityRef as CFTypeRef) == SecIdentityGetTypeID() else {
            throw .noPrivateKey
        }
        // Checked by type ID just above: a conditional cast to a CF type
        // always succeeds, so it can't do that check itself.
        let identity = identityRef as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw .unreadable
        }
        // URLCredential wants the chain *without* the identity's own
        // certificate, which SecPKCS12Import includes.
        let chain = entry[kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        return (identity, certificate, chain.filter { $0 != certificate })
    }
}

enum ClientCertificateError: LocalizedError, Equatable {
    case wrongPassword
    case unreadable
    case noPrivateKey

    var errorDescription: String? {
        switch self {
        case .wrongPassword:
            String(localized: "The password for this certificate file is incorrect.")
        case .unreadable:
            String(localized: "This file isn't a certificate Actuali can read. Choose a .p12 or .pfx file. If you made it with OpenSSL 3 or later and it still won't import, export it again with the -legacy option.")
        case .noPrivateKey:
            String(localized: "This file doesn't contain a private key. Export the certificate together with its private key, then import it again.")
        }
    }
}

/// Answers a request for a client certificate with the user's identity, if
/// there is one. Every other challenge, server trust included, gets the
/// system's default handling, so adding a certificate never loosens how the
/// server itself is verified.
///
/// One per request, passed as its task delegate: with no session delegate,
/// URLSession hands the session-level client-certificate challenge to the
/// task's delegate. It also remembers whether that challenge came, because a
/// proxy that refuses the certificate (or its absence) mid-handshake — Caddy,
/// Traefik, HAProxy, Apache — only shows up as a dropped connection.
final class ClientCertificateDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let credential: URLCredential?
    private let askedForCertificate = Mutex(false)

    init(credential: URLCredential?) {
        self.credential = credential
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // A redirect can challenge the same task from a different origin.
        // Only the server we addressed may receive the client identity.
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              let origin = task.originalRequest?.url,
              origin.scheme?.lowercased() == "https",
              origin.host?.lowercased() == space.host.lowercased(),
              (origin.port ?? 443) == space.port else {
            return (.performDefaultHandling, nil)
        }
        askedForCertificate.withLock { $0 = true }
        guard let credential else { return (.performDefaultHandling, nil) }
        return (.useCredential, credential)
    }

    /// The certificate error a failed request really was, when the server had
    /// asked for a certificate and the connection then failed in a way TLS
    /// rejections surface as; otherwise `error` unchanged.
    func explaining(_ error: URLError) -> URLError {
        guard askedForCertificate.withLock({ $0 }),
              [.networkConnectionLost, .secureConnectionFailed].contains(error.code) else {
            return error
        }
        return URLError(credential == nil ? .clientCertificateRequired : .clientCertificateRejected)
    }
}
