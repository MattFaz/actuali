import SwiftUI

/// The switch for the AI features and, once it is on, their provider setup:
/// which provider reads receipt photos, and what that has cost this month.
struct AIAssistantSettingsView: View {
    private let settings = LLMSettings()

    @AppStorage(LLMSettings.enabledKey) private var isEnabled = false
    /// Nil until the user picks one: there is no default.
    @State private var provider = LLMSettings().provider
    @State private var apiKey = ""
    @State private var customURL = LLMSettings().customURL
    @State private var modelName = ""
    @State private var keySaveFailed = false
    @State private var check = ConnectionCheck.idle
    @State private var checkTask: Task<Void, Never>?

    private enum ConnectionCheck: Equatable {
        case idle
        case running
        case passed
        case failed(String)
    }

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "AI Assistant"), isOn: $isEnabled)
                    .accessibilityIdentifier("aiAssistant.enabled")
            } footer: {
                Text(String(localized: "The AI Assistant is optional. Nothing is sent until you choose a provider and use a feature."))
            }
            if isEnabled {
                providerSection
                if let provider {
                    featuresSection(for: provider)
                    if !provider.isOnDevice {
                        connectionSections
                    }
                }
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "AI Assistant"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: isEnabled) {
            checkTask?.cancel()
            check = .idle
        }
        .onChange(of: provider) {
            checkTask?.cancel()
            check = .idle
            settings.provider = provider
            load()
        }
        .onChange(of: modelName) {
            checkTask?.cancel()
            check = .idle
            if let provider {
                settings.setModelName(modelName, for: provider)
            }
        }
        .onChange(of: customURL) {
            checkTask?.cancel()
            check = .idle
            settings.customURL = customURL
            load()
        }
        .onChange(of: apiKey) {
            // A check still running is for the key as it was.
            checkTask?.cancel()
            check = .idle
            guard let provider else { return }
            do {
                try settings.setAPIKey(apiKey, for: provider)
                keySaveFailed = false
            } catch {
                keySaveFailed = true
            }
        }
    }

    private var providerSection: some View {
        Section {
            Picker(String(localized: "Provider"), selection: $provider) {
                // Only there to show that a choice is still to be made.
                if provider == nil {
                    Text(String(localized: "Choose")).tag(LLMProvider?.none)
                }
                ForEach(LLMProvider.allCases) { provider in
                    Text(verbatim: provider.displayName).tag(Optional(provider))
                }
            }
            .accessibilityIdentifier("aiAssistant.provider")
            if provider == .openAICompatible {
                TextField(String(localized: "Server URL"), text: $customURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("aiAssistant.serverURL")
            }
            if let provider, !provider.isOnDevice {
                modelField(for: provider)
                SecureField(
                    provider == .openAICompatible
                        ? String(localized: "API Key (optional)")
                        : String(localized: "API Key"),
                    text: $apiKey
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                // A custom key is kept for its server, so the address comes first.
                .disabled(provider == .openAICompatible && settings.customBaseURL == nil)
                .accessibilityIdentifier("aiAssistant.apiKey")
            }
        } footer: {
            switch provider {
            case nil: EmptyView()
            case .appleIntelligence:
                Text(String(localized: "Apple Intelligence processes data on this device. No API key or fees."))
                if let reason = AppleIntelligenceClient.unavailableReason {
                    Text(verbatim: reason)
                }
            case .openAICompatible:
                Text(keySaveFailed
                    ? String(localized: "Couldn't save the API key.")
                    : String(localized: "For OpenAI or a compatible server such as Ollama or LM Studio. Enter the address up to /v1."))
            case .anthropic, .openRouter:
                Text(keySaveFailed
                    ? String(localized: "Couldn't save the API key.")
                    : String(localized: "Requests use your API key. You choose when to send photos or a transaction description."))
            }
        }
    }

    /// Each AI feature is a row, with the model it uses beside it, that
    /// opens its own page: the levels of a settings screen say what belongs
    /// to what better than rows folded out in place.
    private func featuresSection(for provider: LLMProvider) -> some View {
        Section {
            ForEach(AIFeature.allCases) { feature in
                NavigationLink {
                    AIFeatureSettingsView(feature: feature, provider: provider)
                } label: {
                    LabeledContent(feature.title, value: shownModel(feature, provider: provider))
                }
                .accessibilityIdentifier("aiAssistant.feature.\(feature.rawValue)")
            }
        } header: {
            Text(String(localized: "Features"))
        }
    }

    @ViewBuilder private var connectionSections: some View {
        Section {
            Button(String(localized: "Test Connection")) {
                checkTask = Task { await testConnection() }
            }
            .disabled(check == .running)
            .accessibilityIdentifier("aiAssistant.testConnection")
        } footer: {
            switch check {
            case .idle: EmptyView()
            case .running: ProgressView()
            case .passed:
                Label(
                    apiKey.isEmpty ? String(localized: "Connected.") : String(localized: "Connected. The key works."),
                    systemImage: "checkmark.circle"
                )
                .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }

        Section {} footer: {
            Text(String(localized: "Costs shown here are estimates. Your provider bills you directly, so check its dashboard for what you actually spend."))
        }
    }

    /// Asks the provider whether the key as saved is usable. No
    /// photo is sent and no tokens are spent.
    private func testConnection() async {
        guard let provider else { return }
        check = .running
        do {
            // Only Anthropic checks access to individual models.
            var checked = Set<String>()
            for feature in AIFeature.allCases {
                guard checked.insert(settings.model(for: feature, provider: provider)).inserted else { continue }
                try await settings.makeClient(for: feature).checkAccess()
                try Task.checkCancellation()
                if provider != .anthropic {
                    break
                }
            }
            check = .passed
        } catch is CancellationError {
            // The key or provider changed, which already reset the check.
        } catch {
            check = .failed(error.localizedDescription)
        }
    }

    /// Any model ID can be typed, so a newer one needs no update. Anthropic
    /// also lists the Claude models to pick from.
    private func modelField(for provider: LLMProvider) -> some View {
        HStack(spacing: 12) {
            LabeledContent(String(localized: "Model")) {
                TextField(
                    AIFeature.receiptImport.model(for: provider).isEmpty
                        ? String(localized: "Model Name")
                        : AIFeature.receiptImport.model(for: provider),
                    text: $modelName
                )
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("aiAssistant.modelName")
            }
            if provider == .anthropic {
                Menu {
                    ForEach(ClaudeModel.allCases) { model in
                        Button(model.displayName) { modelName = model.rawValue }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        // Room to tap without catching the field beside it.
                        .frame(minWidth: 32, minHeight: 32, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "Model"))
                .accessibilityIdentifier("aiAssistant.claudeModels")
            }
        }
    }

    /// Worked out from the field's own state, so a row redraws as it changes.
    private func shownModel(_ feature: AIFeature, provider: LLMProvider) -> String {
        let typed = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return provider.isOnDevice || typed.isEmpty ? feature.model(for: provider) : typed
    }

    private func load() {
        guard let provider else { return }
        modelName = settings.modelName(for: provider)
        apiKey = settings.apiKey(for: provider)
    }

    /// A US dollar amount with enough decimals for a fraction of a cent, which
    /// is what a single photo costs on the cheaper models.
    nonisolated static func dollars(_ amount: Double, locale: Locale = .current) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2...4)).locale(locale))
    }
}

/// One AI feature's page: the model it uses with the selected provider and
/// what a use costs, then a switch for every piece of data it sends, locked
/// on for what it can't work without.
private struct AIFeatureSettingsView: View {
    let feature: AIFeature
    let provider: LLMProvider

    private let settings = LLMSettings()
    /// Bumped when a switch changes, since the switches read straight from
    /// settings.
    @State private var sharingRevision = 0

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Provider"), value: settings.recipientName(for: provider))
                LabeledContent(String(localized: "Model")) {
                    Text(verbatim: settings.model(for: feature, provider: provider))
                }
                .accessibilityIdentifier("aiAssistant.model.\(feature.rawValue)")
                if settings.hasCostEstimate(for: feature, provider: provider) {
                    LabeledContent(
                        feature.costLabel,
                        value: AIAssistantSettingsView.dollars(
                            LLMUsageLog(feature: feature, provider: provider).estimatedCostPerUse()
                        )
                    )
                }
            }
            Section {
                ForEach(feature.required, id: \.self) { data in
                    Toggle(isOn: .constant(true)) {
                        Text(verbatim: data.title)
                        Text(String(localized: "Required"))
                    }
                    .disabled(true)
                }
                ForEach(feature.optional, id: \.self) { data in
                    Toggle(isOn: shares(data)) {
                        Text(verbatim: data.title)
                        if let note = feature.note(for: data) {
                            Text(verbatim: note)
                        }
                    }
                    .accessibilityIdentifier("aiAssistant.share.\(feature.rawValue).\(data.rawValue)")
                }
            } header: {
                Text(provider.isOnDevice ? String(localized: "Data Used on This Device") : String(localized: "Data Sent to the AI"))
            } footer: {
                Text(verbatim: feature.note)
                if provider.isOnDevice {
                    Text(String(localized: "Changes here apply only to Apple Intelligence. They don’t change what you share with cloud providers."))
                }
            }
            Section(String(localized: "This Month")) {
                let month = LLMUsageLog(feature: feature, provider: provider).month()
                LabeledContent(feature.usesLabel, value: month.uses.formatted())
                if !provider.isOnDevice || month.inputTokens > 0 || month.outputTokens > 0 {
                    LabeledContent(
                        String(localized: "Tokens"),
                        value: (month.inputTokens + month.outputTokens).formatted()
                    )
                }
            }
        }
        .readableWidth()
        .navigationTitle(feature.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func shares(_ data: AIData) -> Binding<Bool> {
        Binding {
            // Read so the switch redraws after a change.
            _ = sharingRevision
            return settings.access(for: feature, provider: provider).allows(data)
        } set: {
            settings.setShared($0, data, for: feature, provider: provider)
            sharingRevision += 1
        }
    }
}

#Preview {
    NavigationStack {
        AIAssistantSettingsView()
    }
}
