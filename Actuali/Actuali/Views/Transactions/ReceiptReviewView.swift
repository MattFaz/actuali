import SwiftUI

/// A photo to read, with a small copy to show in the tray and beside the
/// order it turned out to belong to.
struct ReceiptPhoto: Identifiable {
    static let thumbnailSide: CGFloat = 72

    let id = UUID()
    let data: Data
    let thumbnail: UIImage?

    /// Decoding and shrinking a full-size photo takes long enough to stall
    /// the screen, so UIKit does it off the main thread.
    init(_ data: Data) async {
        self.data = data
        thumbnail = await UIImage(data: data)?
            .byPreparingThumbnail(ofSize: CGSize(width: 2 * Self.thumbnailSide, height: 2 * Self.thumbnailSide))
    }
}

struct ReceiptPhotoThumbnail: View {
    let photo: ReceiptPhoto

    var body: some View {
        Image(uiImage: photo.thumbnail ?? UIImage())
            .resizable()
            .scaledToFill()
            .frame(width: ReceiptPhoto.thumbnailSide, height: ReceiptPhoto.thumbnailSide)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The review of what the AI provider read from the photos: one order at a
/// time, where it goes and how it is categorised, then a summary when there
/// are several. Nothing is written to the budget until Save.
struct ReceiptReviewView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss

    @Binding var drafts: [ReceiptDraft]
    /// The photos that were read, in the order sent.
    let photos: [ReceiptPhoto]
    /// Nothing was found: drop the photos and go back to choosing some.
    let onStartOver: () -> Void
    /// Everything was saved: close the importer.
    let onSaved: () -> Void

    /// Which order is showing. One at a time, so each gets the whole screen.
    @State private var page = 0
    /// The photo opened full size from an order's thumbnails.
    @State private var enlarged: ReceiptPhoto?
    /// The item whose category is being picked, and the picker's selection.
    @State private var categorising: LineReference?
    @State private var pickedCategoryId: String?
    /// The order whose new transaction's account is being picked.
    @State private var pickingAccountFor: ReceiptDraft.ID?
    /// Counts the choices made. A counter, not a Bool: `.sensoryFeedback`
    /// needs a value that changes on every one.
    @State private var choiceCount = 0
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isMerging = false

    private struct LineReference: Identifiable {
        let draftId: ReceiptDraft.ID
        let line: Int

        var id: String {
            "\(draftId)-\(line)"
        }
    }

    var body: some View {
        NavigationStack {
            review
                .navigationTitle(reviewTitle)
                .navigationBarTitleDisplayMode(.inline)
                // The searchable list Quick Add uses: a menu of every
                // account is a long scroll in a budget with many.
                .navigationDestination(item: $pickingAccountFor) { draftId in
                    AccountPickerView(
                        selectedAccountId: Binding {
                            drafts.first { $0.id == draftId }?.newAccountId ?? ""
                        } set: { picked in
                            ReceiptImport.setAccount(picked, for: draftId, in: &drafts)
                            choiceCount += 1
                        },
                        accounts: budgetStore.accounts.filter { !$0.closed }
                    )
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel")) { dismiss() }
                            .accessibilityIdentifier("receiptImport.cancelReview")
                    }
                }
        }
        .sheet(item: $categorising) { reference in
            NavigationStack {
                CategoryPickerView(selectedCategoryId: $pickedCategoryId, autofocusSearch: true) {
                    if let index = drafts.firstIndex(where: { $0.id == reference.draftId }),
                       drafts[index].lines.indices.contains(reference.line) {
                        drafts[index].lines[reference.line].categoryId = pickedCategoryId
                        choiceCount += 1
                    }
                }
            }
            .environmentObject(budgetStore)
        }
        .sheet(item: $enlarged) { photo in
            NavigationStack {
                Image(uiImage: UIImage(data: photo.data) ?? UIImage())
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(String(localized: "Photo \(((photos.firstIndex { $0.id == photo.id } ?? 0) + 1).formatted())"))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done")) { enlarged = nil }
                        }
                    }
            }
        }
        // A tick for each choice and page turn, and a firmer signal when
        // something went wrong.
        .sensoryFeedback(.selection, trigger: choiceCount)
        .sensoryFeedback(.selection, trigger: page)
        .sensoryFeedback(trigger: errorMessage) { _, message -> SensoryFeedback? in message == nil ? nil : .error }
    }

    @ViewBuilder private var review: some View {
        if drafts.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "No Orders Found"), systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(String(localized: "The AI model didn't find a receipt or order in these photos."))
            } actions: {
                Button(String(localized: "Try Again"), action: onStartOver)
            }
        } else if currentPage == drafts.count {
            summaryPage
                .disabled(isSaving)
                .safeAreaInset(edge: .bottom) { pageBar(index: currentPage) }
        } else {
            orderPage($drafts[currentPage], index: currentPage)
                // A new order starts at its top, not where the last was scrolled to.
                .id(drafts[currentPage].id)
                .disabled(isSaving)
                .safeAreaInset(edge: .bottom) { pageBar(index: currentPage) }
        }
    }

    /// Several orders end on a summary page, at index `drafts.count`.
    private var hasSummary: Bool {
        drafts.count > 1
    }

    /// `page`, clamped because saving removes drafts as they land.
    private var currentPage: Int {
        min(page, hasSummary ? drafts.count : drafts.count - 1)
    }

    private var reviewTitle: String {
        guard hasSummary else { return String(localized: "Add from Photos") }
        return currentPage == drafts.count
            ? String(localized: "Summary")
            : String(localized: "Order \((currentPage + 1).formatted()) of \(drafts.count.formatted())")
    }

    /// Every order with what saving does to it, before anything is written.
    /// Tapping one goes back to it.
    private var summaryPage: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            Section {
                ForEach(Array(drafts.enumerated()), id: \.element.id) { index, draft in
                    Button {
                        page = index
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(verbatim: draft.order.payee)
                                Spacer()
                                Text(verbatim: budgetStore.formatCurrency(draft.order.totalCents))
                            }
                            Text(verbatim: outcome(of: draft))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if needsCategory(draft) {
                                categoryWarning
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("receiptImport.summary.\(index)")
                }
            }
        }
    }

    /// Whether the order is being saved with an item nobody categorised.
    private func needsCategory(_ draft: ReceiptDraft) -> Bool {
        draft.target != .skip && draft.lines.contains { $0.categoryId == nil }
    }

    private var categoryWarning: some View {
        Label(String(localized: "Some items have no category yet."), systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
    }

    private func accountName(_ accountId: String?) -> String? {
        accountId.flatMap { id in budgetStore.accounts.first { $0.id == id }?.name }
    }

    private func categoryName(_ categoryId: String?) -> String? {
        categoryId.flatMap { id in budgetStore.categoryGroups.flatMap(\.categories).first { $0.id == id }?.name }
    }

    /// One order, top to bottom: what the photos say, where it goes, how it
    /// is categorised, and in a sentence what saving will do.
    private func orderPage(_ draft: Binding<ReceiptDraft>, index: Int) -> some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            Section {
                orderSummary(draft.wrappedValue)
                if index > 0 {
                    Button(String(localized: "Merge with Previous Order")) {
                        Task { await mergeWithPrevious(index) }
                    }
                    .disabled(isMerging)
                    .accessibilityIdentifier("receiptImport.merge")
                }
            }
            if !draft.wrappedValue.candidates.isEmpty {
                Section(String(localized: "Same Amount")) {
                    ForEach(draft.wrappedValue.candidates) { transaction in
                        matchRow(transaction, draft: draft)
                    }
                }
            }
            if !draft.wrappedValue.closeMatches.isEmpty {
                Section(String(localized: "Different Amount")) {
                    ForEach(draft.wrappedValue.closeMatches) { transaction in
                        matchRow(transaction, draft: draft)
                    }
                }
            }
            Section {
                choiceRow(selected: draft.wrappedValue.target == .new) {
                    draft.wrappedValue.target = .new
                } label: {
                    Text(String(localized: "New Transaction"))
                }
                .accessibilityIdentifier("receiptImport.newTransaction")
                choiceRow(selected: draft.wrappedValue.target == .skip) {
                    draft.wrappedValue.target = .skip
                } label: {
                    Text(String(localized: "Don't Add"))
                }
                .accessibilityIdentifier("receiptImport.skip")
            }
            // A matched transaction keeps its own account, payee and date; a
            // new one needs to be told them, and the model's reading of a
            // merchant's name often wants tidying.
            if draft.wrappedValue.target == .new {
                Section(String(localized: "New Transaction")) {
                    Button {
                        pickingAccountFor = draft.wrappedValue.id
                    } label: {
                        HStack {
                            Text(String(localized: "Account"))
                            Spacer()
                            if let name = accountName(draft.wrappedValue.newAccountId) {
                                Text(verbatim: name)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                // No account is assumed, so this has to be
                                // picked before the order can be saved.
                                Label(String(localized: "Pick an account"), systemImage: "exclamationmark.circle.fill")
                                    .foregroundStyle(.orange)
                            }
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("receiptImport.account")
                    // The model can misread a total, and nothing else here
                    // would let it be put right.
                    LabeledContent(String(localized: "Amount")) {
                        TextField(
                            String(localized: "Amount"),
                            value: newTotal(for: draft),
                            format: .number.precision(.fractionLength(2))
                        )
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("receiptImport.amount")
                    }
                    LabeledContent(String(localized: "Payee")) {
                        TextField(String(localized: "Payee"), text: draft.order.payee)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("receiptImport.payee")
                    }
                    DatePicker(String(localized: "Date"), selection: newDate(for: draft), displayedComponents: .date)
                        .accessibilityIdentifier("receiptImport.date")
                }
            }
            if let transaction = draft.wrappedValue.matchedTransaction,
               abs(transaction.amount) != draft.wrappedValue.order.totalCents {
                amountSection(draft, transaction: transaction)
            }
            if let existing = draft.wrappedValue.matchedTransaction?.notes, !existing.isEmpty,
               let note = ReceiptImport.itemsNote(draft.wrappedValue.lines), note != existing {
                noteSection(draft, existing: existing, note: note)
            }
            if draft.wrappedValue.target != .skip {
                let amounts = lineAmounts(of: draft.wrappedValue)
                Section(String(localized: "Categories")) {
                    ForEach(draft.wrappedValue.lines.indices, id: \.self) { line in
                        lineRow(
                            draft.wrappedValue.lines[line], amountCents: amounts[line],
                            reference: LineReference(draftId: draft.wrappedValue.id, line: line),
                            showsItems: draft.wrappedValue.lines.count > 1
                        )
                    }
                }
            }
        }
    }

    /// What each line comes to once saved. A matched transaction that keeps
    /// an amount other than the receipt's has the lines fitted to it, so the
    /// figures shown are the ones that get written.
    private func lineAmounts(of draft: ReceiptDraft) -> [Int] {
        guard let transaction = draft.matchedTransaction else { return draft.lines.map(\.amountCents) }
        let applied = ReceiptImport.appliedAmount(
            draft.order, on: transaction, keepingCharged: draft.keepsChargedAmount
        )
        return ReceiptImport.scaled(draft.lines, to: applied).map(\.amountCents)
    }

    /// What the photos say, with the photos themselves to check it against.
    private func orderSummary(_ draft: ReceiptDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: draft.order.payee)
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(verbatim: budgetStore.formatCurrency(draft.order.totalCents))
                    .font(.title3.weight(.semibold))
            }
            if let date = draft.order.date {
                Text(verbatim: Transaction.formattedDate(from: date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            let shown = draft.order.photoIndexes.filter { photos.indices.contains($0) }
            if !shown.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shown, id: \.self) { index in
                            Button {
                                enlarged = photos[index]
                            } label: {
                                ReceiptPhotoThumbnail(photo: photos[index])
                            }
                            .buttonStyle(.plain)
                            // Numbered as they were added, so each can be told apart.
                            .accessibilityLabel(String(localized: "Photo \((index + 1).formatted())"))
                        }
                    }
                }
                .accessibilityIdentifier("receiptImport.orderPhotos")
            }
        }
    }

    /// A row that is one of several exclusive choices, all of them visible,
    /// marked as the app's pickers mark one: a checkmark on the right.
    private func choiceRow(
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button {
            action()
            choiceCount += 1
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    // Kept in the layout when hidden, so rows don't shift
                    // as the choice moves.
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A transaction already in the budget that the order could be.
    private func matchRow(_ transaction: Transaction, draft: Binding<ReceiptDraft>) -> some View {
        let target = ReceiptTarget.existing(transactionId: transaction.id)
        let difference = abs(transaction.amount) - draft.wrappedValue.order.totalCents
        return choiceRow(selected: draft.wrappedValue.target == target) {
            draft.wrappedValue.target = target
            draft.wrappedValue.keepsChargedAmount = nil
            draft.wrappedValue.replacesNote = false
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: transaction.payeeName ?? "")
                    Spacer()
                    Text(verbatim: budgetStore.formatCurrency(abs(transaction.amount)))
                }
                Text(verbatim: matchDetail(transaction))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if difference > 0 {
                    Text(String(localized: "\(budgetStore.formatCurrency(difference)) more than the receipt"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if difference < 0 {
                    Text(String(localized: "\(budgetStore.formatCurrency(-difference)) less than the receipt"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("receiptImport.match.\(transaction.id)")
    }

    private func matchDetail(_ transaction: Transaction) -> String {
        [
            budgetStore.accounts.first { $0.id == transaction.accountId }?.name ?? "",
            Transaction.formattedDate(from: transaction.date),
            transaction.categoryName ?? String(localized: "Uncategorized"),
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
    }

    /// Which amount a matched transaction ends up with when the receipt and
    /// the charge disagree. Spelled out because one of them gets overwritten.
    private func amountSection(_ draft: Binding<ReceiptDraft>, transaction: Transaction) -> some View {
        let keeps = draft.wrappedValue.keepsChargedAmount
            ?? ReceiptImport.keepsChargedAmount(draft.wrappedValue.order, on: transaction)
        return Section(String(localized: "Amount")) {
            choiceRow(selected: keeps) {
                draft.wrappedValue.keepsChargedAmount = true
            } label: {
                Text(String(localized: "Keep \(budgetStore.formatCurrency(abs(transaction.amount))), what was charged"))
            }
            .accessibilityIdentifier("receiptImport.keepCharged")
            choiceRow(selected: !keeps) {
                draft.wrappedValue.keepsChargedAmount = false
            } label: {
                Text(String(localized: "Change to \(budgetStore.formatCurrency(draft.wrappedValue.order.totalCents)), the receipt's total"))
            }
            .accessibilityIdentifier("receiptImport.useReceiptTotal")
        }
    }

    /// Which note a matched transaction ends up with when it has one of its
    /// own: that one, unless the user would rather have what was bought.
    private func noteSection(_ draft: Binding<ReceiptDraft>, existing: String, note: String) -> some View {
        Section(String(localized: "Notes")) {
            choiceRow(selected: !draft.wrappedValue.replacesNote) {
                draft.wrappedValue.replacesNote = false
            } label: {
                Text(String(localized: "Keep “\(existing)”"))
            }
            .accessibilityIdentifier("receiptImport.keepNote")
            choiceRow(selected: draft.wrappedValue.replacesNote) {
                draft.wrappedValue.replacesNote = true
            } label: {
                Text(String(localized: "Replace with “\(note)”"))
            }
            .accessibilityIdentifier("receiptImport.replaceNote")
        }
    }

    /// In a sentence, what saving does with this order.
    private func outcome(of draft: ReceiptDraft) -> String {
        let lines = ReceiptImport.merged(draft.lines)
        switch draft.target {
        case .skip:
            return String(localized: "This order won't be added.")
        case .new:
            guard let account = accountName(draft.newAccountId) else {
                return String(localized: "Pick an account to add a new transaction.")
            }
            return String(localized: "Adds a new transaction of \(budgetStore.formatCurrency(draft.order.totalCents)) to \(account).")
        case .existing:
            guard let transaction = draft.matchedTransaction else { return "" }
            var sentences: [String] = []
            if lines.count > 1 {
                sentences.append(String(localized: "Splits the transaction between these categories."))
            } else if let categoryId = lines.first?.categoryId {
                let name = categoryName(categoryId) ?? ""
                sentences.append(String(localized: "Sets the transaction's category to \(name)."))
            }
            let applied = ReceiptImport.appliedAmount(
                draft.order, on: transaction, keepingCharged: draft.keepsChargedAmount
            )
            if applied != abs(transaction.amount) {
                sentences.append(String(localized: "Changes its amount from \(budgetStore.formatCurrency(abs(transaction.amount))) to \(budgetStore.formatCurrency(applied))."))
            }
            return sentences.isEmpty
                ? String(localized: "Pick a category to update the transaction.")
                : sentences.joined(separator: " ")
        }
    }

    /// What saving does with this order, kept in view above the buttons
    /// however long the order is, then back and forward between orders. The
    /// last one saves them all.
    private func pageBar(index: Int) -> some View {
        VStack(spacing: 10) {
            if drafts.indices.contains(index) {
                if needsCategory(drafts[index]) {
                    categoryWarning
                }
                Text(verbatim: outcome(of: drafts[index]))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("receiptImport.outcome")
            }
            HStack(spacing: 12) {
                if index > 0 {
                    Button(String(localized: "Back")) { page = index - 1 }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("receiptImport.back")
                }
                // Several orders go on to the summary, which saves them.
                if hasSummary, index < drafts.count {
                    Button {
                        page = index + 1
                    } label: {
                        Text(String(localized: "Next")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("receiptImport.next")
                } else {
                    Button {
                        Task { await save() }
                    } label: {
                        Text(String(localized: "Save")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("receiptImport.save")
                }
            }
            .controlSize(.large)
            .disabled(isSaving)
        }
        .padding()
        .background(.bar)
    }

    /// Joins this order onto the one before it, for photos of one order the
    /// model took for two. The joined order is matched afresh.
    private func mergeWithPrevious(_ index: Int) async {
        guard index > 0, drafts.indices.contains(index), !isMerging else { return }
        isMerging = true
        defer { isMerging = false }
        let pair = (drafts[index - 1].id, drafts[index].id)
        let merged = await ReceiptImport.mergedDraft(at: index, in: drafts) {
            await budgetStore.transactions(matchable: $0)
        }
        // Matching took a moment, so the two are found again rather than
        // trusted to be where they were.
        guard let first = drafts.firstIndex(where: { $0.id == pair.0 }),
              drafts.indices.contains(first + 1), drafts[first + 1].id == pair.1 else { return }
        drafts.replaceSubrange(first...(first + 1), with: [merged])
        page = first
        choiceCount += 1
    }

    private func newTotal(for draft: Binding<ReceiptDraft>) -> Binding<Double> {
        Binding {
            Double(draft.wrappedValue.order.totalCents) / 100
        } set: {
            if let cents = Transaction.cents(fromDollars: $0) {
                draft.wrappedValue.setTotal(cents)
            }
        }
    }

    private func newDate(for draft: Binding<ReceiptDraft>) -> Binding<Date> {
        Binding {
            draft.wrappedValue.order.date.map(Transaction.date(fromYYYYMMDD:)) ?? Date()
        } set: {
            draft.wrappedValue.order.date = Transaction.yyyymmdd(from: $0)
        }
    }

    /// The category an item will be saved under, with the item beneath it
    /// saying what the category is for. The category leads because it is
    /// what gets written and what a tap changes; with the item on top, the
    /// item read as the category. Tapping opens the searchable category
    /// picker. The item is there to tell an order's lines apart, so an
    /// order with one line goes without it.
    private func lineRow(
        _ line: ReceiptCategoryLine, amountCents: Int, reference: LineReference, showsItems: Bool
    ) -> some View {
        Button {
            pickedCategoryId = line.categoryId
            categorising = reference
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let name = categoryName(line.categoryId) {
                        Text(verbatim: name)
                    } else {
                        // Made to stand out: the model wasn't sure, so this
                        // is where the user's attention is needed.
                        Label(String(localized: "Pick a category"), systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                    }
                    if showsItems, !line.itemNames.isEmpty {
                        Text(verbatim: line.itemNames.joined(separator: ", "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(verbatim: budgetStore.formatCurrency(amountCents))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("receiptImport.line.\(reference.line)")
    }

    /// Applies each draft and drops it from the list as it lands, so a retry
    /// after a failure can't write the earlier ones twice.
    private func save() async {
        errorMessage = nil
        guard ReceiptImport.sharedTargets(drafts).isEmpty else {
            errorMessage = String(localized: "Two orders are set to update the same transaction. Merge them, or pick another transaction for one.")
            return
        }
        // Before anything is written, so the orders aren't half saved.
        guard !drafts.contains(where: \.needsAccount) else {
            errorMessage = String(localized: "Pick an account to add a new transaction.")
            return
        }
        isSaving = true
        defer { isSaving = false }
        var updated = 0
        var added = 0
        do {
            for draft in drafts {
                let lines = ReceiptImport.merged(draft.lines)
                switch draft.target {
                case .skip:
                    break
                case .new:
                    // Checked above: every new transaction has an account.
                    guard let accountId = draft.newAccountId else { continue }
                    try await budgetStore.saveTransaction(
                        ReceiptImport.newTransactionForm(order: draft.order, lines: lines, accountId: accountId)
                    )
                    added += 1
                case .existing(let transactionId):
                    // Written onto the transaction as it is now, which a sync
                    // may have split, reconciled or deleted during the review.
                    guard let transaction = try await budgetStore.currentTransaction(id: transactionId),
                          ReceiptImport.isPlainCharge(transaction) else {
                        throw ReceiptSaveError.transactionChanged
                    }
                    guard ReceiptImport.changes(
                        draft.order, lines: lines, on: transaction, keepingCharged: draft.keepsChargedAmount
                    ) else {
                        // Nothing to write onto the matched transaction. The
                        // order stays listed so that isn't mistaken for
                        // having been saved.
                        continue
                    }
                    // Through the form rather than `setCategory` even for a
                    // category alone, so a failed write throws instead of
                    // counting as saved.
                    try await budgetStore.saveTransaction(
                        ReceiptImport.updateForm(
                            for: transaction, order: draft.order, lines: lines,
                            keepingCharged: draft.keepsChargedAmount, replacingNote: draft.replacesNote
                        ),
                        editing: transaction
                    )
                    updated += 1
                }
                drafts.removeAll { $0.id == draft.id }
            }
            if drafts.isEmpty {
                if updated + added > 0 {
                    // The sheets are about to go, taking any view-bound
                    // feedback with them, so this one is sent directly.
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    budgetStore.showNotice(
                        String(localized: "Updated: \(updated.formatted()) · Added: \(added.formatted())")
                    )
                }
                onSaved()
            } else {
                errorMessage = String(localized: "Pick a category for the orders still listed, or set them to New Transaction or Don't Add.")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum ReceiptSaveError: LocalizedError {
    case transactionChanged

    var errorDescription: String? {
        String(localized: "A matched transaction changed during the review. Pick it again, or set its order to New Transaction or Don't Add.")
    }
}
