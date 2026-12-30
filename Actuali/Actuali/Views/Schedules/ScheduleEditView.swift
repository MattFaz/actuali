import PhotosUI
import SwiftUI

/// Create or edit a schedule (GH #221). Mirrors the web's schedule edit form:
/// name, payee or transfer destination, account, amount with an operator, a
/// one-off or recurring date, and the auto-post flag.
struct ScheduleEditView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    private let editing: ScheduleSummary?

    @State private var name: String
    @State private var payeeName: String
    @State private var accountId: String?
    @State private var transferToAccountId: String?
    @State private var txType: TransactionType
    @State private var amountOp: ScheduleAmountOp
    @State private var amountText: String
    @State private var amountHighText: String
    @State private var repeats: Bool
    @State private var oneOffDate: Date
    @State private var recurrence: RecurrenceDraft
    @State private var postsTransaction: Bool
    @State private var upcomingLength: String
    // The calendar tile lives in editor state, so Cancel discards it; it is written to the synced
    // store only after the schedule saves.
    @State private var tileUsesEmoji: Bool
    @State private var tileEmoji: String
    @State private var tileTint: CatppuccinAccent?

    @State private var isScanning = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var confirmingDelete = false

    @State private var linkedTransactions: [Transaction] = []

    /// "Use the budget default" is modelled as an empty string rather than nil
    /// so it can ride in a `Picker` selection.
    private static let defaultUpcomingLength = ""

    init(editing: ScheduleSummary? = nil, budgetStore: BudgetStore) {
        self.editing = editing

        let selectedPayee = editing?.payeeId.flatMap { id in
            budgetStore.payees.first { $0.id == id }?.name
        }
        let transferAccountId = editing?.payeeId.flatMap { id in
            budgetStore.payees.first { $0.id == id }?.transferAccountId
        }
        _name = State(initialValue: editing?.name ?? "")
        _payeeName = State(initialValue: selectedPayee ?? "")
        _accountId = State(initialValue: editing?.accountId
            ?? budgetStore.accounts.first { !$0.closed }?.id)
        _transferToAccountId = State(initialValue: transferAccountId)
        _postsTransaction = State(initialValue: editing?.postsTransaction ?? false)
        _upcomingLength = State(initialValue: editing?.customUpcomingLength
            ?? Self.defaultUpcomingLength)
        _amountOp = State(initialValue: editing?.amountOp ?? .isApprox)
        let storedEmoji = editing.flatMap {
            AccountIconCustomizationStore.shared.scheduleEmojis(for: budgetStore.currentBudgetId)[$0.id]
        }
        _tileTint = State(initialValue: editing.flatMap {
            AccountIconCustomizationStore.shared.scheduleTints(for: budgetStore.currentBudgetId)[$0.id]
        })
        _tileUsesEmoji = State(initialValue: storedEmoji != nil)
        _tileEmoji = State(initialValue: storedEmoji ?? "")

        // Amounts are signed cents; the form edits a magnitude plus a
        // direction, the same way the transaction form does.
        let amount = editing?.amount
        let isIncome = (editing?.postAmount ?? -1) > 0
        _txType = State(initialValue: transferAccountId == nil
            ? (isIncome ? .income : .expense) : .transfer)
        switch amount {
        case .range(let low, let high):
            _amountText = State(initialValue: Self.dollars(min(abs(low), abs(high))))
            _amountHighText = State(initialValue: Self.dollars(max(abs(low), abs(high))))
        case .fixed(let cents):
            _amountText = State(initialValue: Self.dollars(abs(cents)))
            _amountHighText = State(initialValue: "")
        case nil:
            _amountText = State(initialValue: "")
            _amountHighText = State(initialValue: "")
        }

        switch editing?.dateCondition {
        case .recurring(let config):
            _repeats = State(initialValue: true)
            _recurrence = State(initialValue: RecurrenceDraft(config: config))
            _oneOffDate = State(initialValue: Date())
        case .fixed(let day):
            _repeats = State(initialValue: false)
            _recurrence = State(initialValue: RecurrenceDraft(config: nil))
            _oneOffDate = State(initialValue: Transaction.date(fromYYYYMMDD: day.yyyymmdd))
        case .unsupported, nil:
            _repeats = State(initialValue: false)
            _recurrence = State(initialValue: RecurrenceDraft(config: nil))
            _oneOffDate = State(initialValue: Date())
        }
    }

    private var isEditing: Bool {
        editing != nil
    }

    /// The rule carries a date condition we couldn't parse — `dateOp` is set
    /// but `RecurConfig` rejected the value (a legacy string interval, an
    /// out-of-range pattern, a bounded end mode with no bound).
    ///
    /// The form has nothing to show for it, so it falls back to a one-off
    /// today; saving that would overwrite the stored recurrence and push the
    /// loss to the server. Refuse instead. A schedule with NO date condition
    /// (`dateOp == nil`) is the broken-rule repair case and still saves.
    private var hasUnreadableDate: Bool {
        editing?.dateCondition == .unsupported && editing?.dateOp != nil
    }

    var body: some View {
        Form {
            if !isEditing, txType == .expense, payeeName.isEmpty, amountText.isEmpty,
               amountHighText.isEmpty, !repeats {
                BillScanSection(isScanning: $isScanning) { bill in
                    payeeName = bill.merchant
                    amountText = Self.dollars(bill.cents)
                    amountOp = .isExactly
                    oneOffDate = bill.dueDate
                }
            }

            if hasUnreadableDate {
                Section {
                    Label {
                        Text(String(localized: "This schedule repeats on a pattern Actuali can't read, so it can't be edited here — saving would replace the pattern. Edit it in Actual instead."))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.footnote)
                }
            } else if editing?.isCustom == true {
                Section {
                    Label {
                        Text(String(localized: "This schedule has extra rule conditions set up in Actual. They're preserved when you save, but can't be edited here."))
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.footnote)
                }
            }
            Section {
                TextField(String(localized: "Name"), text: $name)
                if txType == .transfer {
                    Picker(String(localized: "Transfer to"), selection: $transferToAccountId) {
                        Text(String(localized: "Select an account")).tag(String?.none)
                        ForEach(transferEligibleAccounts) { account in
                            Text(account.name).tag(String?.some(account.id))
                        }
                    }
                } else {
                    TextField(String(localized: "Payee"), text: $payeeName)
                        .textInputAutocapitalization(.words)
                }

                Picker(String(localized: "Account"), selection: $accountId) {
                    Text(String(localized: "Select an account")).tag(String?.none)
                    ForEach(openAccounts) { account in
                        Text(account.name).tag(String?.some(account.id))
                    }
                }
                .onChange(of: accountId) { _, newValue in
                    if transferToAccountId == newValue {
                        transferToAccountId = nil
                    }
                }
            } footer: {
                if txType != .transfer {
                    Text(String(localized: "A schedule needs an account. Leaving the payee blank matches only transactions that have no payee."))
                }
            }

            amountSection
            dateSection

            Section {
                Toggle(String(localized: "Automatically Add Transaction"), isOn: $postsTransaction)

                Picker(String(localized: "Upcoming Window"), selection: $upcomingLength) {
                    Text(String(localized: "Budget Default")).tag(Self.defaultUpcomingLength)
                    Text(String(localized: "1 Day")).tag("1")
                    Text(String(localized: "1 Week")).tag("7")
                    Text(String(localized: "2 Weeks")).tag("14")
                    Text(String(localized: "1 Month")).tag("oneMonth")
                    Text(String(localized: "Rest of Month")).tag("currentMonth")
                }
            } footer: {
                Text(String(localized: "Automatically added transactions are created on your server when the app opens."))
            }
            // A new schedule has no id yet, so it starts as a monogram.
            if let editing {
                calendarTileSection(editing)
            }
            if let editing {
                Section(String(localized: "Linked Transactions")) {
                    if linkedTransactions.isEmpty {
                        Text(String(localized: "No transactions linked yet."))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(linkedTransactions) { transaction in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(transaction.payeeName ?? String(localized: "No payee"))
                                    Text(transaction.dateFormatted)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(budgetStore.displayBalance(transaction.amount))
                                    .monospacedDigit()
                            }
                            .swipeActions {
                                Button(String(localized: "Unlink")) {
                                    Task {
                                        try? await budgetStore.linkTransactions([transaction], to: nil)
                                        await loadLinkedTransactions(editing.id)
                                    }
                                }
                            }
                        }
                    }
                }
                .task { await loadLinkedTransactions(editing.id) }
            }
            if isEditing {
                Section {
                    Button(String(localized: "Delete Schedule"), role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .disabled(isScanning)
        .navigationTitle(isEditing ? String(localized: "Edit Schedule") : String(localized: "New Schedule"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "Save")) { Task { await save() } }
                    .disabled(isScanning || isSaving || accountId == nil || hasUnreadableDate)
            }
        }
        .overlay {
            if isSaving {
                ProgressView().controlSize(.large)
            }
        }
        .alert(String(localized: "Couldn't Save Schedule"), isPresented: Binding(
            get: { errorMessage != nil },
            set: {
                if !$0 {
                    errorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK")) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            String(localized: "Delete this schedule?"),
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete Schedule"), role: .destructive) { Task { await delete() } }
        } message: {
            Text(String(localized: "Transactions this schedule already created are kept."))
        }
    }

    // MARK: - Sections

    /// The emoji the tile will use: the typed one when Emoji is chosen and it is a single emoji,
    /// otherwise none, which is the monogram.
    nonisolated static func tileEmoji(usesEmoji: Bool, text: String) -> String? {
        let emoji = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return usesEmoji && IconChoice.isEmoji(emoji) ? emoji : nil
    }

    private func calendarTileSection(_ editing: ScheduleSummary) -> some View {
        let emoji = Self.tileEmoji(usesEmoji: tileUsesEmoji, text: tileEmoji)
        let title = name.isEmpty ? (payeeName.isEmpty ? String(localized: "Scheduled Transaction") : payeeName) : name
        let style = BillTileStyle(
            scheduleId: editing.id, title: title, isIncome: txType == .income, emoji: emoji, tint: tileTint
        )
        return Section {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(style.fill)
                    .frame(width: 38, height: 44)
                    .overlay {
                        Text(verbatim: style.glyph)
                            .font(style.emoji == nil ? .body.weight(.bold) : .title3)
                            .foregroundStyle(style.glyphColor)
                    }
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("scheduleEdit.tile.preview")
                Picker(String(localized: "Calendar Tile"), selection: $tileUsesEmoji) {
                    Text(String(localized: "Monogram")).tag(false)
                    Text(String(localized: "Emoji")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("scheduleEdit.tile.mode")
            }
            ScheduleTileTintPicker(tint: $tileTint)
            if tileUsesEmoji {
                TextField(String(localized: "Enter an emoji"), text: $tileEmoji)
                    .accessibilityIdentifier("scheduleEdit.tile.emoji")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(IconChoice.emoji, id: \.self) { choice in
                            Button { tileEmoji = choice } label: {
                                Text(verbatim: choice)
                                    .font(.title3)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background {
                                        if emoji == choice {
                                            RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.25))
                                        }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(emoji == choice ? .isSelected : [])
                            .accessibilityIdentifier("scheduleEdit.tile.quickPick.\(choice)")
                        }
                    }
                }
            }
        } header: {
            Text(String(localized: "Calendar Tile"))
        } footer: {
            Text(String(localized: "The tile shows in the Bills Calendar for this schedule. The choice syncs with your budget."))
        }
    }

    private var amountSection: some View {
        Section(String(localized: "Amount")) {
            Picker(String(localized: "Type"), selection: $txType) {
                Text(String(localized: "Expense")).tag(TransactionType.expense)
                Text(String(localized: "Income")).tag(TransactionType.income)
                Text(String(localized: "Transfer")).tag(TransactionType.transfer)
            }
            .pickerStyle(.segmented)

            Picker(String(localized: "Matches"), selection: $amountOp) {
                ForEach(ScheduleAmountOp.allCases, id: \.self) { op in
                    Text(op.label(locale: locale)).tag(op)
                }
            }

            HStack {
                Text(amountOp == .isBetween ? String(localized: "From") : String(localized: "Amount"))
                Spacer()
                AmountInputField(text: $amountText, alignment: .right)
                    .frame(maxWidth: 140)
            }

            if amountOp == .isBetween {
                HStack {
                    Text(String(localized: "To"))
                    Spacer()
                    AmountInputField(text: $amountHighText, alignment: .right)
                        .frame(maxWidth: 140)
                }
            }
        }
    }

    private var dateSection: some View {
        Section {
            Toggle(String(localized: "Repeats"), isOn: $repeats)

            if repeats {
                NavigationLink {
                    RecurrenceEditorView(draft: $recurrence)
                } label: {
                    HStack {
                        Text(String(localized: "Repeat"))
                        Spacer()
                        Text(ScheduleDescription.recurring(recurrence.config, locale: locale, bundle: .main))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            } else {
                DatePicker("Date", selection: $oneOffDate, displayedComponents: .date)
            }
        } header: {
            Text("Date")
        } footer: {
            if repeats {
                Text("Next: " + ScheduleRecurrence
                    .upcomingDates(for: recurrence.config, count: 1)
                    .map { ScheduleDescription.mediumDate($0, locale: locale) }
                    .joined())
            }
        }
    }

    // MARK: - Data

    private var openAccounts: [Account] {
        budgetStore.accounts.filter { !$0.closed }
    }

    private var transferEligibleAccounts: [Account] {
        openAccounts.filter { $0.id != accountId }
    }

    private static func dollars(_ cents: Int) -> String {
        cents == 0 ? "" : String(format: "%.2f", Double(cents) / 100.0)
    }

    private func cents(_ text: String) -> Int? {
        guard let value = AmountParser.parse(text) else { return nil }
        return Transaction.cents(fromDollars: abs(value))
    }

    /// Assemble the form into the shape the write path takes, resolving (or
    /// creating) the payee on the way — same as the transaction form. A
    /// transfer uses the destination account's existing transfer payee.
    private func buildFields() async throws -> ScheduleFormFields {
        let sign = txType == .income ? 1 : -1

        let amount: ScheduledAmount
        if amountOp == .isBetween {
            guard let low = cents(amountText), let high = cents(amountHighText) else {
                throw BudgetStoreError.invalidAmount
            }
            // Signing flips the ordering for expenses; Actual stores num1 <= num2.
            let a = sign * low, b = sign * high
            amount = .range(min(a, b), max(a, b))
        } else {
            guard let value = cents(amountText) else { throw BudgetStoreError.invalidAmount }
            amount = .fixed(sign * value)
        }

        let date: ScheduleDateCondition = repeats
            ? .recurring(recurrence.config)
            : .fixed(DayDate(yyyymmdd: Transaction.yyyymmdd(from: oneOffDate))
                ?? DayDate.today())

        let payeeId: String?
        if txType == .transfer {
            guard let accountId, let transferToAccountId,
                  accountId != transferToAccountId else {
                throw BudgetStoreError.missingTransferDestination
            }
            guard let transferPayee = budgetStore.payees.first(where: {
                $0.transferAccountId == transferToAccountId && !$0.tombstone
            }) else {
                throw BudgetStoreError.transferPayeeMissing
            }
            let existingRawPayeeId = ScheduleConditions.parse(editing?.conditionsJSON)
                .first { condition in
                    ["payee", "description"].contains(condition["field"] as? String)
                        && condition["op"] as? String == "is"
                }?["value"] as? String
            // Schedule conditions store the payee_mapping id, while the
            // loaded summary exposes its target payee. Keep the raw mapping
            // when the destination is unchanged so imported mappings survive
            // an otherwise unrelated edit.
            payeeId = editing?.payeeId == transferPayee.id
                ? (existingRawPayeeId ?? transferPayee.id)
                : transferPayee.id
        } else {
            let trimmedPayee = payeeName.trimmingCharacters(in: .whitespacesAndNewlines)
            payeeId = try await budgetStore.resolvePayeeId(name: trimmedPayee, editing: nil)
        }

        return ScheduleFormFields(
            name: name,
            payeeId: payeeId,
            accountId: accountId,
            amount: amount,
            amountOp: amountOp,
            date: date,
            postsTransaction: postsTransaction,
            customUpcomingLength: upcomingLength.isEmpty ? nil : upcomingLength
        )
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let fields = try await buildFields()
            if let editing {
                try await budgetStore.updateSchedule(editing, fields: fields)
                AccountIconCustomizationStore.shared.setScheduleTile(
                    emoji: Self.tileEmoji(usesEmoji: tileUsesEmoji, text: tileEmoji), tint: tileTint,
                    budgetID: budgetStore.currentBudgetId, scheduleID: editing.id
                )
            } else {
                try await budgetStore.createSchedule(fields: fields)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete() async {
        guard let editing else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await budgetStore.deleteSchedule(editing)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadLinkedTransactions(_ scheduleId: String) async {
        linkedTransactions = await budgetStore.fetchScheduleTransactions(scheduleId)
    }
}

private struct BillScanSection: View {
    @Binding var isScanning: Bool
    let onScan: (BillScan) -> Void
    @State private var selection: PhotosPickerItem?
    @State private var showingCamera = false
    @State private var failed = false

    var body: some View {
        Section {
            if isScanning {
                ProgressView(String(localized: "Reading photos…"))
            } else {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showingCamera = true
                    } label: {
                        Label(String(localized: "Take Photo"), systemImage: "camera")
                    }
                    .accessibilityIdentifier("billScan.takePhoto")
                }
                PhotosPicker(selection: $selection, matching: .images) {
                    Label(String(localized: "Choose Photos"), systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("billScan.choosePhoto")
            }
        } header: {
            Text("Scan a bill or invoice")
        } footer: {
            Text("Photos are read on this device. Review the payee, amount and due date before saving.")
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraCapture { data in
                showingCamera = false
                if let data {
                    Task { await scan(data) }
                }
            }
        }
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil
            isScanning = true
            Task { await scan(try? item.loadTransferable(type: Data.self)) }
        }
        .alert("Couldn't read the bill. Check that the merchant, amount due and due date are visible.", isPresented: $failed) {
            Button("OK") {}
        }
    }

    private func scan(_ data: Data?) async {
        isScanning = true
        defer { isScanning = false }
        guard let data, let draft = try? await BillScan.read(data) else {
            failed = true
            return
        }
        onScan(draft)
    }
}

/// Automatic, then every accent: the holdouts only keep red, maroon, flamingo and green out of
/// the automatic assignment, so all 14 can be chosen.
struct ScheduleTileTintPicker: View {
    @Binding var tint: CatppuccinAccent?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Tint"))
            ScrollView(.horizontal, showsIndicators: false) { swatches }
        }
        .accessibilityIdentifier("scheduleEdit.tile.tint")
    }

    var swatches: some View {
        HStack(spacing: 8) {
            swatch(nil)
            ForEach(CatppuccinAccent.allCases) { swatch($0) }
        }
        .padding(.vertical, 2)
    }

    private func swatch(_ accent: CatppuccinAccent?) -> some View {
        let selected = tint == accent
        return Button { tint = accent } label: {
            Circle()
                .fill(accent?.color ?? Color(.systemGray4))
                .frame(width: 28, height: 28)
                .overlay {
                    if accent == nil {
                        Image(systemName: "wand.and.stars").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(4)
                .overlay {
                    if selected {
                        Circle().strokeBorder(Color.primary, lineWidth: 2)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accent?.name ?? String(localized: "Automatic"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("scheduleEdit.tile.tint.\(accent?.rawValue ?? "automatic")")
    }
}
