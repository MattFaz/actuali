import SwiftUI
import UIKit

/// Value-based routes for the phone stack. Typed rather than a
/// `NavigationPath` so a notification tap can reset the stack onto All
/// Accounts, and a save can tell when All Accounts is already showing.
private enum AccountsRoute: Hashable {
    case allAccounts
    case onBudgetTransactions
    case offBudgetTransactions
    case account(Account)
}

/// Which detail the iPad's split layout is showing. Accounts are held by id,
/// not by value: the `Account` struct changes on every sync (balances move),
/// and a stored value would stop matching its row the moment it did.
private enum AccountSelection: Hashable {
    case allAccounts
    case onBudgetTransactions
    case offBudgetTransactions
    case account(String)
}

/// One row of a budget section in the accounts list: a group header, or an
/// account under the header above it.
enum AccountListRow: Identifiable {
    case header(AccountListBucket)
    case account(Account, offset: Int, bucket: AccountListBucket)

    var id: String {
        switch self {
        case .header(let bucket): "group.\(bucket.id)"
        case .account(let account, _, _): account.id
        }
    }
}

struct AccountListBucket: Identifiable {
    let id: String
    let group: AccountGroup?
    let accounts: [Account]

    nonisolated static func buckets(for accounts: [Account], groups: [AccountGroup]) -> [AccountListBucket] {
        var buckets: [AccountListBucket] = []
        let groupIds = Set(groups.map(\.id))
        let ungrouped = accounts.filter { $0.groupId.map(groupIds.contains) != true }
        if !ungrouped.isEmpty {
            buckets.append(AccountListBucket(id: "ungrouped", group: nil, accounts: ungrouped))
        }
        for group in groups {
            let members = accounts.filter { $0.groupId == group.id }
            if !members.isEmpty {
                buckets.append(AccountListBucket(id: group.id, group: group, accounts: members))
            }
        }
        return buckets
    }
}

struct AccountGroupDropTarget: Equatable {
    let before: String?
}

/// A month's totals carried together with the month they were fetched for.
/// The two travel as one so the summary card can't caption August's figures
/// with September, which is exactly what happens when the calendar rolls over
/// under a view that reads "now" afresh on every render.
struct AccountsMonthTotals: Equatable {
    let month: String
    let period: ClosedRange<Date>?
    let totals: BudgetDatabase.AccountsMonthSummary
}

/// What the month summary is fetched from, so one `.task(id:)` reloads it
/// when either changes.
private struct MonthSummaryInputs: Equatable {
    let dataVersion: Int
    let excludedFromSpent: Set<String>
    let monthStartRule: MonthStartRule
}

struct AccountsListView: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @StateObject private var notificationRouter = NotificationRouter.shared
    @Environment(\.isWideLayout) private var isWideLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sideMargin) private var sideMargin
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.windowHorizontalInsets) private var windowInsets
    @State private var path: [AccountsRoute] = []
    @State private var showingAddAccount = false
    @State private var showingAccountGroups = false
    @State private var isReordering = false
    @AppStorage("accountsCollapsedAccountGroupIDs") private var collapsedAccountGroupIDs = ""
    @State private var accountGroupBackgroundOverrides: [String: Bool] = [:]
    @State private var pendingAccountGroupTransitions: Set<String> = []
    @State private var showingCreditCards = false
    @State private var showingLoans = false
    @State private var showingDeposits = false
    @State private var showingBills = false
    @State private var showingPendingImports = false
    @StateObject private var pendingImportStore = PendingImportStore.shared
    /// Split layout only. Starts on All Accounts so the detail column has
    /// something in it at launch instead of an empty pane.
    @State private var selection: AccountSelection? = .allAccounts
    /// This month's money in and out, for the summary card. nil until the
    /// first fetch lands.
    @State private var monthSummary: AccountsMonthTotals?
    @State private var accountSearchText = ""
    @State private var isAccountSearchActive = false
    @FocusState private var isAccountSearchFocused: Bool

    private var collapsedAccountGroups: Set<String> {
        get { Set(collapsedAccountGroupIDs.split(separator: ",").map(String.init)) }
        set { collapsedAccountGroupIDs = newValue.sorted().joined(separator: ",") }
    }

    /// Independent expand/collapse state per section, persisted so a
    /// collapsed section stays collapsed across launches — same contract as
    /// the budget tab's collapsedBudgetGroups.
    @AppStorage("accountsOnBudgetExpanded") private var isOnBudgetExpanded = true
    @AppStorage("accountsOffBudgetExpanded") private var isOffBudgetExpanded = true
    @AppStorage("accountsClosedExpanded") private var isClosedExpanded = true

    /// Two real columns, or tap-and-push? `WideLayout` decides: a window too
    /// narrow for a second column would only get the sidebar as a drawer over
    /// the content, which is worse than the phone's push navigation.
    private var usesSplitLayout: Bool {
        isWideLayout
    }

    var totalBalance: Int {
        budgetStore.accounts.sumBalance
    }

    var onBudgetAccounts: [Account] {
        budgetStore.accounts.filter { !$0.offBudget && !$0.closed }
    }

    var offBudgetAccounts: [Account] {
        budgetStore.accounts.filter { $0.offBudget && !$0.closed }
    }

    var closedAccounts: [Account] {
        budgetStore.visibleClosedAccounts
    }

    /// Section totals always cover the whole section, search or not, so a
    /// header's number never silently changes meaning while filtering.
    var onBudgetTotal: Int {
        onBudgetAccounts.sumBalance
    }

    var offBudgetTotal: Int {
        offBudgetAccounts.sumBalance
    }

    var closedTotal: Int {
        closedAccounts.sumBalance
    }

    private var onBudgetBuckets: [AccountListBucket] {
        accountBuckets(for: filteredOnBudgetAccounts)
    }

    private var offBudgetBuckets: [AccountListBucket] {
        accountBuckets(for: filteredOffBudgetAccounts)
    }

    private func accountBuckets(for accounts: [Account]) -> [AccountListBucket] {
        AccountListBucket.buckets(for: accounts, groups: budgetStore.accountGroups)
    }

    /// A budget section as one flat run of rows, so a single `onMove` can
    /// carry an account across groups. Reorders go through `onMove` because
    /// on iPhone a row's `dropDestination` never fires when the drag starts
    /// in the same List (FB12980427).
    private func accountListRows(for buckets: [AccountListBucket]) -> [AccountListRow] {
        buckets.flatMap { bucket -> [AccountListRow] in
            let header: [AccountListRow] = bucket.group == nil ? [] : [.header(bucket)]
            let isExpanded = bucket.group.map { isSearchingAccounts || isReordering || !collapsedAccountGroups.contains($0.id) } ?? true
            guard isExpanded else { return header }
            return header + bucket.accounts.enumerated().map { .account($1, offset: $0, bucket: bucket) }
        }
    }

    /// Where a List move to `destination` lands: straight after the row
    /// above it, so below a header means the top of that group (collapsed
    /// or not). `destination` indexes the rows before the move, as List
    /// reports it.
    nonisolated static func dropSlot(in rows: [AccountListRow], at destination: Int) -> (bucket: AccountListBucket, index: Int)? {
        switch rows.prefix(destination).last {
        case .header(let bucket):
            (bucket, 0)
        case .account(_, let offset, let bucket):
            (bucket, offset + 1)
        case nil:
            if case .account(_, _, let bucket) = rows.first {
                (bucket, 0)
            } else {
                nil
            }
        }
    }

    /// ponytail: derive a group's anchor from native List move indices and the
    /// synced group order; no second drag engine or local-only ordering state.
    nonisolated static func groupDropTarget(
        in rows: [AccountListRow],
        at destination: Int,
        moving groupId: String,
        fullOrder: [String]
    ) -> AccountGroupDropTarget? {
        let visibleOrder = rows.compactMap { row -> String? in
            if case .header(let bucket) = row {
                return bucket.group?.id
            }
            return nil
        }
        guard visibleOrder.count > 1, visibleOrder.contains(groupId), fullOrder.contains(groupId) else {
            return nil
        }

        let remainingVisible = visibleOrder.filter { $0 != groupId }
        let insertionIndex = rows.prefix(destination).reduce(into: 0) { count, row in
            if case .header(let bucket) = row, let id = bucket.group?.id, id != groupId {
                count += 1
            }
        }
        var reordered = remainingVisible
        reordered.insert(groupId, at: min(insertionIndex, reordered.count))
        guard reordered != visibleOrder, let position = reordered.firstIndex(of: groupId) else { return nil }
        if reordered.indices.contains(position + 1) {
            return AccountGroupDropTarget(before: reordered[position + 1])
        }

        // Groups without accounts in this budget section still occupy the
        // shared order; anchor after the last visible group without moving them.
        let remainingFullOrder = fullOrder.filter { $0 != groupId }
        guard position > 0,
              let previousIndex = remainingFullOrder.firstIndex(of: reordered[position - 1]) else { return nil }
        let nextIndex = remainingFullOrder.index(after: previousIndex)
        return AccountGroupDropTarget(
            before: remainingFullOrder.indices.contains(nextIndex) ? remainingFullOrder[nextIndex] : nil
        )
    }

    nonisolated static func groupMoveTarget(
        in groups: [AccountGroup],
        from source: IndexSet,
        to destination: Int
    ) -> AccountGroupDropTarget? {
        guard source.count == 1,
              let index = source.first,
              groups.indices.contains(index),
              (0...groups.count).contains(destination) else { return nil }
        var reordered = groups
        reordered.move(fromOffsets: source, toOffset: destination)
        guard reordered.map(\.id) != groups.map(\.id),
              let moved = reordered.firstIndex(where: { $0.id == groups[index].id }) else { return nil }
        return AccountGroupDropTarget(
            before: reordered.indices.contains(moved + 1) ? reordered[moved + 1].id : nil
        )
    }

    private func moveRow(in rows: [AccountListRow]) -> (IndexSet, Int) -> Void {
        { source, destination in
            guard let from = source.first, rows.indices.contains(from) else { return }
            switch rows[from] {
            case .account(let account, _, _):
                guard let slot = Self.dropSlot(in: rows, at: destination) else { return }
                Task {
                    do {
                        try await budgetStore.dropAccount(
                            account.id, at: slot.index, among: slot.bucket.accounts, groupId: slot.bucket.group?.id
                        )
                    } catch {
                        budgetStore.error = error.localizedDescription
                    }
                }
            case .header(let bucket):
                guard budgetStore.canReorderAccountGroups,
                      let group = bucket.group,
                      let target = Self.groupDropTarget(
                          in: rows,
                          at: destination,
                          moving: group.id,
                          fullOrder: budgetStore.accountGroups.map(\.id)
                      ) else { return }
                Task {
                    do {
                        try await budgetStore.moveAccountGroup(id: group.id, before: target.before)
                    } catch {
                        budgetStore.error = error.localizedDescription
                    }
                }
            }
        }
    }

    /// The margin the rows' card has to supply itself, per edge — see
    /// `SideMargin.cardMargins`.
    private var cardMargins: EdgeInsets {
        SideMargin.cardMargins(sizeClass: sizeClass, safeArea: windowInsets, margin: sideMargin)
    }

    private var accountRowInsets: EdgeInsets? {
        Self.rowInsets(sizeClass: sizeClass, cardMargins: cardMargins)
    }

    /// The horizontal padding account rows keep inside their card. `nil` (the
    /// stock insets) on a plain phone, so its rows don't move. Elsewhere set
    /// explicitly: the list's automatic insets follow the window rather than the
    /// capped column — on a wide window they shrink to nothing, leaving the
    /// chevron on the card edge — and beside a side bar the content has to follow
    /// its card in. Only `leading`/`trailing` are read.
    nonisolated static func rowInsets(
        sizeClass: UserInterfaceSizeClass?,
        cardMargins: EdgeInsets
    ) -> EdgeInsets? {
        guard sizeClass == .regular || cardMargins != EdgeInsets() else { return nil }
        return EdgeInsets(top: 0, leading: 16 + cardMargins.leading, bottom: 0, trailing: 16 + cardMargins.trailing)
    }

    @ViewBuilder
    private func accountListRow(_ row: AccountListRow, among buckets: [AccountListBucket], linked: Bool) -> some View {
        switch row {
        case .header(let bucket):
            if let group = bucket.group {
                AccountGroupListHeader(
                    group: group,
                    total: bucket.accounts.sumBalance,
                    rowPosition: accountGroupHeaderRowPosition(for: bucket, among: buckets),
                    isExpanded: isSearchingAccounts || isReordering || !collapsedAccountGroups.contains(group.id),
                    isBackgroundClear: accountGroupBackgroundIsClear(group.id),
                    allowsCollapse: !isSearchingAccounts && !isReordering,
                    totalTrailingPadding: linked ? 24 : 0,
                    unreviewedCount: bucket.accounts.reduce(0) {
                        $0 + budgetStore.unreviewedCount(forAccountId: $1.id)
                    },
                    cardMargins: cardMargins,
                    action: { toggleAccountGroup(group.id) }
                )
                .moveDisabled(!isReordering || !budgetStore.canReorderAccountGroups)
            }
        case .account(let account, let offset, let bucket):
            if bucket.group != nil {
                accountCell(account, linked: linked)
                    .horizontalRowInsets(accountRowInsets)
                    .listRowSeparator(offset == bucket.accounts.count - 1 ? .hidden : .visible)
                    .listRowBackground(
                        groupedAccountRowBackground(at: offset, in: bucket, among: buckets)
                            .padding(cardMargins)
                    )
                    .moveDisabled(!isReordering)
            } else {
                accountCell(account, linked: linked)
                    .horizontalRowInsets(accountRowInsets)
                    .listRowBackground(
                        AccountGroupRowBackground(
                            position: AccountGroupRowLayout.position(
                                roundsTop: offset == 0,
                                roundsBottom: offset == bucket.accounts.count - 1
                            )
                        )
                        .padding(cardMargins)
                    )
                    .moveDisabled(!isReordering)
            }
        }
    }

    /// What a sync brought in is gone through where pending imports are.
    private func showNewTransactions() {
        budgetStore.dismissBankSyncNotice()
        showingPendingImports = true
    }

    /// Phone rows push the account; iPad sidebar rows drive the selection.
    @ViewBuilder
    private func accountCell(_ account: Account, linked: Bool) -> some View {
        if linked {
            NavigationLink(value: AccountsRoute.account(account)) { AccountRow(account: account) }
        } else {
            AccountRow(account: account)
                .tag(AccountSelection.account(account.id))
        }
    }

    /// Expand/collapse all touch only the open budget's groups; ids
    /// remembered for other budget files stay put (GH #130).
    nonisolated static func collapsedGroupIDs(
        _ collapsed: Set<String>, groupIDs: [String], collapsing: Bool
    ) -> String {
        let groups = collapsing ? collapsed.union(groupIDs) : collapsed.subtracting(groupIDs)
        return groups.sorted().joined(separator: ",")
    }

    private func toggleAccountGroup(_ id: String) {
        guard !pendingAccountGroupTransitions.contains(id) else { return }
        let isExpanding = collapsedAccountGroups.contains(id)
        pendingAccountGroupTransitions.insert(id)
        withTransaction(SwiftUI.Transaction(animation: nil)) {
            accountGroupBackgroundOverrides[id] = isExpanding
        }
        Task { @MainActor in
            await Task.yield()
            withAnimation(AppAnimation.disclosure) {
                var collapsedGroups = collapsedAccountGroups
                if isExpanding {
                    collapsedGroups.remove(id)
                } else {
                    collapsedGroups.insert(id)
                }
                collapsedAccountGroupIDs = collapsedGroups.sorted().joined(separator: ",")
            }
            await Task.yield()
            withTransaction(SwiftUI.Transaction(animation: nil)) {
                accountGroupBackgroundOverrides[id] = nil
            }
            pendingAccountGroupTransitions.remove(id)
        }
    }

    private func accountGroupBackgroundIsClear(_ id: String) -> Bool {
        if isSearchingAccounts {
            return true
        }
        return accountGroupBackgroundOverrides[id] ?? !collapsedAccountGroups.contains(id)
    }

    private func groupedAccountRowsRoundBottom(for bucket: AccountListBucket, among buckets: [AccountListBucket]) -> Bool {
        guard let index = buckets.firstIndex(where: { $0.id == bucket.id }),
              buckets.indices.contains(index + 1),
              let nextGroup = buckets[index + 1].group
        else { return true }
        return accountGroupBackgroundIsClear(nextGroup.id)
    }

    private func groupedAccountRowBackground(at index: Int, in bucket: AccountListBucket, among buckets: [AccountListBucket]) -> AccountGroupRowBackground {
        let roundsBottom = index == bucket.accounts.count - 1 && groupedAccountRowsRoundBottom(for: bucket, among: buckets)
        return AccountGroupRowBackground(
            position: AccountGroupRowLayout.position(roundsTop: index == 0, roundsBottom: roundsBottom)
        )
    }

    private func accountGroupHeaderRowPosition(for bucket: AccountListBucket, among buckets: [AccountListBucket]) -> AccountGroupRowPosition {
        let index = buckets.firstIndex(where: { $0.id == bucket.id }) ?? 0
        return AccountGroupRowLayout.position(
            roundsTop: index == 0,
            roundsBottom: groupedAccountRowsRoundBottom(for: bucket, among: buckets)
        )
    }

    private func closedRowBackground(at index: Int) -> AccountGroupRowBackground {
        AccountGroupRowBackground(position: AccountGroupRowLayout.position(
            roundsTop: index == 0,
            roundsBottom: index == filteredClosedAccounts.count - 1
        ))
    }

    private var filteredOnBudgetAccounts: [Account] {
        filterAccountsAndGroups(onBudgetAccounts)
    }

    private var filteredOffBudgetAccounts: [Account] {
        filterAccountsAndGroups(offBudgetAccounts)
    }

    private var filteredClosedAccounts: [Account] {
        Self.filterAccounts(closedAccounts, matching: accountSearchText)
    }

    private func filterAccountsAndGroups(_ accounts: [Account]) -> [Account] {
        Self.filterAccounts(accounts, groups: budgetStore.accountGroups, matching: accountSearchText)
    }

    /// Matches an account by its own name or by its custom group's name.
    nonisolated static func filterAccounts(_ accounts: [Account], groups: [AccountGroup], matching query: String) -> [Account] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return accounts }
        let matchingGroupIds = Set(groups
            .filter { $0.name.localizedCaseInsensitiveContains(query) }
            .map(\.id))
        return accounts.filter { account in
            account.name.localizedCaseInsensitiveContains(query) ||
                account.groupId.map(matchingGroupIds.contains) == true
        }
    }

    private var isSearchingAccounts: Bool {
        !accountSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasNoSearchResults: Bool {
        isSearchingAccounts
            && filteredOnBudgetAccounts.isEmpty
            && filteredOffBudgetAccounts.isEmpty
            && filteredClosedAccounts.isEmpty
    }

    var body: some View {
        Group {
            // A wide iPad window puts the account list beside its transactions
            // instead of pushing to them.
            if usesSplitLayout {
                splitLayout
            } else {
                stackLayout
            }
        }
        .initialSyncBanner()
        // Outside both navigation containers, not on the list root: a pushed
        // account screen (where Sync from Bank lives) covers the root, and an
        // alert there waits until the user backs out to present.
        .alert("Bank Sync", isPresented: bankSyncAlertBinding) {
            Button(String(localized: "common.ok"), role: .cancel) { budgetStore.bankSyncSummary = nil }
        } message: {
            Text(budgetStore.bankSyncSummary ?? "")
        }
        // A clean sync says so without stopping anyone; only problems get
        // the alert above.
        .overlay(alignment: .bottom) { bankSyncToast }
        .animation(AppAnimation.appearance, value: budgetStore.bankSyncNotice)
        // Only a sync someone asked for sets either of these, so the quiet
        // Wallet imports on foregrounding stay quiet. The return types are
        // spelled out because inferring them here times the type checker out.
        .sensoryFeedback(trigger: budgetStore.bankSyncNotice) { _, notice -> SensoryFeedback? in
            notice == nil ? nil : .success
        }
        .sensoryFeedback(trigger: budgetStore.bankSyncSummary) { _, summary -> SensoryFeedback? in
            summary == nil ? nil : .warning
        }
    }

    /// At the bottom: a tappable toast at the top would take the toolbar's
    /// taps for as long as it shows.
    @ViewBuilder
    private var bankSyncToast: some View {
        if let notice = budgetStore.bankSyncNotice {
            if notice.offersReview {
                Button(action: showNewTransactions) {
                    ToastView(text: notice.text, actionTitle: String(localized: "Review"), edge: .bottom)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bankSync.review")
            } else {
                ToastView(text: notice.text, edge: .bottom)
                    .allowsHitTesting(false)
            }
        }
    }

    /// The phone layout: tap an account, push its transactions.
    private var stackLayout: some View {
        NavigationStack(path: $path) {
            withChrome {
                if hasNoAccounts {
                    emptyState
                } else {
                    List {
                        monthStatsRow
                        if !filteredOnBudgetAccounts.isEmpty {
                            Section {
                                if isOnBudgetExpanded || isSearchingAccounts || isReordering {
                                    let rows = accountListRows(for: onBudgetBuckets)
                                    ForEach(rows) { row in
                                        accountListRow(row, among: onBudgetBuckets, linked: true)
                                    }
                                    .onMove(perform: moveRow(in: rows))
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "on-budget",
                                    title: String(localized: "On Budget"),
                                    total: onBudgetTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isOnBudgetExpanded,
                                    allowsCollapse: !isSearchingAccounts && !isReordering,
                                    onShowTransactions: { path.append(.onBudgetTransactions) }
                                )
                            }
                            .listSectionSeparator(.hidden)
                        }
                        if !filteredOffBudgetAccounts.isEmpty {
                            Section {
                                if isOffBudgetExpanded || isSearchingAccounts || isReordering {
                                    let rows = accountListRows(for: offBudgetBuckets)
                                    ForEach(rows) { row in
                                        accountListRow(row, among: offBudgetBuckets, linked: true)
                                    }
                                    .onMove(perform: moveRow(in: rows))
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "off-budget",
                                    title: String(localized: "Off Budget"),
                                    total: offBudgetTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isOffBudgetExpanded,
                                    allowsCollapse: !isSearchingAccounts && !isReordering,
                                    onShowTransactions: { path.append(.offBudgetTransactions) }
                                )
                            }
                            .listSectionSeparator(.hidden)
                        }
                        if !filteredClosedAccounts.isEmpty {
                            Section {
                                if isClosedExpanded || isSearchingAccounts {
                                    ForEach(Array(filteredClosedAccounts.enumerated()), id: \.element.id) { offset, account in
                                        NavigationLink(value: AccountsRoute.account(account)) {
                                            AccountRow(account: account)
                                        }
                                        .listRowBackground(closedRowBackground(at: offset))
                                    }
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "closed",
                                    title: String(localized: "Closed Accounts"),
                                    total: closedTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isClosedExpanded,
                                    allowsCollapse: !isSearchingAccounts
                                )
                            }
                        }
                    }
                    .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                    .pinnedSectionHeaders()
                    .pinnedBar(edge: .top, fallback: AnyShapeStyle(Color(.systemGroupedBackground))) {
                        pinnedSummary {
                            NavigationLink(value: AccountsRoute.allAccounts) { allAccountsCard }
                        }
                    }
                    // Stays on the List chain (not the chrome around it) so iOS
                    // can focus the native field, and after the summary inset so
                    // the fallback field opens above "All Accounts", at the top
                    // like every other screen's search.
                    .onDemandSearch(
                        text: $accountSearchText,
                        isPresented: $isAccountSearchActive,
                        isFocused: $isAccountSearchFocused,
                        prompt: "Search accounts",
                        accessibilityPrefix: "accounts"
                    )
                    // Capped like the transactions this pushes to, so a
                    // narrow-iPad account list doesn't stretch a row's balance
                    // an inch away from its name. Only here: the split
                    // layout's copy is a sidebar and sizes itself.
                    .readableWidth()
                }
            }
            .navigationDestination(for: AccountsRoute.self) { route in
                switch route {
                case .allAccounts: AccountTransactionsScreen()
                case .onBudgetTransactions: AccountTransactionsScreen(scope: .onBudget)
                case .offBudgetTransactions: AccountTransactionsScreen(scope: .offBudget)
                case .account(let account): AccountTransactionsScreen(account: account)
                }
            }
        }
    }

    /// The iPad layout: the same list as a sidebar, transactions alongside.
    private var splitLayout: some View {
        NavigationSplitView {
            withChrome {
                if hasNoAccounts {
                    emptyState
                } else {
                    List(selection: $selection) {
                        monthStatsRow
                        if !filteredOnBudgetAccounts.isEmpty {
                            Section {
                                if isOnBudgetExpanded || isSearchingAccounts || isReordering {
                                    let rows = accountListRows(for: onBudgetBuckets)
                                    ForEach(rows) { row in
                                        accountListRow(row, among: onBudgetBuckets, linked: false)
                                    }
                                    .onMove(perform: moveRow(in: rows))
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "on-budget",
                                    title: String(localized: "On Budget"),
                                    total: onBudgetTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isOnBudgetExpanded,
                                    allowsCollapse: !isSearchingAccounts && !isReordering,
                                    onShowTransactions: { selection = .onBudgetTransactions }
                                )
                            }
                            .listSectionSeparator(.hidden)
                        }
                        if !filteredOffBudgetAccounts.isEmpty {
                            Section {
                                if isOffBudgetExpanded || isSearchingAccounts || isReordering {
                                    let rows = accountListRows(for: offBudgetBuckets)
                                    ForEach(rows) { row in
                                        accountListRow(row, among: offBudgetBuckets, linked: false)
                                    }
                                    .onMove(perform: moveRow(in: rows))
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "off-budget",
                                    title: String(localized: "Off Budget"),
                                    total: offBudgetTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isOffBudgetExpanded,
                                    allowsCollapse: !isSearchingAccounts && !isReordering,
                                    onShowTransactions: { selection = .offBudgetTransactions }
                                )
                            }
                            .listSectionSeparator(.hidden)
                        }
                        if !filteredClosedAccounts.isEmpty {
                            Section {
                                if isClosedExpanded || isSearchingAccounts {
                                    ForEach(Array(filteredClosedAccounts.enumerated()), id: \.element.id) { offset, account in
                                        AccountRow(account: account)
                                            .tag(AccountSelection.account(account.id))
                                            .listRowBackground(closedRowBackground(at: offset))
                                    }
                                }
                            } header: {
                                AccountSectionHeader(
                                    identifier: "closed",
                                    title: String(localized: "Closed Accounts"),
                                    total: closedTotal,
                                    isExpanded: isSearchingAccounts ? .constant(true) : $isClosedExpanded,
                                    allowsCollapse: !isSearchingAccounts,
                                    totalTrailingPadding: 0
                                )
                            }
                        }
                    }
                    .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                    .pinnedSectionHeaders()
                    .pinnedBar(edge: .top, fallback: AnyShapeStyle(Color(.systemGroupedBackground))) {
                        pinnedSummary {
                            Button { selection = .allAccounts } label: { allAccountsCard }
                        }
                    }
                    .onDemandSearch(
                        text: $accountSearchText,
                        isPresented: $isAccountSearchActive,
                        isFocused: $isAccountSearchFocused,
                        prompt: "Search accounts",
                        accessibilityPrefix: "accounts"
                    )
                }
            }
        } detail: {
            NavigationStack {
                switch selection {
                case .account(let id):
                    // Resolved fresh from the store so the detail follows
                    // balance changes, and degrades gracefully if the account
                    // is closed or removed out from under the selection.
                    if let account = budgetStore.accounts.first(where: { $0.id == id }) {
                        AccountTransactionsScreen(account: account)
                    } else {
                        ContentUnavailableView(
                            "Account Unavailable",
                            systemImage: "building.columns",
                            description: Text("Pick another account from the list.")
                        )
                    }
                case .allAccounts:
                    AccountTransactionsScreen()
                case .onBudgetTransactions:
                    AccountTransactionsScreen(scope: .onBudget)
                case .offBudgetTransactions:
                    AccountTransactionsScreen(scope: .offBudget)
                case nil:
                    ContentUnavailableView(
                        "No Account Selected",
                        systemImage: "building.columns",
                        description: Text("Pick an account from the list.")
                    )
                }
            }
        }
    }

    private func beginReordering() {
        accountSearchText = ""
        isAccountSearchFocused = false
        isAccountSearchActive = false
        withAnimation(.easeInOut(duration: 0.2)) {
            isReordering = true
        }
    }

    private func finishReordering() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isReordering = false
        }
    }

    private var hasNoAccounts: Bool {
        budgetStore.accounts.isEmpty && !budgetStore.isLoading
    }

    /// The card as Budget draws its summary, so the two tabs' summaries line up.
    private var allAccountsCard: some View {
        AccountsSummaryCard(totalBalance: totalBalance)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassSurface(
                in: RoundedRectangle(cornerRadius: 24),
                fill: Color(.secondarySystemGroupedBackground)
            )
    }

    /// This month's income, spending and net scroll away with the list; only
    /// the balance above them stays pinned. Hidden while searching, as the
    /// pinned card is.
    @ViewBuilder
    private var monthStatsRow: some View {
        if !isSearchingAccounts {
            AccountsMonthStats(monthTotals: monthSummary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 24)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("accounts.monthStats")
        }
    }

    /// Kept outside the List so it stays put while the accounts scroll, like
    /// the Budget summary (GH #155). Hidden while searching, as the in-list
    /// row was.
    @ViewBuilder
    private func pinnedSummary(@ViewBuilder _ link: () -> some View) -> some View {
        if !isSearchingAccounts {
            link()
                .buttonStyle(.plain)
                .accessibilityIdentifier("accounts.topBox")
                .padding(.horizontal, sideMargin)
                .padding(.top, TopBoxLayout.verticalContentMargin)
                // Twice the top gutter: the room the later section bars get
                // from the gap between sections, so On Budget isn't squat.
                .padding(.bottom, TopBoxLayout.verticalContentMargin * 2)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if budgetStore.currentBudgetId != nil {
            // A budget is loaded, it just has no accounts (yet) —
            // "go connect a server" would be wrong advice here (GH #122).
            ContentUnavailableView(
                String(localized: "No Accounts"),
                systemImage: "dollarsign.circle",
                description: Text(String(localized: "This budget doesn't have any accounts yet. Create one in Actual Budget, then sync."))
            )
        } else {
            ContentUnavailableView(
                String(localized: "No Budget Loaded"),
                systemImage: "dollarsign.circle",
                description: Text(String(localized: "Go to More → Connection & Data to connect to your Actual Budget server"))
            )
        }
    }

    /// Shared presentation for both account-list layouts: margins, empty search
    /// results, and toolbar items. Search itself stays attached to each List.
    private func withChrome(@ViewBuilder _ content: () -> some View) -> some View {
        Group(content: content)
            // Both layouts' section state lives in @AppStorage, and a write to
            // that lands outside any withAnimation transaction — so the rows
            // have to be animated from here, off the stored flags.
            .animation(
                AppAnimation.disclosure,
                value: [isOnBudgetExpanded, isOffBudgetExpanded, isClosedExpanded]
            )
            .contentMargins(
                .top,
                TopBoxLayout.verticalContentMargin,
                for: .scrollContent
            )
            // Before the sheets below, not after them: a sheet takes on the
            // refresh action of the view it is attached to, and then a swipe
            // down refreshes instead of closing the sheet.
            .refreshable {
                await budgetStore.sync()
            }
            // The split layout's detail column carries its own.
            .quickAddButton(isVisible: !usesSplitLayout)
            .overlay {
                if hasNoSearchResults {
                    ContentUnavailableView.search(text: accountSearchText)
                }
            }
            // Searching filters the rows a drag moves among, so reordering and
            // search stay mutually exclusive (beginReordering clears search).
            .onChange(of: isAccountSearchActive) { _, active in
                if active {
                    finishReordering()
                }
            }
            // The List carrying search leaves with the last account; don't
            // reopen it with a stale query when accounts come back.
            .onChange(of: hasNoAccounts) { _, empty in
                guard empty else { return }
                isAccountSearchActive = false
                isAccountSearchFocused = false
                accountSearchText = ""
            }
            .toolbar {
                if isReordering {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(String(localized: "Done")) {
                            finishReordering()
                        }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("accounts.reorderDone")
                    }
                }
                if !isReordering {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingAddAccount = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .tint(.primary)
                        .accessibilityLabel(String(localized: "accounts.add.title"))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if !budgetStore.accounts.isEmpty {
                            Button {
                                if isReordering {
                                    finishReordering()
                                } else {
                                    beginReordering()
                                }
                            } label: {
                                Label(
                                    isReordering ? "Done Reordering" : "Reorder Items",
                                    systemImage: isReordering ? "checkmark" : "arrow.up.arrow.down"
                                )
                            }
                            .accessibilityIdentifier("accountsOptions.reorder")
                            Divider()
                        }
                        // Stays reachable while local groups exist, so the
                        // sheet can say why they can't be edited.
                        if budgetStore.accountGroupWritesEnabled || !budgetStore.accountGroups.isEmpty {
                            Button {
                                showingAccountGroups = true
                            } label: {
                                Label(String(localized: "Manage Account Groups"), systemImage: "folder")
                            }
                            Divider()
                        }
                        if !budgetStore.bankSyncAccounts.isEmpty {
                            Button {
                                Task { await budgetStore.runBankSync() }
                            } label: {
                                Label(String(localized: "Sync Bank Accounts"), systemImage: "building.columns")
                            }
                            .disabled(budgetStore.isBankSyncing)
                        }
                        Button {
                            showingCreditCards = true
                        } label: {
                            Label(String(localized: "Credit Cards"), systemImage: "creditcard")
                        }
                        Button {
                            showingLoans = true
                        } label: {
                            Label(String(localized: "Loans"), systemImage: "banknote")
                        }
                        Button {
                            showingDeposits = true
                        } label: {
                            Label(String(localized: "Deposits"), systemImage: "chart.line.uptrend.xyaxis")
                        }
                        Button {
                            showingBills = true
                        } label: {
                            Label("Bills & Calendar", systemImage: "calendar")
                        }
                        Divider()
                        Button(String(localized: "Expand All Accounts"), systemImage: "chevron.down") {
                            collapsedAccountGroupIDs = Self.collapsedGroupIDs(
                                collapsedAccountGroups, groupIDs: budgetStore.accountGroups.map(\.id), collapsing: false
                            )
                            isOnBudgetExpanded = true
                            isOffBudgetExpanded = true
                            isClosedExpanded = true
                        }
                        .accessibilityIdentifier("accounts.expandAll")
                        Button(String(localized: "Collapse All Accounts"), systemImage: "chevron.right") {
                            collapsedAccountGroupIDs = Self.collapsedGroupIDs(
                                collapsedAccountGroups, groupIDs: budgetStore.accountGroups.map(\.id), collapsing: true
                            )
                            isOnBudgetExpanded = false
                            isOffBudgetExpanded = false
                            isClosedExpanded = false
                        }
                        .accessibilityIdentifier("accounts.collapseAll")
                        Divider()
                        Toggle(isOn: $budgetStore.hideClosedAccounts) {
                            Label(String(localized: "Hide Closed"), systemImage: "archivebox")
                        }
                        .accessibilityLabel(String(localized: "Hide Closed Accounts"))
                        Toggle(isOn: $budgetStore.showAccountProgressBars) {
                            Label(String(localized: "Progress Bars"), systemImage: "chart.bar.fill")
                        }
                        .accessibilityIdentifier("accounts.showProgressBars")
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .tint(.primary)
                    .accessibilityLabel(String(localized: "Accounts options"))
                    .accessibilityHint(String(localized: "Account list display options"))
                    .accessibilityIdentifier("accounts.optionsMenu")
                }
                // One way in for everything waiting to be looked at: imports to
                // approve and what this device's bank sync brought in.
                let pendingCount = pendingImportStore.count + budgetStore.stagedBankTransactions.count
                let newCount = budgetStore.unreviewedTransactions.count
                if pendingCount + newCount > 0, !isReordering {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showingPendingImports = true
                        } label: {
                            Image(systemName: "tray.and.arrow.down")
                                .overlay(alignment: .topTrailing) {
                                    Text("\(pendingCount + newCount)")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(3)
                                        .background(.red, in: Circle())
                                        .offset(x: 6, y: -6)
                                }
                        }
                        .tint(.primary)
                        .accessibilityLabel(String(localized: "Review"))
                        .accessibilityValue([
                            pendingCount > 0 ? String(localized: "\(pendingCount) pending") : nil,
                            newCount > 0 ? String(localized: "\(newCount) new transactions") : nil,
                        ].compactMap(\.self).joined(separator: ", "))
                        .accessibilityIdentifier("accounts.pendingImports")
                    }
                }
            }
            .sheet(isPresented: $showingAddAccount) {
                AddAccountView()
                    .environmentObject(budgetStore)
            }
            .sheet(isPresented: $showingAccountGroups) {
                AccountGroupsSheet().environmentObject(budgetStore)
            }
            .sheet(isPresented: $showingPendingImports) {
                PendingImportsView()
                    .environmentObject(budgetStore)
            }
            .sheet(isPresented: $showingCreditCards) {
                NavigationStack {
                    CreditCardsSettingsView()
                        .environmentObject(budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "common.done")) { showingCreditCards = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingLoans) {
                NavigationStack {
                    LoansSettingsView()
                        .environmentObject(budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "common.done")) { showingLoans = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingDeposits) {
                NavigationStack {
                    DepositsSettingsView()
                        .environmentObject(budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "common.done")) { showingDeposits = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingBills) {
                NavigationStack {
                    BillsCalendarView()
                        .environmentObject(budgetStore)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingBills = false }
                            }
                        }
                }
            }
            .onAppear {
                consumePendingAllAccountsNavigation()
                consumePendingAccountNavigation()
            }
            .onChange(of: notificationRouter.pendingAllAccountsNavigation) { _, pending in
                if pending {
                    consumePendingAllAccountsNavigation()
                }
            }
            .onChange(of: notificationRouter.pendingAccountNavigation) { _, accountId in
                if accountId != nil {
                    consumePendingAccountNavigation()
                }
            }
            // Keyed to dataVersion so the summary's month totals follow every
            // edit and sync, like the account balances beneath them, and to
            // the Spent exclusions, which change the totals without an edit.
            .task(id: MonthSummaryInputs(
                dataVersion: budgetStore.dataVersion,
                excludedFromSpent: budgetStore.excludedFromSpentCategoryIds,
                monthStartRule: budgetStore.monthStartRule
            )) { await loadMonthSummary() }
            // Nothing above re-runs when only the date changes, so a phone
            // left on this tab overnight would keep showing last month's
            // totals. Foregrounding is when that becomes visible, and the
            // tab's own .task covers coming back from another tab.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await loadMonthSummary() }
            }
            .overlay {
                if budgetStore.isLoading {
                    ProgressView()
                }
            }
    }

    nonisolated static func filterAccounts(_ accounts: [Account], matching query: String) -> [Account] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return accounts }
        return accounts.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var bankSyncAlertBinding: Binding<Bool> {
        Binding(
            get: { budgetStore.bankSyncSummary != nil },
            set: {
                if !$0 {
                    budgetStore.bankSyncSummary = nil
                }
            }
        )
    }

    private func loadMonthSummary() async {
        let month = BudgetView.currentMonthString()
        let rule = budgetStore.monthStartRule
        let budgetID = budgetStore.currentBudgetId
        // The calendar-month rule resolves to this calendar month, so one query covers both.
        let (start, end) = rule.range(relativeTo: DayDate.today().utcDate, first: 0, last: 0)
        let ymd = { DayDate.today(calendar: MonthStartRule.calendar, now: $0).yyyymmdd }
        guard let totals = await budgetStore.fetchAccountsMonthSummary(dates: ymd(start)...ymd(end)),
              !Task.isCancelled, rule == budgetStore.monthStartRule, budgetID == budgetStore.currentBudgetId else { return }
        monthSummary = AccountsMonthTotals(month: month, period: rule.isCalendarMonth ? nil : start...end, totals: totals)
    }

    /// Tapping a success notification lands here: jump the stack straight to
    /// All Accounts (replacing anything the user had pushed) and clear the
    /// signal. onAppear covers cold starts and tab switches; onChange covers
    /// taps while this tab is already showing.
    private func consumePendingAllAccountsNavigation() {
        guard notificationRouter.pendingAllAccountsNavigation else { return }
        if usesSplitLayout {
            selection = .allAccounts
        } else {
            path = [.allAccounts]
        }
        notificationRouter.pendingAllAccountsNavigation = false
    }

    /// A credit card reminder tap lands here: jump the stack straight to the
    /// card's account (replacing anything the user had pushed) and clear the
    /// signal. onChange covers the usual case; onAppear covers a tap before
    /// this tab was ever created, when the signal is already pending as the
    /// view first appears.
    private func consumePendingAccountNavigation() {
        guard let accountId = notificationRouter.pendingAccountNavigation else { return }
        notificationRouter.pendingAccountNavigation = nil
        showAccount(accountId)
    }

    private func showAccount(_ accountId: String) {
        guard let account = budgetStore.accounts.first(where: { $0.id == accountId }) else { return }
        if usesSplitLayout {
            selection = .account(account.id)
        } else {
            path = [.account(account)]
        }
    }
}

/// One owner for the transaction-screen chrome used by both All Accounts and
/// individual accounts. Keeping the status strip outside the two content
/// variants prevents navigation from recycling its rendered scroll content.
private struct AccountTransactionsScreen: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    var account: Account?
    var scope: AccountTransactionsScope?

    var body: some View {
        Group {
            if let account {
                AccountDetailView(account: account)
            } else {
                TransactionsListView(scope: scope)
                    .id(scope?.rawValue ?? "all")
            }
        }
        // Before iOS 26 the list scrolls under an opaque strip in the page's
        // own background, rather than rows showing through between chips.
        .pinnedBar(edge: .top, fallback: AnyShapeStyle(Color(.systemGroupedBackground))) {
            if budgetStore.showTransactionStatusFilters {
                TransactionFilterStrip(
                    selection: $budgetStore.transactionStatusFilter,
                    filters: account?.offBudget == true || scope == .offBudget
                        ? TransactionStatusFilter.allCases.filter { $0 != .uncategorized }
                        : TransactionStatusFilter.allCases
                )
            }
        }
        .task(id: "\(account?.id ?? "")|\(scope?.rawValue ?? "")") {
            if account?.offBudget == true || scope == .offBudget,
               budgetStore.transactionStatusFilter == .uncategorized {
                budgetStore.transactionStatusFilter = .all
            }
        }
    }
}

/// Green over positive, red over negative, primary at exactly zero — shared
/// by every balance-displaying view so the copies don't drift.
func balanceColor(for balance: Int, accent: CatppuccinAccent?) -> Color {
    if balance == 0 {
        return .primary
    }
    if accent != nil {
        return CatppuccinAccent.balanceTint(negative: balance < 0)
    }
    return balance < 0 ? .red : .green
}

private extension [Account] {
    /// Sum of every account's balance in the array — used for the "All
    /// Accounts" total and each section's subtotal alike, so the reduction
    /// itself only lives in one place.
    var sumBalance: Int {
        reduce(0) { $0 + $1.balance }
    }
}

/// The list's lead row: the all-accounts balance over this month's income,
/// spending, and the difference — the same figures, on the same budgeted
/// scope, that the budget tab opens with (GH #256). It's still the row that
/// pushes the All Accounts transaction list, so the figures lead to the
/// transactions behind them.
struct AccountsSummaryCard: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let totalBalance: Int

    var body: some View {
        let balance = budgetStore.displayBalance(totalBalance)
        HStack {
            Text(String(localized: "All Accounts"))
                .font(.headline)
            Spacer()
            Text(balance)
                .font(.headline)
                .foregroundStyle(balanceColor(for: totalBalance, accent: budgetStore.accent))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .animatedAmount(balance)
        }
    }
}

/// The month's income, spending and net under the all-accounts balance. A
/// list row rather than part of the pinned card, so only the balance stays put.
struct AccountsMonthStats: View {
    @EnvironmentObject var budgetStore: BudgetStore
    /// nil until the month's totals land; the stats read "—" until then
    /// rather than flashing zeroes that a moment later turn into real money.
    /// The month rides along with them so the caption always names the month
    /// the figures are for.
    let monthTotals: AccountsMonthTotals?

    private var summary: BudgetDatabase.AccountsMonthSummary? {
        monthTotals?.totals
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Falls back to today's month only while the figures are still
            // dashes — there's nothing yet for the caption to disagree with.
            Group {
                if let period = monthTotals?.period {
                    Text(period.lowerBound..<period.upperBound, format: Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
                } else {
                    Text(MonthPicker.title(for: monthTotals?.month ?? BudgetView.currentMonthString()))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 8) {
                SummaryStat(label: "Income", value: amount(summary?.incomeCents))
                Spacer(minLength: 4)
                SummaryStat(
                    label: "Spent",
                    value: amount(summary?.expenseCents),
                    alignment: .center
                )
                Spacer(minLength: 4)
                SummaryStat(
                    label: "Net",
                    value: amount(summary?.netCents),
                    // Same three-way treatment as the balances, and neutral
                    // while there's only a placeholder to color.
                    valueColor: summary.map { balanceColor(for: $0.netCents, accent: budgetStore.accent) } ?? .primary,
                    alignment: .trailing
                )
            }
        }
        .padding(.vertical, 4)
    }

    private func amount(_ cents: Int?) -> String {
        guard let cents else { return "—" }
        return budgetStore.displayBalance(cents)
    }
}

/// Header used for the On Budget, Off Budget, and Closed Accounts sections.
/// The budget sections split into two buttons: the title and arrow open that
/// section's transactions, the total and chevron expand/collapse it. Closed
/// Accounts has no transactions list, so its whole header collapses.
struct AccountSectionHeader: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let identifier: String
    let title: String
    let total: Int
    @Binding var isExpanded: Bool
    var allowsCollapse = true
    var onShowTransactions: (() -> Void)?
    /// Extra trailing inset lining the Closed total up with row balances that
    /// sit left of a NavigationLink disclosure chevron. The split layout's rows
    /// carry no chevron, so it passes zero to keep its totals flush too.
    var totalTrailingPadding: CGFloat = 24

    var body: some View {
        let totalText = budgetStore.displayBalance(total)
        Group {
            if let onShowTransactions {
                HStack(spacing: 0) {
                    Button(action: onShowTransactions) {
                        HStack(spacing: 8) {
                            sectionTitle
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!allowsCollapse)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(String(format: String(localized: "Show %@ transactions"), title))
                    .accessibilityIdentifier("account.group.\(identifier).transactions")
                    .accessibilityHint(String(localized: "Opens transactions for this budget group"))

                    Button {
                        isExpanded.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Text(totalText)
                                .font(.headline.weight(.regular))
                                .foregroundStyle(balanceColor(for: total, accent: budgetStore.accent))
                                .animatedAmount(totalText)
                                // Grouped-list headers uppercase their content,
                                // which would mangle currency symbols ("kr"→"KR").
                                .textCase(nil)
                                // One line always: a narrow sidebar would wrap it.
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            DisclosureChevron(isExpanded: isExpanded)
                                .frame(width: 12, height: 20)
                                .accessibilityHidden(true)
                        }
                        .padding(.leading, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!allowsCollapse)
                    .accessibilityLabel(
                        String(
                            format: String(localized: "accounts.group.accessibility"),
                            title,
                            expandedState,
                            totalText
                        )
                    )
                    .accessibilityIdentifier("account.group.\(identifier).disclosure")
                    .accessibilityHint(collapseHint)
                }
            } else {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        DisclosureChevron(isExpanded: isExpanded)
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        sectionTitle
                        Spacer(minLength: 8)
                        Text(totalText)
                            .font(.headline.weight(.regular))
                            .foregroundStyle(balanceColor(for: total, accent: budgetStore.accent))
                            .animatedAmount(totalText)
                            .padding(.trailing, totalTrailingPadding)
                            .textCase(nil)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!allowsCollapse)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(
                    String(
                        format: String(localized: "accounts.group.accessibility"),
                        title,
                        expandedState,
                        totalText
                    )
                )
                .accessibilityIdentifier("account.group.\(identifier)")
                .accessibilityHint(collapseHint)
            }
        }
        .listRowSeparator(.hidden)
        // Pinned: take the container's insets away; the bar supplies its own
        // margins, opaque before iOS 26 and floating glass after.
        .listRowInsets(EdgeInsets())
        .glassSectionBar(fill: Color(.systemGroupedBackground), legacyHorizontal: 16)
        .listRowBackground(Color.clear)
    }

    private var collapseHint: String {
        guard allowsCollapse else { return "" }
        return isExpanded
            ? String(localized: "Collapses this section")
            : String(localized: "Expands this section")
    }

    private var expandedState: String {
        isExpanded ? String(localized: "expanded") : String(localized: "collapsed")
    }

    private var sectionTitle: some View {
        Text(title)
            .font(.headline.weight(.semibold))
            .textCase(nil)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

private struct AccountGroupListHeader: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    let group: AccountGroup
    let total: Int
    let rowPosition: AccountGroupRowPosition
    let isExpanded: Bool
    let isBackgroundClear: Bool
    let allowsCollapse: Bool
    /// Sidebar rows have no NavigationLink chevron, so they pass zero to keep
    /// group totals aligned with the account balances below.
    var totalTrailingPadding: CGFloat = 24
    /// New transactions across the group's accounts, shown while it is
    /// collapsed and their own rows can't say so.
    let unreviewedCount: Int
    /// The margin the header's card supplies itself, matching the rows under it.
    var cardMargins = EdgeInsets()
    let action: () -> Void

    var body: some View {
        let totalText = budgetStore.displayBalance(total)
        Button {
            if allowsCollapse {
                action()
            }
        } label: {
            HStack(spacing: 7) {
                Text(group.name)
                    .font(.body.weight(.bold))
                    .foregroundStyle(isExpanded ? .secondary : .primary)
                if !isExpanded, unreviewedCount > 0 {
                    UnreviewedCountBadge(count: unreviewedCount)
                }
                Spacer()
                AccountGroupTotal(totalText: totalText, total: total)
                    .padding(.trailing, totalTrailingPadding)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .overlay(alignment: .leading) {
                DisclosureChevron(isExpanded: isExpanded)
                    .frame(width: 10)
                    .offset(x: -20)
            }
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(
            top: 0,
            leading: 28 + cardMargins.leading,
            bottom: 0,
            trailing: 16 + cardMargins.trailing
        ))
        .listRowBackground(rowBackground.padding(cardMargins))
        .listRowSeparator(isBackgroundClear ? .hidden : .visible, edges: .top)
        .listRowSeparator(.hidden, edges: .bottom)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(String(format: String(localized: "accounts.group.accessibility"), group.name, isExpanded ? String(localized: "expanded") : String(localized: "collapsed"), totalText))
        .accessibilityIdentifier("account.subgroup.\(group.id)")
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isBackgroundClear {
            Color.clear.transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        } else {
            AccountGroupRowBackground(position: rowPosition)
        }
    }
}

enum AccountGroupRowPosition: Equatable {
    case single
    case first
    case middle
    case last
}

enum AccountGroupRowLayout {
    static func position(roundsTop: Bool, roundsBottom: Bool) -> AccountGroupRowPosition {
        switch (roundsTop, roundsBottom) {
        case (true, true): .single
        case (true, false): .first
        case (false, true): .last
        case (false, false): .middle
        }
    }
}

private struct AccountGroupRowBackground: View {
    let position: AccountGroupRowPosition

    var body: some View {
        let topRadius: CGFloat = position == .single || position == .first ? 16 : 0
        let bottomRadius: CGFloat = position == .single || position == .last ? 16 : 0

        UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius
        )
        .fill(Color(uiColor: .secondarySystemGroupedBackground))
    }
}

private struct AccountGroupTotal: View {
    @EnvironmentObject private var budgetStore: BudgetStore

    let totalText: String
    let total: Int

    var body: some View {
        Text(totalText)
            .font(.body)
            .foregroundStyle(balanceColor(for: total, accent: budgetStore.accent))
            .textCase(nil)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// An account's avatar with its synced photo or logo, loaded on first display.
/// Draws nothing when the budget has account icons switched off.
struct AccountAvatar: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @ObservedObject private var iconStore = AccountIconCustomizationStore.shared
    let account: Account
    var size: CGFloat = 36
    @State private var photo: UIImage?

    var body: some View {
        let budgetID = budgetStore.currentBudgetId
        if iconStore.iconsEnabled(for: budgetID) {
            let customization = iconStore.customization(for: budgetID, accountID: account.id)
            let target = customization?.photoFilename ?? customization?.logoURL
            AccountTypeAvatar(
                account: account,
                hasLoan: budgetStore.activeLoanConfig(for: account.id) != nil,
                hasDeposit: budgetStore.activeDepositConfig(for: account.id) != nil,
                hasCreditCard: budgetStore.activeCreditCardCycle(for: account.id) != nil,
                customSymbol: customization?.symbolName,
                customTintHex: customization?.tintHex,
                customImage: photo,
                size: size
            )
            .accessibilityHidden(true)
            .task(id: target.map { "\(budgetID ?? "")|\(account.id)|\($0)|\(iconStore.photoRevision)" }) {
                photo = nil
                guard target != nil else { return }
                let image = await iconStore.loadImage(for: budgetID, accountID: account.id)
                // A run the id change cancelled still finishes; it mustn't
                // overwrite what the newer run set.
                guard !Task.isCancelled else { return }
                photo = image
            }
        }
    }
}

/// Circular badge with an SF Symbol for the account type, or for the loan,
/// deposit or credit card it tracks. Symbols follow `AccountBalanceWidget.iconName`.
struct AccountTypeAvatar: View {
    let account: Account
    var hasLoan: Bool = false
    var hasDeposit: Bool = false
    var hasCreditCard: Bool = false
    var customSymbol: String?
    var customTintHex: String?
    var customImage: UIImage?
    /// The circle's diameter; the symbol keeps its proportion to it.
    var size: CGFloat = 36

    // ponytail: icon derived from account.type and active configs only.
    // Ceiling: no vehicle/personal split for loans. Upgrade path: store
    // the loan instrument kind on LoanConfig when the loan editor gains the field.
    nonisolated static func icon(
        for type: AccountType,
        hasDeposit: Bool = false,
        hasLoan: Bool = false,
        hasCreditCard: Bool = false
    ) -> String {
        if hasDeposit {
            return "lock.fill"
        }
        if hasLoan {
            return "house.fill"
        }
        if hasCreditCard {
            return "creditcard.fill"
        }
        return defaultTypeIcon(for: type)
    }

    nonisolated static func defaultTypeIcon(for type: AccountType) -> String {
        switch type {
        case .checking: "banknote.fill"
        case .savings: "building.columns.fill"
        case .credit: "creditcard.fill"
        case .mortgage: "house.fill"
        case .debt: "exclamationmark.triangle.fill"
        case .investment: "chart.line.uptrend.xyaxis"
        case .other: "dollarsign.circle.fill"
        }
    }

    /// Icon color; the badge fills with the same color at low opacity.
    nonisolated static func iconColor(
        for type: AccountType,
        hasDeposit: Bool = false,
        hasLoan: Bool = false,
        hasCreditCard: Bool = false,
        closed: Bool = false
    ) -> Color {
        if closed {
            return .secondary
        }
        if hasDeposit {
            return .green
        }
        if hasLoan {
            return .blue
        }
        if hasCreditCard {
            return .orange
        }
        switch type {
        case .checking, .mortgage, .debt: return .blue
        case .savings: return .purple
        case .credit: return .orange
        case .investment: return .green
        case .other: return .primary
        }
    }

    var body: some View {
        let color = customTintHex.flatMap { Color(hex: $0) } ?? Self.iconColor(
            for: account.type,
            hasDeposit: hasDeposit,
            hasLoan: hasLoan,
            hasCreditCard: hasCreditCard,
            closed: account.closed
        )
        ZStack {
            Circle().fill(color.opacity(0.18))
            if let customImage {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else if let customSymbol {
                CustomIcon(name: customSymbol, size: size * 15 / 36)
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
            } else {
                Image(systemName: Self.icon(
                    for: account.type,
                    hasDeposit: hasDeposit,
                    hasLoan: hasLoan,
                    hasCreditCard: hasCreditCard
                ))
                .font(.system(size: size * 15 / 36, weight: .semibold))
                .foregroundStyle(color)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The leading swipe that clears one transaction's new mark, shared by
/// Review and the account screen.
struct MarkReviewedButton: View {
    @EnvironmentObject var budgetStore: BudgetStore
    let transactionId: String

    var body: some View {
        Button {
            budgetStore.markReviewed(transactionId)
        } label: {
            Label(String(localized: "Reviewed"), systemImage: "checkmark")
        }
        .tint(.accentColor)
        .accessibilityIdentifier("review.markReviewed.\(transactionId)")
    }
}

/// How many new transactions sit behind a row, the way Mail counts unread.
struct UnreviewedCountBadge: View {
    let count: Int

    var body: some View {
        Text(count, format: .number)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor, in: Capsule())
            .accessibilityLabel(String(localized: "\(count) new transactions"))
    }
}

/// Marks an account as fed by a bank: which feed, whether its last sync went
/// wrong, and a spinner while one is running.
struct BankSyncBadge: View {
    let linked: BankSyncAccount
    let isSyncing: Bool

    var body: some View {
        if isSyncing {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel(String(localized: "Syncing..."))
        } else {
            // A different shape, not only a different color, when it failed.
            Image(systemName: linked.needsAttention
                ? "exclamationmark.triangle.fill"
                : linked.source == .financeKit ? "wallet.pass" : "building.columns")
                .foregroundStyle(linked.needsAttention ? Color.red : Color.secondary)
                .accessibilityLabel(linked.needsAttention
                    ? String(localized: "Bank sync needs attention")
                    : String(localized: "Bank Sync"))
        }
    }
}

struct AccountRow: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @ObservedObject private var iconStore = AccountIconCustomizationStore.shared
    let account: Account

    @State private var isCreatingGroup = false
    @State private var isRenamingAccount = false
    @State private var newGroupName = ""
    @State private var renameName = ""
    @State private var isClosing = false
    @State private var iconPickerMode: AccountIconPickerSheet.Mode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showAccountTypeIcons: Bool {
        iconStore.iconsEnabled(for: budgetStore.currentBudgetId)
    }

    /// Share of payoff or term completed (0...1), or nil when the account has no tracking.
    /// Pure so tests can exercise all combinations of loan, deposit, and credit card configs.
    nonisolated static func progress(
        for account: Account,
        loanConfig: LoanConfig?,
        depositConfig: DepositConfig?,
        creditCardDues: [CreditCardCycle.StatementDue]?,
        creditCardCycle: CreditCardCycle?,
        today: DayDate = .today()
    ) -> Double? {
        guard !account.closed else { return nil }
        if let loanConfig {
            return loanConfig.fractionPaidOff(accountBalance: account.balance)
        }
        if let depositConfig {
            return depositConfig.fractionElapsed(on: today)
        }
        guard let dues = creditCardDues, let cycle = creditCardCycle else { return nil }
        // The dues include the still-open cycle once every closed statement is
        // past due. Nothing is paid against an open cycle, so it always read 0%.
        // Track closed statements only, falling back to the newest one.
        let openDue = cycle.openCycleDueDate(for: today)
        let closed = dues.filter { $0.dueDate != openDue }
        // remainingDue never exceeds statementBalance (calculateStatementDue), so this stays in 0...1.
        // A settled statement past its due date is no longer actionable, so hide
        // the bar rather than show it full against new spend on the open cycle.
        guard let due = CreditCardCycle.pendingStatementDue(in: closed, today: today) ?? closed.last,
              due.statementBalance > 0,
              today <= due.dueDate || due.remainingDue > 0 else { return nil }
        let settled = due.isPending ? due.statementBalance : (due.statementBalance - due.remainingDue)
        return Double(settled) / Double(due.statementBalance)
    }

    /// What the balance fades between while syncing, never so far it can't
    /// be read: steady when nothing is syncing or motion is reduced.
    nonisolated static func syncingOpacities(isSyncing: Bool, reduceMotion: Bool) -> [Double] {
        guard isSyncing else { return [1] }
        return reduceMotion ? [0.5] : [0.45, 0.9]
    }

    /// One account is one instrument, so a bar that is neither loan nor
    /// deposit is a tracked card, whatever the account's type.
    nonisolated static func progressBarColor(p: Double, hasLoan: Bool, hasDeposit: Bool) -> Color {
        if p >= 1.0 || hasDeposit {
            return .green
        }
        return hasLoan ? .blue : .red
    }

    var body: some View {
        row
            .contextMenu {
                Button {
                    renameName = account.name
                    isRenamingAccount = true
                } label: {
                    Label(String(localized: "Rename Account"), systemImage: "pencil")
                }
                .accessibilityIdentifier("accountRename.action")

                Menu {
                    Button {
                        iconPickerMode = .icons
                    } label: {
                        Label("Icons", systemImage: "square.grid.2x2")
                    }
                    Button {
                        iconPickerMode = .logo
                    } label: {
                        Label("Logo", systemImage: "globe")
                    }
                    Button {
                        iconPickerMode = .upload
                    } label: {
                        Label("Upload", systemImage: "photo")
                    }
                } label: {
                    Label("Pick Icon", systemImage: "paintpalette")
                }
                .accessibilityIdentifier("accountRow.pickIcon.\(account.id)")

                if budgetStore.accountGroupWritesEnabled {
                    groupMenu
                }
                typeMenu
                closeMenu
            }
            .sheet(isPresented: $isClosing) {
                CloseAccountSheet(account: account)
            }
            .sheet(item: $iconPickerMode) { mode in
                AccountIconPickerSheet(
                    mode: mode,
                    budgetID: budgetStore.currentBudgetId,
                    account: account
                )
            }
    }

    private func commitRename() {
        let name = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != account.name else { return }
        Task {
            do {
                try await budgetStore.renameAccount(id: account.id, name: name)
            } catch {
                budgetStore.error = error.localizedDescription
            }
        }
    }

    private var typeMenu: some View {
        Menu(String(localized: "accounts.type.title"), systemImage: "tag") {
            ForEach(AccountType.allCases, id: \.self) { type in
                Button {
                    Task {
                        do {
                            try await budgetStore.setAccountType(account, type: type)
                        } catch {
                            budgetStore.error = error.localizedDescription
                        }
                    }
                } label: {
                    if account.type == type {
                        Label(type.title, systemImage: "checkmark")
                    } else {
                        Text(type.title)
                    }
                }
            }
        }
        .accessibilityIdentifier("accountRow.type.\(account.id)")
    }

    @ViewBuilder
    private var closeMenu: some View {
        if account.closed {
            Button {
                Task { try? await budgetStore.reopenAccount(account) }
            } label: {
                Label(String(localized: "Reopen Account"), systemImage: "arrow.uturn.backward")
            }
            .accessibilityIdentifier("accountRow.reopen.\(account.id)")
        } else {
            Button(role: .destructive) {
                isClosing = true
            } label: {
                Label(String(localized: "Close Account"), systemImage: "xmark.circle")
            }
            .accessibilityIdentifier("accountRow.close.\(account.id)")
        }
    }

    private var row: some View {
        let balance = budgetStore.displayBalance(account.balance)
        // progress already excludes closed accounts, and these rows come from the current account list.
        let loanConfig = budgetStore.loanConfigs[account.id]
        let depositConfig = budgetStore.depositConfigs[account.id]
        let progress = budgetStore.showAccountProgressBars ? Self.progress(
            for: account,
            loanConfig: loanConfig,
            depositConfig: depositConfig,
            creditCardDues: budgetStore.creditCardStatementDues[account.id],
            creditCardCycle: budgetStore.creditCardCycle(for: account.id)
        ) : nil
        let unreviewedCount = budgetStore.unreviewedCount(forAccountId: account.id)
        let linked = budgetStore.bankSyncAccount(forAccountId: account.id)
        let isSyncing = linked != nil && budgetStore.bankSyncingAccountIds.contains(account.id)

        return HStack(alignment: .center, spacing: 12) {
            if showAccountTypeIcons {
                AccountAvatar(account: account)
                    // On the icon's corners, the way an app icon carries its
                    // count: beside the name they took its width, so the name
                    // re-wrapped whenever one came or went.
                    .overlay(alignment: .topTrailing) {
                        if unreviewedCount > 0 {
                            unreviewedBadge(unreviewedCount).offset(x: 6, y: -6)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let linked, linked.needsAttention {
                            attentionBadge(linked).offset(x: 4, y: 4)
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    // Two lines at most, and one weight whatever the state,
                    // so the row keeps its height.
                    Text(account.name)
                        .font(.body)
                        .lineLimit(2)
                    // With the icons off there is no corner to sit on.
                    if !showAccountTypeIcons {
                        if unreviewedCount > 0 {
                            unreviewedBadge(unreviewedCount)
                        }
                        // Only when there is something to say: a healthy
                        // link's icon on every row is noise next to the name.
                        if let linked, linked.needsAttention {
                            attentionBadge(linked)
                        }
                    }
                    Spacer()
                    // The balance itself pulses while a bank sync is about to
                    // change it, still readable: a spinner beside it took
                    // width from the name, so a long name re-wrapped and the
                    // row jumped taller for as long as the sync ran.
                    Text(balance)
                        .foregroundStyle(balanceColor(for: account.balance, accent: budgetStore.accent))
                        .animatedAmount(balance)
                        .phaseAnimator(
                            Self.syncingOpacities(isSyncing: isSyncing, reduceMotion: reduceMotion)
                        ) { text, opacity in
                            text.opacity(opacity)
                        } animation: { _ in
                            AppAnimation.pulse
                        }
                        .accessibilityValue(isSyncing ? String(localized: "Syncing...") : "")
                        .accessibilityIdentifier("accountRow.balance.\(account.id)")
                }
                if let p = progress {
                    ProgressView(value: p)
                        .progressViewStyle(.linear)
                        .tint(Self.progressBarColor(p: p, hasLoan: loanConfig != nil, hasDeposit: depositConfig != nil))
                        .accessibilityIdentifier("accountRow.progress.\(account.id)")
                }
            }
        }
        .alert(String(localized: "Create Group"), isPresented: $isCreatingGroup) {
            TextField(String(localized: "Group Name"), text: $newGroupName)
            Button(String(localized: "Add")) {
                let groupName = newGroupName
                Task { try? await budgetStore.createAccountGroup(name: groupName, assignTo: account) }
            }
            .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .alert(String(localized: "Rename Account"), isPresented: $isRenamingAccount) {
            TextField(String(localized: "Account Name"), text: $renameName)
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Save")) {
                commitRename()
            }
            .disabled(renameName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func unreviewedBadge(_ count: Int) -> some View {
        UnreviewedCountBadge(count: count)
            .accessibilityIdentifier("accountRow.unreviewed.\(account.id)")
    }

    private func attentionBadge(_ linked: BankSyncAccount) -> some View {
        BankSyncBadge(linked: linked, isSyncing: false)
            .font(.caption)
            .accessibilityIdentifier("accountRow.bankSync.\(account.id)")
    }

    private var groupMenu: some View {
        Menu(String(localized: "Set Account Group"), systemImage: "folder") {
            Button(String(localized: "None")) { Task { try? await budgetStore.setAccountGroup(account, groupId: nil) } }
            ForEach(budgetStore.accountGroups) { group in
                Button(group.name) { Task { try? await budgetStore.setAccountGroup(account, groupId: group.id) } }
            }
            Divider()
            Button {
                newGroupName = ""
                isCreatingGroup = true
            } label: {
                Label(String(localized: "Add New"), systemImage: "plus")
            }
        }
    }
}

private struct AccountGroupsSheet: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isRenaming = false
    @State private var renameName = ""
    @State private var renameTarget: AccountGroup?

    private func moveGroup(from source: IndexSet, to destination: Int) {
        let groups = budgetStore.accountGroups
        guard budgetStore.canReorderAccountGroups,
              let index = source.first,
              groups.indices.contains(index),
              let target = AccountsListView.groupMoveTarget(in: groups, from: source, to: destination) else { return }
        Task {
            do {
                try await budgetStore.moveAccountGroup(id: groups[index].id, before: target.before)
            } catch {
                budgetStore.error = error.localizedDescription
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if budgetStore.accountGroupWritesEnabled {
                    Section(String(localized: "Create Group")) {
                        HStack {
                            TextField(String(localized: "Group Name"), text: $name)
                            Button(String(localized: "Add")) {
                                Task { try? await budgetStore.createAccountGroup(name: name); name = "" }
                            }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                Section {
                    ForEach(budgetStore.accountGroups) { group in
                        HStack {
                            Text(group.name)
                            Spacer()
                            Button(String(localized: "Rename")) {
                                renameTarget = group
                                renameName = group.name
                                isRenaming = true
                            }
                            Button(role: .destructive) {
                                Task { try? await budgetStore.deleteAccountGroup(group) }
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(!budgetStore.accountGroupWritesEnabled)
                        .moveDisabled(!budgetStore.canReorderAccountGroups)
                    }
                    .onMove(perform: moveGroup)
                } header: {
                    Text(String(localized: "Account Groups"))
                } footer: {
                    if !budgetStore.canReorderAccountGroups {
                        Text(String(localized: "Account groups require Actual Server 26.9.0 or later."))
                    }
                }
            }
            .navigationTitle(String(localized: "Account Groups"))
            .toolbar {
                if budgetStore.canReorderAccountGroups {
                    ToolbarItem(placement: .topBarLeading) {
                        EditButton()
                            .accessibilityIdentifier("accountGroups.edit")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
            .alert(String(localized: "Rename Group"), isPresented: $isRenaming) {
                TextField(String(localized: "Group Name"), text: $renameName)
                Button(String(localized: "Save")) {
                    if let renameTarget {
                        Task { try? await budgetStore.renameAccountGroup(renameTarget, name: renameName) }
                    }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            }
        }
    }
}

#Preview {
    AccountsListView()
        .environmentObject(BudgetStore.previewInstance())
}

/// Close flow for one account (upstream `closeAccount`): a non-zero balance
/// needs a destination account, plus a category when the money leaves the
/// budget for an off-budget account.
private struct CloseAccountSheet: View {
    @EnvironmentObject var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    let account: Account
    @State private var transferAccountId: String?
    @State private var categoryId: String?
    @State private var errorMessage: String?
    @State private var isConfirmingForceClose = false

    private var destinations: [Account] {
        budgetStore.accounts.filter { !$0.closed && $0.id != account.id }
    }

    /// Upstream asks only when an on-budget account empties into an
    /// off-budget one, and won't close until a category is picked.
    private var needsCategory: Bool {
        BudgetStore.transferLegTakesCategory(
            leg: account.id,
            partner: transferAccountId,
            offBudgetAccountIds: budgetStore.offBudgetAccountIds
        )
    }

    private var canClose: Bool {
        account.balance == 0 || (transferAccountId != nil && (!needsCategory || categoryId != nil))
    }

    var body: some View {
        NavigationStack {
            Form {
                if account.balance != 0 {
                    Section {
                        Picker(String(localized: "Move Balance To"), selection: $transferAccountId) {
                            Text(String(localized: "Select Account")).tag(String?.none)
                            ForEach(destinations) { Text($0.name).tag(String?.some($0.id)) }
                        }
                        .accessibilityIdentifier("closeAccount.destination")
                        if needsCategory {
                            Picker(String(localized: "Category"), selection: $categoryId) {
                                Text(String(localized: "Select a category")).tag(String?.none)
                                ForEach(budgetStore.categoryGroups.filter { !$0.isIncome }) { group in
                                    ForEach(group.categories) { Text($0.name).tag(String?.some($0.id)) }
                                }
                            }
                            .accessibilityIdentifier("closeAccount.category")
                        }
                    } footer: {
                        Text(String(
                            localized: "The remaining balance of \(budgetStore.displayBalance(account.balance)) moves to the selected account."
                        ))
                    }
                } else {
                    Section {
                        Text(String(localized: "Closed accounts stay in your history but no longer accept new transactions."))
                    }
                }
                Section {
                    Button(String(localized: "Delete Account and Transactions"), role: .destructive) {
                        isConfirmingForceClose = true
                    }
                    .accessibilityIdentifier("closeAccount.forceClose")
                } footer: {
                    Text(String(localized: "Removes the account and every transaction in it. Transfers in other accounts stay but lose their link. This can't be undone."))
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .confirmationDialog(
                String(localized: "Delete this account and all its transactions?"),
                isPresented: $isConfirmingForceClose,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Delete Account and Transactions"), role: .destructive) {
                    Task {
                        do {
                            try await budgetStore.forceCloseAccount(account)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "Close Account"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Close")) {
                        Task {
                            do {
                                try await budgetStore.closeAccount(
                                    account,
                                    transferAccountId: transferAccountId,
                                    categoryId: needsCategory ? categoryId : nil
                                )
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!canClose)
                    .accessibilityIdentifier("closeAccount.confirm")
                }
            }
        }
    }
}

private extension View {
    /// Sets only the horizontal row insets; `nil` keeps the stock ones. The
    /// vertical insets stay stock, so a row keeps its height.
    ///
    /// shortcut: before iOS 26 there is no per-edge overload, so rows keep the
    /// stock insets there — the wide-iPad chevron fix needs iOS 26, and the side
    /// bar only exists from iOS 27.
    @ViewBuilder
    func horizontalRowInsets(_ insets: EdgeInsets?) -> some View {
        if #available(iOS 26, *) {
            listRowInsets(.leading, insets?.leading).listRowInsets(.trailing, insets?.trailing)
        } else {
            self
        }
    }

    /// Grouped List headers scroll away; the plain style pins them (as
    /// Budget's group headers are, GH #610). The grouped look is put back
    /// by hand: no default background, the grouped canvas colour behind.
    func pinnedSectionHeaders() -> some View {
        listStyle(.plain)
            // The plain style's stock minimum is taller than the 44 pt header
            // rows, which would leave group rows taller than the section bars.
            .environment(\.defaultMinListRowHeight, 44)
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
    }
}
