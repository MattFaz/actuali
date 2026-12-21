import SwiftUI

/// Searchable account list: a sheet from the transaction form's account row
/// when its menu would be too long, and pushed in receipt review.
/// A search bar is pinned above the list. Reuses `AccountListBucket` to mirror
/// the Accounts tab layout (On Budget first, then Off Budget).
struct AccountPickerView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedAccountId: String
    let accounts: [Account]
    /// The transaction form presents this as a sheet, like its payee and
    /// category pickers: an X to close, and focus that rises with the sheet.
    var inSheet = false
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        List {
            bucketSection(String(localized: "On Budget"), onBudgetBuckets)
            bucketSection(String(localized: "Off Budget"), offBudgetBuckets)
        }
        .navigationTitle(String(localized: "Account"))
        .tint(.primary)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if onBudgetBuckets.isEmpty, offBudgetBuckets.isEmpty, !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PickerSearchBar(text: $searchText, clearButtonIdentifier: "accountPicker.clearSearch") {
                TextField(String(localized: "Search accounts"), text: $searchText)
                    .focused($isSearchFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { isSearchFocused = false }
                    .accessibilityIdentifier("accountPicker.searchField")
            }
        }
        .toolbar {
            if inSheet {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("accountPicker.close")
                }
            }
        }
        .task {
            // A push must settle before UIKit can claim the first responder
            // for its destination; a sheet takes it as it rises.
            if !inSheet {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            isSearchFocused = true
        }
    }

    @ViewBuilder
    private func bucketSection(_ title: String, _ buckets: [AccountListBucket]) -> some View {
        if !buckets.isEmpty {
            Section(title) {
                ForEach(buckets) { bucket in
                    if let group = bucket.group {
                        Text(group.name)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(bucket.accounts) { account in
                        accountRow(account)
                    }
                }
            }
        }
    }

    private func accountRow(_ account: Account) -> some View {
        AccountPickerRow(
            account: account,
            isSelected: selectedAccountId == account.id
        ) {
            selectedAccountId = account.id
            dismiss()
        }
    }

    private var filteredAccounts: [Account] {
        AccountsListView.filterAccounts(accounts, groups: budgetStore.accountGroups, matching: searchText)
    }

    private var onBudgetBuckets: [AccountListBucket] {
        AccountListBucket.buckets(
            for: filteredAccounts.filter { !$0.offBudget },
            groups: budgetStore.accountGroups
        )
    }

    private var offBudgetBuckets: [AccountListBucket] {
        AccountListBucket.buckets(
            for: filteredAccounts.filter(\.offBudget),
            groups: budgetStore.accountGroups
        )
    }
}

private struct AccountPickerRow: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @ObservedObject private var iconStore = AccountIconCustomizationStore.shared
    let account: Account
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var photo: UIImage?

    private var customization: AccountIconCustomization? {
        iconStore.customization(for: budgetStore.currentBudgetId, accountID: account.id)
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                if iconStore.iconsEnabled(for: budgetStore.currentBudgetId) {
                    AccountTypeAvatar(
                        account: account,
                        hasLoan: budgetStore.activeLoanConfig(for: account.id) != nil,
                        hasDeposit: budgetStore.activeDepositConfig(for: account.id) != nil,
                        hasCreditCard: budgetStore.activeCreditCardCycle(for: account.id) != nil,
                        customSymbol: customization?.symbolName,
                        customTintHex: customization?.tintHex,
                        customImage: photo,
                        size: 28
                    )
                    .accessibilityHidden(true)
                }
                Text(account.name)
                    .foregroundStyle(.primary)
                Spacer()
                Text(budgetStore.displayBalance(account.balance))
                    .foregroundStyle(.secondary)
                    .font(.callout)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
        .accessibilityIdentifier("accountPicker.account.\(account.id)")
        .task(id: (customization?.photoFilename ?? customization?.logoURL).map { "\($0)|\(iconStore.photoRevision)" }) {
            photo = nil
            guard let budgetID = budgetStore.currentBudgetId,
                  customization?.photoFilename != nil || customization?.logoURL != nil else { return }
            let image = await iconStore.loadImage(for: budgetID, accountID: account.id)
            guard !Task.isCancelled else { return }
            photo = image
        }
    }
}
