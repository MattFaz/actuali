import SwiftUI
import UniformTypeIdentifiers

/// Imports, shows and removes the client certificate presented for mutual TLS.
/// A chosen file is only stored once its password imports it, and a wrong
/// password asks again for the same file rather than sending the user back
/// to the document picker.
struct ClientCertificateSettingsView: View {
    @ObservedObject var budgetStore: BudgetStore
    @State private var showingImporter = false
    @State private var chosenFile: Data?
    @State private var askingForPassword = false
    @State private var passwordWasWrong = false
    @State private var password = ""
    @State private var certificateError: String?
    @State private var showingRemoveConfirm = false

    var body: some View {
        Form {
            Section {
                if let certificate = budgetStore.clientCertificate {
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
                certificateError = error.localizedDescription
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
            String(localized: "Error"),
            isPresented: Binding(
                get: { certificateError != nil },
                set: {
                    if !$0 {
                        certificateError = nil
                    }
                }
            )
        ) {
            Button(String(localized: "OK")) {}
        } message: {
            Text(certificateError ?? "")
        }
        .confirmationDialog(
            String(localized: "Remove client certificate?"),
            isPresented: $showingRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove Certificate"), role: .destructive) {
                save(nil)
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

    private func save(_ certificate: ClientCertificate?) {
        do {
            try budgetStore.setClientCertificate(certificate)
        } catch {
            certificateError = String(localized: "Couldn't save the client certificate changes to the Keychain.")
        }
    }

    private func importChosenFile() {
        guard let chosenFile else { return }
        defer { password = "" }
        do {
            try save(ClientCertificate(pkcs12: chosenFile, password: password))
            self.chosenFile = nil
        } catch .wrongPassword {
            passwordWasWrong = true
            // Ask again once this alert has finished closing; setting it
            // inside its own button action is undone by the dismissal.
            Task { askingForPassword = true }
        } catch {
            self.chosenFile = nil
            certificateError = error.localizedDescription
        }
    }
}
