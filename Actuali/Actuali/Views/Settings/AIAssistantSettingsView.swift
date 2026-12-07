import SwiftUI

/// Bring-your-own-key setup for the AI features: which provider reads receipt
/// photos, with which model, and what that has cost this month.
struct AIAssistantSettingsView: View {
    private let settings = LLMSettings()
    private let usageLog = LLMUsageLog()

    @State private var provider = LLMSettings().provider
    @State private var apiKey = ""
    @State private var model = ""
    @State private var prices = LLMPrices(inputPerMillion: 0, outputPerMillion: 0)
    /// The model's list price as looked up online; nil shows the fields to
    /// type one instead.
    @State private var lookedUpPrices: LLMPrices?
    @State private var keySaveFailed = false
    @State private var check = ConnectionCheck.idle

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
                TextField(String(localized: "Model"), text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("aiAssistant.model")
            } footer: {
                Text(keySaveFailed
                    ? String(localized: "Couldn't save the API key.")
                    : String(localized: "Photos you choose are sent to this provider with your own API key, along with your category names. Nothing is sent until you pick photos."))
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
                    Label(String(localized: "Connected. The key and model work."), systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }

            if provider.reportsCost {
                Section {} footer: {
                    Text(String(localized: "OpenRouter reports what each request cost, so no prices are needed."))
                }
            } else if let lookedUpPrices {
                Section {
                    LabeledContent(
                        String(localized: "Input price"), value: Self.dollars(lookedUpPrices.inputPerMillion)
                    )
                    LabeledContent(
                        String(localized: "Output price"), value: Self.dollars(lookedUpPrices.outputPerMillion)
                    )
                } header: {
                    Text(String(localized: "Pricing"))
                } footer: {
                    Text(String(localized: "US dollars per million tokens, looked up daily from OpenRouter's public price list."))
                }
            } else {
                Section {
                    LabeledContent(String(localized: "Input price")) {
                        priceField($prices.inputPerMillion)
                            .accessibilityIdentifier("aiAssistant.inputPrice")
                    }
                    LabeledContent(String(localized: "Output price")) {
                        priceField($prices.outputPerMillion)
                            .accessibilityIdentifier("aiAssistant.outputPrice")
                    }
                } header: {
                    Text(String(localized: "Pricing"))
                } footer: {
                    Text(String(localized: "US dollars per million tokens, used to estimate what each photo costs. Check your provider's price list when you change the model."))
                }
            }

            Section(String(localized: "This Month")) {
                let month = usageLog.month()
                LabeledContent(String(localized: "Photos"), value: month.images.formatted())
                LabeledContent(
                    String(localized: "Tokens"),
                    value: (month.inputTokens + month.outputTokens).formatted()
                )
                LabeledContent(String(localized: "Estimated cost"), value: Self.dollars(month.costUSD))
                LabeledContent(
                    String(localized: "Estimated cost per photo"),
                    value: Self.dollars(usageLog.estimatedCostPerImage(prices: lookedUpPrices ?? prices))
                )
            }
        }
        .readableWidth()
        .navigationTitle(String(localized: "AI Assistant"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .task(id: [provider.rawValue, model]) {
            lookedUpPrices = settings.lookedUpPrices(for: provider)
            // Wait out typing: the model name changes with every keystroke.
            guard await (try? Task.sleep(for: .milliseconds(800))) != nil else { return }
            await settings.refreshPricesIfStale()
            lookedUpPrices = settings.lookedUpPrices(for: provider)
        }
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
        .onChange(of: model) {
            check = .idle
            settings.setModel(model, for: provider)
        }
        .onChange(of: prices) { settings.setPrices(prices, for: provider) }
    }

    private func priceField(_ value: Binding<Double>) -> some View {
        TextField(String(localized: "Price"), value: value, format: .number)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
    }

    /// Asks the provider whether the key and model as saved are usable. No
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
        model = settings.model(for: provider)
        prices = settings.manualPrices(for: provider)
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
