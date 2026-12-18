import SwiftUI

struct PayeePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var budgetStore: BudgetStore

    @Binding var nearbyPayees: [NearbyPayee]
    let transferFromAccountId: String?
    /// Accounts offered as a transfer, the way Actual lists "Transfer to/from"
    /// payees: choosing one makes the transaction a transfer to or from that
    /// account. Empty hides the section (split lines, which can't transfer
    /// through this list, use `transferFromAccountId` instead).
    let transferAccounts: [Account]
    let accountsOnly: Bool
    let onSelectAccount: (Account) -> Void
    let onSelect: (Payee) -> Void
    let onCommit: (String) -> Void
    let onDeleteNearby: (NearbyPayee) -> Void

    @State private var searchText: String
    @State private var searchSelection: TextSelection?
    @State private var hasAutoSelectedAll = false
    @State private var suggestedPayees: [Payee] = []
    @FocusState private var searchFocused: Bool

    init(
        payeeName: String,
        nearbyPayees: Binding<[NearbyPayee]>,
        transferFromAccountId: String? = nil,
        transferAccounts: [Account] = [],
        accountsOnly: Bool = false,
        onSelectAccount: @escaping (Account) -> Void = { _ in },
        onSelect: @escaping (Payee) -> Void,
        onCommit: @escaping (String) -> Void,
        onDeleteNearby: @escaping (NearbyPayee) -> Void
    ) {
        _nearbyPayees = nearbyPayees
        self.transferFromAccountId = transferFromAccountId
        self.transferAccounts = transferAccounts
        self.accountsOnly = accountsOnly
        self.onSelectAccount = onSelectAccount
        self.onSelect = onSelect
        self.onCommit = onCommit
        self.onDeleteNearby = onDeleteNearby
        _searchText = State(initialValue: payeeName)
    }

    /// Select the whole pre-filled payee name so the first keystroke replaces
    /// it instead of appending to it (GH #486).
    private func selectAllSearchText() {
        searchSelection = TextSelection(range: searchText.startIndex..<searchText.endIndex)
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPayees: [Payee] {
        Self.filteredPayees(
            from: budgetStore.payees,
            accounts: budgetStore.accounts,
            transferFromAccountId: transferFromAccountId,
            searchText: trimmedSearchText
        )
    }

    /// The accounts matching the search, in the order given (callers pass them
    /// on-budget first). An empty search lists them all.
    nonisolated static func transferAccounts(
        matching searchText: String,
        in accounts: [Account]
    ) -> [Account] {
        guard !searchText.isEmpty else { return accounts }
        return accounts.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    nonisolated static func allowedPayees(_ payees: [Payee]) -> [Payee] {
        payees.filter { payee in
            !payee.tombstone && payee.transferAccountId == nil
        }
    }

    nonisolated static func filteredPayees(
        from payees: [Payee],
        searchText: String
    ) -> [Payee] {
        filteredPayees(
            from: payees, accounts: [], transferFromAccountId: nil,
            searchText: searchText
        )
    }

    nonisolated static func filteredPayees(
        from payees: [Payee],
        accounts: [Account],
        transferFromAccountId: String?,
        searchText: String
    ) -> [Payee] {
        let accountNames = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let openAccountIds = Set(accounts.filter { !$0.closed }.map(\.id))
        let usablePayees = payees.filter { payee in
            guard !payee.tombstone else { return false }
            guard let transferAccountId = payee.transferAccountId else { return true }
            return transferFromAccountId != nil
                && transferAccountId != transferFromAccountId
                && openAccountIds.contains(transferAccountId)
        }
        func name(_ payee: Payee) -> String {
            displayName(for: payee, accountNames: accountNames)
        }

        guard !searchText.isEmpty else {
            let sorted = usablePayees.sorted {
                name($0).localizedCaseInsensitiveCompare(name($1))
                    == .orderedAscending
            }
            guard transferFromAccountId != nil else {
                return Array(sorted.prefix(20))
            }
            return Array(sorted.filter { $0.transferAccountId == nil }.prefix(20))
                + sorted.filter { $0.transferAccountId != nil }
        }

        let lower = searchText.lowercased()

        return usablePayees
            .filter { name($0).localizedCaseInsensitiveContains(searchText) }
            .sorted { lhs, rhs in
                let lhsName = name(lhs)
                let rhsName = name(rhs)
                let lhsPrefix = lhsName.lowercased().hasPrefix(lower)
                let rhsPrefix = rhsName.lowercased().hasPrefix(lower)

                if lhsPrefix != rhsPrefix {
                    return lhsPrefix
                }

                return lhsName.localizedCaseInsensitiveCompare(rhsName)
                    == .orderedAscending
            }
            .prefix(20)
            .map(\.self)
    }

    nonisolated static func displayName(
        for payee: Payee,
        accounts: [Account]
    ) -> String {
        displayName(
            for: payee,
            accountNames: Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        )
    }

    private nonisolated static func displayName(
        for payee: Payee,
        accountNames: [String: String]
    ) -> String {
        guard let accountId = payee.transferAccountId,
              let accountName = accountNames[accountId] else { return payee.name }
        return "\(String(localized: "Transfer")): \(accountName)"
    }

    private var nonSuggestedPayees: [Payee] {
        filteredPayees.filter { payee in
            !suggestedPayees.contains { suggestedPayee in
                suggestedPayee.id == payee.id
            }
        }
    }

    private var canCommitCustomPayee: Bool {
        Self.canCommitCustomPayee(
            searchText: trimmedSearchText,
            payees: budgetStore.payees
        )
    }

    nonisolated static func canCommitCustomPayee(
        searchText: String,
        payees: [Payee]
    ) -> Bool {
        guard !searchText.isEmpty else {
            return false
        }

        return !payees.contains { payee in
            !payee.tombstone &&
                payee.transferAccountId == nil &&
                payee.name.caseInsensitiveCompare(searchText) == .orderedSame
        }
    }

    nonisolated static func committedPayeeId(
        currentName: String,
        currentId: String?,
        committedName: String
    ) -> String? {
        currentName == committedName ? currentId : nil
    }

    private func payeeButton(_ payee: Payee) -> some View {
        Button {
            onSelect(payee)
        } label: {
            Label {
                Text(Self.displayName(for: payee, accounts: budgetStore.accounts))
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var matchingTransferAccounts: [Account] {
        Self.transferAccounts(matching: trimmedSearchText, in: transferAccounts)
    }

    private var transferAccountsSection: some View {
        Section("Transfer to / from") {
            ForEach(matchingTransferAccounts) { account in
                Button {
                    onSelectAccount(account)
                } label: {
                    Label {
                        Text(account.name)
                            .foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "arrow.left.arrow.right")
                            .foregroundStyle(.secondary)
                            .font(.footnote)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("payeePicker.transfer.\(account.id)")
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !accountsOnly, trimmedSearchText.isEmpty {
                    if !nearbyPayees.isEmpty {
                        Section("Nearby") {
                            ForEach(nearbyPayees.prefix(5)) { nearby in
                                Button {
                                    onSelect(nearby.payee)
                                } label: {
                                    HStack {
                                        Image(systemName: "location.fill")
                                            .foregroundStyle(.secondary)
                                            .font(.footnote)
                                        Text(nearby.payee.name)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(LocationUtils.formatDistance(meters: nearby.distanceMeters))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        onDeleteNearby(nearby)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    if !suggestedPayees.isEmpty {
                        Section("Suggested Payees") {
                            ForEach(suggestedPayees.prefix(5)) { payee in
                                payeeButton(payee)
                            }
                        }
                    }
                }

                if !matchingTransferAccounts.isEmpty {
                    transferAccountsSection
                }

                if !accountsOnly, trimmedSearchText.isEmpty {
                    if !nonSuggestedPayees.isEmpty {
                        Section("Payees") {
                            ForEach(nonSuggestedPayees) { payee in
                                payeeButton(payee)
                            }
                        }
                    }
                } else if !accountsOnly, !filteredPayees.isEmpty {
                    Section("Suggestions") {
                        ForEach(filteredPayees) { payee in
                            payeeButton(payee)
                        }
                    }
                }

                if !accountsOnly, canCommitCustomPayee {
                    Section {
                        Button {
                            onCommit(trimmedSearchText)
                        } label: {
                            HStack {
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(.tint)
                                Text(String(format: String(localized: "Use \"%@\""), trimmedSearchText))
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                }
            }
            // Not a pinnedBar: a field in a safeAreaBar drops the select-all
            // TextSelection write, so typing appended to the pre-filled name
            // again (GH #486).
            .safeAreaInset(edge: .top, spacing: 0) {
                searchBar.background(.bar)
            }
            .navigationTitle("Payee")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.immediately)
            .onAppear {
                searchFocused = true
            }
            .onChange(of: searchFocused) { _, focused in
                // Select the pre-filled name only when focus first lands.
                // Re-selecting on every refocus would wipe a query the user
                // typed before scrolling (GH #486 review).
                guard focused, !hasAutoSelectedAll else { return }
                hasAutoSelectedAll = true
                selectAllSearchText()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        if accountsOnly {
                            dismiss()
                        } else {
                            onCommit(trimmedSearchText)
                        }
                    }
                }
            }
            // Nearby and suggested payees arrive after the list is up, above
            // the rows a finger may already be heading for: ease them in.
            .animation(AppAnimation.appearance, value: nearbyPayees.isEmpty)
            .animation(AppAnimation.appearance, value: suggestedPayees.isEmpty)
            .task {
                suggestedPayees = await Self.allowedPayees(
                    budgetStore.fetchCommonPayees()
                )
            }
        }
        .tint(.primary)
    }
}

/// The picker's search field. `TextField(_:text:selection:)` (iOS 16+) is the
/// whole fix for GH #486: writing a select-all `TextSelection` while the field
/// is focused makes the first keystroke replace the pre-filled name — the
/// `.searchable` drawer field ignores `.searchSelection` writes entirely.
private extension PayeePickerView {
    var searchBar: some View {
        PickerSearchBar(text: $searchText, clearButtonIdentifier: "payeePicker.clearSearch") {
            TextField("Search payees", text: $searchText, selection: $searchSelection)
                .focused($searchFocused)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { searchFocused = false }
        }
    }
}

struct PickerSearchBar<Field: View>: View {
    @Binding private var text: String
    private let clearButtonIdentifier: String
    private let field: () -> Field

    init(
        text: Binding<String>,
        clearButtonIdentifier: String,
        @ViewBuilder field: @escaping () -> Field
    ) {
        _text = text
        self.clearButtonIdentifier = clearButtonIdentifier
        self.field = field
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            field()
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(clearButtonIdentifier)
                .accessibilityLabel("Clear text")
            }
        }
        // The capsule and margins of the system search field the transaction
        // lists show, so a search doesn't sit flush against the edge. Shared
        // with `CapsuleSearchField`, so the two can't drift apart.
        .frame(minHeight: 44)
        .padding(.horizontal, 12)
        .glassOnIOS26(in: Capsule()) { $0.background(.quaternary, in: Capsule()) }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
