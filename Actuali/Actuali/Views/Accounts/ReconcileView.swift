import SwiftUI
import UIKit

/// The bank-balance entry step of Actual's reconciliation flow.
struct ReconcileView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    let account: Account
    let onReconcile: (Int) -> Void

    @ScaledMetric(relativeTo: .title2) private var signButtonSize: CGFloat = 44
    @ScaledMetric(relativeTo: .title2) private var signGlyphSize: CGFloat = 18.7
    @ScaledMetric(relativeTo: .largeTitle) private var amountMinWidth: CGFloat = 88

    @State private var balanceText = ""
    @State private var isNegative = false
    @State private var clearedBalance: Int?
    @State private var isLoading = true

    private var targetCents: Int? {
        Self.resolvedTargetCents(from: balanceText, isNegative: isNegative)
    }

    /// Calculator expressions publish their signed result; the toggle signs a plain magnitude.
    nonisolated static func resolvedTargetCents(from balanceText: String, isNegative: Bool) -> Int? {
        guard let dollars = AmountParser.parse(balanceText),
              let cents = Transaction.cents(fromDollars: dollars) else { return nil }
        return cents < 0 ? cents : (isNegative ? -cents : cents)
    }

    /// Chooses the localized explanation from the signed difference.
    nonisolated static func messageKey(targetCents: Int?, clearedBalance: Int?) -> String {
        guard let targetCents, let clearedBalance else {
            return "reconcile.balancePrompt"
        }
        let difference = targetCents - clearedBalance
        if difference == 0 {
            return "reconcile.allReconciled"
        }
        return difference > 0 ? "reconcile.adjustmentAdds" : "reconcile.adjustmentSubtracts"
    }

    /// Uses the same Dynamic Type font as the amount field for its currency affixes.
    private var currencyAffixFont: Font {
        let descriptor = UIFontDescriptor
            .preferredFontDescriptor(withTextStyle: .extraLargeTitle)
            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold]])
        return Font(UIFont(descriptor: descriptor, size: 0))
    }

    /// Keep the currency symbol/code in its locale-defined position around the amount.
    private var currencyAffixes: (prefix: String, suffix: String) {
        CurrencyAmountFormat.symbolAffixes(in: budgetStore.formatCurrency(0))
    }

    private var reconciliationMessage: String {
        guard let targetCents, let clearedBalance else {
            return String(localized: "reconcile.balancePrompt")
        }

        switch Self.messageKey(targetCents: targetCents, clearedBalance: clearedBalance) {
        case "reconcile.adjustmentAdds":
            let amount = budgetStore.reconciliationAmount(abs(targetCents - clearedBalance))
            return String(format: String(localized: "reconcile.adjustmentAdds"), amount)
        case "reconcile.adjustmentSubtracts":
            let amount = budgetStore.reconciliationAmount(abs(targetCents - clearedBalance))
            return String(format: String(localized: "reconcile.adjustmentSubtracts"), amount)
        default:
            return String(localized: "reconcile.allReconciled")
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text(String(localized: "reconcile.bankBalanceHeading"))
                        .font(.subheadline)
                        .accessibilityIdentifier("reconcile.bankBalanceHeading")
                        .accessibilityAddTraits(.isHeader)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)

                    HStack(alignment: .center, spacing: 12) {
                        Button {
                            isNegative.toggle()
                        } label: {
                            Image(systemName: isNegative ? "minus" : "plus")
                                .font(.system(size: signGlyphSize, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: signButtonSize, height: signButtonSize)
                                .background(Color.accentColor.opacity(0.14), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Amount sign")
                        .accessibilityValue(isNegative ? "−" : "+")
                        .accessibilityHint(String(localized: "reconcile.amountSignHint"))
                        .accessibilityIdentifier("reconcile.sign")

                        if !currencyAffixes.prefix.isEmpty {
                            Text(currencyAffixes.prefix)
                                .font(currencyAffixFont)
                        }

                        if isLoading {
                            ProgressView()
                                .frame(minWidth: amountMinWidth)
                                .accessibilityIdentifier("reconcile.balance.loading")
                        } else {
                            AmountInputField(
                                text: $balanceText,
                                conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                                alignment: .center,
                                textStyle: .extraLargeTitle,
                                weight: .bold,
                                autofocus: true,
                                onToggleSign: { isNegative.toggle() }
                            )
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: amountMinWidth)
                            .accessibilityIdentifier("reconcile.balance")
                        }

                        if !currencyAffixes.suffix.isEmpty {
                            Text(currencyAffixes.suffix)
                                .font(currencyAffixFont)
                        }

                        Color.clear
                            .frame(width: signButtonSize, height: 1)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                    Capsule()
                        .fill(Color.accentColor.opacity(0.9))
                        .frame(width: 220, height: 2)

                    VStack(spacing: 0) {
                        summaryRow(
                            title: String(localized: "reconcile.inActual"),
                            value: clearedBalance.map { budgetStore.reconciliationAmount($0) } ?? "—",
                            identifier: "reconcile.inActual"
                        )

                        Divider()
                            .overlay(Color.primary.opacity(0.08))

                        summaryRow(
                            title: String(localized: "reconcile.difference"),
                            value: targetCents.flatMap { target in
                                clearedBalance.map {
                                    budgetStore.reconciliationAmount(target - $0, signed: true)
                                }
                            } ?? "—",
                            identifier: "reconcile.difference"
                        )
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                    )

                    Text(reconciliationMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("reconcile.explanation")

                    Button {
                        guard let targetCents else { return }
                        onReconcile(targetCents)
                        dismiss()
                    } label: {
                        Text("Reconcile")
                            .font(.headline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(targetCents == nil || isLoading)
                    .accessibilityIdentifier("reconcile.submit")
                }
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .background(Color(uiColor: .systemBackground))
            .background(alignment: .topLeading) {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel("Reconcile")
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("reconcile.title")
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                let balance = await budgetStore.clearedBalance(accountId: account.id)
                guard !Task.isCancelled else { return }

                clearedBalance = balance
                if balanceText.isEmpty, let balance {
                    isNegative = balance < 0
                    balanceText = AmountInputField.text(
                        for: abs(Double(balance)) / 100,
                        conventionalAmountEntry: budgetStore.conventionalAmountEntry
                    )
                }
                isLoading = false
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func summaryRow(title: String, value: String, identifier: String) -> some View {
        HStack {
            Text(title)
                .font(.body)
                .accessibilityIdentifier(identifier + ".label")
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .accessibilityIdentifier(identifier + ".value")
        }
        .padding(.vertical, 8)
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
