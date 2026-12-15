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
                    .submitLabel(budgetStore.asksForPassword ? .next : .done)
                    // Not straight into OpenID: it signs in where the last
                    // probe pointed, and leaving the field probes this address.
                    .onSubmit {
                        focusedField = budgetStore.asksForPassword ? .password : nil
                    }
                    .accessibilityIdentifier("onboarding.address")
                }

                if budgetStore.asksForPassword {
                    let label = budgetStore.passwordFieldLabel
                    LabeledContent(label) {
                        SecureField(label, text: $password, prompt: Text(String(localized: "Required")))
                            .textContentType(.password)
                            .multilineTextAlignment(fieldAlignment)
                            .focused($focusedField, equals: .password)
                            .submitLabel(.go)
                            .onSubmit(signIn)
                            .accessibilityIdentifier("onboarding.password")
                    }
                }
            } footer: {
                Text("The address you use to open Actual Budget in a browser.")
            }

            Section {
                DisclosureGroup(String(localized: "Advanced"), isExpanded: $showsAdvanced) {
                    LabeledContent(String(localized: "Fallback address")) {
                        TextField(
                            String(localized: "Fallback address"),
                            text: $budgetStore.fallbackServerURL,
                            prompt: Text("Optional")
                        )
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(fieldAlignment)
                        .accessibilityHint(String(localized: "Optional. Used when the primary server cannot be reached"))
                        .accessibilityIdentifier("onboarding.fallbackAddress")
                    }
                    // Like Connection & Data, an unset row shows no value.
                    NavigationLink(value: OnboardingStep.customHeaders) {
                        LabeledContent(String(localized: "Custom HTTP headers")) {
                            let count = budgetStore.configuredCustomHeaderCount
                            if count > 0 {
                                Text(count, format: .number)
                            }
                        }
                    }
                    .accessibilityIdentifier("onboarding.customHeaders")
                    NavigationLink(value: OnboardingStep.clientCertificate) {
                        LabeledContent(String(localized: "Client certificate")) {
                            if let name = budgetStore.clientCertificate?.name {
                                Text(name)
                            }
                        }
                    }
                    .accessibilityIdentifier("onboarding.clientCertificate")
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
                // On an OpenID server Connect could only probe again, so the
                // OpenID button takes its place.
                if budgetStore.signsInWithOpenID {
                    Button(action: signIn) {
                        busyLabel(String(localized: "Sign in with OpenID"))
                    }
                    .onboardingProminentButton()
                    .disabled(!canSignInWithOpenID)
                    .accessibilityIdentifier("onboarding.openID")
                } else {
                    Button(action: signIn) {
                        busyLabel(String(localized: "Connect"))
                    }
                    .onboardingProminentButton()
                    .disabled(!budgetStore.canConnect(password: password))
                    .accessibilityIdentifier("onboarding.connect")

                    if budgetStore.supportsOpenIDLogin {
                        Button(String(localized: "Sign in with OpenID"), action: signInWithOpenID)
                            .controlSize(.large)
                            .disabled(!canSignInWithOpenID)
                            .accessibilityIdentifier("onboarding.openID")
                    }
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
            if !budgetStore.fallbackServerURL.isEmpty || budgetStore.configuredCustomHeaderCount > 0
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

    private var canSignInWithOpenID: Bool {
        !budgetStore.isLoading && !(budgetStore.requiresServerPassword && password.isEmpty)
    }

    /// The prominent button's label, swapped for a spinner while busy. The
    /// spinner keeps the button's name, so VoiceOver still says what it is.
    private func busyLabel(_ title: String) -> some View {
        Group {
            if budgetStore.isLoading {
                ProgressView()
            } else {
                Text(title)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel(title)
    }

    /// What the prominent button and the password field's Go do.
    private func signIn() {
        if budgetStore.signsInWithOpenID {
            signInWithOpenID()
        } else {
            guard budgetStore.canConnect(password: password) else { return }
            focusedField = nil
            Task { await budgetStore.connectAndSignIn(password: password) }
        }
    }

    private func signInWithOpenID() {
        guard canSignInWithOpenID else { return }
        focusedField = nil
        Task {
            await budgetStore.loginWithOpenID(firstTimePassword: password.isEmpty ? nil : password)
        }
    }
}
