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
    @Binding var targetBalance: Int?
    let account: Account

    @State private var clearedBalance: Int?
    @State private var loadedTarget: Int?
    @State private var loadedAccountID: String?
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var retryCount = 0

    var body: some View {
        if let target = targetBalance {
            Section {
                VStack(spacing: 12) {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("reconciliationBanner.loading")
                    } else if let clearedBalance {
                        let difference = target - clearedBalance
                        if difference == 0 {
                            Label("All reconciled!", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityIdentifier("reconciliationBanner.allReconciled")

                            HStack(spacing: 8) {
                                Button {
                                    Task { await lockTransactions() }
                                } label: {
                                    actionLabel("Lock transactions")
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.roundedRectangle(radius: 10))
                                .controlSize(.small)
                                .disabled(isWorking || isLoading)
                                .accessibilityIdentifier("reconciliationBanner.lock")

                                Button {
                                    exitReconciliation()
                                } label: {
                                    actionLabel("Exit reconciliation")
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.roundedRectangle(radius: 10))
                                .controlSize(.small)
                                .disabled(isWorking)
                                .accessibilityIdentifier("reconciliationBanner.exit")
                            }
                        } else {
                            Text(
                                String(
                                    format: String(localized: "reconcile.differenceMessage"),
                                    budgetStore.displayBalance(clearedBalance),
                                    differenceText(difference),
                                    budgetStore.displayBalance(target)
                                )
                            )
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("reconciliationBanner.difference")

                            HStack(spacing: 8) {
                                Button {
                                    Task { await createAdjustment(difference) }
                                } label: {
                                    actionLabel("Create transaction")
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.roundedRectangle(radius: 10))
                                .controlSize(.small)
                                .disabled(isWorking || isLoading)
                                .accessibilityIdentifier("reconciliationBanner.create")

                                Button {
                                    exitReconciliation()
                                } label: {
                                    actionLabel("Exit reconciliation")
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.roundedRectangle(radius: 10))
                                .controlSize(.small)
                                .disabled(isWorking || isLoading)
                                .accessibilityIdentifier("reconciliationBanner.exit")
                            }
                        }
                    } else {
                        Text(String(localized: "reconcile.balanceLoadFailed"))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("reconciliationBanner.loadError")

                        HStack(spacing: 8) {
                            Button("Retry") {
                                retryCount += 1
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.roundedRectangle(radius: 10))
                            .controlSize(.small)
                            .disabled(isWorking)
                            .accessibilityIdentifier("reconciliationBanner.retry")

                            Button("Exit reconciliation") {
                                exitReconciliation()
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle(radius: 10))
                            .controlSize(.small)
                            .disabled(isWorking)
                            .accessibilityIdentifier("reconciliationBanner.exit")
                        }
                    }
                }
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
            .task(id: "\(account.id)-\(target)-\(budgetStore.dataVersion)-\(retryCount)") {
                await loadClearedBalance(target: target)
            }
        }
    }

    private func loadClearedBalance(target: Int) async {
        if loadedTarget != target || loadedAccountID != account.id || clearedBalance == nil {
            clearedBalance = nil
            isLoading = true
        }

        let balance = await budgetStore.clearedBalance(accountId: account.id)
        guard !Task.isCancelled else { return }

        loadedTarget = target
        loadedAccountID = account.id
        clearedBalance = balance
        isLoading = false
    }

    private func exitReconciliation() {
        targetBalance = nil
        loadedTarget = nil
        loadedAccountID = nil
        clearedBalance = nil
        isLoading = true
    }

    private func actionLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
    }

    private func differenceText(_ cents: Int) -> String {
        (cents > 0 ? "+" : "") + budgetStore.displayBalance(cents)
    }

    private func lockTransactions() async {
        isWorking = true
        defer { isWorking = false }
        if await budgetStore.lockClearedTransactions(accountId: account.id) {
            exitReconciliation()
        }
    }

    private func createAdjustment(_ difference: Int) async {
        isWorking = true
        defer { isWorking = false }
        await budgetStore.createReconciliationAdjustment(
            accountId: account.id,
            amountCents: difference
        )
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
