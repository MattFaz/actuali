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
    /// The account each new transaction goes to, where it isn't `accountId`.
    @State private var newAccountIds: [ReceiptDraft.ID: String] = [:]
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
                    .navigationTitle(String(localized: "Add from Photos"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(String(localized: "Cancel")) { showingReview = false }
                                .accessibilityIdentifier("receiptImport.cancelReview")
                        }
                        if !drafts.isEmpty {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(String(localized: "Save")) {
                                    Task { await save() }
                                }
                                .disabled(isSaving)
                                .accessibilityIdentifier("receiptImport.save")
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
                    Image(uiImage: photo.thumbnail ?? UIImage())
                        .resizable()
                        .scaledToFill()
                        .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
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
            let analysis = try await analyzer.analyze(
                images: images,
                categories: ReceiptImport.categoryOptions(from: budgetStore.categoryGroups)
            )
            LLMUsageLog(provider: provider).record(analysis.usage, imageCount: images.count)
            drafts = await ReceiptImport.drafts(for: analysis.orders) { order in
                // Searching by the amount reaches the whole history and every
                // account, not just a recent page; the draft keeps only
                // exact, usable matches.
                var found: [Transaction] = []
                for amount in order.chargeAmounts {
                    found += await budgetStore.fetchTransactions(
                        limit: 200, search: SplitEntryMath.amountString(fromCents: amount)
                    )
                }
                return found
            }
            phase = .picking
            showingReview = true
        } catch is CancellationError {
            phase = .picking
        } catch {
            errorMessage = error.localizedDescription
            phase = .picking
        }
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
            List {
                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
                ForEach($drafts) { $draft in
                    Section {
                        Picker(String(localized: "Apply To"), selection: $draft.target) {
                            ForEach(draft.candidates) { transaction in
                                Text(verbatim: candidateLabel(transaction))
                                    .tag(ReceiptTarget.existing(transactionId: transaction.id))
                            }
                            Text(String(localized: "New Transaction")).tag(ReceiptTarget.new)
                            Text(String(localized: "Don't Add")).tag(ReceiptTarget.skip)
                        }
                        // A matched transaction keeps its own account; a new
                        // one needs to be told where it belongs.
                        if draft.target == .new {
                            Picker(String(localized: "Account"), selection: newAccountId(for: draft)) {
                                ForEach(budgetStore.accounts.filter { !$0.closed }) { account in
                                    Text(verbatim: account.name).tag(account.id)
                                }
                            }
                            .accessibilityIdentifier("receiptImport.account")
                        }
                        ForEach(draft.lines.indices, id: \.self) { index in
                            lineRow($draft.lines[index])
                        }
                    } header: {
                        Text(verbatim: header(for: draft.order))
                    }
                }
            }
            .disabled(isSaving)
        }
    }

    private func newAccountId(for draft: ReceiptDraft) -> Binding<String> {
        Binding {
            newAccountIds[draft.id] ?? accountId
        } set: {
            newAccountIds[draft.id] = $0
        }
    }

    private func lineRow(_ line: Binding<ReceiptCategoryLine>) -> some View {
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
                Text(verbatim: budgetStore.formatCurrency(line.wrappedValue.amountCents))
            }
            if !line.wrappedValue.itemNames.isEmpty {
                Text(verbatim: line.wrappedValue.itemNames.joined(separator: ", "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func header(for order: ReceiptOrder) -> String {
        var parts = [order.payee]
        if let date = order.date {
            parts.append(Transaction.formattedDate(from: date))
        }
        parts.append(budgetStore.formatCurrency(order.totalCents))
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func candidateLabel(_ transaction: Transaction) -> String {
        [
            transaction.payeeName ?? "",
            budgetStore.accounts.first { $0.id == transaction.accountId }?.name ?? "",
            Transaction.formattedDate(from: transaction.date),
            // Shown because it can differ from the receipt's total: a charge
            // still pending without its tip.
            budgetStore.formatCurrency(abs(transaction.amount)),
            transaction.categoryName ?? "",
        ]
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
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
                            order: draft.order, lines: lines, accountId: newAccountIds[draft.id] ?? accountId
                        )
                    )
                case .existing(let transactionId):
                    if let transaction = draft.candidates.first(where: { $0.id == transactionId }) {
                        if ReceiptImport.needsForm(draft.order, lines: lines, on: transaction) {
                            try await budgetStore.saveTransaction(
                                ReceiptImport.updateForm(for: transaction, order: draft.order, lines: lines),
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
