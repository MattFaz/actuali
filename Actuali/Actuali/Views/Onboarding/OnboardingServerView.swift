import SwiftUI

/// Server sign-in for onboarding. Advanced options sit behind a disclosure so
/// the address and password come first; signing in swaps the stack for the
/// budget list (see `OnboardingView`).
struct OnboardingServerView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var password = ""
    @State private var showsAdvanced = false
    @State private var showingSupport = false
    @FocusState private var focusedField: Field?

    private enum Field {
        case address, password
    }

    /// Trailing values read as a settings form, but at accessibility sizes the
    /// field shares its row with a wrapped label and would cut the URL short.
    private var fieldAlignment: TextAlignment {
        dynamicTypeSize.isAccessibilitySize ? .leading : .trailing
    }

    /// Same rule as Connection & Data: before the probe, when password login
    /// is active, or when the first OpenID sign-in needs the server password.
    private var showsPasswordField: Bool {
        budgetStore.availableLoginMethods.isEmpty
            || budgetStore.passwordLoginActive
            || budgetStore.requiresServerPassword
    }

    private var passwordLabel: String {
        budgetStore.requiresServerPassword && !budgetStore.passwordLoginActive
            ? String(localized: "Server password (first sign-in)")
            : String(localized: "Password")
    }

    private var customHeaderCount: Int {
        budgetStore.customHeaders.filter {
            !$0.name.trimmingCharacters(in: .whitespaces).isEmpty
        }.count
    }

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Address")) {
                    TextField(
                        String(localized: "Address"),
                        text: $budgetStore.serverURL,
                        prompt: Text(verbatim: "https://actual.example.com")
                    )
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(fieldAlignment)
                    .focused($focusedField, equals: .address)
                    .submitLabel(showsPasswordField ? .next : .go)
                    .onSubmit {
                        if showsPasswordField {
                            focusedField = .password
                        } else {
                            connect()
                        }
                    }
                    .accessibilityIdentifier("onboarding.address")
                }

                if showsPasswordField {
                    LabeledContent(passwordLabel) {
                        SecureField(passwordLabel, text: $password, prompt: Text(String(localized: "Required")))
                            .textContentType(.password)
                            .multilineTextAlignment(fieldAlignment)
                            .focused($focusedField, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(connect)
                            .accessibilityIdentifier("onboarding.password")
                    }
                }
            } footer: {
                Text("The address you use to open Actual Budget in a browser.")
            }

            Section {
                DisclosureGroup(String(localized: "Advanced"), isExpanded: $showsAdvanced) {
                    LabeledContent(String(localized: "Fallback Address")) {
                        TextField(
                            String(localized: "Fallback Address"),
                            text: $budgetStore.fallbackServerURL,
                            prompt: Text("Optional")
                        )
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(fieldAlignment)
                        .accessibilityHint(String(localized: "Optional. Used when the primary server cannot be reached"))
                    }
                    NavigationLink(value: OnboardingStep.customHeaders) {
                        LabeledContent(
                            String(localized: "Custom HTTP headers"),
                            value: customHeaderCount > 0 ? "\(customHeaderCount)" : String(localized: "None")
                        )
                    }
                    NavigationLink(value: OnboardingStep.clientCertificate) {
                        LabeledContent(
                            String(localized: "Client certificate"),
                            value: budgetStore.clientCertificate?.name ?? String(localized: "None")
                        )
                    }
                }
                .accessibilityIdentifier("onboarding.advanced")
            } footer: {
                Text("Only needed for a second address, a proxy like Cloudflare Access, or a client certificate.")
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "Your Server"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Support"), systemImage: "questionmark.circle") {
                    showingSupport = true
                }
                .accessibilityIdentifier("onboarding.support")
            }
        }
        .onboardingBottomBar {
            VStack(spacing: 4) {
                Button(action: connect) {
                    Group {
                        if budgetStore.isLoading {
                            ProgressView()
                        } else {
                            Text("Connect")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .onboardingProminentButton()
                .disabled(!budgetStore.canConnect(password: password))
                .accessibilityIdentifier("onboarding.connect")

                if budgetStore.supportsOpenIDLogin {
                    Button(String(localized: "Sign in with OpenID")) {
                        Task {
                            await budgetStore.loginWithOpenID(
                                firstTimePassword: password.isEmpty ? nil : password
                            )
                        }
                    }
                    .controlSize(.large)
                    .disabled(
                        budgetStore.isLoading
                            || (budgetStore.requiresServerPassword && password.isEmpty)
                    )
                    .accessibilityIdentifier("onboarding.openID")
                }
            }
        }
        .sheet(isPresented: $showingSupport) {
            NavigationStack {
                SupportView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done")) { showingSupport = false }
                        }
                    }
            }
        }
        // Someone coming back with a proxy or certificate set up shouldn't
        // have to hunt for it.
        .onAppear {
            if !budgetStore.fallbackServerURL.isEmpty || customHeaderCount > 0
                || budgetStore.clientCertificate != nil {
                showsAdvanced = true
            }
        }
        // Discover login methods once the address is known, so OpenID shows
        // before any password attempt. Wait for the field to lose focus: the
        // probe carries the custom headers, which can hold a proxy service
        // token, so it must not reach a half-typed host.
        .task(id: focusedField == .address ? nil : budgetStore.serverURL) {
            guard focusedField != .address, !budgetStore.serverURL.isEmpty else { return }
            await budgetStore.discoverLoginMethods()
        }
    }

    private func connect() {
        guard budgetStore.canConnect(password: password) else { return }
        focusedField = nil
        Task { await budgetStore.connectAndSignIn(password: password) }
    }
}
