import PhotosUI
import SwiftUI

/// The Add tab's photo importer: pick receipt photos or order screenshots, or
/// photograph a receipt, have the configured AI provider read them, then
/// review what it found before anything is written to the budget.
struct ReceiptImportView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss

    /// The account new transactions are added to unless another is picked in review.
    let accountId: String

    private let settings = LLMSettings()

    private enum Phase {
        case picking
        case reading
    }

    @State private var phase = Phase.picking
    /// What the system picker hands back; moved into `photos` at once.
    @State private var picked: [PhotosPickerItem] = []
    /// The photos to read, picked and taken alike, in the order added.
    @State private var photos: [Photo] = []
    @State private var drafts: [ReceiptDraft] = []
    /// Which order the review is showing. It shows one at a time, so each
    /// gets the whole screen.
    @State private var page = 0
    /// The photo opened full size from an order's thumbnails.
    @State private var enlarged: Photo?
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var showingCamera = false
    @State private var showingReview = false

    private struct Photo: Identifiable {
        let id = UUID()
        let data: Data
        let thumbnail: UIImage?

        init(_ data: Data) {
            self.data = data
            thumbnail = UIImage(data: data)?
                .preparingThumbnail(of: CGSize(width: 2 * ReceiptImportView.thumbnailSide, height: 2 * ReceiptImportView.thumbnailSide))
        }
    }

    private static let thumbnailSide: CGFloat = 72
    /// Just tall enough for the tray and the buttons, so the panel isn't
    /// mostly empty space.
    private static let panelDetent = PresentationDetent.height(300)

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Add from Photos"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel")) { dismiss() }
                            .accessibilityIdentifier("receiptImport.cancel")
                    }
                }
        }
        .presentationDetents([Self.panelDetent, .large])
        // The review opens as its own full-height sheet over the panel. The
        // panel's sheet would not grow to the large detent when asked to
        // (seen on iOS 27, simulator and device).
        .sheet(isPresented: $showingReview) {
            NavigationStack {
                review
                    .navigationTitle(reviewTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel")) { showingReview = false }
                                .accessibilityIdentifier("receiptImport.cancelReview")
                        }
                    }
            }
            .sheet(item: $enlarged) { photo in
                NavigationStack {
                    Image(uiImage: UIImage(data: photo.data) ?? UIImage())
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel(String(localized: "Photo"))
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "Done")) { enlarged = nil }
                            }
                        }
                }
            }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraCapture { photo in
                showingCamera = false
                if let photo {
                    photos.append(Photo(photo))
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .picking: picker
        case .reading: ProgressView(String(localized: "Reading photos…"))
        }
    }

    // MARK: Picking

    /// A small panel: the photos gathered so far, and the ways to add more.
    /// The library opens in the system's own picker. Embedded in this sheet
    /// it stopped registering taps after the first selection at half height
    /// (seen on iOS 27).
    private var picker: some View {
        VStack(spacing: 12) {
            if !photos.isEmpty {
                tray
            }
            Spacer(minLength: 0)
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 12) {
                PhotosPicker(
                    selection: $picked,
                    maxSelectionCount: 10,
                    matching: .images,
                    preferredItemEncoding: .compatible
                ) {
                    Label(String(localized: "Choose Photos"), systemImage: "photo.on.rectangle")
                        .font(.title3)
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("receiptImport.choosePhotos")
                // The simulator has no camera.
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showingCamera = true
                    } label: {
                        Label(String(localized: "Take Photo"), systemImage: "camera")
                            .font(.title3)
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("receiptImport.takePhoto")
                }
            }
            // Icons alone; the labels still name the buttons for VoiceOver.
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .controlSize(.large)
            Button {
                Task { await read() }
            } label: {
                Text(String(localized: "Read Photos"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(photos.isEmpty)
            .accessibilityIdentifier("receiptImport.read")
        }
        .padding()
        .onChange(of: picked) {
            let items = picked
            guard !items.isEmpty else { return }
            // Emptied so the next visit to the picker adds to the tray
            // instead of reopening with these still ticked.
            picked = []
            Task { await add(items) }
        }
    }

    /// The photos gathered so far, each with a button to drop it.
    private var tray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    thumbnail(photo)
                        .accessibilityHidden(true)
                        .overlay(alignment: .topTrailing) {
                            Button {
                                photos.removeAll { $0.id == photo.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6))
                                    .padding(2)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Remove"))
                        }
                }
            }
        }
        .accessibilityIdentifier("receiptImport.photos")
    }

    private func thumbnail(_ photo: Photo) -> some View {
        Image(uiImage: photo.thumbnail ?? UIImage())
            .resizable()
            .scaledToFill()
            .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func add(_ items: [PhotosPickerItem]) async {
        errorMessage = nil
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                errorMessage = String(localized: "Couldn't load one of the photos.")
                continue
            }
            photos.append(Photo(data))
        }
    }

    /// Sends the photos to the provider and opens the review.
    private func read() async {
        errorMessage = nil
        phase = .reading
        do {
            let analyzer = try settings.makeAnalyzer()
            var images: [ReceiptImage] = []
            for photo in photos {
                guard let image = await ReceiptImagePreparer.prepare(photo.data) else {
                    errorMessage = String(localized: "Couldn't load one of the photos.")
                    phase = .picking
                    return
                }
                images.append(image)
            }
            let provider = settings.provider
            let analysis = try await analyzer.analyze(ReceiptRequest(
                images: images,
                categories: ReceiptImport.categoryOptions(from: budgetStore.categoryGroups),
                access: settings.access(for: .receiptImport)
            ))
            LLMUsageLog(provider: provider).record(analysis.usage, imageCount: images.count)
            drafts = await ReceiptImport.drafts(for: analysis.orders) { await matchable($0) }
            page = 0
            phase = .picking
            showingReview = true
        } catch is CancellationError {
            phase = .picking
        } catch {
            errorMessage = error.localizedDescription
            phase = .picking
        }
    }

    /// The budget's transactions an order could be matched to: every one of
    /// its amount, and every one around its date for the close matches.
    private func matchable(_ order: ReceiptOrder) async -> [Transaction] {
        var found: [Transaction] = []
        // Searching by the amount reaches the whole history and every
        // account, not just a recent page.
        for amount in order.chargeAmounts {
            found += await budgetStore.fetchTransactions(
                limit: 200, search: SplitEntryMath.amountString(fromCents: amount)
            )
        }
        if let dates = ReceiptImport.closeMatchDates(for: order) {
            found += await budgetStore.fetchTransactions(
                startDate: dates.lowerBound, endDate: dates.upperBound, limit: 500
            )
        }
        return found
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        if drafts.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "No Orders Found"), systemImage: "doc.text.magnifyingglass")
            } description: {
                Text(String(localized: "The AI model didn't find a receipt or order in these photos."))
            } actions: {
                Button(String(localized: "Try Again")) {
                    photos = []
                    showingReview = false
                }
            }
        } else {
            // Clamped because saving removes drafts as they land.
            let index = min(page, drafts.count - 1)
            orderPage($drafts[index], index: index)
                // A new order starts at its top, not where the last was scrolled to.
                .id(drafts[index].id)
                .disabled(isSaving)
                .safeAreaInset(edge: .bottom) { pageBar(index: index) }
        }
    }

    private var reviewTitle: String {
        drafts.count > 1
            ? String(localized: "Order \((min(page, drafts.count - 1) + 1).formatted()) of \(drafts.count.formatted())")
            : String(localized: "Add from Photos")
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
                    Picker(String(localized: "Account"), selection: newAccountId(for: draft)) {
                        ForEach(budgetStore.accounts.filter { !$0.closed }) { account in
                            Text(verbatim: account.name).tag(account.id)
                        }
                    }
                    .accessibilityIdentifier("receiptImport.account")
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
            if draft.wrappedValue.target != .skip {
                let amounts = lineAmounts(of: draft.wrappedValue)
                Section(String(localized: "Categories")) {
                    ForEach(draft.wrappedValue.lines.indices, id: \.self) { line in
                        lineRow(draft.lines[line], amountCents: amounts[line])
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
            let shown = draft.order.photoIndexes.filter { photos.indices.contains($0) }.map { photos[$0] }
            if !shown.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shown) { photo in
                            Button {
                                enlarged = photo
                            } label: {
                                thumbnail(photo)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Photo"))
                        }
                    }
                }
                .accessibilityIdentifier("receiptImport.orderPhotos")
            }
        }
    }

    /// A row that is one of several exclusive choices, all of them visible.
    private func choiceRow(
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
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
                    Text(String(localized: "\(budgetStore.formatCurrency(difference)) more than the receipt, likely the tip"))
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

    /// In a sentence, what saving does with this order.
    private func outcome(of draft: ReceiptDraft) -> String {
        let lines = ReceiptImport.merged(draft.lines)
        switch draft.target {
        case .skip:
            return String(localized: "This order won't be added.")
        case .new:
            let account = budgetStore.accounts.first { $0.id == draft.newAccountId ?? accountId }?.name ?? ""
            return String(localized: "Adds a new transaction of \(budgetStore.formatCurrency(draft.order.totalCents)) to \(account).")
        case .existing:
            guard let transaction = draft.matchedTransaction else { return "" }
            var sentences: [String] = []
            if lines.count > 1 {
                sentences.append(String(localized: "Splits the transaction between these categories."))
            } else if let categoryId = lines.first?.categoryId {
                let name = budgetStore.categoryGroups.flatMap(\.categories).first { $0.id == categoryId }?.name ?? ""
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
            Text(verbatim: outcome(of: drafts[index]))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("receiptImport.outcome")
            HStack(spacing: 12) {
                if index > 0 {
                    Button(String(localized: "Back")) { page = index - 1 }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("receiptImport.back")
                }
                if index < drafts.count - 1 {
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
        guard index > 0, drafts.indices.contains(index) else { return }
        let order = drafts[index - 1].order.merging(drafts[index].order)
        let merged = await ReceiptDraft(order: order, transactions: matchable(order))
        drafts.replaceSubrange((index - 1)...index, with: [merged])
        page = index - 1
    }

    private func newAccountId(for draft: Binding<ReceiptDraft>) -> Binding<String> {
        Binding {
            draft.wrappedValue.newAccountId ?? accountId
        } set: {
            draft.wrappedValue.newAccountId = $0
        }
    }

    private func newDate(for draft: Binding<ReceiptDraft>) -> Binding<Date> {
        Binding {
            draft.wrappedValue.order.date.map(Transaction.date(fromYYYYMMDD:)) ?? Date()
        } set: {
            draft.wrappedValue.order.date = Transaction.yyyymmdd(from: $0)
        }
    }

    private func lineRow(_ line: Binding<ReceiptCategoryLine>, amountCents: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(selection: line.categoryId) {
                Text(String(localized: "Uncategorized")).tag(String?.none)
                ForEach(budgetStore.categoryGroups.filter { !$0.hidden && !$0.isIncome }) { group in
                    Section {
                        ForEach(group.categories.filter { !$0.hidden }) { category in
                            Text(verbatim: category.name).tag(String?.some(category.id))
                        }
                    } header: {
                        Text(verbatim: group.name)
                    }
                }
            } label: {
                Text(verbatim: budgetStore.formatCurrency(amountCents))
            }
            if !line.wrappedValue.itemNames.isEmpty {
                Text(verbatim: line.wrappedValue.itemNames.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    /// Applies each draft and drops it from the list as it lands, so a retry
    /// after a failure can't write the earlier ones twice.
    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            for draft in drafts {
                let lines = ReceiptImport.merged(draft.lines)
                switch draft.target {
                case .skip:
                    break
                case .new:
                    try await budgetStore.saveTransaction(
                        ReceiptImport.newTransactionForm(
                            order: draft.order, lines: lines, accountId: draft.newAccountId ?? accountId
                        )
                    )
                case .existing:
                    if let transaction = draft.matchedTransaction {
                        if ReceiptImport.needsForm(
                            draft.order, lines: lines, on: transaction, keepingCharged: draft.keepsChargedAmount
                        ) {
                            try await budgetStore.saveTransaction(
                                ReceiptImport.updateForm(
                                    for: transaction, order: draft.order, lines: lines,
                                    keepingCharged: draft.keepsChargedAmount
                                ),
                                editing: transaction
                            )
                        } else if let categoryId = lines.first?.categoryId {
                            await budgetStore.setCategory(categoryId, for: [transaction])
                        } else {
                            // Nothing to write onto the matched transaction.
                            // The order stays listed so that isn't mistaken
                            // for having been saved.
                            continue
                        }
                    }
                }
                drafts.removeAll { $0.id == draft.id }
            }
            if drafts.isEmpty {
                dismiss()
            } else {
                errorMessage = String(localized: "Pick a category for the orders still listed, or set them to New Transaction or Don't Add.")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The system camera, for photographing a paper receipt. The photo goes to
/// the AI provider as taken, because cropping or filtering could cut off or
/// alter what the model has to read.
private struct CameraCapture: UIViewControllerRepresentable {
    /// The photo as JPEG, or nil when the camera was cancelled.
    let onFinish: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_: UIImagePickerController, context _: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let onFinish: (Data?) -> Void

        init(onFinish: @escaping (Data?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerController(
            _: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            onFinish((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) {
            onFinish(nil)
        }
    }
}
