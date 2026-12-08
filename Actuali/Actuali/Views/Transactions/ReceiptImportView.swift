import PhotosUI
import SwiftUI

/// The Add tab's photo importer: pick receipt photos or order screenshots, or
/// photograph a receipt, and have the configured AI provider read them.
/// What it finds is reviewed in `ReceiptReviewView` before anything is
/// written to the budget.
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
    @State private var photos: [ReceiptPhoto] = []
    @State private var drafts: [ReceiptDraft] = []
    @State private var errorMessage: String?
    @State private var showingCamera = false
    @State private var showingReview = false
    @State private var showingManifest = false

    /// Just tall enough for the tray and the buttons, so the panel isn't
    /// mostly empty space.
    private static let panelDetent = PresentationDetent.height(310)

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
            ReceiptReviewView(drafts: $drafts, photos: photos, accountId: accountId) {
                photos = []
                showingReview = false
            } onSaved: {
                dismiss()
            }
            .environmentObject(budgetStore)
        }
        // A firm signal when the photos have been read or something went
        // wrong.
        .sensoryFeedback(trigger: showingReview) { _, shown -> SensoryFeedback? in shown ? .success : nil }
        .sensoryFeedback(trigger: errorMessage) { _, message -> SensoryFeedback? in message == nil ? nil : .error }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraCapture { photo in
                showingCamera = false
                if let photo {
                    Task { await photos.append(ReceiptPhoto(photo)) }
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .picking: picker
        case .reading: reading
        }
    }

    /// The photos being read, a light sweeping down each one, so the wait
    /// shows what is happening and to how many photos.
    private var reading: some View {
        VStack(spacing: 20) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(photos) { photo in
                        ReceiptPhotoThumbnail(photo: photo).overlay { ScanSweep() }
                    }
                }
                .padding(.horizontal)
            }
            .accessibilityHidden(true)
            Label(String(localized: "Reading photos…"), systemImage: "sparkles")
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity)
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
            if !photos.isEmpty {
                // One short line says who gets the photos; what exactly goes
                // with them is a tap away rather than spelled out every time.
                Button {
                    showingManifest = true
                } label: {
                    Label(
                        String(localized: "Review data sent to \(settings.provider.displayName)"),
                        systemImage: "info.circle"
                    )
                    .font(.footnote)
                }
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("receiptImport.sending")
                .popover(isPresented: $showingManifest) {
                    manifestDetails
                        .presentationCompactAdaptation(.popover)
                }
            }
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
        // The sheet already keeps clear of the home indicator, so only a
        // sliver is added beneath the button.
        .padding([.horizontal, .top])
        .padding(.bottom, 4)
        .onChange(of: picked) {
            let items = picked
            guard !items.isEmpty else { return }
            // Emptied so the next visit to the picker adds to the tray
            // instead of reopening with these still ticked.
            picked = []
            Task { await add(items) }
        }
    }

    /// What Read Photos is about to send: each kind of data the user
    /// allows with how much of it, then what is never sent.
    private var manifestDetails: some View {
        let manifest = AIManifest(access: settings.access(for: .receiptImport), counts: [
            .chosenPhotos: photos.count,
            .categoryNames: budgetStore.aiCategories().count,
        ])
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(manifest.lines, id: \.data) { line in
                LabeledContent(line.data.title, value: line.count.formatted())
            }
            // Small, so the list stays compact as features send more kinds.
            .font(.footnote)
            Divider()
            Text(verbatim: AIFeature.receiptImport.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 280)
    }

    /// The photos gathered so far, each with a button to drop it.
    private var tray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    ReceiptPhotoThumbnail(photo: photo)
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
            await photos.append(ReceiptPhoto(data))
        }
    }

    /// Sends the photos to the provider and opens the review.
    private func read() async {
        errorMessage = nil
        phase = .reading
        do {
            let client = try settings.makeClient(for: .receiptImport)
            var images: [AIImage] = []
            for photo in photos {
                guard let image = await ReceiptImagePreparer.prepare(photo.data) else {
                    errorMessage = String(localized: "Couldn't load one of the photos.")
                    phase = .picking
                    return
                }
                images.append(image)
            }
            let provider = settings.provider
            // The context holds only what the user lets this feature send.
            let context = AIContext(
                access: settings.access(for: .receiptImport),
                provided: AIProvided(photos: images),
                budget: budgetStore
            )
            let analysis = try await ReceiptReader.read(context, with: client)
            LLMUsageLog(feature: .receiptImport, provider: provider).record(analysis.usage, uses: images.count)
            drafts = await ReceiptImport.drafts(for: analysis.orders) { await budgetStore.transactions(matchable: $0) }
            phase = .picking
            showingReview = true
        } catch is CancellationError {
            phase = .picking
        } catch {
            errorMessage = error.localizedDescription
            phase = .picking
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

/// A band of light sweeping down a photo while it is being read. Still when
/// Reduce Motion is on.
private struct ScanSweep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var atBottom = false

    var body: some View {
        GeometryReader { geometry in
            LinearGradient(
                colors: [.clear, Color.accentColor.opacity(0.55), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: geometry.size.height * 0.4)
            .offset(y: geometry.size.height * (atBottom ? 0.7 : -0.1))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                atBottom = true
            }
        }
    }
}

extension BudgetStore {
    /// The budget's transactions an order could be matched to: every one of
    /// its amount, and every one around its date for the close matches.
    func transactions(matchable order: ReceiptOrder) async -> [Transaction] {
        var found: [Transaction] = []
        // Searching by the amount reaches the whole history and every
        // account, not just a recent page.
        for amount in order.chargeAmounts {
            found += await fetchTransactions(
                limit: 200, search: SplitEntryMath.amountString(fromCents: amount)
            )
        }
        if let dates = ReceiptImport.closeMatchDates(for: order) {
            found += await fetchTransactions(
                startDate: dates.lowerBound, endDate: dates.upperBound, limit: 500
            )
        }
        return found
    }
}
