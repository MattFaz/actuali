import SwiftUI
import UIKit

/// The bank-balance entry step of Actual's reconciliation flow.
struct ReconcileView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    let account: Account
    let onReconcile: (Int) -> Void

    @State private var balanceText = ""
    @State private var isLoading = true

    private var targetCents: Int? {
        guard let dollars = AmountParser.parse(balanceText) else { return nil }
        return Transaction.cents(fromDollars: dollars)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(String(localized: "reconcile.balancePrompt"))
                        .fixedSize(horizontal: false, vertical: true)

                    AmountInputField(
                        text: $balanceText,
                        conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                        alignment: .center,
                        allowsNegative: true,
                        autofocus: true
                    )
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("reconcile.balance")

                    Button {
                        guard let targetCents else { return }
                        onReconcile(targetCents)
                        dismiss()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Reconcile")
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(targetCents == nil || isLoading)
                    .accessibilityIdentifier("reconcile.submit")
                }
            }
            .navigationTitle("Reconcile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                let clearedBalance = await budgetStore.clearedBalance(accountId: account.id)
                guard !Task.isCancelled else { return }

                if balanceText.isEmpty, let clearedBalance {
                    balanceText = AmountInputField.text(
                        for: Double(clearedBalance) / 100,
                        conventionalAmountEntry: budgetStore.conventionalAmountEntry
                    )
                }
                isLoading = false
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

/// The reconciliation status stays above the register after the entry sheet
/// closes, matching Actual's persistent reconciliation bar.
struct ReconciliationBanner: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    let accountID: String
    let target: Int
    let onExit: () -> Void

    @State private var clearedBalance: Int?
    @State private var loadedVersion: Int?
    @State private var isWorking = false
    @State private var retryCount = 0

    var body: some View {
        let version = budgetStore.dataVersion
        Section {
            VStack(spacing: 12) {
                if loadedVersion == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("reconciliationBanner.loading")
                } else {
                    if let clearedBalance {
                        if target == clearedBalance {
                            Label("All reconciled!", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityIdentifier("reconciliationBanner.allReconciled")
                        } else {
                            Text(String(
                                format: String(localized: "reconcile.differenceMessage"),
                                budgetStore.reconciliationAmount(clearedBalance),
                                budgetStore.reconciliationAmount(target - clearedBalance, signed: true),
                                budgetStore.reconciliationAmount(target)
                            ))
                            .accessibilityIdentifier("reconciliationBanner.difference")
                        }
                    } else {
                        Text(String(localized: "reconcile.balanceLoadFailed"))
                            .accessibilityIdentifier("reconciliationBanner.loadError")
                    }

                    HStack(spacing: 8) {
                        if let clearedBalance {
                            let matches = target == clearedBalance
                            Button {
                                guard !isWorking else { return }
                                isWorking = true
                                Task { await reconcile(clearedBalance) }
                            } label: {
                                actionLabel(matches ? "Lock transactions" : "Create transaction")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(loadedVersion != version)
                            .accessibilityIdentifier(matches ? "reconciliationBanner.lock" : "reconciliationBanner.create")
                        } else {
                            Button("Retry") {
                                loadedVersion = nil
                                retryCount += 1
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("reconciliationBanner.retry")
                        }
                        Button(action: onExit) {
                            actionLabel("Exit reconciliation")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("reconciliationBanner.exit")
                    }
                    .buttonBorderShape(.roundedRectangle(radius: 10))
                    .controlSize(.small)
                    .disabled(isWorking)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }
        .task(id: "\(accountID)-\(version)-\(retryCount)") {
            let balance = await budgetStore.clearedBalance(accountId: accountID)
            guard !Task.isCancelled else { return }
            clearedBalance = balance
            loadedVersion = version
        }
    }

    private func actionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
    }

    private func reconcile(_ displayedBalance: Int) async {
        defer { isWorking = false }
        // A register edit can reach SQLite before the store publishes its next version.
        guard await budgetStore.clearedBalance(accountId: accountID) == displayedBalance else {
            retryCount += 1
            return
        }
        if target == displayedBalance {
            if await budgetStore.lockClearedTransactions(accountId: accountID) {
                onExit()
            }
        } else if await budgetStore.createReconciliationAdjustment(
            accountId: accountID, amountCents: target - displayedBalance
        ), loadedVersion == budgetStore.dataVersion {
            // A successful write can be followed by a failed store refresh.
            retryCount += 1
        }
    }
}

#Preview {
    ReconcileView(account: Account(
        id: "1",
        name: "Checking",
        type: .checking,
        offBudget: false,
        closed: false,
        sortOrder: 0,
        balance: 245_073
    )) { _ in }
        .environmentObject(BudgetStore.previewInstance())
}
