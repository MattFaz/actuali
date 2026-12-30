import SwiftUI

private let shortcutsAppURL = URL(string: "shortcuts://")!

/// Configures include/exclude terms for `ImportTransactionMessageIntent` and
/// explains how to set up a single broad Message automation in Shortcuts.
struct MessageImportSettingsView: View {
    private let settings = MessageImportFilterSettings()
    @State private var includeTerms: [String] = []
    @State private var excludeTerms: [String] = []
    @State private var newIncludeTerm = ""
    @State private var newExcludeTerm = ""

    private static let steps: [LocalizedStringResource] = [
        "Open the Shortcuts app and go to the Automation tab.",
        "Tap New Automation, then choose Message.",
        "Pick your bank senders, or put a broad match like a currency code (e.g. INR, $) or a space in Message Contains. Choose Run Immediately, turn off Notify When Run, and tap Next.",
        "Choose Create New Shortcut, add Import Transaction from Message from Actuali, and pass Message as the input.",
    ]

    var body: some View {
        Form {
            Section {
                Text(String(localized: "Use Import Transaction from Message in a single Shortcuts automation. Filter rules live in the editable lists below—remove any preset term you don't want skipped."))
            }

            termSection(
                title: String(localized: "Exclude Terms"),
                footer: String(localized: "Messages containing any of these words are always skipped, even if they also match an include term."),
                placeholder: String(localized: "Add word or phrase"),
                input: $newExcludeTerm,
                terms: $excludeTerms,
                idPrefix: "messageImport.exclude",
                onSave: { settings.excludeTerms = $0 }
            ) {
                Button(String(localized: "Reset to Default Exclude Terms")) {
                    excludeTerms = MessageImportFilterSettings.defaultExcludeTerms
                    settings.excludeTerms = excludeTerms
                }
                .accessibilityIdentifier("messageImport.exclude.reset")
            }

            termSection(
                title: String(localized: "Include Terms"),
                footer: String(localized: "Optional. When set, a message must contain at least one of these words to be checked. Leave empty to check all messages."),
                placeholder: String(localized: "Add word or phrase"),
                input: $newIncludeTerm,
                terms: $includeTerms,
                idPrefix: "messageImport.include",
                onSave: { settings.includeTerms = $0 }
            ) {
                EmptyView()
            }

            Section {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)")
                            .font(.subheadline.monospacedDigit().bold())
                            .foregroundStyle(.secondary)
                        Text(step)
                    }
                }
            } header: {
                Text(String(localized: "Set It Up"))
            }

            Section {
                Link(destination: shortcutsAppURL) {
                    Label(String(localized: "Open Shortcuts"), systemImage: "arrow.up.forward.app")
                }
                .accessibilityIdentifier("messageImport.openShortcuts")
            }
        }
        .navigationTitle(String(localized: "Message Import"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            includeTerms = settings.includeTerms
            excludeTerms = settings.excludeTerms
        }
    }

    private func termSection(
        title: String,
        footer: String,
        placeholder: String,
        input: Binding<String>,
        terms: Binding<[String]>,
        idPrefix: String,
        onSave: @escaping ([String]) -> Void,
        @ViewBuilder extra: () -> some View
    ) -> some View {
        Section {
            ForEach(terms.wrappedValue, id: \.self) { term in
                Text(term)
                    .accessibilityIdentifier("\(idPrefix).row.\(term)")
            }
            .onDelete { offsets in
                var updated = terms.wrappedValue
                updated.remove(atOffsets: offsets)
                terms.wrappedValue = updated
                onSave(updated)
            }

            HStack {
                TextField(placeholder, text: input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("\(idPrefix).field")
                    .onSubmit {
                        addTerm(input: input, terms: terms, onSave: onSave)
                    }

                Button {
                    addTerm(input: input, terms: terms, onSave: onSave)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .accessibilityLabel(String(localized: "Add"))
                }
                .buttonStyle(.borderless)
                .disabled(input.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("\(idPrefix).add")
            }

            extra()
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }

    private func addTerm(
        input: Binding<String>,
        terms: Binding<[String]>,
        onSave: ([String]) -> Void
    ) {
        let updated = MessageImportFilterSettings.normalize(terms.wrappedValue + [input.wrappedValue])
        terms.wrappedValue = updated
        input.wrappedValue = ""
        onSave(updated)
    }
}
