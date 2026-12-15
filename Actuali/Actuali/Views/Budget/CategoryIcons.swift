import SwiftUI

private extension EnvironmentValues {
    @Entry var categoryIcons: [String: String] = [:]
    @Entry var pickCategoryIcon: ((String) -> Void)?
}

/// Present from the budget, so scrolling a row offscreen cannot dismiss the picker.
struct CategoryIconPicker: ViewModifier {
    private struct Target: Identifiable {
        let id: String
        let budgetID: String
    }

    let budgetID: String?
    @ObservedObject private var store = AccountIconCustomizationStore.shared
    @State private var target: Target?

    func body(content: Content) -> some View {
        let icons = store.categoryIcons(for: budgetID)
        content
            .environment(\.categoryIcons, icons)
            .environment(\.pickCategoryIcon) { id in
                if let budgetID {
                    target = Target(id: id, budgetID: budgetID)
                }
            }
            .onChange(of: budgetID) { target = nil }
            .sheet(item: $target) { selection in
                NavigationStack {
                    IconPicker(
                        current: icons[selection.id], tint: .primary, identifier: "categoryIcon",
                        resetTab: "None", resetAction: "Remove icon"
                    ) { name in
                        save(name, for: selection)
                    }
                    .navigationTitle("Category icon")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { target = nil }
                                .accessibilityIdentifier("categoryIcon.cancel")
                        }
                    }
                }
                .presentationDragIndicator(.visible)
            }
    }

    private func save(_ name: String?, for selection: Target) {
        guard selection.budgetID == budgetID else { return }
        store.setCategoryIcon(name, budgetID: selection.budgetID, categoryID: selection.id)
        target = nil
    }
}

struct PickCategoryIconButton: View {
    let id: String
    @Environment(\.pickCategoryIcon) private var pick

    var body: some View {
        if let pick {
            Button("Pick Icon", systemImage: "paintpalette") { pick(id) }
                .accessibilityIdentifier("categoryIcon.pick.\(id)")
        }
    }
}

struct CategoryIcon: View {
    let id: String
    var compact = false
    @Environment(\.categoryIcons) private var icons
    @ScaledMetric(relativeTo: .body) private var standardSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var compactSize: CGFloat = 15

    var body: some View {
        if let name = icons[id] {
            CustomIcon(name: name, size: compact ? compactSize : standardSize)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        }
    }
}
