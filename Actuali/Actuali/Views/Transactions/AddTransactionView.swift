// Actuali/Actuali/Views/Transactions/AddTransactionView.swift

import SwiftUI

struct AddTransactionView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase

    private let editing: Transaction?
    @State private var purchase: PurchaseNote
    /// Called after a successful save (not on cancel). The optional id is the
    /// exact row written by the save path, or nil when nothing was created.
    private let onSaved: ((String?) throws -> Void)?
    private let saveOverride: ((BudgetStore.TransactionForm) async throws -> PendingImportApprover.SaveResult)?
    private let reviewRequirements: [PendingImportReviewRequirement]
    /// Non-nil only in the Quick Add sheet: opens the photo importer, which
    /// reads receipts and order screenshots into transactions.
    private let onImportFromPhotos: (() -> Void)?

    /// The header buttons scale together with Dynamic Type.
    @ScaledMetric(relativeTo: .title2) private var headerButtonSize: CGFloat = 44
    @ScaledMetric(relativeTo: .title2) private var headerGlyphSize: CGFloat = 18.7
    /// Sized so the drawn X is about 19pt across, 0.44 of the circle, as in
    /// the system close button (Messages); the symbol's ink is about 0.8 of
    /// its point size.
    @ScaledMetric(relativeTo: .title2) private var closeGlyphSize: CGFloat = 23.5
    /// Floor for the content-sized amount field: keeps an empty field wide
    /// enough to stay tappable and keep its placeholder visible at every
    /// text size.
    @ScaledMetric(relativeTo: .largeTitle) private var amountMinWidth: CGFloat = 88

    @State private var selectedAccountId: String
    @State private var amount: String
    /// The amount's sign, as in Actual: false is money out (an expense, or a
    /// transfer to the other account), true is money in.
    @State private var isInflow: Bool
    @State private var payeeName: String
    /// The other account of a transfer: choosing an account as the payee
    /// makes this a transfer, as in Actual. Nil for a regular transaction.
    @State private var transferToAccountId: String?
    @State private var selectedCategoryId: String?
    @State private var notes: String
    @State private var date: Date
    @State private var cleared: Bool

    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var scheduleConfirmation: String?
    @State private var userPickedCategory = false
    @State private var automaticCategoryPreview: BudgetStore.AutomaticCategoryPreview?
    @State private var nearbyPayees: [NearbyPayee] = []
    @State private var showPayeePicker = false
    @State private var showCategoryPicker = false
    @AppStorage(LLMSettings.enabledKey) private var aiEnabled = false
    @State private var showingDescription = false
    @State private var transactionText = ""
    @State private var entryProvider: LLMProvider?
    @State private var entryAccess = AIDataAccess(feature: .transactionEntry)
    @State private var matchingEntry = false
    @State private var entryContext: AIContext?
    @State private var entryBudgetId: String?
    @State private var confirmingEntry = false
    @State private var showAccountPicker = false
    /// The floating save buttons step aside while a keyboard is up: the
    /// keypad's Done is the action then, and the buttons would sit over the
    /// form's last rows.
    @State private var keyboardShown = false
    @State private var saveLocation = true
    /// Set once the user flips Save Location, so the at-home default never
    /// overrides their choice for this entry (GH #845).
    @State private var saveLocationChosen = false
    /// Bumped per fresh entry and on return to the foreground: an open form
    /// outlives a trip away from Home, and the at-home default must follow
    /// the phone rather than the last entry.
    @State private var homeCheck = 0
    @State private var splitLines: [BudgetStore.SplitLineForm] = []
    /// True while the edit form's "Remove Split" is toggled on an existing
    /// split parent: the lines are kept in memory (so tapping "Split into
    /// multiple categories" undoes the toggle instantly) but the form shows
    /// the category picker and saves as a single transaction.
    @State private var unsplitRequested = false
    @State private var confirmedReviewRequirements: Set<PendingImportReviewRequirement> = []

    /// Initializer for the "Add" flow. The optional prefill parameters carry
    /// whatever an automation passed along — a failed Wallet log or the Add
    /// Transaction with Review intent (see TransactionPrefill).
    init(
        accountId: String,
        payee: String = "",
        amountCents: Int? = nil,
        date: Date = Date(),
        notes: String = "",
        categoryId: String? = nil,
        isIncome: Bool = false,
        cleared: Bool = false,
        splitLines: [BudgetStore.SplitLineForm] = [],
        saveOverride: ((BudgetStore.TransactionForm) async throws -> PendingImportApprover.SaveResult)? = nil,
        onSaved: ((String?) throws -> Void)? = nil,
        reviewRequirements: [PendingImportReviewRequirement] = [],
        onImportFromPhotos: (() -> Void)? = nil
    ) {
        self.editing = nil
        _splitLines = State(initialValue: splitLines)
        let purchase = PurchaseNote(notes)
        _purchase = State(initialValue: purchase)
        self.onImportFromPhotos = onImportFromPhotos
        self.onSaved = onSaved
        self.saveOverride = saveOverride
        self.reviewRequirements = reviewRequirements
        _selectedAccountId = State(initialValue: accountId)
        _amount = State(initialValue: amountCents.map { String(format: "%.2f", Double(abs($0)) / 100.0) } ?? "")
        _isInflow = State(initialValue: isIncome)
        _payeeName = State(initialValue: payee)
        _transferToAccountId = State(initialValue: nil)
        _selectedCategoryId = State(initialValue: categoryId)
        _notes = State(initialValue: purchase.userText)
        _date = State(initialValue: date)
        _cleared = State(initialValue: cleared)
        // A prefilled category is the automation's explicit choice — don't
        // let the payee-history suggestion overwrite it.
        _userPickedCategory = State(initialValue: categoryId != nil)
    }

    /// Initializer for the "Edit" flow. Transfer legs load as transfers: the
    /// opened row's account is the form's account, its sign the direction, and
    /// the partner account is read off the transfer payee (GH #104).
    init(
        editing: Transaction,
        suggestedCategory: Category? = nil,
        suggestedPayee: Payee? = nil,
        startsSplit: Bool = false
    ) {
        self.editing = editing
        self.onSaved = nil
        self.saveOverride = nil
        self.reviewRequirements = []
        self.onImportFromPhotos = nil

        let cents = abs(editing.amount)
        let dollars = Double(cents) / 100.0
        let initialCategoryId = suggestedCategory?.id ?? editing.categoryId
        _splitLines = State(initialValue: startsSplit ? [
            .init(categoryId: initialCategoryId, amount: String(format: "%.2f", dollars)),
            .init(),
        ] : [])
        _amount = State(initialValue: String(format: "%.2f", dollars))
        // The opened row's own account and sign, whether or not it is a
        // transfer leg: a transfer's other account is the payee side.
        _isInflow = State(initialValue: editing.amount >= 0)
        _selectedAccountId = State(initialValue: editing.accountId)
        _transferToAccountId = State(initialValue: editing.transferId != nil ? editing.transferAcct : nil)
        _payeeName = State(initialValue: suggestedPayee?.name ?? editing.payeeName ?? "")
        _selectedCategoryId = State(initialValue: initialCategoryId)
        _userPickedCategory = State(initialValue: suggestedCategory != nil)
        let purchase = PurchaseNote(editing.notes ?? "")
        _purchase = State(initialValue: purchase)
        _notes = State(initialValue: purchase.userText)
        _date = State(initialValue: Transaction.date(fromYYYYMMDD: editing.date))
        _cleared = State(initialValue: editing.cleared)
    }

    private var isEditing: Bool {
        editing != nil
    }

    /// A transfer is a transaction whose payee is another account. An existing
    /// transfer stays one even if its partner can't be resolved.
    private var isTransfer: Bool {
        transferToAccountId != nil || isEditingTransfer
    }

    private var txType: TransactionType {
        Self.type(isTransfer: isTransfer, isInflow: isInflow)
    }

    nonisolated static func type(isTransfer: Bool, isInflow: Bool) -> TransactionType {
        if isTransfer {
            return .transfer
        }
        return isInflow ? .income : .expense
    }

    /// The accounts a transfer is written between, source then destination.
    /// Money out of this account goes to the partner; money in comes from it.
    /// Converting an existing row keeps that row on its own side, whatever the
    /// sign, since the store reads its direction off the original.
    nonisolated static func transferEnds(
        accountId: String,
        partnerId: String,
        isInflow: Bool,
        keepsOwnSide: Bool
    ) -> (from: String, to: String) {
        keepsOwnSide || !isInflow ? (accountId, partnerId) : (partnerId, accountId)
    }

    /// The account and transfer account the save path gets: a transfer's
    /// accounts in source/destination order, or the account alone.
    private var formAccounts: (accountId: String, transferToAccountId: String?) {
        guard isTransfer, let partner = transferToAccountId else {
            return (selectedAccountId, transferToAccountId)
        }
        let ends = Self.transferEnds(
            accountId: selectedAccountId,
            partnerId: partner,
            isInflow: isInflow,
            keepsOwnSide: isConvertingToTransfer
        )
        return (ends.from, ends.to)
    }

    private var isEditingSplitParent: Bool {
        editing?.isParent == true
    }

    private var isEditingTransfer: Bool {
        editing?.transferId != nil
    }

    private struct AutomaticCategoryInput: Equatable {
        var accountId: String
        var type: TransactionType
        var amount: String
        var payeeId: String?
        var payeeName: String
        var notes: String
        var date: Date
        var cleared: Bool
        var isSplit: Bool
        var isEditing: Bool
        var categoryIsExplicit: Bool
    }

    private var automaticCategoryInput: AutomaticCategoryInput {
        AutomaticCategoryInput(
            accountId: selectedAccountId,
            type: txType,
            amount: amount,
            payeeId: matchingPayee(for: payeeName)?.id,
            payeeName: payeeName,
            notes: notes,
            date: date,
            cleared: cleared,
            isSplit: isSplitting,
            isEditing: isEditing,
            categoryIsExplicit: userPickedCategory
        )
    }

    /// Whether the edit form may offer turning this transaction into a
    /// transfer (GH #259). Split parents and children are excluded — the
    /// store refuses them, since a parent's amount is its children's and a
    /// child has no row of its own to pair.
    private var canConvertToTransfer: Bool {
        guard let editing else { return false }
        return editing.transferId == nil && !editing.isParent && editing.parentId == nil
    }

    private var isConvertingToTransfer: Bool {
        isTransfer && canConvertToTransfer
    }

    /// Whether the transfer being entered takes a category. Tracks the live
    /// picker selections so re-targeting the accounts shows/hides the row
    /// immediately.
    private var transferTakesCategory: Bool {
        guard isTransfer else { return false }
        let offBudgetIds = budgetStore.offBudgetAccountIds
        func takes(leg: String?, partner: String?) -> Bool {
            BudgetStore.transferLegTakesCategory(leg: leg, partner: partner, offBudgetAccountIds: offBudgetIds)
        }
        guard editing != nil else {
            // `createTransfer` puts it on whichever leg is on-budget.
            return takes(leg: selectedAccountId, partner: transferToAccountId)
                || takes(leg: transferToAccountId, partner: selectedAccountId)
        }
        // An edit writes the form's category to the opened row alone, and the
        // opened row's account is the form's account.
        return takes(leg: selectedAccountId, partner: transferToAccountId)
    }

    /// Whether the single-category row belongs on the form. A hidden pick is
    /// kept (so it reappears with the row) but never saved: every save path
    /// drops a category the row hides (GH #561).
    private var showsCategoryRow: Bool {
        isTransfer ? transferTakesCategory : showsStandardCategoryFields
    }

    private var isSplitting: Bool {
        !splitLines.isEmpty && !unsplitRequested
    }

    /// Whether the split entry section is on screen. Shared by the body and
    /// the save gate so the two can't disagree about when split rules apply.
    private var showsSplitEntry: Bool {
        isSplitting && !isTransfer && showsStandardCategoryFields
    }

    /// Whether the form can offer the split option: a plain transaction in
    /// either flow, or an existing parent mid-"Remove Split" (as an undo).
    /// Transfers are excluded — they pair two accounts through `transferId`
    /// and splitting would orphan the partner leg (the store refuses it), so
    /// the button stays hidden rather than failing on save. Gated on the live
    /// payee, which also covers a saved transfer, so choosing an account as a
    /// new transaction's payee hides it (GH #556).
    private var canSplitIntoCategories: Bool {
        Self.canSplitIntoCategories(
            isTransfer: isTransfer,
            isEditingSplitParent: isEditingSplitParent,
            unsplitRequested: unsplitRequested
        )
    }

    nonisolated static func canSplitIntoCategories(
        isTransfer: Bool,
        isEditingSplitParent: Bool,
        unsplitRequested: Bool
    ) -> Bool {
        !isTransfer && (!isEditingSplitParent || unsplitRequested)
    }

    /// The budget month the transaction lands in, whose balances the
    /// category picker shows.
    private var balanceMonth: String {
        TransactionImpact.month(forDate: Transaction.yyyymmdd(from: date))
    }

    /// Cents still unassigned across the split lines, nil while the total
    /// doesn't parse yet. Blank lines count as zero so the remainder stays
    /// visible while the user is still filling lines in.
    private var splitRemainingCents: Int? {
        // Opposite-direction lines hand their amount back to the remainder
        // instead of consuming it (GH #216).
        SplitEntryMath.remainingCents(total: amount, lineAmounts: splitLines.map { line in
            line.isOpposite && !line.amount.isEmpty ? "-\(line.amount)" : line.amount
        })
    }

    private var hasBlankSplitLine: Bool {
        splitLines.contains { $0.amount.isEmpty }
    }

    /// Open accounts ordered to match the webapp's AccountAutocomplete:
    /// on-budget first, then off-budget, each group by sort_order.
    private var orderedOpenAccounts: [Account] {
        budgetStore.accounts
            .filter { !$0.closed }
            .sorted { lhs, rhs in
                if lhs.offBudget != rhs.offBudget {
                    return !lhs.offBudget
                }
                return lhs.sortOrder < rhs.sortOrder
            }
    }

    /// A budget's handful of accounts fits a menu that opens from the row:
    /// one tap, no page and no keyboard. Past this many, the menu is a long
    /// scroll, so the searchable sheet takes over.
    nonisolated static let accountMenuLimit = 12

    /// The menu when the accounts fit one, else the row that opens the
    /// searchable sheet.
    @ViewBuilder
    private var accountRow: some View {
        if orderedOpenAccounts.count <= Self.accountMenuLimit {
            Menu {
                accountMenuSection(String(localized: "On Budget"), orderedOpenAccounts.filter { !$0.offBudget })
                accountMenuSection(String(localized: "Off Budget"), orderedOpenAccounts.filter(\.offBudget))
            } label: {
                accountRowLabel(chevron: "chevron.up.chevron.down")
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
        } else {
            Button {
                dismissKeyboard()
                showAccountPicker = true
            } label: {
                accountRowLabel(chevron: nil)
            }
            .buttonStyle(.plain)
        }
    }

    /// `chevron` marks the menu; the sheet row has none, like the payee row.
    private func accountRowLabel(chevron: String?) -> some View {
        HStack {
            Label(String(localized: AddTransactionLocalization.account, locale: locale), systemImage: "building.columns")
            Spacer()
            Text(budgetStore.accounts.first { $0.id == selectedAccountId }?.name ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let chevron {
                Image(systemName: chevron)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func accountMenuSection(_ title: String, _ accounts: [Account]) -> some View {
        if !accounts.isEmpty {
            Section(title) {
                ForEach(accounts) { account in
                    // A toggle draws a menu's checkmark; an inline picker
                    // would drop the balance subtitle and the section title.
                    Toggle(isOn: Binding(
                        get: { selectedAccountId == account.id },
                        set: {
                            if $0 {
                                selectedAccountId = account.id
                            }
                        }
                    )) {
                        Text(account.name)
                        Text(budgetStore.displayBalance(account.balance))
                    }
                }
            }
        }
    }

    private var showsStandardCategoryFields: Bool {
        budgetStore.accounts.first { $0.id == selectedAccountId }?.offBudget != true
    }

    private var transferEligibleAccounts: [Account] {
        orderedOpenAccounts.filter { $0.id != selectedAccountId }
    }

    /// Whether the payee list may offer accounts as transfers. A split in
    /// progress and an edit that couldn't become a transfer (a split parent
    /// or child) can't take one.
    private var offersTransfer: Bool {
        Self.offersTransfer(
            isSplitting: isSplitting,
            isEditingSplitParent: isEditingSplitParent,
            isEditing: isEditing,
            isEditingTransfer: isEditingTransfer,
            canConvertToTransfer: canConvertToTransfer
        )
    }

    nonisolated static func offersTransfer(
        isSplitting: Bool,
        isEditingSplitParent: Bool,
        isEditing: Bool,
        isEditingTransfer: Bool = false,
        canConvertToTransfer: Bool
    ) -> Bool {
        !isSplitting && !isEditingSplitParent
            && (!isEditing || isEditingTransfer || canConvertToTransfer)
    }

    /// Choosing an account in the payee list makes this a transfer between the
    /// form's account and that one.
    private func selectTransferAccount(_ account: Account) {
        transferToAccountId = account.id
        // Converting a row to a transfer keeps the row on its own side, so the
        // sign goes back to the row's.
        if let editing, canConvertToTransfer {
            isInflow = editing.amount >= 0
        }
        showPayeePicker = false
    }

    /// The payee row's text: the other account for a transfer, with the
    /// direction the sign gives it.
    private var transferPayeeText: String {
        guard let partner = budgetStore.accounts.first(where: { $0.id == transferToAccountId })?.name else {
            return String(localized: "Select account", locale: locale)
        }
        let direction = isInflow
            ? String(localized: AddTransactionLocalization.transferFrom, locale: locale)
            : String(localized: AddTransactionLocalization.transferTo, locale: locale)
        return "\(direction): \(partner)"
    }

    private func matchingPayee(for name: String) -> Payee? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return budgetStore.payees.first { payee in
            !payee.tombstone &&
                payee.transferAccountId == nil &&
                payee.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private func applyAutomaticCategory(for input: AutomaticCategoryInput) async {
        guard !input.categoryIsExplicit,
              !input.isEditing,
              input.type != .transfer,
              !input.isSplit,
              input == automaticCategoryInput else { return }
        let form = currentForm()
        let preview: BudgetStore.AutomaticCategoryPreview
        do {
            preview = try await budgetStore.automaticCategoryPreview(for: form)
        } catch { return }
        guard !Task.isCancelled,
              !userPickedCategory,
              input == automaticCategoryInput else { return }
        automaticCategoryPreview = preview
        selectedCategoryId = preview.resultCategoryId
    }

    private func applyEditCategoryFromHistory(payeeId: String) {
        guard isEditing, !userPickedCategory else { return }
        Task { @MainActor in
            guard let categoryId = try? await budgetStore.payeeHistoryCategoryId(
                forPayeeId: payeeId
            ), !userPickedCategory,
            matchingPayee(for: payeeName)?.id == payeeId else { return }
            selectedCategoryId = categoryId
        }
    }

    /// Load nearby payees when the payee field gains focus. Requests
    /// permission on first use; every failure path degrades to "no
    /// suggestions" silently.
    private func loadNearbyPayees() {
        guard !isEditing else { return }
        Task { @MainActor in
            let provider = BudgetStore.locationProvider
            var status = await provider.authorizationStatus()
            if status == .notDetermined {
                status = await provider.requestPermission()
            }
            guard status == .granted,
                  let position = try? await provider.currentPosition() else {
                nearbyPayees = []
                return
            }
            nearbyPayees = await budgetStore.fetchNearbyPayees(
                latitude: position.latitude, longitude: position.longitude
            )
        }
    }

    /// Swipe-delete on a nearby suggestion tombstones that one location
    /// record, then reloads: the payee legitimately reappears if it has
    /// another recorded location within range.
    private func deleteNearbySuggestion(_ nearby: NearbyPayee) {
        Task { @MainActor in
            guard await budgetStore.deletePayeeLocation(nearby.location) else { return }
            nearbyPayees.removeAll { $0.id == nearby.id }
            loadNearbyPayees()
        }
    }

    private var selectedCategoryName: String {
        guard let id = selectedCategoryId else {
            return String(localized: AddTransactionLocalization.none, locale: locale)
        }
        for group in budgetStore.categoryGroups {
            if let match = group.categories.first(where: { $0.id == id }) {
                return match.name
            }
        }
        return String(localized: AddTransactionLocalization.none, locale: locale)
    }

    /// The amount's keypad goes down first, so UIKit doesn't restore it
    /// when the sheet closes (GH #558).
    private var categoryRow: some View {
        Button {
            dismissKeyboard()
            showCategoryPicker = true
        } label: {
            HStack {
                Label("Category", systemImage: "tag")
                Spacer()
                // One line: the name is suggested while the payee or amount
                // is being typed, and a wrapping one grew the row mid-entry.
                // No chevron: it promises a push, and this opens a sheet,
                // as the payee row does.
                Text(selectedCategoryName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("addTransaction.category")
    }

    /// Whether the category card is on screen: the single category row, the
    /// placeholder over an existing split's lines, or the split lines
    /// themselves. A transfer between on-budget accounts has none.
    private var showsCategorySection: Bool {
        isEditingSplitParent || showsCategoryRow || showsSplitEntry
    }

    @ViewBuilder
    private var categoryRows: some View {
        if isEditingSplitParent, !isSplitting, !unsplitRequested {
            // Placeholder while the children load into the
            // editable split lines below.
            HStack {
                Label("Category", systemImage: "tag")
                Spacer()
                Text("Split")
                    .foregroundStyle(.secondary)
            }
        } else if showsCategoryRow, !isSplitting {
            categoryRow
            if canSplitIntoCategories {
                Button {
                    startSplit()
                } label: {
                    Label("Split into multiple categories", systemImage: "arrow.triangle.branch")
                }
            }
        }

        // Split lines grow the same pill in place, right where the
        // category row was, instead of opening a section of their own.
        if showsSplitEntry {
            splitEntryRows
            // Right under the lines it counts, so a disabled Save
            // button is never a mystery.
            if let remaining = splitRemainingCents, remaining != 0 {
                Text("\(budgetStore.formatCurrency(remaining)) left to assign")
                    .foregroundStyle(.red)
            } else if splitRemainingCents == 0, hasBlankSplitLine {
                // Nothing left to assign but a line is still blank.
                Text("Fill in or remove the empty line")
                    .foregroundStyle(.red)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Two rows: header actions at the top, then the
                    // sign and amount below it with room to breathe.
                    VStack(spacing: 20) {
                        // The add flow opens with the keypad up and has no Cancel
                        // row, so this is the one-tap way out of an accidental
                        // open. It discards straight away, as the Cancel row it
                        // replaced did: a confirmation popover beside the amount
                        // read as clutter.
                        Button(action: cancelEntry) {
                            Image(systemName: "xmark")
                                .font(.system(size: closeGlyphSize, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: headerButtonSize, height: headerButtonSize)
                                .modifier(HeaderGlassCircle())
                                // A one-tap discard needs the full 44pt
                                // target, not just the drawn circle.
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("addTransaction.close")
                        // An edit's Cancel row already owns Esc.
                        .keyboardShortcut(isEditing ? nil : .cancelAction)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        // The amount is the first thing entered in a fresh form,
                        // so the add flow opens with the keyboard ready. Edits and
                        // prefilled amounts already have one and start with the
                        // keyboard down. The field is fixed to its text width, so
                        // the sign hugs it; an equal spacer on the far side keeps
                        // the amount itself on the row's center line.
                        HStack(alignment: .center, spacing: 12) {
                            // Tapping the sign flips it, like the keyboard's ± key.
                            Button {
                                toggleDirection()
                            } label: {
                                // A symbol, not a "+"/"-" character: the text's
                                // line box sat the hyphen low in the circle.
                                Image(systemName: isInflow ? "plus" : "minus")
                                    .font(.system(size: headerGlyphSize, weight: .semibold))
                                    .foregroundStyle(amountSignColor)
                                    .frame(width: headerButtonSize, height: headerButtonSize)
                                    .modifier(HeaderGlassCircle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canToggleDirection)
                            .accessibilityLabel("Amount sign")
                            .accessibilityValue(amountSignDescription)
                            .accessibilityHint("Switches between expense and income, or reverses a transfer")
                            .accessibilityIdentifier("addTransaction.sign")
                            AmountInputField(
                                text: $amount,
                                conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                                alignment: .center,
                                textStyle: .extraLargeTitle,
                                weight: .bold,
                                autofocus: !isEditing && amount.isEmpty,
                                onToggleSign: toggleDirection,
                                canToggleSign: canToggleDirection
                            )
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: amountMinWidth)
                            Color.clear
                                .frame(width: headerButtonSize, height: 1)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    // The sheet's title, for VoiceOver only: drawn, it would
                    // push the header row below where add has it.
                    .background(alignment: .topLeading) {
                        if isEditing {
                            Color.clear
                                .accessibilityElement()
                                .accessibilityLabel("Edit Transaction")
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("addTransaction.title")
                        }
                    }
                    // Mirrors the close button on the other side of the top row.
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 8) {
                            if aiEnabled, let onImportFromPhotos {
                                Button {
                                    dismissKeyboard()
                                    onImportFromPhotos()
                                } label: {
                                    // A photo with the sparkles the AI Assistant
                                    // settings and the reading screen use, so
                                    // the button says what reads the photo.
                                    Image(systemName: "photo")
                                        .font(.system(size: headerGlyphSize, weight: .semibold))
                                        .overlay(alignment: .topTrailing) {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: headerGlyphSize * 0.6, weight: .semibold))
                                                .offset(x: headerGlyphSize / 2, y: -headerGlyphSize * 0.4)
                                        }
                                        .offset(x: -headerGlyphSize * 0.1, y: headerGlyphSize * 0.1)
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: headerButtonSize, height: headerButtonSize)
                                        .modifier(HeaderGlassCircle())
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(localized: "Add from Photos"))
                                .accessibilityIdentifier("addTransaction.importFromPhotos")
                            }
                            if aiEnabled, !isEditing, saveOverride == nil, !isTransfer {
                                describeButton
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden, edges: .all)

                Section {
                    accountRow
                        .accessibilityIdentifier("addTransaction.account")
                        .onChange(of: selectedAccountId) { oldValue, newValue in
                            if transferToAccountId == newValue {
                                // Keep the pair when the partner becomes the form's account.
                                transferToAccountId = oldValue
                            }
                        }

                    Button {
                        loadNearbyPayees()
                        dismissKeyboard()
                        showPayeePicker = true
                    } label: {
                        HStack {
                            Label("Payee", systemImage: "person")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if isTransfer {
                                Label {
                                    Text(transferPayeeText)
                                } icon: {
                                    Image(systemName: "arrow.left.arrow.right")
                                }
                                .foregroundStyle(.blue)
                            } else if !payeeName.isEmpty {
                                Text(payeeName)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                        }
                        .contentShape(Rectangle()) // Ensures the whole row is tappable
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("addTransaction.payee")
                    .sheet(isPresented: $showPayeePicker) {
                        PayeePickerView(
                            payeeName: isTransfer ? "" : payeeName,
                            nearbyPayees: $nearbyPayees,
                            transferAccounts: offersTransfer ? transferEligibleAccounts : [],
                            accountsOnly: isEditingTransfer,
                            onSelectAccount: { account in
                                selectTransferAccount(account)
                            },
                            onSelect: { payee in
                                transferToAccountId = nil
                                payeeName = payee.name
                                applyEditCategoryFromHistory(payeeId: payee.id)
                                showPayeePicker = false
                            },
                            onCommit: { name in
                                guard !isTransfer || !name.isEmpty else {
                                    showPayeePicker = false
                                    return
                                }
                                transferToAccountId = nil
                                payeeName = name
                                if let payee = matchingPayee(for: name) {
                                    applyEditCategoryFromHistory(payeeId: payee.id)
                                }
                                showPayeePicker = false
                            },
                            onDeleteNearby: { nearby in
                                deleteNearbySuggestion(nearby)
                            }
                        )
                        .environmentObject(budgetStore)
                    }
                }

                if showsCategorySection {
                    Section {
                        categoryRows
                    }
                }

                Section {
                    DatePicker(selection: $date, displayedComponents: .date) {
                        Label("Date", systemImage: "calendar")
                    }
                    .modifier(DateRowInsets())
                    Toggle(isOn: $cleared) {
                        Label("Cleared", systemImage: "checkmark.circle")
                    }
                    // Only adds record locations (GH #794), so the per-save
                    // opt-out would be a no-op on an edit.
                    if !isEditing, !isTransfer,
                       budgetStore.payeeLocationWritesEnabled,
                       budgetStore.recordPayeeLocations {
                        Toggle(isOn: Binding(
                            get: { saveLocation },
                            set: {
                                saveLocation = $0
                                saveLocationChosen = true
                            }
                        )) {
                            Label("Save Location", systemImage: "location")
                        }
                        .accessibilityIdentifier("addTransaction.saveLocation")
                    }
                }

                if let details = purchase.details {
                    PurchaseDetailsSection(details: details, transactionAmount: formAmountCents)
                } else if let summary = purchase.summary {
                    Section {
                        Text(verbatim: summary)
                            .accessibilityIdentifier("purchaseDetails.summary")
                    }
                }

                Section {
                    // Above the field, not below: the keyboard's Done accessory
                    // floats over whatever sits directly under the focused
                    // field and swallows taps aimed at the chips.
                    TagSuggestionBar(text: $notes, availableTags: budgetStore.tags)
                    // One line while the note is short — an empty three-line
                    // box only pushes the save button off screen —
                    // growing as the text needs it, up to six.
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "note.text")
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        TextField("Notes", text: $notes, axis: .vertical)
                            .lineLimit(1...6)
                            .accessibilityIdentifier("addTransaction.notes")
                        // With the text already empty, the same button detaches a receipt
                        // an automation attached by mistake; nothing else can.
                        if !notes.isEmpty || purchase.summary != nil {
                            Button {
                                (notes, purchase) = Self.clearingNotes(notes, purchase: purchase)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(notes.isEmpty ? "Remove" : "Clear text")
                            .accessibilityIdentifier("addTransaction.notesClear")
                        }
                    }
                    // Links in the note stay openable while the text is a
                    // TextField (GH #190) — this form doubles as the only
                    // full view of a transaction's note.
                    NoteLinkRows(text: notes)
                }

                if errorMessage != nil || scheduleConfirmation != nil {
                    Section {
                        if let error = errorMessage {
                            Text(error)
                                .foregroundStyle(.red)
                        } else if let scheduleConfirmation {
                            Label(scheduleConfirmation, systemImage: "checkmark.circle")
                                .foregroundStyle(.green)
                        }
                    }
                }

                if !reviewRequirements.isEmpty {
                    Section {
                        ForEach(reviewRequirements, id: \.self) { requirement in
                            Toggle(
                                requirement.prompt(locale: locale),
                                isOn: Binding(
                                    get: { confirmedReviewRequirements.contains(requirement) },
                                    set: { isConfirmed in
                                        if isConfirmed {
                                            confirmedReviewRequirements.insert(requirement)
                                        } else {
                                            confirmedReviewRequirements.remove(requirement)
                                        }
                                    }
                                )
                            )
                        }
                    }
                }

                // Cancel ends the form rather than sitting in the navigation
                // bar. Adding has only the close button above the amount,
                // reachable with the keypad up.
                if isEditing {
                    Section {
                        Button(role: .destructive, action: cancelEntry) {
                            HStack {
                                Spacer()
                                Text("Cancel")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                        // Esc cancels on a hardware keyboard while the row is on
                        // screen. A Form row is lazy, so on a form long enough to
                        // scroll the shortcut isn't registered until the row is
                        // reached — the same reachability the tap has.
                        .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .readableWidth()
            // The save action floats at the foot of the screen, in reach
            // without scrolling to the end of the form.
            .safeAreaInset(edge: .bottom) {
                if !keyboardShown {
                    HStack(spacing: 12) {
                        if canScheduleTransaction {
                            Button {
                                Task { await scheduleTransaction() }
                            } label: {
                                Text("Schedule")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                            }
                            .glassButtonStyle()
                            .accessibilityIdentifier("addTransaction.schedule")
                        }
                        Button {
                            Task { await saveTransaction() }
                        } label: {
                            Text(saveButtonTitle)
                                .fontWeight(.semibold)
                                .frame(maxWidth: .infinity)
                        }
                        .glassButtonStyle(prominent: true)
                        .accessibilityIdentifier("addTransaction.save")
                    }
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .disabled(saveDisabled)
                    .readableWidth()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            // Hardware-keyboard commit, for the iPad case where the form is
            // filled without ever leaving the keys. Return on its own belongs
            // to the focused field; ⌘Return is the whole form. It lives
            // outside the floating buttons because they leave the view tree
            // while a keyboard is up, which is exactly when it's needed.
            // Inert while the save is disabled.
            .background {
                Button { Task { await saveTransaction() } } label: { EmptyView() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saveDisabled)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
            }
            // The form's default ~35pt top inset is dead space without a
            // header; 8pt keeps the first section off the status bar.
            .contentMargins(.top, 8, for: .scrollContent)
            // A sheet like the payee picker's: it rises with its keyboard,
            // one motion, where a push slid in sideways under a keyboard
            // coming up from below.
            .sheet(isPresented: $showCategoryPicker) {
                NavigationStack {
                    CategoryPickerView(
                        selectedCategoryId: $selectedCategoryId,
                        suggestsRecent: true,
                        autofocusSearch: true,
                        showsClose: true,
                        balanceMonth: balanceMonth
                    ) {
                        userPickedCategory = true
                    }
                }
            }
            .sheet(isPresented: $showAccountPicker) {
                NavigationStack {
                    AccountPickerView(
                        selectedAccountId: $selectedAccountId,
                        accounts: orderedOpenAccounts,
                        inSheet: true
                    )
                }
            }
            // Add and edit both open on the amount alone, with the close
            // button above it: any title, even a hidden one, keeps a bar
            // that pushes the form down. An edit names itself to VoiceOver
            // through the header row instead.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .listSectionSpacing(.compact)
            .scrollDismissesKeyboard(.interactively)
            // The split's "left to assign" line comes and goes as amounts
            // are typed; eased, it stops knocking the rows under it about.
            .animation(AppAnimation.appearance, value: splitRemainingCents == 0)
            .animation(AppAnimation.appearance, value: hasBlankSplitLine)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                        .fontWeight(.semibold)
                }
            }
            .disabled(isLoading || matchingEntry)
            .overlay {
                if matchingEntry {
                    VStack {
                        ProgressView()
                        Button("Cancel") {
                            matchingEntry = false
                            entryContext = nil
                        }
                        .accessibilityIdentifier("addTransaction.cancelMatching")
                    }
                    .padding()
                    .floatingGlass(in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .task(id: matchingEntry) {
                if matchingEntry, let entryProvider {
                    await matchDescription(using: entryProvider)
                }
            }
            .task {
                // Load a split parent's children as editable lines. Inherited
                // payees load as empty so a parent payee edit follows through
                // to them, mirroring Actual's cascade rule.
                await loadSplitChildren()
            }
            .task(id: homeCheck) {
                guard !isEditing else { return }
                let atHome = await budgetStore.isAtHome()
                if !saveLocationChosen {
                    saveLocation = !atHome
                }
            }
            .task(id: automaticCategoryInput) {
                let input = automaticCategoryInput
                // Keep every rule input; cancellation skips lookup while typing.
                // Save calls applyAutomaticCategory directly without this delay.
                do {
                    try await Task.sleep(for: .milliseconds(300))
                } catch { return }
                await applyAutomaticCategory(for: input)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    homeCheck += 1
                }
            }
            .onChange(of: amount) { _, newValue in
                if !newValue.isEmpty {
                    scheduleConfirmation = nil
                }
            }
        }
    }

    private var describeButton: some View {
        let provider = entryProvider.map { LLMSettings().recipientName(for: $0) } ?? ""
        let onDevice = entryProvider?.isOnDevice == true
        return Button {
            dismissKeyboard()
            let settings = LLMSettings()
            entryBudgetId = budgetStore.currentBudgetId
            entryProvider = settings.isConfigured ? settings.provider : nil
            entryAccess = settings.access(for: .transactionEntry, provider: entryProvider)
            showingDescription = true
        } label: {
            Image(systemName: "text.bubble")
                .font(.system(size: headerGlyphSize, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: headerButtonSize, height: headerButtonSize)
                .modifier(HeaderGlassCircle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Describe Transaction")
        .accessibilityIdentifier("addTransaction.describe")
        .alert("Describe Transaction", isPresented: $showingDescription) {
            TextField("Transaction", text: $transactionText)
            Button("Cancel", role: .cancel) {}
            Button(isSplitting ? String(localized: "Replace Split") : String(localized: "Review")) {
                applyDescription(TransactionTextParser.draft(transactionText, in: budgetStore))
            }
            .disabled(transactionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || transactionText.count > 2000)
            if let entryProvider {
                Button(entryProvider.displayName) {
                    guard entryBudgetId == budgetStore.currentBudgetId else { return }
                    entryContext = AIContext(access: entryAccess, provided: AIProvided(transactionDescription: transactionText), budget: budgetStore)
                    confirmingEntry = true
                }
                .disabled(transactionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || transactionText.count > 2000)
            }
        } message: {
            let example = String(localized: "Replace draft fields using English, e.g. “30 at Market using Visa yesterday split 20 Food and 10 Home”.")
            Text(verbatim: isSplitting && entryProvider != nil ? example + "\n" + String(localized: "AI suggestions replace the current split.") : example)
        }
        .alert(onDevice ? String(localized: "Data Used on This Device") : String(localized: "Send to \(provider)"), isPresented: $confirmingEntry, presenting: entryContext) { _ in
            Button("Cancel", role: .cancel) { entryContext = nil }
            Button(onDevice ? String(localized: "Use Apple Intelligence") : String(localized: "Send")) {
                guard let entryProvider else { return }
                let settings = LLMSettings()
                if !settings.hasConsented(to: entryProvider) {
                    settings.recordConsent(to: entryProvider)
                }
                matchingEntry = true
            }
        } message: { context in
            let manifest = AIManifest(access: entryAccess, context: context)
            Text(verbatim: [
                manifest.lines.map { "• \($0.data.title) (\($0.count))" }.joined(separator: "\n"),
                onDevice ? String(localized: "Apple Intelligence processes data on this device. No API key or fees.") : String(localized: "\(provider)'s own privacy policy applies to what it receives."),
                AIFeature.transactionEntry.note,
            ].joined(separator: "\n\n"))
        }
    }

    private func matchDescription(using provider: LLMProvider) async {
        let settings = LLMSettings()
        let feature = AIFeature.transactionEntry
        let draft = TransactionTextParser.draft(transactionText, in: budgetStore)
        defer {
            if !Task.isCancelled {
                matchingEntry = false
                entryContext = nil
            }
        }
        do {
            guard let context = entryContext, settings.hasConsented(to: provider),
                  entryBudgetId == budgetStore.currentBudgetId, settings.provider == provider,
                  settings.access(for: feature, provider: provider) == entryAccess else { return }
            let client = try settings.makeClient(for: feature, provider: provider)
            try Task.checkCancellation()
            let reply = try await client.complete(TransactionEntryAI.prompt(context))
            LLMUsageLog(feature: feature, provider: provider).record(reply.usage, uses: 1)
            guard !Task.isCancelled, matchingEntry, draft.budgetId == budgetStore.currentBudgetId else { return }
            try applyDescription(TransactionEntryAI.applying(reply.text, context: context, to: draft))
        } catch {
            guard !Task.isCancelled, matchingEntry else { return }
            errorMessage = String(localized: "AI matching failed. Try again or review locally.")
        }
    }

    private func applyDescription(_ draft: TransactionPrefill) {
        errorMessage = nil
        if let account = draft.accountId {
            selectedAccountId = account
        }
        amount = draft.amountCents.map(SplitEntryMath.amountString) ?? ""
        payeeName = draft.payee
        isInflow = draft.isIncome
        date = draft.date
        selectedCategoryId = draft.categoryId
        userPickedCategory = draft.categoryId != nil
        splitLines = draft.splitLines
    }

    private func cancelEntry() {
        dismiss()
    }

    /// Load a split parent's children as editable lines. Inherited payees
    /// load as empty so a parent payee edit follows through to them,
    /// mirroring Actual's cascade rule. Reused both on first appearance and
    /// when the user undoes an unsplit after swiping the lines away.
    private func loadSplitChildren() async {
        guard let editing, editing.isParent, splitLines.isEmpty else { return }
        splitLines = await budgetStore.fetchSplitChildren(parentId: editing.id).map { child in
            let overridesParentPayee = child.payeeId != editing.payeeId
            return BudgetStore.SplitLineForm(
                childId: child.id,
                categoryId: child.categoryId,
                amount: SplitEntryMath.amountString(fromCents: abs(child.amount)),
                isOpposite: SplitEntryMath.isOpposite(childCents: child.amount, parentCents: editing.amount),
                notes: child.notes ?? "",
                payeeName: overridesParentPayee
                    ? budgetStore.payees.first(where: { $0.id == child.payeeId }).map {
                        PayeePickerView.displayName(for: $0, accounts: budgetStore.accounts)
                    } ?? child.payeeName ?? ""
                    : "",
                payeeId: overridesParentPayee ? child.payeeId : nil
            )
        }
    }

    /// Editable split lines, rendered inline in the main section so the pill
    /// simply grows: one category + amount per line.
    @ViewBuilder
    private var splitEntryRows: some View {
        ForEach($splitLines) { $line in
            SplitLineRow(
                line: $line,
                accountId: selectedAccountId,
                txType: txType,
                balanceMonth: balanceMonth,
                remainingCents: splitRemainingCents,
                nearbyPayees: $nearbyPayees,
                onOpenPayeePicker: loadNearbyPayees,
                onDeleteNearby: deleteNearbySuggestion
            )
        }
        .onDelete { offsets in
            if isEditingSplitParent {
                // Swiping away every line on an existing parent is the
                // same intent as "Remove Split": switch to
                // single-transaction mode and seed the collapse category
                // from a removed line (the parent carries none). The
                // lines are gone from memory, so undoing via the split
                // button reloads them from the database.
                let removed = offsets.compactMap { splitLines[$0] }
                splitLines.remove(atOffsets: offsets)
                if splitLines.isEmpty {
                    unsplitRequested = true
                    if let category = removed.first(where: { $0.categoryId != nil })?.categoryId {
                        selectedCategoryId = category
                    }
                }
            } else {
                splitLines.remove(atOffsets: offsets)
            }
        }
        Button {
            splitLines.append(.init())
        } label: {
            Label("Add Line", systemImage: "plus")
        }
        // Tapping "Remove Split" on an existing parent switches the form
        // to single-transaction mode: keep the lines in memory for an
        // instant undo and seed the collapse category from the first
        // line that has one (the parent itself carries none). In the add
        // flow it just clears the lines, as before.
        Button(role: .destructive) {
            if isEditingSplitParent {
                unsplitRequested = true
                if let first = splitLines.first(where: { $0.categoryId != nil }) {
                    selectedCategoryId = first.categoryId
                }
            } else {
                splitLines = []
            }
        } label: {
            Text("Remove Split")
        }
    }

    /// Begin a split from the form. The add flow starts from two empty
    /// lines; editing a plain transaction seeds the first line with the
    /// transaction's current category and full amount so nothing is lost if
    /// the user only fills the second line — mirroring Actual's desktop
    /// behavior of moving the row's category onto the first sub-row. An
    /// existing parent undoing "Remove Split" just re-enters split mode: the
    /// children were kept in `splitLines`, so nothing needs reloading.
    private func startSplit() {
        unsplitRequested = false
        guard !isEditingSplitParent else {
            // Existing parent: if the lines were kept (Remove Split toggle)
            // they reappear instantly; if they were swiped away, reload them.
            if splitLines.isEmpty {
                Task { await loadSplitChildren() }
            }
            return
        }
        if isEditing {
            splitLines = [
                .init(categoryId: selectedCategoryId, amount: amount),
                .init(),
            ]
        } else {
            splitLines = [.init(), .init()]
        }
    }

    /// The sign is the direction, as in Actual. A split parent flips as a
    /// whole once its lines load: the save plan applies the new direction to
    /// every line and keeps each line's flip, and a transfer line's partner
    /// follows its amount as it does for a per-line flip. An existing transfer
    /// reverses both legs (GH #844); converting a row keeps its own side.
    private var canToggleDirection: Bool {
        Self.canToggleDirection(
            isEditingSplitParent: isEditingSplitParent,
            // Before the lines load, a save would keep the parent's old amount.
            splitLoaded: unsplitRequested || !splitLines.isEmpty,
            isConvertingToTransfer: isConvertingToTransfer,
            isTransfer: isTransfer,
            hasTransferPartner: transferToAccountId != nil
        )
    }

    nonisolated static func canToggleDirection(
        isEditingSplitParent: Bool,
        splitLoaded: Bool,
        isConvertingToTransfer: Bool,
        isTransfer: Bool,
        hasTransferPartner: Bool
    ) -> Bool {
        guard !isConvertingToTransfer, !isEditingSplitParent || splitLoaded else { return false }
        return !isTransfer || hasTransferPartner
    }

    /// Flip the amount's sign: expense and income swap, and a transfer
    /// reverses, as in Actual.
    private func toggleDirection() {
        guard canToggleDirection else { return }
        isInflow.toggle()
    }

    private var amountSignDescription: String {
        switch txType {
        case .expense: return String(localized: AddTransactionLocalization.outflow, locale: locale)
        case .income: return String(localized: AddTransactionLocalization.inflow, locale: locale)
        case .transfer:
            let ownAccount = budgetStore.accounts.first { $0.id == selectedAccountId }?.name
            let partnerAccount = budgetStore.accounts.first { $0.id == transferToAccountId }?.name
            return Self.transferDirectionDescription(
                from: isInflow ? partnerAccount : ownAccount,
                to: isInflow ? ownAccount : partnerAccount,
                locale: locale
            )
        }
    }

    nonisolated static func transferDirectionDescription(from source: String?, to destination: String?, locale: Locale) -> String {
        guard let source, let destination else { return String(localized: "Transfer", locale: locale) }
        return String(localized: "Transfer from \(source) to \(destination)", locale: locale)
    }

    private var amountSignColor: Color {
        switch txType {
        case .expense: .red
        case .income: .green
        case .transfer: .blue
        }
    }

    private var saveButtonTitle: String {
        if isEditing {
            return String(localized: AddTransactionLocalization.saveChanges, locale: locale)
        }
        return isTransfer
            ? String(localized: AddTransactionLocalization.addTransfer, locale: locale)
            : String(localized: AddTransactionLocalization.addTransaction, locale: locale)
    }

    /// Pure eligibility gate, shared with unit tests so each exclusion stays covered.
    nonisolated static func canSchedule(
        isEditing: Bool,
        hasSaveOverride: Bool,
        reviewRequirements: [PendingImportReviewRequirement],
        hasSplits: Bool,
        date: Date,
        today: Date = Date()
    ) -> Bool {
        !isEditing
            && !hasSaveOverride
            && reviewRequirements.isEmpty
            && !hasSplits
            && FutureTransactionSchedule.isFutureDate(date, relativeTo: today)
    }

    /// Scheduling is only offered for new, future, non-split transactions.
    private var canScheduleTransaction: Bool {
        Self.canSchedule(
            isEditing: isEditing,
            hasSaveOverride: saveOverride != nil,
            reviewRequirements: reviewRequirements,
            hasSplits: showsSplitEntry || !splitLines.isEmpty,
            date: date
        )
    }

    private var saveDisabled: Bool {
        if isLoading || amount.isEmpty {
            return true
        }
        if !reviewRequirements.isEmpty,
           !confirmedReviewRequirements.isSuperset(of: reviewRequirements) {
            return true
        }
        if isTransfer, transferToAccountId == nil {
            return true
        }
        // A blank line reads as zero for the remainder display, but an
        // unfilled line isn't an intentional 0 — keep save blocked until it's
        // filled in or removed.
        if showsSplitEntry,
           splitRemainingCents != 0 || hasBlankSplitLine {
            return true
        }
        return false
    }

    private func saveTransaction() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        await applyAutomaticCategory(for: automaticCategoryInput)
        let form = currentForm()

        do {
            let savedTransactionId: String? = if let saveOverride {
                switch try await saveOverride(form) {
                case .inserted(let id): id
                case .duplicate: nil
                case .suppressedByRule: throw PendingImportApprover.ApproveError.suppressedByRule
                }
            } else {
                try await budgetStore.saveTransaction(form, editing: editing)
            }
            try onSaved?(savedTransactionId)
            dismiss()
        } catch {
            errorMessage = PendingImportApprover.localizedErrorMessage(
                for: error, locale: locale
            )
        }
    }

    private func scheduleTransaction() async {
        guard canScheduleTransaction, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        await applyAutomaticCategory(for: automaticCategoryInput)
        // Recheck eligibility after async category resolution before snapshotting the form.
        guard canScheduleTransaction else { return }
        let form = currentForm()

        do {
            let payeeId: String?
            if form.type == .transfer {
                guard let destinationId = form.transferToAccountId,
                      let transferPayee = budgetStore.transferPayee(forAccountId: destinationId) else {
                    throw BudgetStoreError.transferPayeeMissing
                }
                payeeId = transferPayee.id
            } else {
                payeeId = try await budgetStore.resolvePayeeId(
                    name: form.payeeName.trimmingCharacters(in: .whitespacesAndNewlines),
                    editing: nil
                )
            }

            let dateText = form.date.formatted(
                Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
            )
            let fields = try FutureTransactionSchedule.fields(
                from: form,
                payeeId: payeeId,
                offBudgetAccountIds: budgetStore.offBudgetAccountIds
            )
            try await budgetStore.createSchedule(fields: fields)

            // Reset first: it clears the confirmation set below.
            resetForm()
            scheduleConfirmation = String(
                localized: "Schedule created for \(dateText)",
                locale: locale
            )
        } catch {
            errorMessage = PendingImportApprover.localizedErrorMessage(
                for: error, locale: locale
            )
        }
    }

    /// The notes clear button: text first, then the receipt once the text is empty.
    nonisolated static func clearingNotes(_ notes: String, purchase: PurchaseNote) -> (String, PurchaseNote) {
        notes.isEmpty ? ("", PurchaseNote("")) : ("", purchase)
    }

    /// The form's amount, signed like a stored transaction.
    private var formAmountCents: Int {
        let cents = Double(amount).flatMap(Transaction.cents(fromDollars:)) ?? 0
        return isInflow ? cents : -cents
    }

    private func currentForm() -> BudgetStore.TransactionForm {
        BudgetStore.TransactionForm(
            accountId: formAccounts.accountId,
            type: txType,
            amount: amount,
            payeeName: payeeName,
            transferToAccountId: formAccounts.transferToAccountId,
            categoryId: selectedCategoryId,
            notes: purchase.replacingUserText(notes),
            date: date,
            cleared: cleared,
            splits: isTransfer ? [] : (unsplitRequested ? [] : splitLines),
            collapseSplit: unsplitRequested,
            recordLocation: saveLocation,
            recordLocationNearHome: saveLocationChosen,
            reviewConfirmations: confirmedReviewRequirements,
            categoryIsExplicit: userPickedCategory,
            automaticCategoryPreview: automaticCategoryPreview,
            transferOpenedLegIsSource: !isInflow
        )
    }

    private func resetForm() {
        transactionText = ""
        purchase = PurchaseNote("")
        amount = ""
        isInflow = false
        payeeName = ""
        transferToAccountId = nil
        selectedCategoryId = nil
        notes = ""
        date = Date()
        cleared = false
        errorMessage = nil
        scheduleConfirmation = nil
        splitLines = []
        unsplitRequested = false
        // A fresh form suggests categories from payee history again — a
        // discarded manual pick must not keep suppressing the lookup.
        userPickedCategory = false
        automaticCategoryPreview = nil
        saveLocationChosen = false
        homeCheck += 1
        // A reset can arrive with the amount or payee field still focused —
        // Esc or ⌘Return from a hardware keyboard — and a fresh form doesn't
        // keep the old keyboard up.
        dismissKeyboard()
    }
}

/// Resign whatever field is focused. Pickers call this before they open: UIKit
/// remembers the first responder across a sheet or push and restores it on the
/// way back, which would bring the amount keypad up again with its text
/// selected (GH #558).
@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil, from: nil, for: nil
    )
}

/// Math for the split entry section, kept off the view for testability.
enum SplitEntryMath {
    /// Cents still unassigned across the split lines. Blank lines count as
    /// zero so the remainder stays visible mid-entry; nil while the total or
    /// a non-blank line doesn't parse.
    static func remainingCents(total: String, lineAmounts: [String]) -> Int? {
        guard let dollars = Double(total),
              let totalCents = Transaction.cents(fromDollars: dollars) else { return nil }
        var assigned = 0
        for amount in lineAmounts where !amount.isEmpty {
            guard let lineDollars = Double(amount),
                  let cents = Transaction.cents(fromDollars: lineDollars) else { return nil }
            assigned += cents
        }
        return totalCents - assigned
    }

    /// Whether a child runs against the parent's direction — a refund inside
    /// a spend split keeps its flip on reload (GH #216). A 0 child has no
    /// sign, so it follows the parent (GH #815).
    static func isOpposite(childCents: Int, parentCents: Int) -> Bool {
        childCents != 0 && (childCents < 0) != (parentCents < 0)
    }

    /// Plain dot-decimal string for non-negative cents, the format
    /// AmountInputField keeps in its binding.
    static func amountString(fromCents cents: Int) -> String {
        "\(cents / 100).\(String(format: "%02d", cents % 100))"
    }
}

/// The form's header circles: neutral Liquid Glass on iOS 26, so a glyph's
/// own colour carries the meaning, and a material before that.
private struct HeaderGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle())
        }
    }
}

/// The compact date picker's pill is taller than a label, so the default
/// vertical insets made its row ~13pt taller than its neighbours. Without
/// them the row's minimum height sets it, the same as every other row.
/// ponytail: iOS 26+ only, since the per-edge `listRowInsets` is; iOS 18
/// keeps the taller row rather than hard-coding the Form's side insets.
private struct DateRowInsets: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.listRowInsets(.vertical, 0)
        } else {
            content
        }
    }
}

/// One editable split line with category, amount, payee, and notes controls.
private struct SplitLineRow: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.locale) private var locale
    @Binding var line: BudgetStore.SplitLineForm
    var accountId: String
    /// The transaction's direction, so the line's sign glyph can show its
    /// effective direction relative to it.
    var txType: TransactionType
    var balanceMonth: String
    /// The section-wide unassigned remainder; a positive value on a line with
    /// no amount yet offers one-tap fill instead of mental arithmetic.
    var remainingCents: Int?
    @Binding var nearbyPayees: [NearbyPayee]
    let onOpenPayeePicker: () -> Void
    let onDeleteNearby: (NearbyPayee) -> Void
    @State private var showCategoryPicker = false
    @State private var showPayeePicker = false

    private var categoryName: String {
        guard let id = line.categoryId else {
            return String(localized: AddTransactionLocalization.category, locale: locale)
        }
        for group in budgetStore.categoryGroups {
            if let match = group.categories.first(where: { $0.id == id }) {
                return match.name
            }
        }
        return String(localized: AddTransactionLocalization.category, locale: locale)
    }

    /// Whether the line runs as an outflow once the transaction's direction
    /// and the line's flip are combined.
    private var isOutflow: Bool {
        (txType == .expense) != line.isOpposite
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    dismissKeyboard()
                    showCategoryPicker = true
                } label: {
                    Text(categoryName)
                        .foregroundStyle(line.categoryId == nil ? Color.secondary : Color.primary)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("addTransaction.splitLine.category")
                Spacer()
                // Every line carries a sign like the total's, so direction is
                // never implicit; tapping it flips the line — how a refund
                // goes inside a spend split (GH #216).
                Button {
                    line.isOpposite.toggle()
                } label: {
                    Text(isOutflow ? "-" : "+")
                        .foregroundStyle(isOutflow ? Color.red : Color.green)
                        // Grow the tap target beyond the one-character glyph.
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    isOutflow
                        ? String(localized: AddTransactionLocalization.outflow, locale: locale)
                        : String(localized: AddTransactionLocalization.inflow, locale: locale)
                )
                .accessibilityHint(String(localized: AddTransactionLocalization.flipsDirection, locale: locale))
                AmountInputField(
                    text: $line.amount,
                    conventionalAmountEntry: budgetStore.conventionalAmountEntry,
                    accessibilityIdentifier: "addTransaction.splitLine.amount"
                )
                .frame(width: 110)
            }
            // No fill offer on a flipped line: the remainder is stated in the
            // transaction's direction, and filling it here would double the
            // gap instead of closing it.
            if line.amount.isEmpty, !line.isOpposite, let remaining = remainingCents, remaining > 0 {
                HStack {
                    Spacer()
                    Button {
                        line.amount = SplitEntryMath.amountString(fromCents: remaining)
                    } label: {
                        Text("Use remaining \(budgetStore.formatCurrency(remaining))")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("addTransaction.splitLine.useRemaining")
                }
            }
            // Empty payee inherits the transaction's payee.
            Button {
                onOpenPayeePicker()
                dismissKeyboard()
                showPayeePicker = true
            } label: {
                Text(line.payeeName.isEmpty
                    ? String(localized: AddTransactionLocalization.optionalPayee, locale: locale)
                    : line.payeeName)
                    .foregroundStyle(line.payeeName.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("addTransaction.splitLine.payee")
            .font(.subheadline)
            .sheet(isPresented: $showPayeePicker) {
                PayeePickerView(
                    payeeName: line.payeeName,
                    nearbyPayees: $nearbyPayees,
                    transferFromAccountId: accountId,
                    onSelect: { payee in
                        line.payeeId = payee.id
                        line.payeeName = PayeePickerView.displayName(
                            for: payee, accounts: budgetStore.accounts
                        )
                        showPayeePicker = false
                    },
                    onCommit: { name in
                        line.payeeId = PayeePickerView.committedPayeeId(
                            currentName: line.payeeName,
                            currentId: line.payeeId,
                            committedName: name
                        )
                        line.payeeName = name
                        showPayeePicker = false
                    },
                    onDeleteNearby: onDeleteNearby
                )
                .environmentObject(budgetStore)
            }
            TagSuggestionBar(text: $line.editableNotes, availableTags: budgetStore.tags)
            TextField(String(localized: AddTransactionLocalization.optionalNotes, locale: locale), text: $line.editableNotes)
                .font(.subheadline)
                .accessibilityIdentifier("addTransaction.splitLine.notes")
            NoteLinkRows(text: line.editableNotes)
                .font(.subheadline)
            if let summary = PurchaseNote(line.notes).summary {
                Text(verbatim: summary).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("addTransaction.splitLine.purchaseSummary")
            }
        }
        // The "Use remaining" offer leaves on the first digit typed.
        .animation(AppAnimation.appearance, value: line.amount.isEmpty)
        .sheet(isPresented: $showCategoryPicker) {
            NavigationStack {
                CategoryPickerView(
                    selectedCategoryId: $line.categoryId,
                    suggestsRecent: true,
                    autofocusSearch: true,
                    showsClose: true,
                    balanceMonth: balanceMonth
                )
            }
        }
    }
}

/// Currency amount field with two digit-entry modes, picked by the
/// `conventionalAmountEntry` setting.
///
/// Calculator entry (the default): digits shift right-to-left into the cents
/// position — typing 1, 2, 0 produces 0.01, 0.12, 1.20. As soon as the user
/// taps `.` (or `,` in comma-decimal locales), the field switches to explicit
/// decimal entry where prior digits are reinterpreted as the integer part —
/// so 1, ., 0 produces 1.0.
///
/// Conventional entry: digits stand for whole units and the decimal separator
/// is always typed — 1, 2, 0 produces 120, and 1, ., 0 produces 1.0. Nothing
/// gains a fraction the user didn't type, so zero-decimal currencies never
/// need a trailing ".00" (GH #211).
///
/// With `allowsNegative`, a ± key on the keypad flips the text's own sign.
/// Without it the text stays unsigned and the sign is the caller's: the add
/// flow's sign button beside the amount, a split line's flip. A caller that
/// passes `onToggleSign` gets the ± key too, wired to its own sign.
///
/// `textStyle` picks the Dynamic Type text style the font scales from.
///
/// The amount-entry controls also carry +, −, × and ÷ for quick math: typing
/// 12.50, then +, then 6.00 shows "12.50 + 6.00" in the field and collapses
/// to "18.50" when editing ends. In compact mode the operators live in the
/// accessory row; calculator mode puts them on the keypad. Evaluation is
/// strictly left-to-right with no operator precedence — this is an entry aid,
/// not a calculator. The binding always holds the plain evaluated decimal,
/// never the expression, so a save taken mid-expression (⌘Return on a
/// hardware keyboard doesn't end editing) still commits a parseable amount.
struct AmountInputField: UIViewRepresentable {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Binding var text: String
    /// When true, digits are entered as a conventional decimal amount instead
    /// of shifting into cents.
    var conventionalAmountEntry = false
    var accessibilityIdentifier = "amountInputField"
    var alignment: NSTextAlignment = .natural
    var textStyle: UIFont.TextStyle = .body
    var allowsNegative = false
    var weight: UIFont.Weight = .regular
    /// Bring up the keyboard as soon as the field lands on screen. For
    /// sheets whose whole purpose is entering an amount.
    var autofocus = false
    var onToggleSign: (@MainActor () -> Void)?
    /// Disables the keypad's ± while the caller's sign can't flip.
    var canToggleSign = true

    /// becomeFirstResponder is a no-op until the view joins a window, and
    /// during a sheet presentation that happens well after makeUIView —
    /// didMoveToWindow is the earliest reliable moment.
    final class AutofocusTextField: UITextField {
        var wantsAutofocus = false
        private var hasAutofocused = false

        func updateAutofocus(_ wants: Bool) {
            guard wants != wantsAutofocus else { return }
            wantsAutofocus = wants
            guard wants else { return }
            hasAutofocused = false
            guard window != nil else { return }
            hasAutofocused = true
            becomeFirstResponder()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard wantsAutofocus, !hasAutofocused, window != nil else { return }
            hasAutofocused = true
            becomeFirstResponder()
        }
    }

    func makeUIView(context: Context) -> UITextField {
        let field = AutofocusTextField()
        field.accessibilityIdentifier = accessibilityIdentifier
        field.wantsAutofocus = autofocus
        field.placeholder = budgetStore.numberFormat.format(
            number: NSNumber(value: 0), wholeUnits: conventionalAmountEntry, currencyCode: nil
        )
        field.textAlignment = alignment
        field.delegate = context.coordinator
        field.text = text
        if weight == .regular {
            field.font = .preferredFont(forTextStyle: textStyle)
        } else {
            // Weighted variant of the selected text style so Dynamic Type still scales.
            let descriptor = UIFontDescriptor
                .preferredFontDescriptor(withTextStyle: textStyle)
                .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
            field.font = UIFont(descriptor: descriptor, size: 0)
        }
        field.adjustsFontForContentSizeCategory = true
        // No predictive or shortcut bar: on a custom keypad it's an empty
        // strip above the keys.
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        let coordinator = context.coordinator
        coordinator.textField = field
        configureKeyboard(
            for: field,
            coordinator: coordinator,
            useCalculatorKeypad: budgetStore.useCalculatorKeypad,
            decimalSeparator: budgetStore.numberFormat.decimalSeparator
        )
        coordinator.numberFormat = budgetStore.numberFormat
        context.coordinator.sync(fromDisplay: text)
        context.coordinator.renderDisplay(to: field)
        return field
    }

    func configureKeyboard(
        for field: UITextField,
        coordinator: Coordinator,
        useCalculatorKeypad: Bool,
        decimalSeparator: String
    ) {
        coordinator.signButton = nil

        if useCalculatorKeypad {
            field.inputAccessoryView = nil
            field.inputView = AmountKeypadView(
                decimalSeparator: decimalSeparator,
                onType: { [weak coordinator] in coordinator?.type($0) },
                onOperator: { [weak coordinator] in coordinator?.pushOperator($0) },
                onToggleSign: allowsNegative || onToggleSign != nil ? { [weak coordinator] in coordinator?.toggleSign() } : nil,
                onPaste: { [weak coordinator] in coordinator?.paste($0) ?? false },
                onDone: { [weak field] in field?.resignFirstResponder() }
            )
            return
        }

        // The compact keypad keeps arithmetic, sign and Done actions in the
        // accessory row while preserving a three-column decimal layout.
        field.inputView = DecimalAmountKeypadView(
            decimalSeparator: decimalSeparator,
            onType: { [weak coordinator] in coordinator?.type($0) }
        )

        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 100, height: 44))
        var items: [UIBarButtonItem] = []
        if allowsNegative || onToggleSign != nil {
            let item = Self.keyItem(
                symbol: "plus.forwardslash.minus",
                label: String(localized: "Flip sign")
            ) { [weak coordinator] in
                coordinator?.toggleSign()
            }
            coordinator.signButton = item.customView as? UIButton
            coordinator.signButton?.isEnabled = canToggleSign
            items.append(item)
        }
        for op in Coordinator.Operator.allCases {
            items.append(Self.keyItem(
                symbol: op.symbolName,
                label: op.accessibilityLabel
            ) { [weak coordinator] in
                coordinator?.pushOperator(op)
            })
        }
        items.append(UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil))
        let doneStyle: UIBarButtonItem.Style = if #available(iOS 26, *) {
            .prominent
        } else {
            .done
        }
        items.append(UIBarButtonItem(
            title: String(localized: "Done"),
            style: doneStyle,
            target: field,
            action: #selector(UIResponder.resignFirstResponder)
        ))
        toolbar.items = items
        toolbar.sizeToFit()
        toolbar.frame.size.height += 4
        toolbar.autoresizingMask = [.flexibleWidth]
        toolbar.accessibilityIdentifier = "amountKeypad.accessory"
        // The accessory sits in the keyboard's window, outside SwiftUI's .tint.
        if let chosen = CatppuccinAccent.persisted {
            toolbar.tintColor = chosen.uiColor
        }
        field.inputAccessoryView = toolbar
    }

    private static func keyItem(
        symbol: String,
        label: String,
        action: @escaping @MainActor () -> Void
    ) -> UIBarButtonItem {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        // Six keys plus the Done pill only fit a 375 pt bar (iPhone 13 mini)
        // with tight insets; the default ones push Done into an overflow
        // menu up to 402 pt (GH #746).
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in
            action()
        })
        button.accessibilityLabel = label
        return UIBarButtonItem(customView: button)
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        (uiView as? AutofocusTextField)?.updateAutofocus(autofocus)
        let formatChanged = context.coordinator.numberFormat != budgetStore.numberFormat
        context.coordinator.numberFormat = budgetStore.numberFormat
        context.coordinator.parent = self
        if budgetStore.useCalculatorKeypad != (uiView.inputView is AmountKeypadView) {
            configureKeyboard(
                for: uiView,
                coordinator: context.coordinator,
                useCalculatorKeypad: budgetStore.useCalculatorKeypad,
                decimalSeparator: budgetStore.numberFormat.decimalSeparator
            )
            if uiView.isFirstResponder {
                uiView.reloadInputViews()
            }
        }
        (uiView.inputView as? AmountKeypadView)?.isSignEnabled = canToggleSign
        context.coordinator.signButton?.isEnabled = canToggleSign

        if formatChanged {
            (uiView.inputView as? AmountKeypadView)?.decimalSeparator = budgetStore.numberFormat.decimalSeparator
            (uiView.inputView as? DecimalAmountKeypadView)?.decimalSeparator = budgetStore.numberFormat.decimalSeparator
            uiView.placeholder = budgetStore.numberFormat.format(
                number: NSNumber(value: 0),
                wholeUnits: conventionalAmountEntry,
                currencyCode: nil
            )
        }
        // Compare against what the coordinator last wrote out rather than the
        // field's own text: mid-expression the field reads "12.50 + 6.00"
        // while the binding holds "18.50", and that mismatch is expected.
        // Only a change from outside the field should reset the state.
        if text != context.coordinator.lastPublishedText {
            uiView.text = text
            context.coordinator.sync(fromDisplay: text)
            context.coordinator.renderDisplay(to: uiView)
        } else if formatChanged {
            context.coordinator.renderDisplay(to: uiView)
        }
    }

    /// A value as the binding carries it: two decimals, except in
    /// conventional entry where a whole value stays whole. Callers seeding
    /// the field from a number use it too, so the field reads it back as is.
    nonisolated static func text(for value: Double, conventionalAmountEntry: Bool) -> String {
        let whole = conventionalAmountEntry && value == value.rounded()
        return String(format: whole ? "%.0f" : "%.2f", value)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        /// The keypad's four operators. Left-to-right evaluation only.
        enum Operator: Character, CaseIterable {
            case add = "+", subtract = "−", multiply = "×", divide = "÷"

            var symbolName: String {
                switch self {
                case .add: "plus"
                case .subtract: "minus"
                case .multiply: "multiply"
                case .divide: "divide"
                }
            }

            var accessibilityLabel: String {
                switch self {
                case .add: String(localized: "Add")
                case .subtract: String(localized: "Subtract")
                case .multiply: String(localized: "Multiply")
                case .divide: String(localized: "Divide")
                }
            }

            func apply(_ lhs: Double, _ rhs: Double) -> Double {
                switch self {
                case .add: lhs + rhs
                case .subtract: lhs - rhs
                case .multiply: lhs * rhs
                // Dividing by zero has no sensible amount to show, so the
                // operator is dropped and the running total stands.
                case .divide: rhs == 0 ? lhs : lhs / rhs
                }
            }
        }

        var parent: AmountInputField
        weak var textField: UITextField?
        weak var signButton: UIButton?
        /// The last value written to the binding, so `updateUIView` can tell
        /// an outside change from the field's own echo.
        private(set) var lastPublishedText: String?
        private var integerDigits: String = ""
        private var hasDecimalPoint: Bool = false
        private var fractionDigits: String = ""
        private var isNegative: Bool = false
        /// Everything to the left of the pending operator, already evaluated.
        private var accumulatedValue: Double?
        private var pendingOperator: Operator?
        var numberFormat: ActualNumberFormat = .commaDot

        init(_ parent: AmountInputField) {
            self.parent = parent
        }

        /// True once the current operand has any content of its own, so a
        /// bare sign or a dangling operator doesn't count as typed input.
        private var hasTypedOperand: Bool {
            !integerDigits.isEmpty || hasDecimalPoint
        }

        func sync(fromDisplay value: String) {
            accumulatedValue = nil
            pendingOperator = nil
            lastPublishedText = value
            isNegative = parent.allowsNegative && value.hasPrefix("-")
            if value.isEmpty {
                integerDigits = ""
                hasDecimalPoint = false
                fractionDigits = ""
                return
            }
            if let dotIdx = value.firstIndex(where: { $0 == "." || $0 == "," }) {
                integerDigits = String(value[..<dotIdx]).filter(\.isWholeNumber)
                hasDecimalPoint = true
                fractionDigits = String(value[value.index(after: dotIdx)...])
                    .filter(\.isWholeNumber)
                    .prefix(2)
                    .map(String.init).joined()
            } else {
                integerDigits = value.filter(\.isWholeNumber)
                hasDecimalPoint = false
                fractionDigits = ""
            }
        }

        func textField(
            _ textField: UITextField,
            shouldChangeCharactersIn range: NSRange,
            replacementString string: String
        ) -> Bool {
            let currentLength = (textField.text as NSString?)?.length ?? 0
            let isFullReplace = range.location == 0 && range.length == currentLength && currentLength > 0

            if isFullReplace {
                integerDigits = ""
                hasDecimalPoint = false
                fractionDigits = ""
                isNegative = false
                accumulatedValue = nil
                pendingOperator = nil
            }

            // UIKit delivers a pasted value as one replacement string. Parse
            // that complete value before feeding characters through the
            // calculator-mode digit shifter; otherwise a grouping comma is
            // mistaken for the decimal point ("450,046.23" became "450.04").
            // A multi-character replacement is a paste, never keystrokes. Parse it
            // as a whole value or refuse it: the digit shifter reads a grouping
            // separator as a decimal point ("1.234,56" became 1.23).
            if string.count > 1 {
                guard let pastedValue = pastedAmount(string) else { return false }
                setOperand(to: pastedValue)
            } else if string.isEmpty {
                handleBackspace()
            } else {
                for character in string {
                    handleCharacter(character)
                }
            }
            applyDisplay(to: textField)
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            DispatchQueue.main.async {
                textField.selectAll(nil)
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            // Done, tapping away or dismissing the keyboard always leaves a
            // plain amount behind, never a half-finished expression.
            finalizeExpression()
            applyDisplay(to: textField)
        }

        /// A keypad key, applied as a keystroke at the field's selection so a
        /// selected amount is replaced the way typing over it would be. ""
        /// deletes. `insertText` would skip the delegate, and this logic.
        func type(_ text: String) {
            guard let textField else { return }
            var range = NSRange(location: (textField.text as NSString?)?.length ?? 0, length: 0)
            if let selection = textField.selectedTextRange {
                range = NSRange(
                    location: textField.offset(from: textField.beginningOfDocument, to: selection.start),
                    length: textField.offset(from: selection.start, to: selection.end)
                )
            }
            if text.isEmpty, range.length == 0, range.location > 0 {
                range = NSRange(location: range.location - 1, length: 1)
            }
            _ = self.textField(textField, shouldChangeCharactersIn: range, replacementString: text)
        }

        func toggleSign() {
            guard parent.allowsNegative else {
                parent.onToggleSign?()
                return
            }
            isNegative.toggle()
            if let textField {
                applyDisplay(to: textField)
            }
        }

        /// Folds the operand just typed into the running total and arms the
        /// next operator. Tapping a second operator without typing anything
        /// in between just swaps which one is armed.
        func pushOperator(_ op: Operator) {
            guard accumulatedValue != nil || hasTypedOperand else { return }
            if hasTypedOperand {
                let operand = currentOperandValue()
                if let acc = accumulatedValue, let pending = pendingOperator {
                    accumulatedValue = pending.apply(acc, operand)
                } else {
                    accumulatedValue = operand
                }
                resetOperand()
            }
            pendingOperator = op
            if let textField {
                applyDisplay(to: textField)
            }
        }

        /// The Paste key: the clipboard's amount replaces the whole entry.
        /// Anything that isn't a single amount leaves it unchanged.
        func paste(_ string: String) -> Bool {
            guard let value = pastedAmount(string) else { return false }
            accumulatedValue = nil
            pendingOperator = nil
            setOperand(to: value)
            if let textField {
                applyDisplay(to: textField)
                // Left selected, like a freshly focused field, so the next
                // digit starts a new amount instead of hitting the full cents.
                textField.selectedTextRange = textField.textRange(
                    from: textField.beginningOfDocument,
                    to: textField.endOfDocument
                )
            }
            return true
        }

        /// A pasted string as one whole amount, or nil if it isn't one.
        private func pastedAmount(_ string: String) -> Double? {
            guard let value = AmountParser.parse(string, numberFormat: numberFormat) ?? AmountParser.parse(string),
                  Transaction.cents(fromDollars: value) != nil else { return nil }
            return value
        }

        /// Collapses the expression back down to a single editable operand.
        private func finalizeExpression() {
            guard let pending = pendingOperator, let acc = accumulatedValue else { return }
            // A dangling operator ("12.50 ×" then Done) leaves the running
            // total alone rather than multiplying it by an implied zero.
            let result = hasTypedOperand ? pending.apply(acc, currentOperandValue()) : acc
            accumulatedValue = nil
            pendingOperator = nil
            setOperand(to: result)
        }

        /// The value the expression carries so far, evaluated left to right.
        private func resolvedValue() -> Double {
            guard let pending = pendingOperator, let acc = accumulatedValue else {
                return currentOperandValue()
            }
            return hasTypedOperand ? pending.apply(acc, currentOperandValue()) : acc
        }

        private func currentOperandValue() -> Double {
            let unsigned: Double
            if hasDecimalPoint {
                let whole = integerDigits.isEmpty ? "0" : integerDigits
                unsigned = Double("\(whole).\(fractionDigits)") ?? 0
            } else if parent.conventionalAmountEntry {
                unsigned = Double(integerDigits.isEmpty ? "0" : integerDigits) ?? 0
            } else {
                unsigned = Double(Int(integerDigits) ?? 0) / 100.0
            }
            return isNegative ? -unsigned : unsigned
        }

        /// Rounds to cents and drops the sign where the field can't show one
        /// — those callers get their sign from the expense/income toggle, so
        /// the field carries a magnitude and 50 − 80 reads as 30.00.
        private func normalized(_ value: Double) -> Double {
            let signed = parent.allowsNegative ? value : abs(value)
            return (signed * 100).rounded() / 100
        }

        private func resetOperand() {
            integerDigits = ""
            hasDecimalPoint = false
            fractionDigits = ""
            isNegative = false
        }

        /// Loads a computed result back into the digit state so it keeps
        /// behaving like typed input (backspace, another operator, and so on).
        private func setOperand(to value: Double) {
            let rounded = normalized(value)
            let cents = Int((abs(rounded) * 100).rounded())
            isNegative = parent.allowsNegative && rounded < 0
            integerDigits = String(cents / 100)
            // Conventional entry never adds a fraction the user didn't type,
            // so a whole result comes back as a whole number.
            hasDecimalPoint = !(parent.conventionalAmountEntry && cents % 100 == 0)
            fractionDigits = hasDecimalPoint ? String(format: "%02d", cents % 100) : ""
        }

        private func handleCharacter(_ character: Character) {
            // Hardware-keyboard minus; the on-screen path is the keypad's ± key.
            if character == "-", parent.allowsNegative {
                isNegative.toggle()
                return
            }
            if character == "." || character == "," {
                hasDecimalPoint = true
                return
            }
            guard character.isWholeNumber else { return }
            if hasDecimalPoint {
                if fractionDigits.count < 2 {
                    fractionDigits.append(character)
                }
            } else if integerDigits.count < 10 {
                integerDigits.append(character)
            }
        }

        private func handleBackspace() {
            if hasDecimalPoint {
                if !fractionDigits.isEmpty {
                    fractionDigits.removeLast()
                } else {
                    hasDecimalPoint = false
                }
            } else if !integerDigits.isEmpty {
                integerDigits.removeLast()
            } else if isNegative {
                isNegative = false
            } else if pendingOperator != nil {
                // Backspacing through an empty operand undoes the operator and
                // hands the running total back as editable digits.
                pendingOperator = nil
                if let acc = accumulatedValue {
                    setOperand(to: acc)
                }
                accumulatedValue = nil
            }
        }

        /// Just the operand currently being typed, with no running total in
        /// front of it.
        private func computeOperandDisplay() -> String {
            let sign = isNegative ? "-" : ""
            if !hasDecimalPoint, integerDigits.isEmpty {
                // A bare "-" so a sign toggled before any digits stays visible.
                return sign
            }
            if hasDecimalPoint {
                let whole = integerDigits.isEmpty ? "0" : integerDigits
                if fractionDigits.isEmpty {
                    let wholeValue = Double("\(sign)\(whole)") ?? 0
                    return numberFormat.format(
                        number: NSNumber(value: wholeValue),
                        wholeUnits: true,
                        currencyCode: nil
                    ) + numberFormat.decimalSeparator
                }
                let value = Double("\(sign)\(whole).\(fractionDigits)") ?? 0
                return numberFormat.format(
                    number: NSNumber(value: value),
                    wholeUnits: false,
                    currencyCode: nil
                )
            }
            if parent.conventionalAmountEntry {
                let value = Double("\(sign)\(integerDigits)") ?? 0
                return numberFormat.format(
                    number: NSNumber(value: value),
                    wholeUnits: true,
                    currencyCode: nil
                )
            }
            let cents = Int(integerDigits) ?? 0
            let dollars = Double(cents) / 100.0
            return numberFormat.format(
                number: NSNumber(value: isNegative ? -dollars : dollars),
                wholeUnits: false,
                currencyCode: nil
            )
        }

        /// An evaluated value as the field shows it: two decimals, except in
        /// conventional entry where a whole result stays whole.
        private func displayValue(_ value: Double) -> String {
            let whole = parent.conventionalAmountEntry && value == value.rounded()
            return numberFormat.format(
                number: NSNumber(value: value),
                wholeUnits: whole,
                currencyCode: nil
            )
        }

        /// What the field shows: the running total and armed operator, if any,
        /// followed by the operand being typed.
        private func computeFieldText() -> String {
            let operandText = computeOperandDisplay()
            guard let pending = pendingOperator, let acc = accumulatedValue else {
                return operandText
            }
            let accText = displayValue(acc)
            return operandText.isEmpty
                ? "\(accText) \(pending.rawValue) "
                : "\(accText) \(pending.rawValue) \(operandText)"
        }

        /// What the binding carries: always a plain decimal, so callers can
        /// parse it at any moment — including mid-expression.
        private func computeBoundText() -> String {
            guard hasTypedOperand || pendingOperator != nil else { return "" }
            return AmountInputField.text(for: normalized(resolvedValue()), conventionalAmountEntry: parent.conventionalAmountEntry)
        }

        /// Display-only sibling of applyDisplay: makeUIView and external binding updates
        /// must not publish state while SwiftUI is updating the view hierarchy.
        fileprivate func renderDisplay(to textField: UITextField) {
            textField.text = computeFieldText()
            // The display can grow or shrink without the binding changing
            // (arming an operator shows "12.50 + " while the binding still
            // reads 12.50), so a field sized to its text must be told to
            // re-measure rather than wait for a SwiftUI update.
            textField.invalidateIntrinsicContentSize()
        }

        fileprivate func applyDisplay(to textField: UITextField) {
            renderDisplay(to: textField)
            let bound = computeBoundText()
            lastPublishedText = bound
            if parent.text != bound {
                parent.text = bound
            }
            let end = textField.endOfDocument
            textField.selectedTextRange = textField.textRange(from: end, to: end)
        }
    }
}

private enum AddTransactionLocalization {
    static let account: String.LocalizationValue = "Account"
    static let addTransaction: String.LocalizationValue = "Add Transaction"
    static let addTransfer: String.LocalizationValue = "Add Transfer"
    static let category: String.LocalizationValue = "Category"
    static let flipsDirection: String.LocalizationValue = "Flips this line's direction"
    static let inflow: String.LocalizationValue = "Inflow"
    static let none: String.LocalizationValue = "None"
    static let optionalNotes: String.LocalizationValue = "Notes (optional)"
    static let optionalPayee: String.LocalizationValue = "Payee (optional)"
    static let outflow: String.LocalizationValue = "Outflow"
    static let saveChanges: String.LocalizationValue = "Save Changes"
    static let transferFrom: String.LocalizationValue = "Transfer from"
    static let transferTo: String.LocalizationValue = "Transfer to"
}

/// Searchable category list, shared by the transaction form and the
/// uncategorized-transactions quick-categorize flow.
struct CategoryPickerView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedCategoryId: String?
    var suggestion: Category?
    /// Leads the list with the categories used most recently, so a repeat
    /// pick is one tap without searching.
    var suggestsRecent = false
    var autofocusSearch = false
    /// An X to close, as the payee sheet has, for the transaction form.
    var showsClose = false
    /// The "yyyy-MM" month whose available balances show beside each
    /// category. Upstream's picker uses the transaction date's month, not the
    /// month the Budget tab browses. nil (the quick-categorize flows) shows none.
    var balanceMonth: String?
    var showsSplitAction = false
    var splitActionDisabledReason: String?
    var onSplit: (() -> Void)?
    var onPick: (() -> Void)?
    @State private var searchText = ""
    @State private var searchFocused = false
    @State private var balances: [String: Int] = [:]
    @State private var recentCategoryIds: [String] = []

    /// How many categories the Suggestions section offers.
    nonisolated static let suggestionLimit = 3

    /// `suggestion` first, then the recent ones, each once, leaving out
    /// categories that are hidden, in a hidden group, or gone. Recents skip
    /// income, as `incomeLast` does, so a paycheck can't lead an expense; the
    /// passed suggestion is the payee's own history, so it stays.
    nonisolated static func suggestions(
        _ suggestion: Category?,
        recentIds: [String],
        in groups: [CategoryGroup]
    ) -> [Category] {
        let visible = groups.filter { !$0.hidden }.flatMap(\.categories).filter { !$0.hidden }
        let income = Set(groups.filter(\.isIncome).flatMap(\.categories).map(\.id))
        let ids = (suggestion.map { [$0.id] } ?? []) + recentIds.filter { !income.contains($0) }
        var seen = Set<String>()
        return ids.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return visible.first { $0.id == id }
        }
        .prefix(suggestionLimit)
        .map(\.self)
    }

    /// Balances were asked for and haven't arrived yet.
    nonisolated static func awaitsBalances(month: String?, loaded: [String: Int]) -> Bool {
        month != nil && loaded.isEmpty
    }

    /// Available balance per category, hidden ones included because the
    /// browse list shows hidden categories in visible groups. Income
    /// categories have no envelope balance, so they get none.
    nonisolated static func availableBalances(in budget: BudgetMonth?) -> [String: Int] {
        Dictionary(
            (budget?.allCategoryBudgets ?? []).map { ($0.categoryId, $0.available) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    var body: some View {
        List {
            if searchText.isEmpty {
                Button {
                    selectedCategoryId = nil
                    onPick?()
                    dismiss()
                } label: {
                    HStack {
                        Text("None")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedCategoryId == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }

                if showsSplitAction {
                    Button {
                        guard splitActionDisabledReason == nil else { return }
                        onSplit?()
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Split into multiple categories", systemImage: "arrow.triangle.branch")
                                .foregroundStyle(.primary)
                            if let splitActionDisabledReason {
                                Text(splitActionDisabledReason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(splitActionDisabledReason != nil || onSplit == nil)
                    .accessibilityIdentifier("categoryPicker.split")
                }
            }

            let suggested = searchText.isEmpty
                ? Self.suggestions(suggestion, recentIds: recentCategoryIds, in: budgetStore.categoryGroups)
                : []
            if !suggested.isEmpty {
                Section("Suggestions") {
                    ForEach(suggested) { category in
                        categoryRow(category)
                            .accessibilityIdentifier("categoryPicker.suggestion.\(category.id)")
                    }
                }
            }

            ForEach(filteredGroups, id: \.id) { group in
                Section(group.name) {
                    ForEach(group.categories) { category in
                        categoryRow(category)
                    }
                }
            }

            if filteredGroups.isEmpty, !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .navigationTitle("Category")
        .tint(.primary)
        .navigationBarTitleDisplayMode(.inline)
        .pinnedBar(edge: .top) {
            PickerSearchBar(text: $searchText, clearButtonIdentifier: "categoryPicker.clearSearch") {
                CategorySearchField(text: $searchText, isFocused: $searchFocused)
            }
        }
        .toolbar {
            if showsClose {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("categoryPicker.close")
                }
            }
        }
        .task(id: balanceMonth) {
            guard let balanceMonth else { return }
            balances = await Self.availableBalances(in: budgetStore.budgetMonth(balanceMonth))
        }
        .task {
            guard suggestsRecent else { return }
            recentCategoryIds = await budgetStore.recentCategoryIds(limit: Self.suggestionLimit * 2)
        }
        // Every autofocusing caller presents this in a sheet. Focus taken
        // as it appears raises the keyboard together with the sheet.
        .onAppear {
            if autofocusSearch {
                searchFocused = true
            }
        }
    }

    private func categoryRow(_ category: Category) -> some View {
        Button {
            selectedCategoryId = category.id
            onPick?()
            dismiss()
        } label: {
            HStack {
                Text(category.name)
                    .foregroundStyle(.primary)
                Spacer()
                if let balance = balances[category.id] {
                    Text(budgetStore.displayBalance(balance))
                        .font(.subheadline)
                        .foregroundStyle(balanceColor(for: balance, accent: budgetStore.accent))
                        .accessibilityIdentifier("categoryPicker.balance.\(category.id)")
                } else if Self.awaitsBalances(month: balanceMonth, loaded: balances) {
                    // Holds the column until the balances
                    // load, so they don't push names onto a
                    // second line as they arrive.
                    Text(budgetStore.displayBalance(0))
                        .font(.subheadline)
                        .hidden()
                }
                if selectedCategoryId == category.id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
    }

    private var filteredGroups: [CategoryGroup] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups: [CategoryGroup] = if trimmed.isEmpty {
            budgetStore.categoryGroups.filter { !$0.hidden }
        } else {
            budgetStore.categoryGroups.compactMap { group -> CategoryGroup? in
                let matches = group.categories.filter { category in
                    !category.hidden &&
                        (category.name.localizedCaseInsensitiveContains(trimmed) ||
                            group.name.localizedCaseInsensitiveContains(trimmed))
                }
                guard !matches.isEmpty else { return nil }
                var copy = group
                copy.categories = matches
                return copy
            }
        }
        return Self.incomeLast(groups)
    }

    nonisolated static func incomeLast(_ groups: [CategoryGroup]) -> [CategoryGroup] {
        groups.filter { !$0.isIncome } + groups.filter(\.isIncome)
    }
}

/// The native `.searchFocused` path did not present the keyboard for this
/// navigation destination on the deployment-floor simulator, so this field
/// owns the first-responder request directly.
struct CategorySearchField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> AmountInputField.AutofocusTextField {
        let field = AmountInputField.AutofocusTextField()
        field.placeholder = String(localized: "Search categories")
        // Match the SwiftUI `TextField` the payee and account pickers put in
        // the same bar: body text that follows Dynamic Type.
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.accessibilityIdentifier = "categoryPicker.search"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textChanged),
            for: .editingChanged
        )
        field.wantsAutofocus = isFocused
        return field
    }

    /// Fill the bar's width but stay one text line tall, as a SwiftUI
    /// `TextField` does; a bare UIKit field would take all proposed height.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: AmountInputField.AutofocusTextField,
        context _: Context
    ) -> CGSize? {
        let fitting = uiView.intrinsicContentSize
        return CGSize(width: proposal.width ?? fitting.width, height: fitting.height)
    }

    func updateUIView(_ uiView: AmountInputField.AutofocusTextField, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
        }
        uiView.wantsAutofocus = isFocused
        if isFocused, uiView.window != nil, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                guard uiView.window != nil, !uiView.isFirstResponder else { return }
                uiView.becomeFirstResponder()
            }
        } else if !isFocused, uiView.isFirstResponder {
            DispatchQueue.main.async {
                guard uiView.isFirstResponder else { return }
                uiView.resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CategorySearchField

        init(_ parent: CategorySearchField) {
            self.parent = parent
        }

        @objc func textChanged(_ textField: UITextField) {
            parent.text = textField.text ?? ""
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.isFocused = true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.isFocused = false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.isFocused = false
            return true
        }
    }
}
