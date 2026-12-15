//
//  ContentView.swift
//  Actuali
//
//  Created by Matt Farrell on 9/12/2025.
//

import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @StateObject private var notificationRouter = NotificationRouter.shared
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// What the window measures, read once per layout pass: width and horizontal
    /// insets together, so a fold resizes the layout in one go.
    private struct WindowMetrics: Equatable {
        var width: CGFloat = 0
        var insets = WindowInsets()
    }

    /// Window width, measured here rather than deeper in the hierarchy so it
    /// doesn't move when a sidebar expands. Feeds `\.isWideLayout`.
    @State private var metrics = WindowMetrics()

    @State private var showingClientCertificate = false

    private nonisolated static func host(ofDeepLink url: URL) -> String {
        url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    nonisolated static func tab(forDeepLink url: URL) -> Int? {
        switch host(ofDeepLink: url) {
        case "budget":
            StartTab.budget.tabTag
        case "accounts":
            StartTab.accounts.tabTag
        default:
            nil
        }
    }

    /// The widget link that opens the add-transaction sheet rather than a tab.
    nonisolated static func opensAddTransaction(deepLink url: URL) -> Bool {
        host(ofDeepLink: url) == "add-transaction"
    }

    /// Presents whenever the store publishes an error; dismissing clears it
    /// so the next failure can present again.
    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { budgetStore.error != nil },
            set: {
                if !$0 {
                    budgetStore.error = nil
                }
            }
        )
    }

    /// Without a budget the tabs have nothing to show (#944).
    @ViewBuilder private var root: some View {
        if budgetStore.currentBudgetId == nil, !budgetStore.isReplacingBudgetWithDemo {
            OnboardingView()
                // A widget's "add transaction" has no budget to add to yet;
                // left pending, the sheet would open by itself once one is.
                .onChange(of: notificationRouter.pendingAddTransaction, initial: true) { _, pending in
                    if pending {
                        notificationRouter.pendingAddTransaction = false
                    }
                }
        } else {
            MainTabView()
        }
    }

    var body: some View {
        root
            .onGeometryChange(for: WindowMetrics.self) { proxy in
                WindowMetrics(
                    width: proxy.size.width,
                    insets: WindowInsets(
                        leading: proxy.safeAreaInsets.leading,
                        trailing: proxy.safeAreaInsets.trailing
                    )
                )
            } action: { metrics = $0 }
            .environment(\.windowHorizontalInsets, metrics.insets)
            .environment(\.isWideLayout, WideLayout.isWide(
                sizeClass: sizeClass,
                width: metrics.width
            ))
            .background(ShakeResponder(
                isEnabled: budgetStore.shakeToHideBalances,
                onShake: budgetStore.handleDeviceShake
            ))
            .onOpenURL { url in
                if Self.opensAddTransaction(deepLink: url) {
                    notificationRouter.pendingAddTransaction = true
                } else if let tab = Self.tab(forDeepLink: url) {
                    notificationRouter.pendingTabNavigation = tab
                } else if let route = NotificationRouter.route(deepLink: url) {
                    Task { await notificationRouter.open(route, in: budgetStore) }
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: budgetStore.shakeFeedbackTrigger)
            .alert("Something Went Wrong", isPresented: errorAlertBinding) {
                if let error = budgetStore.error, ActualServerError.isClientCertificateFailure(error) {
                    Button(String(localized: "Client Certificate Settings")) { showingClientCertificate = true }
                        .accessibilityIdentifier("errorAlert.clientCertificate")
                }
                Button("OK") {}
            } message: {
                Text(budgetStore.error ?? "")
            }
            .sheet(isPresented: $showingClientCertificate) {
                NavigationStack {
                    ClientCertificateSettingsView(budgetStore: budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "Done")) { showingClientCertificate = false }
                            }
                        }
                }
            }
            .sheet(item: $notificationRouter.pendingPrefill) { prefill in
                if !prefill.canOpen(in: budgetStore.currentBudgetId)
                    || !budgetStore.isReadyForShortcutRecovery(in: prefill.budgetId) {
                    VStack(spacing: 16) {
                        ContentUnavailableView(
                            "Select the Correct Budget",
                            systemImage: "tray.full",
                            description: Text("Switch to the transaction's budget to finish adding it.")
                        )
                        if let id = prefill.budgetId,
                           let name = budgetStore.nameForShortcutRecoveryBudget(id) {
                            Button {
                                Task { await budgetStore.switchToShortcutRecoveryBudget(id) }
                            } label: {
                                Text(String(format: String(localized: "Switch to %@"), name))
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(budgetStore.isLoading)
                        } else {
                            Text("Open Connection & Data to download or unlock the budget, then retry.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let accountId = resolvedAccountId(for: prefill) {
                    AddTransactionView(
                        accountId: accountId,
                        payee: prefill.payee,
                        amountCents: prefill.amountCents,
                        date: prefill.date,
                        notes: prefill.notes,
                        categoryId: prefill.categoryId,
                        isIncome: prefill.isIncome,
                        cleared: prefill.cleared,
                        splitLines: prefill.splitLines
                    )
                } else {
                    ContentUnavailableView(
                        "No Accounts",
                        systemImage: "building.columns",
                        description: Text("Add an account to create transactions")
                    )
                }
            }
            .sheet(item: $notificationRouter.destination) { destination in
                switch destination {
                case .editor(let transaction):
                    AddTransactionView(editing: transaction)
                        .environmentObject(budgetStore)
                case .uncategorized:
                    NavigationStack {
                        UncategorizedTransactionsView()
                    }
                    .environmentObject(budgetStore)
                case .tag(let tag):
                    NavigationStack {
                        TagTransactionsView(tag: tag)
                    }
                    .environmentObject(budgetStore)
                }
            }
    }

    /// The notification's account if it is still open, else the default
    /// account, else any open account (mirrors `AddTransactionSheet`).
    private func resolvedAccountId(for prefill: TransactionPrefill) -> String? {
        let openAccounts = budgetStore.accounts.filter { !$0.closed }
        if let id = prefill.accountId, openAccounts.contains(where: { $0.id == id }) {
            return id
        }
        if let id = budgetStore.defaultAccountId, openAccounts.contains(where: { $0.id == id }) {
            return id
        }
        return openAccounts.first?.id
    }
}

private struct ShakeResponder: UIViewRepresentable {
    let isEnabled: Bool
    let onShake: @MainActor () -> Void

    func makeUIView(context: Context) -> ShakeResponderView {
        ShakeResponderView(isEnabled: isEnabled, onShake: onShake)
    }

    func updateUIView(_ view: ShakeResponderView, context: Context) {
        view.update(isEnabled: isEnabled, onShake: onShake)
    }
}

@MainActor
final class ShakeResponderView: UIView {
    private var isEnabled: Bool
    private var onShake: @MainActor () -> Void

    init(isEnabled: Bool, onShake: @escaping @MainActor () -> Void) {
        self.isEnabled = isEnabled
        self.onShake = onShake
        super.init(frame: .zero)

        for name in [
            UIResponder.keyboardDidHideNotification,
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification,
            UIWindow.didBecomeKeyNotification,
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(reclaimFirstResponder),
                name: name,
                object: nil
            )
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var canBecomeFirstResponder: Bool {
        isEnabled
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateFirstResponder()
    }

    func update(isEnabled: Bool, onShake: @escaping @MainActor () -> Void) {
        self.onShake = onShake
        guard self.isEnabled != isEnabled else { return }
        self.isEnabled = isEnabled
        updateFirstResponder()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        guard isEnabled, motion == .motionShake else {
            super.motionEnded(motion, with: event)
            return
        }
        onShake()
    }

    @objc private func reclaimFirstResponder() {
        updateFirstResponder()
    }

    private func updateFirstResponder() {
        if isEnabled, let window {
            /// Keyboard and key-window notifications can arrive after a new field gained focus.
            func hasFocusedInput(_ view: UIView) -> Bool {
                (view.isFirstResponder && view is UITextInput) || view.subviews.contains(where: hasFocusedInput)
            }
            guard !isFirstResponder, !hasFocusedInput(window) else { return }
            becomeFirstResponder()
        } else if isFirstResponder {
            resignFirstResponder()
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(BudgetStore.previewInstance())
}
