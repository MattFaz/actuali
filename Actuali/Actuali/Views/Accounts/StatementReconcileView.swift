import SwiftUI
import UniformTypeIdentifiers

/// Dedicated single-account sheet for reconciling a bank or credit card PDF
/// statement (including password-protected PDFs) against Actuali transactions.
///
/// Separate from `PendingImportsView`: operates on a single account's statement
/// period with a two-sided diff and commits everything in one batch on Apply.
struct StatementReconcileView: View {
    @EnvironmentObject private var budgetStore: BudgetStore
    @Environment(\.dismiss) private var dismiss

    let account: Account
    var initialURL: URL?
    private let llmSettings = LLMSettings()

    private enum Phase: Equatable {
        case picking
        case passwordRequired(wrongPassword: Bool)
        case parsing
        case needsAI(reason: String, hasTextLayer: Bool)
        case readingAI
        case reviewing
    }

    @State private var phase: Phase = .picking
    @State private var showingFileImporter = false
    @State private var selectedURL: URL?
    @State private var securityScoped = false
    /// Held strictly in memory for the current session; never persisted or logged.
    @State private var password = ""
    @State private var cachedPageTexts: [String] = []
    @State private var draft: StatementReconcileDraft?
    @State private var currentClearedBalance = 0
    @State private var errorMessage: String?
    @State private var isApplying = false

    @State private var editingTransaction: Transaction?
    @State private var pairingStatementLine: StatementLine?
    @State private var askingAIConsent = false
    @State private var applyResultSummary: String?
    @State private var aiTask: Task<Void, Never>?
    @State private var parseTask: Task<Void, Never>?
    @State private var didStartInitialURL = false

    private var availableAIProvider: LLMProvider? {
        // Same gate as every other AI entry point: on, chosen, and usable.
        llmSettings.isConfigured ? llmSettings.provider : nil
    }

    private var hasTextLayer: Bool {
        cachedPageTexts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .picking:
                    pickingContent
                case .passwordRequired(let wrongPassword):
                    passwordContent(wrongPassword: wrongPassword)
                case .parsing:
                    ProgressView(String(localized: "statement.parsing"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .needsAI(let reason, let hasTextLayer):
                    needsAIContent(reason: reason, hasTextLayer: hasTextLayer)
                case .readingAI:
                    ProgressView(String(localized: "statement.readingAI"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .reviewing:
                    reviewContent
                }
            }
            .navigationTitle(String(localized: "Reconcile Statement"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        cleanupAndDismiss()
                    }
                    .disabled(isApplying)
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                handlePickedFile(result)
            }
            .alert(String(localized: "statement.error.title"), isPresented: Binding(
                get: { errorMessage != nil },
                set: {
                    if !$0 {
                        errorMessage = nil
                    }
                }
            )) {
                Button(String(localized: "OK")) {}
            } message: {
                if let errorMessage {
                    Text(errorMessage)
                }
            }
            .alert(String(localized: "statement.apply.doneTitle"), isPresented: Binding(
                get: { applyResultSummary != nil },
                set: {
                    if !$0 {
                        cleanupAndDismiss()
                    }
                }
            )) {
                Button(String(localized: "Done")) {
                    cleanupAndDismiss()
                }
            } message: {
                if let applyResultSummary {
                    Text(applyResultSummary)
                }
            }
            .confirmationDialog(
                availableAIProvider.map {
                    String(format: String(localized: "statement.aiConsent.title"), llmSettings.recipientName(for: $0))
                } ?? "",
                isPresented: $askingAIConsent,
                titleVisibility: .visible
            ) {
                Button(String(localized: "statement.aiConsent.send")) {
                    if let provider = availableAIProvider {
                        llmSettings.recordConsent(to: provider)
                    }
                    aiTask?.cancel()
                    aiTask = Task { await runAIExtraction() }
                }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: {
                Text(verbatim: AIFeature.statementReconcile.note)
            }
            .sheet(item: $editingTransaction) { tx in
                AddTransactionView(editing: tx)
                    .environmentObject(budgetStore)
            }
            .onChange(of: budgetStore.dataVersion) {
                // If the user edited a transaction in AddTransactionView, refresh
                // the match window while preserving manual pairings and choices.
                guard phase == .reviewing, draft != nil else { return }
                Task { await refreshWindowAfterEdit() }
            }
            .onDisappear {
                aiTask?.cancel()
                parseTask?.cancel()
                releaseFileAccess()
                password = ""
            }
            .task {
                startInitialURLIfNeeded()
            }
            .sheet(item: $pairingStatementLine) { line in
                manualPairSheet(for: line)
            }
        }
    }

    // MARK: - Phase Views

    private var pickingContent: some View {
        ContentUnavailableView {
            Label(String(localized: "statement.pick.title"), systemImage: "doc.text.magnifyingglass")
        } description: {
            Text(String(localized: "statement.pick.description"))
        } actions: {
            Button {
                showingFileImporter = true
            } label: {
                Text(String(localized: "statement.pick.button"))
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("statementReconcile.choosePDF")
        }
    }

    private func passwordContent(wrongPassword: Bool) -> some View {
        Form {
            Section {
                SecureField(String(localized: "statement.password.placeholder"), text: $password)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("statementReconcile.password")
                Button {
                    parseTask?.cancel()
                    parseTask = Task { await parseSelectedPDF() }
                } label: {
                    Text(String(localized: "statement.password.unlock"))
                        .frame(maxWidth: .infinity)
                }
                .disabled(password.isEmpty)
                .accessibilityIdentifier("statementReconcile.unlock")
            } header: {
                Text(String(localized: "statement.password.header"))
            } footer: {
                if wrongPassword {
                    Text(String(localized: "statement.error.wrongPassword"))
                        .foregroundStyle(.red)
                } else {
                    Text(String(localized: "statement.password.footer"))
                }
            }
        }
    }

    private func needsAIContent(reason: String, hasTextLayer: Bool) -> some View {
        ContentUnavailableView {
            Label(
                hasTextLayer
                    ? String(localized: "statement.needsAI.unrecognizedTitle")
                    : String(localized: "statement.needsAI.scannedTitle"),
                systemImage: hasTextLayer ? "exclamationmark.triangle" : "doc.viewfinder"
            )
        } description: {
            Text(reason)
        } actions: {
            VStack(spacing: 12) {
                if let provider = availableAIProvider {
                    Button {
                        if llmSettings.hasConsented(to: provider) {
                            aiTask?.cancel()
                            aiTask = Task { await runAIExtraction() }
                        } else {
                            askingAIConsent = true
                        }
                    } label: {
                        Text(String(localized: "statement.needsAI.tryAI"))
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("statementReconcile.tryAI")
                } else {
                    Text(String(localized: "statement.needsAI.noProvider"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if draft != nil {
                    Button(String(localized: "statement.needsAI.reviewAnyway")) {
                        phase = .reviewing
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statementReconcile.reviewAnyway")
                }

                Button(String(localized: "statement.pick.chooseAnother")) {
                    showingFileImporter = true
                }
            }
        }
    }

    @ViewBuilder
    private var reviewContent: some View {
        if let currentDraft = draft {
            List {
                summarySection(currentDraft)

                if !currentDraft.missingInActuali.isEmpty {
                    missingInActualiSection(currentDraft)
                }
                if !currentDraft.missingOnStatement.isEmpty {
                    missingOnStatementSection(currentDraft)
                }
                if !currentDraft.matched.isEmpty {
                    matchedSection(currentDraft)
                }
                if !currentDraft.alreadyReconciled.isEmpty {
                    alreadyReconciledSection(currentDraft)
                }
            }
            .pinnedBar(edge: .bottom) {
                applyBar(currentDraft)
            }
        }
    }

    private func summarySection(_ currentDraft: StatementReconcileDraft) -> some View {
        Section {
            LabeledContent(
                String(localized: "Statement Period"),
                value: "\(Transaction.formattedDate(from: currentDraft.statement.periodStart, style: .abbreviated)) – \(Transaction.formattedDate(from: currentDraft.statement.periodEnd, style: .abbreviated))"
            )
            LabeledContent(String(localized: "statement.summary.validation")) {
                validationBadge(currentDraft.statement.validation)
            }
            if let closing = currentDraft.statement.closingBalanceCents {
                LabeledContent(String(localized: "statement.summary.closing"), value: budgetStore.displayBalance(closing))
                let projected = currentDraft.projectedClearedBalance(currentClearedCents: currentClearedBalance)
                LabeledContent(String(localized: "statement.summary.projected"), value: budgetStore.displayBalance(projected))
                let diff = closing - projected
                LabeledContent(String(localized: "reconcile.difference")) {
                    Text(budgetStore.reconciliationAmount(diff, signed: true))
                        .foregroundStyle(diff == 0 ? Color.green : Color.orange)
                        .fontWeight(.semibold)
                }
            }
            Toggle(String(localized: "statement.toggle.lockReconciled"), isOn: boolBinding(\.lockReconciled))
                .accessibilityIdentifier("statementReconcile.lockToggle")
            Toggle(String(localized: "statement.toggle.useStatementDates"), isOn: boolBinding(\.useStatementDates))
                .accessibilityIdentifier("statementReconcile.useDatesToggle")
            Button {
                draft?.flipSigns()
            } label: {
                Label(String(localized: "statement.action.flipSigns"), systemImage: "arrow.up.arrow.down")
            }
            .accessibilityIdentifier("statementReconcile.flipSigns")
        } header: {
            Text(account.name)
        } footer: {
            if !currentDraft.statement.validation.issues.isEmpty {
                Text(currentDraft.statement.validation.issues.joined(separator: "\n"))
            }
        }
    }

    private func validationBadge(_ validation: StatementValidation) -> some View {
        let (title, color): (String, Color) = switch validation.status {
        case .passed: (String(localized: "statement.validation.passed"), .green)
        case .failed: (String(localized: "statement.validation.failed"), .red)
        case .skipped: (String(localized: "statement.validation.skipped"), .secondary)
        }
        return Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
    }

    private func missingInActualiSection(_ currentDraft: StatementReconcileDraft) -> some View {
        Section(String(format: String(localized: "statement.section.missingInActuali"), Int64(currentDraft.missingInActuali.count))) {
            ForEach(currentDraft.missingInActuali) { item in
                HStack(alignment: .center, spacing: 12) {
                    Button {
                        toggleAdd(item.id)
                    } label: {
                        Image(systemName: item.shouldAdd ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.shouldAdd ? Color.accentColor : Color.secondary)
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.shouldAdd ? String(localized: "statement.action.skipAdd") : String(localized: "statement.action.includeAdd"))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.line.payee)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(Transaction.formattedDate(from: item.line.date, style: .abbreviated))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(budgetStore.displayBalance(item.line.amountCents))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .swipeActions(edge: .trailing) {
                    if !currentDraft.missingOnStatement.isEmpty {
                        Button {
                            pairingStatementLine = item.line
                        } label: {
                            Label(String(localized: "statement.action.pair"), systemImage: "link")
                        }
                        .tint(.blue)
                    }
                }
                .accessibilityIdentifier("statementReconcile.missingActual.\(item.id)")
            }
        }
    }

    private func missingOnStatementSection(_ currentDraft: StatementReconcileDraft) -> some View {
        Section(String(format: String(localized: "statement.section.missingOnStatement"), Int64(currentDraft.missingOnStatement.count))) {
            ForEach(currentDraft.missingOnStatement) { item in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.transaction.payeeName ?? item.transaction.importedPayee ?? String(localized: "Unknown"))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .strikethrough(item.action == .delete)
                        Text(Transaction.formattedDate(from: item.transaction.date, style: .abbreviated))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(budgetStore.displayBalance(item.transaction.amount))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(item.action == .delete ? .secondary : .primary)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !item.transaction.reconciled {
                        Button(role: .destructive) {
                            toggleDelete(item.id)
                        } label: {
                            Label(
                                item.action == .delete ? String(localized: "statement.action.keep") : String(localized: "Delete"),
                                systemImage: item.action == .delete ? "arrow.uturn.backward" : "trash"
                            )
                        }
                    }
                    Button {
                        editingTransaction = item.transaction
                    } label: {
                        Label(String(localized: "Edit"), systemImage: "pencil")
                    }
                    .tint(.orange)
                }
                .accessibilityIdentifier("statementReconcile.missingStatement.\(item.id)")
            }
        }
    }

    private func matchedSection(_ currentDraft: StatementReconcileDraft) -> some View {
        Section(String(format: String(localized: "statement.section.matched"), Int64(currentDraft.matched.count))) {
            ForEach(currentDraft.matched) { pair in
                HStack(alignment: .center, spacing: 12) {
                    Button {
                        toggleMatched(pair.id)
                    } label: {
                        Image(systemName: pair.isIncluded ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(pair.isIncluded ? Color.green : Color.secondary)
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pair.existing.payeeName ?? pair.statementLine.payee)
                    .accessibilityAddTraits(pair.isIncluded ? .isSelected : [])

                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.existing.payeeName ?? pair.statementLine.payee)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(Transaction.formattedDate(from: pair.existing.date, style: .abbreviated))
                            if pair.dayDifference != 0 {
                                Text(verbatim: "(\(pair.dayDifference > 0 ? "+" : "")\(pair.dayDifference)d)")
                                    .foregroundStyle(.orange)
                            }
                            if pair.isManual {
                                Text(String(localized: "statement.badge.manual"))
                                    .foregroundStyle(.blue)
                            }
                            if pair.statementLine.amountCents != pair.existing.amount {
                                Text(verbatim: "≠ \(budgetStore.displayBalance(pair.statementLine.amountCents))")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    // Apply keeps this amount, also on a manual pair where the bank's differs.
                    Text(budgetStore.displayBalance(pair.existing.amount))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .swipeActions(edge: .trailing) {
                    if pair.isManual {
                        Button(String(localized: "statement.action.unpair")) {
                            draft?.unpair(statementLineId: pair.statementLine.id)
                        }
                        .tint(.orange)
                    }
                    Button(String(localized: "Edit")) {
                        editingTransaction = pair.existing
                    }
                    .tint(.blue)
                }
                .accessibilityIdentifier("statementReconcile.matched.\(pair.id)")
            }
        }
    }

    private func alreadyReconciledSection(_ currentDraft: StatementReconcileDraft) -> some View {
        Section(String(format: String(localized: "statement.section.alreadyReconciled"), Int64(currentDraft.alreadyReconciled.count))) {
            ForEach(currentDraft.alreadyReconciled) { pair in
                HStack {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pair.existing.payeeName ?? pair.statementLine.payee)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(Transaction.formattedDate(from: pair.existing.date, style: .abbreviated))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(budgetStore.displayBalance(pair.existing.amount))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func applyBar(_ currentDraft: StatementReconcileDraft) -> some View {
        let matchCount = currentDraft.matched.count(where: \.isIncluded)
        let addCount = currentDraft.missingInActuali.count(where: \.shouldAdd)
        let deleteCount = currentDraft.missingOnStatement.count { $0.action == .delete }
        let totalActions = matchCount + addCount + deleteCount

        return Button {
            Task { await commitDraft() }
        } label: {
            Group {
                if isApplying {
                    ProgressView()
                } else {
                    Text(String(
                        format: String(localized: "statement.apply.button"),
                        Int64(matchCount),
                        Int64(addCount),
                        Int64(deleteCount)
                    ))
                    .fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .glassButtonStyle(prominent: true)
        .disabled(isApplying || totalActions == 0)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityIdentifier("statementReconcile.apply")
    }

    private func manualPairSheet(for line: StatementLine) -> some View {
        NavigationStack {
            List {
                Section(String(localized: "statement.pair.statementRow")) {
                    LabeledContent(line.payee, value: budgetStore.displayBalance(line.amountCents))
                    Text(Transaction.formattedDate(from: line.date, style: .abbreviated))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section(String(localized: "statement.pair.chooseActual")) {
                    ForEach(draft?.missingOnStatement ?? []) { item in
                        Button {
                            draft?.pairManually(statementLineId: line.id, transactionId: item.transaction.id)
                            pairingStatementLine = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.transaction.payeeName ?? String(localized: "Unknown"))
                                    Text(Transaction.formattedDate(from: item.transaction.date, style: .abbreviated))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(budgetStore.displayBalance(item.transaction.amount))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "statement.pair.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { pairingStatementLine = nil }
                }
            }
        }
    }

    // MARK: - Actions

    private func startInitialURLIfNeeded() {
        guard !didStartInitialURL, let url = initialURL else { return }
        didStartInitialURL = true
        selectedURL = url
        password = ""
        parseTask?.cancel()
        parseTask = Task { await parseSelectedPDF() }
    }

    private func handlePickedFile(_ result: Result<[URL], any Error>) {
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            if securityScoped, let old = selectedURL {
                old.stopAccessingSecurityScopedResource()
            }
            securityScoped = url.startAccessingSecurityScopedResource()
            selectedURL = url
            password = ""
            parseTask?.cancel()
            parseTask = Task { await parseSelectedPDF() }
        }
    }

    private func parseSelectedPDF() async {
        guard let url = selectedURL else { return }
        phase = .parsing
        // A draft left from the last file must not be offered for this one.
        draft = nil
        do {
            let result = try await StatementPDFParser.open(url: url, password: password.isEmpty ? nil : password)
            try Task.checkCancellation()
            switch result {
            case .passwordRequired:
                phase = .passwordRequired(wrongPassword: false)
            case .wrongPassword:
                password = ""
                phase = .passwordRequired(wrongPassword: true)
            case .opened(let pageTexts, let lines):
                cachedPageTexts = StatementPDFParser.formattedPageTexts(from: lines, fallback: pageTexts)
                guard hasTextLayer else {
                    phase = .needsAI(reason: String(localized: "statement.error.noTextLayer"), hasTextLayer: false)
                    return
                }
                if let doc = StatementPDFParser.parse(
                    lines: lines,
                    pageTexts: pageTexts
                ) {
                    try await prepareDraft(with: doc)
                    if doc.validation.status == .failed {
                        phase = .needsAI(
                            reason: doc.validation.issues.joined(separator: "\n"),
                            hasTextLayer: true
                        )
                    } else {
                        phase = .reviewing
                    }
                } else {
                    phase = .needsAI(
                        reason: String(localized: "statement.error.noTransactionsFound"),
                        hasTextLayer: true
                    )
                }
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            phase = .picking
        }
    }

    private func runAIExtraction() async {
        guard let provider = availableAIProvider, let url = selectedURL else { return }
        phase = .readingAI
        do {
            let client = try llmSettings.makeClient(for: .statementReconcile, provider: provider)
            let provided: AIProvided
            var skippedImagePages = 0
            if hasTextLayer {
                provided = AIProvided(statementPageTexts: cachedPageTexts)
            } else {
                let rendered = try await StatementPDFParser.renderPages(url: url, password: password.isEmpty ? nil : password)
                skippedImagePages = max(0, rendered.totalPages - rendered.images.count)
                provided = AIProvided(statementImages: rendered.images)
            }
            try Task.checkCancellation()
            let context = AIContext(
                access: llmSettings.access(for: .statementReconcile, provider: provider),
                provided: provided,
                budget: budgetStore
            )
            var readResult = try await StatementReader.read(context, with: client)
            if skippedImagePages > 0 {
                readResult.document.validation.issues.insert(
                    String(format: String(localized: "statement.issue.pagesSkipped"), Int64(skippedImagePages)),
                    at: 0
                )
            }
            try Task.checkCancellation()
            LLMUsageLog(feature: .statementReconcile, provider: provider)
                .record(readResult.usage, uses: readResult.pagesProcessed)
            try await prepareDraft(with: readResult.document)
            phase = .reviewing
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            phase = .needsAI(reason: error.localizedDescription, hasTextLayer: hasTextLayer)
        }
    }

    private func prepareDraft(with document: StatementDocument) async throws {
        let window = try await budgetStore.fetchStatementReconcileWindow(accountId: account.id, statement: document)
        currentClearedBalance = await budgetStore.clearedBalance(accountId: account.id, through: document.periodEnd) ?? 0
        var newDraft = StatementReconcileDraft(
            statement: document,
            existingTransactions: window.transactions,
            existingFinancialIds: window.financialIds
        )
        newDraft.rebuildMatches()
        draft = newDraft
    }

    private func refreshWindowAfterEdit() async {
        guard var current = draft, let window = try? await budgetStore.fetchStatementReconcileWindow(accountId: account.id, statement: current.statement) else { return }
        currentClearedBalance = await budgetStore.clearedBalance(accountId: account.id, through: current.statement.periodEnd) ?? currentClearedBalance
        current.existingTransactions = window.transactions
        current.existingFinancialIds = window.financialIds
        current.rebuildMatches()
        draft = current
    }

    private func commitDraft() async {
        guard let currentDraft = draft, !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        do {
            let result = try await budgetStore.applyStatementReconciliation(accountId: account.id, draft: currentDraft)
            applyResultSummary = String(
                format: String(localized: "statement.apply.summary"),
                Int64(result.updated),
                Int64(result.added),
                Int64(result.deleted)
            )
        } catch {
            errorMessage = error.localizedDescription
            // Some rows may be written already. Match them, so a second Apply
            // doesn't add them again.
            await refreshWindowAfterEdit()
        }
    }

    private func boolBinding(_ keyPath: WritableKeyPath<StatementReconcileDraft, Bool>) -> Binding<Bool> {
        Binding(
            get: { draft?[keyPath: keyPath] ?? false },
            set: { draft?[keyPath: keyPath] = $0 }
        )
    }

    private func toggleAdd(_ id: String) {
        guard let idx = draft?.missingInActuali.firstIndex(where: { $0.id == id }) else { return }
        draft?.missingInActuali[idx].shouldAdd.toggle()
    }

    private func toggleDelete(_ id: String) {
        guard let idx = draft?.missingOnStatement.firstIndex(where: { $0.id == id }) else { return }
        let current = draft?.missingOnStatement[idx].action ?? .keep
        draft?.missingOnStatement[idx].action = current == .delete ? .keep : .delete
    }

    private func toggleMatched(_ id: String) {
        guard let idx = draft?.matched.firstIndex(where: { $0.id == id }) else { return }
        draft?.matched[idx].isIncluded.toggle()
    }

    private func releaseFileAccess() {
        guard securityScoped, let url = selectedURL else { return }
        url.stopAccessingSecurityScopedResource()
        securityScoped = false
    }

    private func cleanupAndDismiss() {
        aiTask?.cancel()
        aiTask = nil
        parseTask?.cancel()
        parseTask = nil
        releaseFileAccess()
        password = ""
        dismiss()
    }
}
