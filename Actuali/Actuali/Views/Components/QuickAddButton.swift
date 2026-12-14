import SwiftUI

extension View {
    /// Floats the round "+" over the bottom-right corner (just above the tab
    /// bar inside a tab) and leaves scroll content room to clear it. Apply it
    /// to a screen's own content, inside its navigation container, so screens
    /// pushed on top don't inherit it.
    ///
    /// Without an `action` it opens the form for the default account. A screen
    /// that stands for one account passes its own, to add to that account; it
    /// gets the button's zoom source ID for `addTransactionZoom(from:in:)`.
    /// `isVisible` hides the button the same way the setting does, without
    /// rebuilding the page underneath.
    func quickAddButton(isVisible: Bool = true, action: ((UUID) -> Void)? = nil) -> some View {
        modifier(QuickAddButtonModifier(isVisible: isVisible, action: action))
    }

    /// Zooms an add sheet out of the "+" that opened it, and back into it on
    /// dismiss. Without a source (a Home Screen quick action, a widget link,
    /// Command-N) the sheet keeps the system's own presentation.
    @ViewBuilder
    func addTransactionZoom(from sourceID: UUID?, in namespace: Namespace.ID) -> some View {
        if let sourceID {
            navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        } else {
            self
        }
    }
}

extension EnvironmentValues {
    /// The namespace a Quick Add button marks itself in as a zoom source. Set
    /// by whoever presents the sheet the button opens.
    @Entry var quickAddNamespace: Namespace.ID?
}

private struct QuickAddButtonModifier: ViewModifier {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.quickAddNamespace) private var namespace
    /// Each button is its own zoom source: TabView keeps every tab's button
    /// alive, and a pushed page's button sits over its parent's.
    @State private var sourceID = UUID()
    let isVisible: Bool
    let action: ((UUID) -> Void)?

    /// Hidden by the caller or by choice, or nothing to add to: without an
    /// open account the form has no account to open on.
    private var isShown: Bool {
        isVisible && budgetStore.showsQuickAddButton && budgetStore.accounts.contains { !$0.closed }
    }

    func body(content: Content) -> some View {
        // Both parts keep `content` in place when the button comes or goes, so
        // the page underneath isn't rebuilt. The room under the scroll content
        // is safe area padding, not `contentMargins`: a scroll view that sets
        // its own bottom margin (Budget's cards do) would replace an outer one.
        content
            .safeAreaPadding(.bottom, isShown ? QuickAddButton.clearance : 0)
            .overlay(alignment: .bottomTrailing) {
                if isShown {
                    QuickAddButton { (action ?? Self.openSharedSheet)(sourceID) }
                        .zoomSource(id: sourceID, in: namespace)
                        .padding(QuickAddButton.margin)
                        // A search keyboard covers the button rather than
                        // pushing it up over the results.
                        .ignoresSafeArea(.keyboard)
                }
            }
    }

    private static func openSharedSheet(from sourceID: UUID) {
        NotificationRouter.shared.addTransactionSourceID = sourceID
        NotificationRouter.shared.pendingAddTransaction = true
    }
}

private extension View {
    @ViewBuilder
    func zoomSource(id: UUID, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }
}

private struct QuickAddButton: View {
    static let diameter: CGFloat = 56
    static let margin: CGFloat = 16
    /// What the button takes from the bottom of a page: itself and the margin
    /// on both sides, so the last row can scroll clear of it.
    static let clearance = diameter + 2 * margin

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: Self.diameter, height: Self.diameter)
                .contentShape(Circle())
        }
        .modifier(QuickAddBackground())
        .accessibilityLabel("Add Transaction")
        .accessibilityIdentifier("quickAdd.button")
    }
}

/// Liquid Glass on iOS 26 and a material with a shadow before that.
private struct QuickAddBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        }
    }
}
