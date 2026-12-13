import SwiftUI
import UniformTypeIdentifiers

/// Imports, shows and removes the client certificate presented for mutual TLS.
/// A chosen file is only stored once its password imports it, so a typo never
/// replaces a working certificate.
struct ClientCertificateSettingsView: View {
    @Binding var certificate: ClientCertificate?
    @State private var showingImporter = false
    @State private var pendingFile: Data?
    @State private var password = ""
    @State private var importError: String?
    @State private var showingRemoveConfirm = false

    var body: some View {
        Form {
            Section {
                if let certificate {
                    LabeledContent(String(localized: "Name"), value: certificate.name)
                    if let expiresAt = certificate.expiresAt {
                        LabeledContent(
                            expiresAt < .now ? String(localized: "Expired") : String(localized: "Expires"),
                            value: expiresAt.formatted(date: .abbreviated, time: .omitted)
                        )
                    }
                    Button(String(localized: "Remove Certificate"), role: .destructive) {
                        showingRemoveConfirm = true
                    }
                    .accessibilityIdentifier("clientCertificate.remove")
                } else {
                    Button(String(localized: "Import Certificate")) { showingImporter = true }
                        .accessibilityIdentifier("clientCertificate.import")
                }
            } footer: {
                Text(String(localized: "For servers behind a proxy that requires mutual TLS. Choose a .p12 or .pfx file that contains your certificate and its private key. Actuali presents it whenever your server asks for one."))
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "Client certificate"))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pkcs12]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                pendingFile = try Data(contentsOf: url)
            } catch {
                importError = error.localizedDescription
            }
        }
        .alert(
            String(localized: "Certificate Password"),
            isPresented: Binding(
                get: { pendingFile != nil },
                set: {
                    if !$0 {
                        pendingFile = nil
                    }
                }
            )
        ) {
            SecureField(String(localized: "Password"), text: $password)
                .accessibilityIdentifier("clientCertificate.password")
            Button(String(localized: "Import")) { importPendingFile() }
            Button(String(localized: "Cancel"), role: .cancel) { password = "" }
        } message: {
            Text(String(localized: "Enter the password the certificate file was exported with."))
        }
        .alert(
            String(localized: "Couldn't Import Certificate"),
            isPresented: Binding(
                get: { importError != nil },
                set: {
                    if !$0 {
                        importError = nil
                    }
                }
            )
        ) {
            Button(String(localized: "OK")) {}
        } message: {
            Text(importError ?? "")
        }
        .confirmationDialog(
            String(localized: "Remove client certificate?"),
            isPresented: $showingRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove Certificate"), role: .destructive) {
                certificate = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "A server that requires it will refuse to connect until you import a certificate again."))
        }
    }

    private func importPendingFile() {
        guard let pendingFile else { return }
        defer { password = "" }
        do {
            certificate = try ClientCertificate(pkcs12: pendingFile, password: password)
        } catch {
            importError = error.localizedDescription
        }
    }
}
