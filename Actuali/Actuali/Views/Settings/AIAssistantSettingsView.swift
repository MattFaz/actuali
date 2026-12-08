import SwiftUI

/// Bring-your-own-key setup for the AI features: which provider reads receipt
/// photos, and what that has cost this month.
struct AIAssistantSettingsView: View {
    private let settings = LLMSettings()

    @State private var provider = LLMSettings().provider
    @State private var apiKey = ""
    /// Bumped when a sharing switch changes, since the switches read
    /// straight from settings.
    @State private var sharingRevision = 0
    @State private var keySaveFailed = false
    @State private var check = ConnectionCheck.idle

    /// The selected provider's usage; each provider keeps its own.
    private var usageLog: LLMUsageLog {
        LLMUsageLog(provider: provider)
    }

    private enum ConnectionCheck: Equatable {
        case idle
        case running
        case passed
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Provider"), selection: $provider) {
                    ForEach(LLMProvider.allCases) { provider in
                        Text(verbatim: provider.displayName).tag(provider)
                    }
                }
                .accessibilityIdentifier("aiAssistant.provider")
                SecureField(String(localized: "API Key"), text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("aiAssistant.apiKey")
                LabeledContent(String(localized: "Model")) {
                    Text(verbatim: provider.modelNames)
                }
                .accessibilityIdentifier("aiAssistant.model")
                LabeledContent(
                    String(localized: "Estimated cost per photo"),
                    value: Self.dollars(usageLog.estimatedCostPerImage())
                )
            } footer: {
                Text(keySaveFailed
                    ? String(localized: "Couldn't save the API key.")
                    : String(localized: "Requests go to this provider with your own API key. Nothing is sent until you pick photos."))
            }

            // One section per AI feature: what it always sends, and a switch
            // for each thing the user may keep back.
            ForEach(AIFeature.allCases) { feature in
                Section {
                    ForEach(feature.required, id: \.self) { data in
                        LabeledContent(data.title, value: String(localized: "Always"))
                    }
                    ForEach(feature.optional, id: \.self) { data in
                        Toggle(data.title, isOn: shares(data, for: feature))
                            .accessibilityIdentifier("aiAssistant.share.\(feature.rawValue).\(data.rawValue)")
                    }
                } header: {
                    Text(verbatim: feature.title)
                } footer: {
                    Text(verbatim: feature.note)
                }
            }

            Section {
                Button(String(localized: "Test Connection")) {
                    Task { await testConnection() }
                }
                .disabled(check == .running)
                .accessibilityIdentifier("aiAssistant.testConnection")
            } footer: {
                switch check {
                case .idle: EmptyView()
                case .running: ProgressView()
                case .passed:
                    Label(String(localized: "Connected. The key works."), systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            Section {
                let month = usageLog.month()
                LabeledContent(String(localized: "Photos"), value: month.images.formatted())
                LabeledContent(
                    String(localized: "Tokens"),
                    value: (month.inputTokens + month.outputTokens).formatted()
                )
            } header: {
                Text(String(localized: "This Month"))
            } footer: {
                Text(String(localized: "Costs shown here are estimates. Your provider bills you directly, so check its dashboard for what you actually spend."))
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "AI Assistant"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: provider) {
            check = .idle
            settings.provider = provider
            load()
        }
        .onChange(of: apiKey) {
            check = .idle
            do {
                try settings.setAPIKey(apiKey, for: provider)
                keySaveFailed = false
            } catch {
                keySaveFailed = true
            }
        }
    }

    private func shares(_ data: AIData, for feature: AIFeature) -> Binding<Bool> {
        Binding {
            // Read so the switch redraws after a change.
            _ = sharingRevision
            return settings.access(for: feature).allows(data)
        } set: {
            settings.setShared($0, data, for: feature)
            sharingRevision += 1
        }
    }

    /// Asks the provider whether the key as saved is usable. No
    /// photo is sent and no tokens are spent.
    private func testConnection() async {
        check = .running
        do {
            try await settings.makeAnalyzer().checkAccess()
            check = .passed
        } catch {
            check = .failed(error.localizedDescription)
        }
    }

    private func load() {
        apiKey = settings.apiKey(for: provider)
    }

    /// A US dollar amount with enough decimals for a fraction of a cent, which
    /// is what a single photo costs on the cheaper models.
    nonisolated static func dollars(_ amount: Double, locale: Locale = .current) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2...4)).locale(locale))
    }
}

#Preview {
    NavigationStack {
        AIAssistantSettingsView()
    }
}
