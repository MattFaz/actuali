import SwiftUI

/// A previous provider-wide consent covered only trends or the question.
struct ReportConsentView: View {
    let feature: AIFeature
    let provider: LLMProvider
    let confirm: (AIDataAccess) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var withheld: Set<AIData> = []
    private let settings = LLMSettings()

    var body: some View {
        let recipient = settings.recipientName(for: provider)
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: feature.note)
                    if !provider.isOnDevice {
                        Text("\(recipient)'s own privacy policy applies to what it receives.")
                    }
                } header: {
                    Text(verbatim: recipient)
                }
                Section(provider.isOnDevice ? String(localized: "Data Used on This Device") : String(localized: "Data Sent to the AI")) {
                    ForEach(feature.optional, id: \.self) { data in
                        Toggle(isOn: Binding(get: { !withheld.contains(data) }, set: { on in
                            if on {
                                withheld.remove(data)
                            } else {
                                withheld.insert(data)
                            }
                        })) {
                            Text(verbatim: data.title)
                            if let note = feature.note(for: data) {
                                Text(verbatim: note)
                            }
                        }
                        .accessibilityIdentifier("reportConsent.\(data.rawValue)")
                    }
                }
            }
            .navigationTitle("Report data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        guard settings.provider == provider, settings.recipientName(for: provider) == recipient else { return }
                        for data in feature.optional {
                            settings.setShared(!withheld.contains(data), data, for: feature, provider: provider)
                        }
                        settings.recordConsent(to: provider)
                        dismiss()
                        confirm(settings.access(for: feature, provider: provider))
                    }
                    .accessibilityIdentifier("reportConsent.send")
                }
            }
        }
        .onAppear {
            let access = settings.access(for: feature, provider: provider)
            withheld = Set(feature.optional.filter { !access.allows($0) })
        }
    }
}
