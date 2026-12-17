import SwiftUI

struct AIReviewSection<Result, Content: View>: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.locale) private var locale
    let feature: AIFeature
    let header: LocalizedStringKey
    let action: LocalizedStringKey
    let setup: LocalizedStringKey
    let actionID: String
    let provided: AIProvided
    var report: ((AIDataAccess) async throws -> AIReport)?
    let prompt: (AIContext, Locale) throws -> AIPrompt
    let parse: (String, AIContext) throws -> Result
    @Binding var result: Result?
    @ViewBuilder let content: (Result) -> Content

    @AppStorage(LLMSettings.enabledKey) private var aiEnabled = false
    @State private var provider: LLMProvider?
    @State private var reportConsent = false
    @State private var approved: AIDataAccess?
    @State private var confirming = false
    @State private var generating = false
    @State private var failure: String?

    private var name: String {
        provider.map { LLMSettings().recipientName(for: $0) } ?? ""
    }

    var body: some View {
        if aiEnabled {
            section
        }
    }

    private var section: some View {
        Section {
            if let result {
                content(result)
            } else if generating {
                ProgressView()
            } else if let provider {
                Button {
                    if report != nil {
                        reportConsent = true
                    } else if provider.isOnDevice {
                        generating = true
                    } else {
                        confirming = true
                    }
                } label: {
                    Label(action, systemImage: "sparkles")
                }
                .accessibilityIdentifier(actionID)
                .sheet(isPresented: $reportConsent) {
                    ReportConsentView(feature: feature, provider: provider) { access in
                        approved = access
                        generating = true
                    }
                }
                .alert(String(localized: "Send to \(name)"), isPresented: $confirming) {
                    Button("Cancel", role: .cancel) {}
                    Button("Send") {
                        guard LLMSettings().provider == provider else { return }
                        LLMSettings().recordConsent(to: provider)
                        generating = true
                    }
                } message: {
                    Text(verbatim: feature.note + "\n\n" + String(localized: "\(name)'s own privacy policy applies to what it receives."))
                }
                if let failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                }
            } else {
                Text(setup)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(header)
        } footer: {
            if provider != nil {
                Text(verbatim: name + " · " + feature.note)
            }
        }
        .onAppear {
            let settings = LLMSettings()
            if !generating, result == nil {
                provider = settings.isConfigured ? settings.provider : nil
            }
        }
        .task(id: generating) {
            guard generating, let provider else { return }
            defer { generating = false }
            failure = nil
            let settings = LLMSettings()
            do {
                guard settings.provider == provider, settings.hasConsented(to: provider) else { throw LLMError.invalidResponse }
                let access = settings.access(for: feature, provider: provider)
                guard report == nil || approved == access else { throw LLMError.invalidResponse }
                let budget = store.currentBudgetId
                let source = try await report?(access)
                try Task.checkCancellation()
                guard budget == store.currentBudgetId, settings.provider == provider,
                      settings.access(for: feature, provider: provider) == access else { throw LLMError.invalidResponse }
                let context = AIContext(access: access, provided: provided, budget: store, report: source)
                let client = try settings.makeClient(for: feature, provider: provider)
                try Task.checkCancellation()
                let request = try prompt(context, locale)
                let reply = [.monthlyReview, .recurringTransactions, .unusualSpending].contains(feature) ? try await client.completeReport(request, provider: provider) : try await client.complete(request)
                LLMUsageLog(feature: feature, provider: provider).record(reply.usage, uses: 1)
                guard !Task.isCancelled, settings.provider == provider else { return }
                result = try parse(reply.text, context)
            } catch {
                if !Task.isCancelled {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
