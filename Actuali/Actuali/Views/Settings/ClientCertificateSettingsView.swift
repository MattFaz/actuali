import SwiftUI
import UniformTypeIdentifiers

/// Imports, shows and removes the client certificate presented for mutual TLS.
/// A chosen file is only stored once its password imports it, and a wrong
/// password asks again for the same file rather than sending the user back
/// to the document picker.
struct ClientCertificateSettingsView: View {
    @Binding var certificate: ClientCertificate?
    @State private var showingImporter = false
    @State private var chosenFile: Data?
    @State private var askingForPassword = false
    @State private var passwordWasWrong = false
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
                chosenFile = try Data(contentsOf: url)
                passwordWasWrong = false
                askingForPassword = true
            } catch {
                importError = error.localizedDescription
            }
        }
        .alert(String(localized: "Certificate Password"), isPresented: $askingForPassword) {
            SecureField(String(localized: "Password"), text: $password)
                .accessibilityIdentifier("clientCertificate.password")
            Button(String(localized: "Import")) { importChosenFile() }
            Button(String(localized: "Cancel"), role: .cancel) {
                chosenFile = nil
                password = ""
            }
        } message: {
            Text(passwordPrompt)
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

    /// After a wrong password the same prompt comes back, saying why.
    private var passwordPrompt: String {
        passwordWasWrong
            ? ClientCertificateError.wrongPassword.localizedDescription
            : String(localized: "Enter the password the certificate file was exported with.")
    }

    private func importChosenFile() {
        guard let chosenFile else { return }
        defer { password = "" }
        do {
            certificate = try ClientCertificate(pkcs12: chosenFile, password: password)
            self.chosenFile = nil
        } catch .wrongPassword {
            passwordWasWrong = true
            // Ask again once this alert has finished closing; setting it
            // inside its own button action is undone by the dismissal.
            Task { askingForPassword = true }
        } catch {
            self.chosenFile = nil
            importError = error.localizedDescription
        }
    }
}
