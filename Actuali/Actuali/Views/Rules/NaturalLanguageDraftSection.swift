import SwiftUI

struct NaturalLanguageDraftSection: View {
    let example: LocalizedStringKey
    let apply: (String) -> Bool

    @State private var expanded = false
    @State private var text = ""
    @State private var failed = false

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                Text(example)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("Description", text: $text, axis: .vertical)
                    .accessibilityIdentifier("naturalDraft.text")
                    .onChange(of: text) { failed = false }
                if failed {
                    Text("Couldn’t create a draft. Check the names and follow the example.")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
                Button("Review Draft") {
                    if apply(text) {
                        text = ""
                        expanded = false
                    } else {
                        failed = true
                    }
                }
                .disabled(text.isEmpty)
                .accessibilityIdentifier("naturalDraft.review")
            } label: {
                Text("Describe in English")
                    .accessibilityIdentifier("naturalDraft.expand")
            }
        }
    }
}
