import Combine
import Foundation
import os
import SwiftUI
import UIKit

private let logger = Logger(subsystem: "com.mfazz.Actuali", category: "BudgetStore")

/// Pure rules for transaction batch edits and selection totals.
enum TransactionBulkEdit {
    /// The selection's net amount in cents (outflows negative).
    nonisolated static func total(of transactions: [Transaction]) -> Int {
        transactions.reduce(0) { $0 + $1.amount }
    }

    /// Whether the selection's schedule action should unlink rather than link,
    /// as upstream's selection menu decides it.
    nonisolated static func allLinkedToSchedule(_ transactions: [Transaction]) -> Bool {
        !transactions.isEmpty && transactions.allSatisfy { $0.schedule != nil }
    }

    /// Whether two transactions can be merged, following Actual's rules:
    /// same account and amount, with transfers going to the same destination.
    nonisolated static func canMerge(_ a: Transaction, _ b: Transaction) -> Bool {
        guard a.id != b.id,
              a.accountId == b.accountId,
              a.amount == b.amount,
              a.parentId == nil, b.parentId == nil else {
            return false
        }

        let aIsTransfer = a.transferId != nil
        let bIsTransfer = b.transferId != nil
        guard (a.transferAcct != nil) == aIsTransfer,
              (b.transferAcct != nil) == bIsTransfer else {
            return false
        }
        if aIsTransfer || bIsTransfer {
            guard !a.isParent, !b.isParent else { return false }
        }
        if aIsTransfer, a.transferAcct == a.accountId {
            return false
        }
        if bIsTransfer, b.transferAcct == b.accountId {
            return false
        }
        guard aIsTransfer, bIsTransfer else {
            return true
        }
        return a.transferAcct == b.transferAcct && a.payeeId == b.payeeId
    }

    /// Whether two existing, unsplit ledger entries can be linked as a transfer.
    ///
    /// Only `transferId` marks a row as already linked, as in loot-core's
    /// `validForTransfer`: a rule can leave an imported row with a transfer
    /// payee and no partner. Split parents and children stay ineligible until
    /// the operation can handle their related rows as a unit.
    nonisolated static func canMakeTransfer(_ a: Transaction, _ b: Transaction) -> Bool {
        guard a.id != b.id,
              a.accountId != b.accountId,
              a.transferId == nil,
              b.transferId == nil,
              !a.isParent,
              !b.isParent,
              a.parentId == nil,
              b.parentId == nil,
              !a.tombstone,
              !b.tombstone else {
            return false
        }

        return a.amount.magnitude == b.amount.magnitude && (a.amount < 0) != (b.amount < 0)
    }

    /// Whether the selected rows require confirmation before a transfer link.
    nonisolated static func requiresReconciledConfirmation(_ transactions: [Transaction]) -> Bool {
        transactions.contains(where: \.reconciled)
    }

    /// A transfer can only be merged when its other leg is a live, reciprocal
    /// transaction in the destination account with the opposite amount.
    nonisolated static func isValidTransferPair(
        _ transfer: Transaction,
        _ partner: Transaction
    ) -> Bool {
        guard let partnerId = transfer.transferId,
              let destinationAccountId = transfer.transferAcct,
              let sourceAccountId = partner.transferAcct,
              destinationAccountId != transfer.accountId,
              transfer.payeeId != nil, partner.payeeId != nil else {
            return false
        }
        let oppositeAmounts = transfer.amount.magnitude == partner.amount.magnitude
            && ((transfer.amount < 0 && partner.amount > 0)
                || (transfer.amount > 0 && partner.amount < 0))
        return partnerId == partner.id
            && partner.transferId == transfer.id
            && partner.accountId == destinationAccountId
            && sourceAccountId == transfer.accountId
            && oppositeAmounts
            && !partner.isParent
    }

    /// Which of two mergeable transactions survives, per Actual's
    /// `determineKeepDrop`: the bank-imported one, then the one with an
    /// imported payee, then the earlier one (the second on a tie).
    nonisolated static func keepAndDrop(
        _ a: Transaction, _ b: Transaction, importedIds: Set<String>
    ) -> (keep: Transaction, drop: Transaction) {
        let aImported = importedIds.contains(a.id)
        let bImported = importedIds.contains(b.id)
        if bImported, !aImported {
            return (b, a)
        }
        if aImported, !bImported {
            return (a, b)
        }
        let aPayee = !(a.importedPayee ?? "").isEmpty
        let bPayee = !(b.importedPayee ?? "").isEmpty
        if bPayee, !aPayee {
            return (b, a)
        }
        if aPayee, !bPayee {
            return (a, b)
        }
        return a.date < b.date ? (a, b) : (b, a)
    }

    /// The kept transaction after absorbing what the dropped one has and it
    /// lacks (payee, category, notes), with cleared, reconciled and schedule
    /// carried over if either had them. A split parent keeps no category.
    nonisolated static func merged(keep: Transaction, drop: Transaction) -> Transaction {
        var result = keep
        if keep.payeeId == nil {
            result.payeeId = drop.payeeId
            result.payeeName = drop.payeeName
        }
        if (keep.notes ?? "").isEmpty {
            result.notes = drop.notes
        }
        if keep.categoryId == nil, !keep.isParent {
            result.categoryId = drop.categoryId
            result.categoryName = drop.categoryName
        }
        result.cleared = keep.cleared || drop.cleared
        result.reconciled = keep.reconciled || drop.reconciled
        result.schedule = keep.schedule ?? drop.schedule
        return result
    }

    /// `notes` with `#tag` appended, or nil when the note already carries
    /// the tag (compared case-insensitively, like Actual's tag filter). A
    /// purchase-details block stays intact, with the tag on the text above it.
    nonisolated static func notes(adding tag: String, to notes: String?) -> String? {
        let name = Tag.normalizeTagName(tag)
        guard Tag.isValidTagName(name) else { return nil }
        var parts = PurchaseNote(notes ?? "")
        if TagFilter.notesContainTag(parts.userText, tag: "#" + name, caseSensitive: false) {
            return nil
        }
        let existing = (parts.before ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        parts.before = existing.isEmpty ? "#" + name : existing + " #" + name
        return parts.notes
    }
}

/// Errors thrown by `BudgetStore` write operations.
enum BudgetStoreError: LocalizedError, Equatable {
    case syncNotConfigured
    case transferAccountsMatch
    case transferAmountNotPositive
    case transferPayeeMissing
    case invalidTransferSelection
    case reconciledTransferNeedsConfirmation
    case transferCategoriesMatch
    case transferAmountExceedsSource
    case invalidAmount
    case missingTransferDestination
    case payeeCreationFailed(String)
    case transferPartnerIsSplitChild
    case transferPartnerMissing
    case cannotConvertToTransfer
    case cannotConvertToSplit
    case splitNeedsTwoLines
    case splitAmountMismatch
    case invalidAccountName
    case accountCreationFailed(String)
    case invalidCategoryName
    case invalidCategoryGroupName
    case categoryCreationFailed(String)
    case categoryUpdateFailed(String)
    case categoryGroupCreationFailed(String)
    case categoryGroupUpdateFailed(String)
    case ruleNeedsCondition
    case ruleNeedsAction
    case ruleInvalidCondition(field: String, op: String)
    case ruleInvalidAction
    case ruleEmptyValue(field: String)
    case ruleInvalidPattern(pattern: String)
    case ruleOwnedBySchedule
    case ruleNotSerializable
    case bankSyncNotConfigured
    case bankSyncAccountNotLinked
    case invalidTagName
    case tagAlreadyExists
    case tagCreationFailed(String)
    case tagUpdateFailed(String)
    case loanAccountOnBudget

    var errorDescription: String? {
        message(locale: .autoupdatingCurrent)
    }

    func message(locale: Locale, bundle: Bundle = .main) -> String {
        switch self {
        case .syncNotConfigured:
            ReportStrings.text("error.syncNotConfigured", locale: locale, bundle: bundle)
        case .transferAccountsMatch:
            ReportStrings.text("error.transferAccountsMatch", locale: locale, bundle: bundle)
        case .transferAmountNotPositive:
            ReportStrings.text("error.transferAmountNotPositive", locale: locale, bundle: bundle)
        case .transferPayeeMissing:
            ReportStrings.text("error.transferPayeeMissing", locale: locale, bundle: bundle)
        case .invalidTransferSelection:
            ReportStrings.text("error.invalidTransferSelection", locale: locale, bundle: bundle)
        case .reconciledTransferNeedsConfirmation:
            ReportStrings.text("error.reconciledTransferNeedsConfirmation", locale: locale, bundle: bundle)
        case .transferCategoriesMatch:
            ReportStrings.text("error.transferCategoriesMatch", locale: locale, bundle: bundle)
        case .transferAmountExceedsSource:
            ReportStrings.text("error.transferAmountExceedsSource", locale: locale, bundle: bundle)
        case .invalidAmount:
            ReportStrings.text("error.invalidAmount", locale: locale, bundle: bundle)
        case .missingTransferDestination:
            ReportStrings.text("error.missingTransferDestination", locale: locale, bundle: bundle)
        case .payeeCreationFailed(let message):
            ReportStrings.format(
                "error.payeeCreationFailed %@", message, locale: locale, bundle: bundle
            )
        case .transferPartnerIsSplitChild:
            ReportStrings.text("error.transferPartnerIsSplitChild", locale: locale, bundle: bundle)
        case .transferPartnerMissing:
            ReportStrings.text("error.transferPartnerMissing", locale: locale, bundle: bundle)
        case .cannotConvertToTransfer:
            ReportStrings.text("error.cannotConvertToTransfer", locale: locale, bundle: bundle)
        case .cannotConvertToSplit:
            ReportStrings.text("error.cannotConvertToSplit", locale: locale, bundle: bundle)
        case .splitNeedsTwoLines:
            ReportStrings.text("error.splitNeedsTwoLines", locale: locale, bundle: bundle)
        case .splitAmountMismatch:
            ReportStrings.text("error.splitAmountMismatch", locale: locale, bundle: bundle)
        case .invalidAccountName:
            ReportStrings.text("error.invalidAccountName", locale: locale, bundle: bundle)
        case .accountCreationFailed(let message):
            ReportStrings.format(
                "error.accountCreationFailed %@", message, locale: locale, bundle: bundle
            )
        case .invalidCategoryName:
            ReportStrings.text("error.invalidCategoryName", locale: locale, bundle: bundle)
        case .invalidCategoryGroupName:
            ReportStrings.text("error.invalidCategoryGroupName", locale: locale, bundle: bundle)
        case .categoryCreationFailed(let message):
            ReportStrings.format(
                "error.categoryCreationFailed %@", message, locale: locale, bundle: bundle
            )
        case .categoryUpdateFailed(let message):
            ReportStrings.format(
                "error.categoryUpdateFailed %@", message, locale: locale, bundle: bundle
            )
        case .categoryGroupCreationFailed(let message):
            ReportStrings.format(
                "error.categoryGroupCreationFailed %@", message, locale: locale, bundle: bundle
            )
        case .categoryGroupUpdateFailed(let message):
            ReportStrings.format(
                "error.categoryGroupUpdateFailed %@", message, locale: locale, bundle: bundle
            )
        case .ruleNeedsCondition:
            ReportStrings.text("error.ruleNeedsCondition", locale: locale, bundle: bundle)
        case .ruleNeedsAction:
            ReportStrings.text("error.ruleNeedsAction", locale: locale, bundle: bundle)
        case .ruleInvalidCondition(let field, let op):
            ReportStrings.format(
                "error.ruleInvalidCondition %@ %@",
                RuleSchema.label(
                    op: op,
                    type: RuleSchema.fieldType(field),
                    locale: locale,
                    bundle: bundle
                ),
                RuleSchema.label(field: field, locale: locale, bundle: bundle),
                locale: locale,
                bundle: bundle
            )
        case .ruleInvalidAction:
            ReportStrings.text("error.ruleInvalidAction", locale: locale, bundle: bundle)
        case .ruleEmptyValue(let field):
            ReportStrings.format(
                "error.ruleEmptyValue %@",
                RuleSchema.sentenceCased(
                    RuleSchema.label(field: field, locale: locale, bundle: bundle),
                    locale: locale
                ),
                locale: locale,
                bundle: bundle
            )
        case .ruleInvalidPattern(let pattern):
            ReportStrings.format(
                "error.ruleInvalidPattern %@", pattern, locale: locale, bundle: bundle
            )
        case .ruleOwnedBySchedule:
            ReportStrings.text("error.ruleOwnedBySchedule", locale: locale, bundle: bundle)
        case .ruleNotSerializable:
            ReportStrings.text("error.ruleNotSerializable", locale: locale, bundle: bundle)
        case .bankSyncNotConfigured:
            ReportStrings.text("error.bankSyncNotConfigured", locale: locale, bundle: bundle)
        case .bankSyncAccountNotLinked:
            ReportStrings.text("error.bankSyncAccountNotLinked", locale: locale, bundle: bundle)
        case .loanAccountOnBudget:
            ReportStrings.text("error.loanAccountOnBudget", locale: locale, bundle: bundle)
        case .invalidTagName:
            ReportStrings.text("error.invalidTagName", locale: locale, bundle: bundle)
        case .tagAlreadyExists:
            ReportStrings.text("error.tagAlreadyExists", locale: locale, bundle: bundle)
        case .tagCreationFailed(let message):
            ReportStrings.format(
                "error.tagCreationFailed %@", message, locale: locale, bundle: bundle
            )
        case .tagUpdateFailed(let message):
            ReportStrings.format(
                "error.tagUpdateFailed %@", message, locale: locale, bundle: bundle
            )
        }
    }
}

/// A user-configured HTTP header applied to every request to the Actual
/// server. Used to authenticate through reverse proxies that guard the server
/// (e.g. Cloudflare Access service tokens: `CF-Access-Client-Id` /
/// `CF-Access-Client-Secret`). The `id` is UI-only and not persisted meaningfully.
struct CustomHeader: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String = ""
    var value: String = ""
}

@MainActor
final class BudgetStore: ObservableObject {
    private var categoryFundingTask: Task<Void, Never>?
    /// The latest icon push. Each push waits for the one before it, so they land in the order the user made them,
    /// and callers can wait for the row to be written (`deleteSchedule`).
    private(set) var iconPushTask: Task<Void, Never>?

    func enqueueCategoryFunding(
        savedTransactionId: String,
        defaults: UserDefaults
    ) {
        let previousTask = categoryFundingTask
        categoryFundingTask = Task { @MainActor [weak self] in
            _ = await previousTask?.result
            guard let self else { return }
            await CategoryFundingAutomation.process(
                savedTransactionId: savedTransactionId,
                using: self,
                defaults: defaults
            )
        }
    }

    // MARK: - Published State

    @Published var isLoading = false
    private(set) var isBudgetLoaded = false
    @Published var downloadingBudgetId: String?
    /// Global error alert (rendered in ContentView) for background/destructive operation failures (e.g. delete); form-local errors (e.g. saveTransaction validation) stay in the presenting view.
    @Published var error: String?

    @Published var serverURL: String = "" {
        didSet {
            UserDefaults.standard.set(serverURL, forKey: "serverURL")
            if Self.normalizedServerURL(oldValue) != Self.normalizedServerURL(serverURL) {
                availableLoginMethods = []
                ownerExists = true
            }
        }
    }

    @Published var fallbackServerURL: String = "" {
        didSet {
            UserDefaults.standard.set(fallbackServerURL, forKey: "fallbackServerURL")
        }
    }

    /// Extra HTTP headers the user wants stamped onto every server request
    /// (e.g. Cloudflare Access service-token headers). Persisted in the Keychain
    /// because values may be secrets. Assigning re-persists and pushes the live
    /// set to the network client.
    @Published var customHeaders: [CustomHeader] = [] {
        didSet {
            persistCustomHeaders()
            applyCustomHeadersToClient()
        }
    }

    @Published private(set) var clientCertificate: ClientCertificate?

    @Published var isConnected = false

    /// Login methods advertised by the configured server (populated by
    /// `checkLoginMethods()`). Empty until the server has been probed.
    @Published var availableLoginMethods: [LoginMethod] = []

    /// Whether the server already has an account owner. When false, the first
    /// OpenID sign-in must supply the server password (see `requiresServerPassword`).
    @Published var ownerExists = true

    /// Whether the configured server has a password method at all (active or not).
    var supportsPasswordLogin: Bool {
        availableLoginMethods.contains { $0.method == "password" }
    }

    /// Whether password is the *active* login method — i.e. tapping Connect
    /// should perform a direct password login.
    var passwordLoginActive: Bool {
        availableLoginMethods.contains { $0.method == "password" && $0.isActive }
    }

    /// Whether the Connect button has anything to do. Once the server is known
    /// to use password login, an empty password can only fail, so the button
    /// stays off instead of appearing to do nothing. Before the probe answers
    /// it stays available: tapping it is what discovers an OpenID-only server.
    func canConnect(password: String) -> Bool {
        !serverURL.isEmpty && !isLoading && !(passwordLoginActive && password.isEmpty)
    }

    /// Whether the configured server offers OpenID/OAuth login.
    var supportsOpenIDLogin: Bool {
        availableLoginMethods.contains { $0.method == "openid" }
    }

    /// Whether OpenID is how this server signs in, so its button should lead
    /// rather than a Connect that could only probe again.
    var signsInWithOpenID: Bool {
        supportsOpenIDLogin && !passwordLoginActive
    }

    /// Whether sign-in asks for a password: before the probe answers, when
    /// password login is active, or when the first OpenID sign-in needs the
    /// server password (no owner yet).
    var asksForPassword: Bool {
        availableLoginMethods.isEmpty || passwordLoginActive || requiresServerPassword
    }

    /// The password field's label. A first OpenID sign-in asks for the
    /// server's password, which isn't the one used afterwards.
    var passwordFieldLabel: String {
        requiresServerPassword && !passwordLoginActive
            ? String(localized: "Server password (first sign-in)")
            : String(localized: "Password")
    }

    /// Custom headers that are actually sent: a row without a name is not.
    var configuredCustomHeaderCount: Int {
        customHeaders.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    /// Whether the first OpenID sign-in must include the server password: the
    /// server still has a password fallback and no owner has been created yet.
    /// Mirrors the official web client's "Enter server password" prompt.
    var requiresServerPassword: Bool {
        supportsOpenIDLogin && supportsPasswordLogin && !ownerExists
    }

    @Published private(set) var currentLocalBudget: BudgetMetadata?

    @Published var currentBudgetId: String? {
        didSet {
            UserDefaults.standard.set(currentBudgetId, forKey: "currentBudgetId")
            // Outside the change check: re-downloading the open budget keeps
            // its id but rewrites its metadata.
            refreshCurrentLocalBudget()
            if currentBudgetId != oldValue {
                dismissTransactionImpactCues()
                budgetType = .envelope
                creditCardConfigs = [:]
                loanConfigs = [:]
                depositConfigs = [:]
                cardAccountMappings = [:]
                monthStartRule = .load(for: currentBudgetId)
                budgetMonths = .calendar
                loadBudgetSettings()
                excludedFromSpentCategoryIds = Self.loadExcludedFromSpentCategoryIds(for: currentBudgetId)
                // Read before either write: both didSets save under the new id.
                let matched = Self.loadMatchedTransactionIds(for: currentBudgetId)
                unreviewedTransactions = Self.loadUnreviewedTransactions(for: currentBudgetId)
                matchedTransactionIds = matched.intersection(unreviewedTransactions.keys)
                stagedBankTransactions = Self.loadStagedBankTransactions(for: currentBudgetId)
                rejectedBankImportIds = Self.loadRejectedBankImportIds(for: currentBudgetId)
            }
        }
    }

    @Published var remoteBudgets: [RemoteBudget] = []
    @Published var accounts: [Account] = []
    @Published var accountGroups: [AccountGroup] = []
    @Published var transactions: [Transaction] = []
    /// How many transactions still need a category (drives the Budget tab
    /// link to UncategorizedTransactionsView, and the opt-in app icon badge).
    @Published var uncategorizedCount: Int = 0 {
        didSet {
            // No oldValue guard: each launch starts at 0, so a load that reads
            // 0 must still clear a badge iOS kept from the last session.
            // Chained so writes land in order; the system call runs off-actor.
            let count = uncategorizedCount
            badgeWrite = Task { [previous = badgeWrite] in
                await previous?.value
                await AppIconBadge.update(count: count)
            }
        }
    }

    /// Tail of the badge-write chain; awaited by syncInBackground and tests.
    private(set) var badgeWrite: Task<Void, Never>?

    @Published var categoryGroups: [CategoryGroup] = []
    @Published var payees: [Payee] = []
    @Published var tags: [Tag] = [] {
        didSet {
            tagsByName = Dictionary(tags.map { ($0.tag.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private(set) var tagsByName: [String: Tag] = [:]
    @Published var tagSummaries: [TagSummary] = []
    @Published var schedules: [ScheduleSummary] = []
    @Published private(set) var schedulesLoaded = false
    @Published private(set) var scheduleLoadError: String?
    @Published var upcomingScheduledTransactionLength: String?
    @Published var scheduleStatuses: [String: ScheduleStatus] = [:]
    @Published var schedulePaymentDates: [String: Set<DayDate>] = [:]
    /// Statement dues (statement balance, payments since closing, remaining due) for active credit card accounts.
    @Published var creditCardStatementDues: [String: [CreditCardCycle.StatementDue]] = [:]
    @Published var currentBudgetMonth: BudgetMonth?
    @Published private(set) var budgetType: BudgetType = .envelope

    @Published var monthStartRule = MonthStartRule.calendarMonth {
        didSet {
            guard let budgetID = currentBudgetId else { return }
            monthStartRule.save(for: budgetID)
        }
    }

    /// The days each budget month covers, read from the budget with every load and refresh.
    @Published private(set) var budgetMonths = BudgetMonths.calendar

    /// Categories left out of the Spent (and so Saved/Net) summaries on the
    /// Budget and Accounts tabs. This
    /// is intentionally local to the device and budget: it is a presentation
    /// preference, not a change to Actual's synced budget data.
    @Published var excludedFromSpentCategoryIds: Set<String> = [] {
        didSet {
            guard let budgetId = currentBudgetId else { return }
            let key = Self.excludedFromSpentDefaultsKey(for: budgetId)
            UserDefaults.standard.set(Array(excludedFromSpentCategoryIds), forKey: key)
        }
    }

    /// Transactions this device's bank sync imported that haven't been
    /// looked at yet, as transaction id → account id. What another device
    /// synced in is left out: its owner already saw it there. Local to
    /// the device and budget, like the notification watermark: what this
    /// phone has shown its owner is not budget data.
    // ponytail: ids are only checked against the database when the New
    // Transactions list loads, so a transaction deleted before then stays
    // counted until that list is opened. Prune on refresh if that ever shows.
    // ponytail: marks are kept until cleared on purpose, so nothing bounds
    // them for someone who never reviews. Each change rewrites the whole
    // dictionary to UserDefaults and each account row scans it for its
    // count: fine for hundreds, not for tens of thousands. If it shows,
    // age out the oldest marks past a cap.
    @Published private(set) var unreviewedTransactions: [String: String] = [:] {
        didSet {
            guard let budgetId = currentBudgetId else { return }
            UserDefaults.standard.set(unreviewedTransactions, forKey: Self.unreviewedDefaultsKey(for: budgetId))
            // A mark that is gone takes its "matched" note with it.
            if !matchedTransactionIds.isSubset(of: unreviewedTransactions.keys) {
                matchedTransactionIds.formIntersection(unreviewedTransactions.keys)
            }
        }
    }

    /// Which of `unreviewedTransactions` the bank sync didn't create but
    /// matched: a transaction the budget already had, updated from the
    /// download. Shown apart so a match is never silent.
    @Published private(set) var matchedTransactionIds: Set<String> = [] {
        didSet {
            guard let budgetId = currentBudgetId, matchedTransactionIds != oldValue else { return }
            UserDefaults.standard.set(matchedTransactionIds.sorted(), forKey: Self.matchedDefaultsKey(for: budgetId))
        }
    }

    /// Whether a bank sync holds new transactions for approval instead of
    /// importing them. How this device's owner likes to work, not budget
    /// data, so it stays in UserDefaults.
    @Published var stagesBankImports = UserDefaults.standard.bool(forKey: "bankSyncStagesImports") {
        didSet { UserDefaults.standard.set(stagesBankImports, forKey: "bankSyncStagesImports") }
    }

    /// Downloaded transactions waiting for approval. Local to the device and
    /// budget: nothing here is in the budget until it is approved.
    @Published private(set) var stagedBankTransactions: [StagedBankTransaction] = [] {
        didSet {
            guard let budgetId = currentBudgetId, stagedBankTransactions != oldValue else { return }
            UserDefaults.standard.set(
                try? JSONEncoder().encode(stagedBankTransactions),
                forKey: Self.stagedBankDefaultsKey(for: budgetId)
            )
        }
    }

    /// Provider ids turned down in the queue, by account, so the next
    /// download doesn't offer them again.
    private var rejectedBankImportIds: [String: Set<String>] = [:] {
        didSet {
            guard let budgetId = currentBudgetId, rejectedBankImportIds != oldValue else { return }
            UserDefaults.standard.set(
                rejectedBankImportIds.mapValues { $0.sorted() },
                forKey: Self.rejectedBankDefaultsKey(for: budgetId)
            )
        }
    }

    /// Accounts wired up to a bank feed, refreshed alongside the rest of the
    /// budget so the accounts tab knows which rows can be synced.
    @Published private(set) var bankSyncAccounts: [BankSyncAccount] = []
    private var bankSyncLoadGeneration = 0
    /// Whether this device has claimed a SimpleFIN access key.
    @Published private(set) var isSimpleFINConfigured = SimpleFINCredentials.isConfigured
    /// The accounts a running bank sync is working on; empty when none is.
    /// The UI shows their progress, a second sync won't start on top of the
    /// first, and a budget change waits for this to empty.
    @Published private(set) var bankSyncingAccountIds: Set<String> = [] {
        didSet {
            guard bankSyncingAccountIds.isEmpty else { return }
            let waiters = bankSyncEndWaiters
            bankSyncEndWaiters = []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    var isBankSyncing: Bool {
        !bankSyncingAccountIds.isEmpty
    }

    /// Whether the open budget has finished loading, which a bank sync needs:
    /// a run reads the open budget throughout, and must only ever see the one
    /// it started in. Every budget change first releases the old budget,
    /// which clears `loadedBudgetId`, so this stays false until the next one
    /// has loaded, or after a load that failed. Not `isBudgetLoaded`, which
    /// turns true once the budget shows, before its sync client is set up.
    /// Both ids are nil only while no budget is open, and there a run stops
    /// at the missing database.
    private var isOpenBudgetLoaded: Bool {
        loadedBudgetId == currentBudgetId
    }

    /// A visible budget whose sync client failed to configure must report
    /// the failure on manual actions, while a switch stays quiet.
    private var bankSyncSetupFailed = false

    private var bankSyncEndWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelBankSyncDownload: (() -> Void)?

    /// Releasing a budget, once it has cleared `loadedBudgetId`, ends the
    /// running bank sync before the budget closes or changes. A bank's
    /// download is cancelled, since it can take a minute; Wallet's is local,
    /// and an import is quick, so both land in the budget they started in.
    /// Not cancellable itself: the change must not go ahead of the run.
    private func endRunningBankSync() async {
        guard isBankSyncing else { return }
        cancelBankSyncDownload?()
        await withCheckedContinuation { bankSyncEndWaiters.append($0) }
    }

    /// One of a run's downloads, which a budget change cancels. Whatever
    /// comes back once a change is under way is dropped: that budget's next
    /// sync brings it.
    private func bankSyncDownload<Value: Sendable>(
        _ download: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        guard isOpenBudgetLoaded else { throw CancellationError() }
        let task = Task { try await download() }
        cancelBankSyncDownload = { task.cancel() }
        defer { cancelBankSyncDownload = nil }
        let result = await task.result
        guard isOpenBudgetLoaded else { throw CancellationError() }
        return try result.get()
    }

    #if DEBUG
    var bankSyncBeforeMaterializationHook: (() -> Void)?
    #endif

    /// The current calendar month's budget, tracked separately from
    /// `currentBudgetMonth` (which follows whatever month BudgetView is
    /// browsing) so the widget never publishes historical balances.
    var widgetBudgetMonth: BudgetMonth?
    /// widgetBudgetMonth's comparison figures — see monthToDateSpending.
    var widgetMonthToDateSpending: MonthToDateSpending?

    /// Where publishWidgetSnapshot() writes; injectable for tests. nil when
    /// the build's provisioning lacks the app group.
    var widgetSnapshotStore: WidgetSnapshotStore? = .standard()
    var lastWidgetSnapshot: (url: URL, snapshot: WidgetSnapshot)?
    var isPublishingReload = false
    private let creditCardDueNotifier = CreditCardDueNotifier()

    /// Bumped every time the published data snapshot above is republished
    /// (budget load, local mutation, sync). Views that cache their own
    /// fetches (transaction pagers, report widgets) key reloads on this so
    /// changes made elsewhere in the app reach them without a pull-down.
    @Published private(set) var dataVersion = 0
    /// Only views displaying sync status observe this object; status changes
    /// must not invalidate every view observing the budget data.
    let syncStatus = SyncStatus()

    /// True from the moment a budget is opened until its first sync attempt
    /// finishes. Everything on screen until then comes from the downloaded
    /// server snapshot (or the local copy the last launch left behind), which
    /// can trail the server by hours or days — the UI says so rather than
    /// presenting those figures as final (GH #126).
    @Published private(set) var isInitialSyncing = false

    /// Whether we may WRITE payee_locations CRDT messages (server >= 26.4.0,
    /// probed via `GET /info` after each budget load). Persisted per server
    /// URL so offline launches keep the last known answer.
    @Published private(set) var payeeLocationWritesEnabled = false

    /// Whether we may WRITE account_groups / accounts.account_group_id CRDT
    /// messages (server >= 26.9.0). Probed and persisted like
    /// `payeeLocationWritesEnabled`.
    @Published private(set) var accountGroupWritesEnabled = false

    /// Whether the rule editor offers the conditions added in Actual 27.1.0.
    /// Probed and persisted like `payeeLocationWritesEnabled`.
    @Published private(set) var actual271ConditionsEnabled = false

    /// Demo data has no server that could fail to understand them.
    var offersActual271Conditions: Bool {
        actual271ConditionsEnabled || currentBudgetId == DemoDataSeeder.budgetId
    }

    /// Demo data is local-only, so its reorder controls persist directly to SQLite
    /// instead of going through the server-gated CRDT write path.
    var canReorderAccountGroups: Bool {
        accountGroupWritesEnabled || currentBudgetId == DemoDataSeeder.budgetId
    }

    /// Synced credit card configurations loaded from the preferences table (accountId -> CreditCardConfig).
    @Published var creditCardConfigs: [String: CreditCardConfig] = [:]

    /// Synced loan configurations loaded from the preferences table (accountId -> LoanConfig).
    @Published var loanConfigs: [String: LoanConfig] = [:]
    /// Synced deposit configurations loaded from the preferences table (accountId -> DepositConfig).
    @Published var depositConfigs: [String: DepositConfig] = [:]
    /// Synced card-to-account mappings loaded from the preferences table (keyword -> accountId).
    @Published var cardAccountMappings: [String: String] = [:]

    /// Currency code for formatting (e.g., "USD", "EUR", "GBP")
    /// Persisted to UserDefaults, defaults to "USD"
    @Published var currencyCode: String = "USD" {
        didSet {
            guard oldValue != currencyCode else { return }
            UserDefaults.standard.set(currencyCode, forKey: "currencyCode")
            publishWidgetSnapshot()
        }
    }

    /// Number formatting follows Actual's synced `numberFormat` preference.
    /// It deliberately has no UserDefaults fallback: the budget's synced
    /// preference is the source of truth, with `.commaDot` as the Actual default.
    @Published var numberFormat: ActualNumberFormat = .commaDot {
        didSet {
            guard oldValue != numberFormat else { return }
            publishWidgetSnapshot()
        }
    }

    private static func currencyCodeCacheKey(for budgetId: String) -> String {
        "currencyCode.\(budgetId)"
    }

    private func cachedCurrencyCode(for budgetId: String) -> String? {
        UserDefaults.standard.string(forKey: Self.currencyCodeCacheKey(for: budgetId))
    }

    /// Failure notifications can precede loading the selected budget.
    func cachedDisplayPreferences(
        for budgetId: String
    ) async -> (currencyCode: String, numberFormat: ActualNumberFormat) {
        if budgetId == loadedBudgetId {
            return (currencyCode, numberFormat)
        }
        let cachedCurrency = cachedCurrencyCode(for: budgetId) ?? "USD"
        guard fileManager.budgetExists(budgetId) else {
            return (cachedCurrency, .commaDot)
        }
        do {
            let db = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            let code = try await db.fetchCurrencyCode() ?? cachedCurrency
            let format = try await db.fetchPreference(id: "numberFormat")
            return (code, format.flatMap(ActualNumberFormat.init(rawValue:)) ?? .commaDot)
        } catch {
            return (cachedCurrency, .commaDot)
        }
    }

    private func cacheCurrencyCode(_ code: String, for budgetId: String) {
        // Keep an explicit empty value too: it is Actual's meaningful "None"
        // preference, distinct from a budget we have never cached.
        UserDefaults.standard.set(code, forKey: Self.currencyCodeCacheKey(for: budgetId))
    }

    private func forgetCachedCurrencyCode(for budgetId: String) {
        UserDefaults.standard.removeObject(forKey: Self.currencyCodeCacheKey(for: budgetId))
    }

    /// User-initiated currency changes (the Settings picker) go through
    /// here, not a direct `currencyCode = ...` assignment: it also persists
    /// the choice into the budget's own `preferences` table via sync, so it
    /// survives a relaunch instead of being silently overwritten by whatever
    /// value the DB load path finds there (GH #59). Every DB load already
    /// assigns `currencyCode` directly (bypassing this method), which is
    /// exactly what keeps this from looping back on itself.
    func setCurrencyCode(_ code: String) async {
        currencyCode = code
        if let currentBudgetId {
            cacheCurrencyCode(code, for: currentBudgetId)
        }
        guard let syncClient else { return }
        do {
            try await syncClient.updateCurrencyCode(code)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Targets belong to the budget, not a particular month. Reuse the schedules
    /// already loaded for this snapshot, including when the user browses months.
    @Published private var goalProgressTargets: [String: GoalProgressTarget] = [:]

    func categoryForProgress(_ category: CategoryBudget) -> CategoryBudget {
        var row = category
        row.goalTarget = goalTemplatesEnabled
            ? goalProgressTargets[row.categoryId] ?? GoalProgressTarget(mode: .undecided, balanceGoal: nil)
            : nil
        return row
    }

    private func refreshGoalProgress() async {
        guard goalTemplatesEnabled, let database else { return }
        let version = dataVersion
        let targets = await Self.goalTargets(database: database, schedules: schedules)
        guard self.database === database, goalTemplatesEnabled, dataVersion == version,
              targets != goalProgressTargets else { return }
        goalProgressTargets = targets
        publishWidgetSnapshot()
    }

    private static func goalTargets(database: BudgetDatabase, schedules: [ScheduleSummary]) async -> [String: GoalProgressTarget] {
        guard let rows = try? await database.fetchGoalTemplateCategories() else { return [:] }
        func scheduleAmount(_ template: GoalTemplate) -> Int {
            let schedule = if let id = template.scheduleId {
                schedules.first { $0.id == id }
            } else if let name = template.name?.trimmingCharacters(in: .whitespaces) {
                schedules.first { $0.name?.trimmingCharacters(in: .whitespaces) == name }
            } else {
                nil as ScheduleSummary?
            }
            guard let schedule, !schedule.completed else { return 0 }
            return abs(GoalTemplateSchedules.scheduleAmount(schedule.amount, template: template))
        }
        var targets: [String: GoalProgressTarget] = [:]
        for row in rows where !row.isIncome {
            let templates = row.templates
            if !templates.isEmpty {
                targets[row.id] = GoalProgressTarget(templates: templates, scheduleAmount: scheduleAmount)
            }
        }
        return targets
    }

    nonisolated static func targetSymbol(_ kind: GoalTemplate.Kind) -> String {
        switch kind {
        case .periodic, .simple: "repeat"
        case .schedule: "calendar"
        case .by, .spend: "calendar.badge.clock"
        case .percentage: "percent"
        case .average, .copy: "clock.arrow.circlepath"
        case .refill: "arrow.counterclockwise"
        case .remainder: "banknote"
        case .limit: "arrow.up.to.line"
        case .goal, .error: "target"
        }
    }

    /// User-initiated budget type changes use Actual's synced `budgetType`
    /// preference. Refreshing the local budget after the write switches reads
    /// between `zero_budgets` and `reflect_budgets` immediately.
    func setBudgetType(_ type: BudgetType) async {
        guard let budgetId = currentBudgetId, let database, let syncClient, type != budgetType else { return }

        let previous = budgetType
        budgetType = type
        do {
            try await syncClient.setPreference(key: "budgetType", value: type.rawValue)
            guard currentBudgetId == budgetId, self.database === database else { return }
            await refreshDataOnly()
        } catch {
            guard currentBudgetId == budgetId, self.database === database else { return }
            budgetType = previous
            // The preference and CRDT message can commit before saving the
            // sync clock fails. Re-read the database instead of assuming rollback.
            await refreshDataOnly()
            guard currentBudgetId == budgetId, self.database === database else { return }
            self.error = error.localizedDescription
        }
    }

    /// User-initiated number formatting changes use the same generic synced
    /// preference path as other Actual preferences. No local persistence is
    /// needed because the budget database is authoritative.
    func setNumberFormat(_ format: ActualNumberFormat) async {
        numberFormat = format
        guard let syncClient else { return }
        do {
            try await syncClient.setPreference(key: "numberFormat", value: format.rawValue)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Show just the narrow currency symbol ("$" instead of "NZ$"/"US$"),
    /// for users who find the disambiguation prefix noisy (GH #83).
    /// Persisted to UserDefaults, defaults to off (standard symbols).
    @Published var useNarrowCurrencySymbol: Bool = false {
        didSet {
            UserDefaults.standard.set(useNarrowCurrencySymbol, forKey: "useNarrowCurrencySymbol")
            publishWidgetSnapshot()
        }
    }

    /// User-selected appearance (system / light / dark). Persisted to UserDefaults.
    @Published var appearanceMode: AppearanceMode = .system {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "appearanceMode")
        }
    }

    /// The Catppuccin accent chosen in Display settings; nil keeps the app's
    /// purple. Persisted to UserDefaults.
    @Published var accent: CatppuccinAccent? {
        didSet {
            if let accent {
                UserDefaults.standard.set(accent.rawValue, forKey: CatppuccinAccent.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CatppuccinAccent.defaultsKey)
            }
        }
    }

    /// Tab the app opens on at launch. Persisted to UserDefaults, defaults to
    /// Accounts. Read at launch via AppTab.persistedStart, so changes apply on
    /// the next launch.
    @Published var startTab: AppTab = .accounts {
        didSet {
            UserDefaults.standard.set(startTab.rawValue, forKey: AppTab.startKey)
        }
    }

    /// The pages in the tab bar, in order, without More. Persisted to UserDefaults.
    @Published var tabBar: [AppTab] = AppTab.defaultBar {
        didSet {
            UserDefaults.standard.set(tabBar.map(\.rawValue).joined(separator: ","), forKey: AppTab.barKey)
        }
    }

    /// How the Budget tab lays out its summary and category rows
    /// (actios-96wa). Persisted to UserDefaults; defaults to the clean
    /// card look from the App Store screenshots.
    @Published var budgetDisplayStyle: BudgetDisplayStyle = .clean {
        didSet {
            UserDefaults.standard.set(
                budgetDisplayStyle.rawValue,
                forKey: "budgetDisplayStyle"
            )
        }
    }

    /// Whether the Clean Budget view style shows its pinned monthly summary.
    /// Defaults on.
    @Published var showCleanBudgetOverview: Bool = true {
        didSet {
            UserDefaults.standard.set(
                showCleanBudgetOverview,
                forKey: "showCleanBudgetOverview"
            )
        }
    }

    /// Whether the Compact Budget view style shows its pinned monthly overview.
    /// This is independent of the Clean summary and defaults on.
    @Published var showCompactBudgetOverview: Bool = true {
        didSet {
            UserDefaults.standard.set(
                showCompactBudgetOverview,
                forKey: "showCompactBudgetOverview"
            )
        }
    }

    /// Whether the Budget tab shows budgeted amounts (row captions/columns,
    /// group totals, summary). Display-only, for people who use Actual to
    /// track spending rather than to budget (GH #562). Defaults on.
    @Published var showBudgetedAmounts: Bool = true {
        didSet {
            UserDefaults.standard.set(showBudgetedAmounts, forKey: "showBudgetedAmounts")
        }
    }

    /// Default for `showCompactSpentColumn` (GH #452), shared by the
    /// property declaration and the init's persisted-restore path so the
    /// two can't drift.
    static let defaultShowCompactSpentColumn = true

    /// Whether the Compact Budget view style includes the Spent column.
    /// Defaults on (GH #452); the narrower two-amount layout is opt-out.
    @Published var showCompactSpentColumn: Bool = BudgetStore.defaultShowCompactSpentColumn {
        didSet {
            UserDefaults.standard.set(
                showCompactSpentColumn,
                forKey: "showCompactSpentColumn"
            )
        }
    }

    /// How transaction lists are presented (flat list vs grouped by date).
    /// Persisted to UserDefaults, defaults to flat list.
    @Published var transactionDisplayMode: TransactionDisplayMode = .flat {
        didSet {
            UserDefaults.standard.set(transactionDisplayMode.rawValue, forKey: TransactionDisplayMode.defaultsKey)
        }
    }

    /// What tapping a row in the Uncategorized list opens.
    /// Persisted to UserDefaults, defaults to the category picker.
    @Published var uncategorizedTapAction: UncategorizedTapAction = .categoryPicker {
        didSet {
            UserDefaults.standard.set(uncategorizedTapAction.rawValue, forKey: UncategorizedTapAction.defaultsKey)
        }
    }

    /// Whether Budget rows show a spent-vs-available progress bar.
    /// Persisted per budget, defaults to on.
    @Published var showBudgetProgressBars: Bool = true {
        didSet {
            if showBudgetProgressBars != oldValue {
                saveBudgetSetting(showBudgetProgressBars, forKey: "showBudgetProgressBars")
            }
        }
    }

    /// Whether Budget progress bars are inverted so they start full and
    /// decrease as category spending is used up. Persisted to UserDefaults,
    /// defaults to off to preserve the existing progress-bar behavior.
    @Published var showInverseBudgetProgressBars: Bool = false {
        didSet {
            UserDefaults.standard.set(
                showInverseBudgetProgressBars,
                forKey: "showInverseBudgetProgressBars"
            )
            // The widgets' category bars run the same way as the Budget tab's.
            publishWidgetSnapshot()
        }
    }

    /// Whether individual Budget categories have their progress bar hidden.
    /// Device-local presentation preference; category IDs are stable within Actual.
    @Published private(set) var hiddenBudgetProgressCategoryIDs: Set<String> = [] {
        didSet {
            UserDefaults.standard.set(
                hiddenBudgetProgressCategoryIDs.sorted(),
                forKey: "hiddenBudgetProgressCategoryIDs"
            )
            // A bar hidden here is hidden on the widgets too.
            publishWidgetSnapshot()
        }
    }

    func setBudgetProgressBarHidden(_ hidden: Bool, for categoryId: String) {
        if hidden {
            hiddenBudgetProgressCategoryIDs.insert(categoryId)
        } else {
            hiddenBudgetProgressCategoryIDs.remove(categoryId)
        }
    }

    /// Whether the app draws `category`'s progress bar, in its row or its details.
    func showsProgressBar(for category: CategoryBudget) -> Bool {
        showBudgetProgressBars && category.showsProgressBar(hiding: hiddenBudgetProgressCategoryIDs)
    }

    private static func loadHiddenBudgetProgressCategoryIDs(from defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: "hiddenBudgetProgressCategoryIDs") ?? [])
    }

    /// Whether Budget rows show their compact category-status dot.
    /// Persisted to UserDefaults, defaults to on.
    @Published var showCategoryStatusDots: Bool = true {
        didSet {
            UserDefaults.standard.set(showCategoryStatusDots, forKey: "showCategoryStatusDots")
        }
    }

    /// Device-local presentation preferences, shared across budgets like the
    /// existing show/hide presentation toggles.
    private static let categoryStatusDotColorsDefaultsKey = "categoryStatusDotColors"

    private static func colorComponents(from data: Data) -> CategoryStatusDotColorComponents? {
        guard let components = try? JSONDecoder().decode(CategoryStatusDotColorComponents.self, from: data),
              components.isFinite else {
            return nil
        }
        return components
    }

    private static func loadCategoryStatusDotColors(from defaults: UserDefaults) -> [String: Data] {
        guard let stored = defaults.dictionary(
            forKey: categoryStatusDotColorsDefaultsKey
        ) as? [String: Data] else {
            return [:]
        }
        return stored.filter { entry in
            if colorComponents(from: entry.value) == nil {
                logger.debug("Ignored invalid persisted category status color for \(entry.key, privacy: .public)")
                return false
            }
            return true
        }
    }

    private func persistCategoryStatusDotColors() {
        if categoryStatusDotColors.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.categoryStatusDotColorsDefaultsKey)
        } else {
            UserDefaults.standard.set(
                categoryStatusDotColors,
                forKey: Self.categoryStatusDotColorsDefaultsKey
            )
        }
    }

    /// User-selected colors for category status dots and their progress bars.
    /// Unset states fall back to the status' existing system tint.
    @Published private var categoryStatusDotColors: [String: Data] = [:] {
        didSet {
            persistCategoryStatusDotColors()
            // The widgets draw the progress bars in these colors too. A
            // ColorPicker drag sets one on every tick, so they get a single
            // snapshot once it settles rather than a rebuild per tick.
            statusColorWidgetPublish?.cancel()
            statusColorWidgetPublish = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.publishWidgetSnapshot()
            }
        }
    }

    /// The pending widget publish after a status color change; tests await it.
    private(set) var statusColorWidgetPublish: Task<Void, Never>?

    func categoryStatusDotColor(for state: CategoryProgressState) -> Color {
        if categoryStatusDotColors[state.rawValue] == nil, accent != nil,
           let tint = CatppuccinAccent.statusTint(for: state) {
            return tint
        }
        let components = categoryStatusDotColors[state.rawValue].flatMap(Self.colorComponents(from:))
        if components == nil {
            logger.debug("Invalid persisted category status color for \(state.rawValue, privacy: .public)")
        }
        return state.color(custom: components)
    }

    /// The custom status colors, by CategoryProgressState raw value, for the
    /// widget snapshot; states the user hasn't changed are absent.
    var customCategoryStatusColors: [String: CategoryStatusDotColorComponents] {
        categoryStatusDotColors.compactMapValues(Self.colorComponents(from:))
    }

    func setCategoryStatusDotColor(_ color: Color, for state: CategoryProgressState) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              let data = try? JSONEncoder().encode(
                  CategoryStatusDotColorComponents(
                      red: Double(red),
                      green: Double(green),
                      blue: Double(blue),
                      alpha: Double(alpha)
                  )
              ) else {
            logger.warning("Unable to persist category status color for \(state.rawValue, privacy: .public)")
            return
        }
        categoryStatusDotColors[state.rawValue] = data
    }

    func hasCustomCategoryStatusDotColor(for state: CategoryProgressState) -> Bool {
        categoryStatusDotColors[state.rawValue] != nil
    }

    func resetCategoryStatusDotColor(for state: CategoryProgressState) {
        categoryStatusDotColors.removeValue(forKey: state.rawValue)
    }

    /// Whether Budget shows the status filter strip above the category list.
    /// Persisted to UserDefaults, defaults to on. It costs a row of vertical
    /// space on a phone, so a budget that never needs the filters can reclaim
    /// it — hiding the strip drops any active filter with it.
    @Published var showBudgetCheckInStrip: Bool = true {
        didSet {
            UserDefaults.standard.set(showBudgetCheckInStrip, forKey: "showBudgetCheckInStrip")
        }
    }

    /// Whether the Compact style's group headers total their columns.
    /// Persisted per budget, defaults to on. Groups with long names are
    /// the reason this is optional: the totals cost the name real width, and
    /// not every budget file makes the sums worth it.
    @Published var showGroupTotals: Bool = true {
        didSet {
            if showGroupTotals != oldValue {
                saveBudgetSetting(showGroupTotals, forKey: "showGroupTotals")
            }
        }
    }

    /// The cards of the balance impact popup, empty when it isn't showing.
    @Published var transactionImpactCues: [TransactionImpactCue] = []
    var impactDismissTask: Task<Void, Never>?

    /// Whether changing a transaction shows the balance impact popup.
    /// Persisted to UserDefaults, defaults to on.
    @Published var showTransactionImpactCue: Bool = true {
        didSet {
            UserDefaults.standard.set(showTransactionImpactCue, forKey: "showTransactionImpactCue")
            if !showTransactionImpactCue {
                dismissTransactionImpactCues()
            }
        }
    }

    /// Whether the Budget tab shows a badge with the overspent-category
    /// count (GH #68). Persisted to UserDefaults, defaults to on.
    @Published var showOverspentBadge: Bool = true {
        didSet {
            UserDefaults.standard.set(showOverspentBadge, forKey: "showOverspentBadge")
        }
    }

    @Published var showBalancePills: Bool = true {
        didSet {
            if showBalancePills != oldValue {
                saveBudgetSetting(showBalancePills, forKey: "showBalancePills")
            }
        }
    }

    @Published var showGoalIcons: Bool = true {
        didSet {
            if showGoalIcons != oldValue {
                saveBudgetSetting(showGoalIcons, forKey: "showGoalIcons")
            }
        }
    }

    /// Whether Accounts rows show the loan, credit card and deposit progress
    /// bar. Persisted to UserDefaults, defaults to on.
    @Published var showAccountProgressBars: Bool = true {
        didSet {
            UserDefaults.standard.set(showAccountProgressBars, forKey: "showAccountProgressBars")
        }
    }

    /// Whether the Budget tab leaves out the Income group. The summary card
    /// still shows income. Persisted per budget, defaults to off.
    @Published var hideIncomeGroup: Bool = false {
        didSet {
            if hideIncomeGroup != oldValue {
                saveBudgetSetting(hideIncomeGroup, forKey: "hideIncomeGroup")
            }
        }
    }

    /// Whether amount fields accept conventional decimal entry. Persisted
    /// per budget and defaults to the established calculator-style entry.
    @Published var conventionalAmountEntry: Bool = false {
        didSet {
            if conventionalAmountEntry != oldValue {
                saveBudgetSetting(conventionalAmountEntry, forKey: "conventionalAmountEntry")
            }
        }
    }

    /// Whether amount fields use the four-column calculator keypad instead
    /// of the compact decimal keypad. Persisted to UserDefaults, defaults off.
    @Published var useCalculatorKeypad = false {
        didSet {
            UserDefaults.standard.set(useCalculatorKeypad, forKey: "useCalculatorKeypad")
        }
    }

    /// Whether a new transaction with no chosen category takes the category of
    /// the payee's most recent transaction. Persisted to UserDefaults,
    /// defaults to on. Rules still run after the pick.
    @Published var suggestCategoryFromPayeeHistory: Bool = true {
        didSet {
            UserDefaults.standard.set(suggestCategoryFromPayeeHistory, forKey: "suggestCategoryFromPayeeHistory")
        }
    }

    /// Whether monetary values are obscured wherever the app displays them:
    /// account balances, the budget table, reports, and transaction lists.
    /// Screens where the user is actively working with an amount (entering a
    /// transaction, reconciling against the bank) intentionally stay visible.
    ///
    /// This is a device-level privacy preference, rather than budget data: a
    /// person may want to hide amounts before handing their phone to someone,
    /// regardless of which budget is currently open. It persists across
    /// relaunches and defaults to showing balances.
    @Published var hideBalances: Bool = false {
        didSet {
            UserDefaults.standard.set(hideBalances, forKey: "hideBalances")
            if hideBalances {
                dismissTransactionImpactCues()
            }
            publishWidgetSnapshot()
        }
    }

    /// Whether shaking the device toggles `hideBalances`.
    /// Persisted to UserDefaults, defaults to off (opt-in to avoid
    /// conflicting with Shake to Undo).
    @Published var shakeToHideBalances: Bool = false {
        didSet {
            UserDefaults.standard.set(shakeToHideBalances, forKey: "shakeToHideBalances")
        }
    }

    /// Changes only for enabled shake gestures, so view feedback is not
    /// coupled to every other way `hideBalances` can change.
    @Published private(set) var shakeFeedbackTrigger = false

    /// Whether displayed currency amounts omit their fractional digits.
    /// The underlying cent values remain unchanged; this is presentation only.
    @Published var hideDecimalPlaces: Bool = false {
        didSet {
            UserDefaults.standard.set(hideDecimalPlaces, forKey: "hideDecimalPlaces")
            publishWidgetSnapshot()
        }
    }

    /// Whether Budget hides categories with no budget left this month.
    /// Persisted to UserDefaults, defaults to off.
    @Published var hideZeroBudgetCategories: Bool = false {
        didSet {
            UserDefaults.standard.set(hideZeroBudgetCategories, forKey: "hideZeroBudgetCategories")
        }
    }

    /// Whether hidden categories and groups are included on the Budget tab.
    /// Persisted per budget so an item stays reachable until the user turns the
    /// view option off again.
    @Published var showHiddenCategories: Bool = false {
        didSet {
            if showHiddenCategories != oldValue {
                saveBudgetSetting(showHiddenCategories, forKey: "showHiddenCategories")
            }
        }
    }

    /// Whether an account's transactions show the balance after each one.
    /// Persisted per budget, defaults to on.
    @Published var showAccountRunningBalance: Bool = true {
        didSet {
            if showAccountRunningBalance != oldValue {
                saveBudgetSetting(showAccountRunningBalance, forKey: "showAccountRunningBalance")
            }
        }
    }

    /// The status preset selected by the transaction lists' chip strip
    /// (GH #439). Persisted so the choice survives a relaunch, and shared so
    /// the All Accounts list and every account list agree.
    @Published var transactionStatusFilter: TransactionStatusFilter = .all {
        didSet {
            UserDefaults.standard.set(
                transactionStatusFilter.rawValue,
                forKey: TransactionStatusFilter.defaultsKey
            )
        }
    }

    /// Whether the transaction lists show the status filter strip. Persisted
    /// to UserDefaults, defaults to on, like the Budget tab's check-in strip.
    /// Hiding the strip drops any active filter with it: a chip that isn't
    /// visible can't be tapped back to All.
    @Published var showTransactionStatusFilters: Bool = true {
        didSet {
            UserDefaults.standard.set(
                showTransactionStatusFilters,
                forKey: TransactionStatusFilter.stripVisibilityDefaultsKey
            )
            if !showTransactionStatusFilters {
                transactionStatusFilter = .all
            }
        }
    }

    /// Whether the Accounts list drops its Closed Accounts section, for
    /// budgets that have accumulated closed accounts over the years
    /// (GH #277). Persisted to UserDefaults, defaults to off.
    @Published var hideClosedAccounts: Bool = false {
        didSet {
            UserDefaults.standard.set(hideClosedAccounts, forKey: "hideClosedAccounts")
        }
    }

    /// Categories the Budget list should show. With the hide toggle on, only
    /// exactly-zero available drops out: overspent (negative) categories stay
    /// visible so problems that need fixing are never masked.
    func visibleCategoryBudgets(_ categories: [CategoryBudget], includeSpent: Bool = false) -> [CategoryBudget] {
        let visible = categories.filter { !$0.isEffectivelyHidden }
        let filtered = hideZeroBudgetCategories && !includeSpent
            ? visible.filter { $0.available != 0 }
            : visible
        return showHiddenCategories
            ? filtered + categories.filter(\.isEffectivelyHidden)
            : filtered
    }

    func isCategoryIncludedInSpent(_ categoryId: String) -> Bool {
        !excludedFromSpentCategoryIds.contains(categoryId)
    }

    func setCategoryIncludedInSpent(_ included: Bool, categoryId: String) {
        if included {
            excludedFromSpentCategoryIds.remove(categoryId)
        } else {
            excludedFromSpentCategoryIds.insert(categoryId)
        }
    }

    private static func excludedFromSpentDefaultsKey(for budgetId: String) -> String {
        "excludedFromSpentCategoryIds.\(budgetId)"
    }

    private static func loadExcludedFromSpentCategoryIds(for budgetId: String?) -> Set<String> {
        guard let budgetId,
              let values = UserDefaults.standard.array(forKey: excludedFromSpentDefaultsKey(for: budgetId)) as? [String]
        else { return [] }
        return Set(values)
    }

    private static func stagedBankDefaultsKey(for budgetId: String) -> String {
        "stagedBankTransactions.\(budgetId)"
    }

    private static func rejectedBankDefaultsKey(for budgetId: String) -> String {
        "rejectedBankImports.\(budgetId)"
    }

    private static func loadStagedBankTransactions(for budgetId: String?) -> [StagedBankTransaction] {
        guard let budgetId,
              let data = UserDefaults.standard.data(forKey: stagedBankDefaultsKey(for: budgetId)) else { return [] }
        return (try? JSONDecoder().decode([StagedBankTransaction].self, from: data)) ?? []
    }

    private static func loadRejectedBankImportIds(for budgetId: String?) -> [String: Set<String>] {
        guard let budgetId,
              let stored = UserDefaults.standard.dictionary(forKey: rejectedBankDefaultsKey(for: budgetId))
              as? [String: [String]] else { return [:] }
        return stored.mapValues(Set.init)
    }

    private static func matchedDefaultsKey(for budgetId: String) -> String {
        "matchedTransactions.\(budgetId)"
    }

    private static func loadMatchedTransactionIds(for budgetId: String?) -> Set<String> {
        guard let budgetId else { return [] }
        return Set(UserDefaults.standard.stringArray(forKey: matchedDefaultsKey(for: budgetId)) ?? [])
    }

    private static func unreviewedDefaultsKey(for budgetId: String) -> String {
        "unreviewedTransactions.\(budgetId)"
    }

    private static func loadUnreviewedTransactions(for budgetId: String?) -> [String: String] {
        guard let budgetId else { return [:] }
        return UserDefaults.standard.dictionary(forKey: unreviewedDefaultsKey(for: budgetId)) as? [String: String] ?? [:]
    }

    /// How many of an account's transactions are waiting to be looked at.
    func unreviewedCount(forAccountId accountId: String) -> Int {
        unreviewedTransactions.values.filter { $0 == accountId }.count
    }

    /// Split children are left out: the parent is the row the register shows.
    private func markUnreviewed(_ transactions: [Transaction]) {
        let fresh = transactions.filter { $0.parentId == nil }.map { ($0.id, $0.accountId) }
        guard !fresh.isEmpty else { return }
        unreviewedTransactions.merge(fresh) { _, new in new }
    }

    /// Transactions a sync matched and updated, as transaction id → account id.
    private func markMatched(_ matched: [String: String]) {
        guard !matched.isEmpty else { return }
        unreviewedTransactions.merge(matched) { _, new in new }
        matchedTransactionIds.formUnion(matched.keys)
    }

    /// Marks are only cleared on purpose, here or below: opening an account
    /// or closing Review doesn't mean every new transaction in it was seen.
    func markReviewed(_ transactionId: String) {
        guard unreviewedTransactions[transactionId] != nil else { return }
        unreviewedTransactions[transactionId] = nil
    }

    /// From the account's own screen, where only its transactions are in view.
    func markAccountReviewed(_ accountId: String) {
        guard unreviewedTransactions.values.contains(accountId) else { return }
        unreviewedTransactions = unreviewedTransactions.filter { $0.value != accountId }
    }

    func markAllReviewed() {
        guard !unreviewedTransactions.isEmpty else { return }
        unreviewedTransactions = [:]
    }

    /// The transactions still marked new, newest first. Marks whose
    /// transaction has since been deleted are dropped on the way.
    func fetchUnreviewedTransactions() async -> [Transaction] {
        let marked = unreviewedTransactions
        guard let database,
              let found = try? await database.fetchTransactions(ids: Array(marked.keys)) else { return [] }
        let live = Set(found.map(\.id))
        if live.count != marked.count {
            // Only what this call looked up: a mark made during the read stays.
            unreviewedTransactions = unreviewedTransactions.filter { marked[$0.key] == nil || live.contains($0.key) }
        }
        return found
    }

    /// Closed accounts the Accounts list should show — none when the hide
    /// toggle is on. A view filter only: the All Accounts total still counts
    /// closed accounts, so hiding them can't quietly change the net worth on
    /// screen.
    var visibleClosedAccounts: [Account] {
        hideClosedAccounts ? [] : accounts.filter(\.closed)
    }

    /// One consistent-width replacement keeps masked amounts visually stable
    /// while avoiding a numeric value in the UI. Bullets read as the familiar
    /// passcode-style "hidden" treatment while inheriting each label's font,
    /// size, and color.
    static let hiddenBalanceText = "\u{2022}\u{2022}\u{2022}\u{2022}"

    /// Formats a standard currency amount unless the privacy mask is enabled.
    func displayBalance(_ cents: Int) -> String {
        displayBalance(cents, locale: .autoupdatingCurrent)
    }

    func displayBalance(_ cents: Int, locale: Locale) -> String {
        guard !hideBalances else { return Self.hiddenBalanceText }
        return hideDecimalPlaces
            ? formatCurrencyWholeUnits(cents, locale: locale)
            : formatCurrency(cents, locale: locale)
    }

    /// Equivalent to `displayBalance(_:)` for reports that intentionally omit
    /// cents in their normal presentation.
    func displayBalanceWholeUnits(_ cents: Int) -> String {
        displayBalanceWholeUnits(cents, locale: .autoupdatingCurrent)
    }

    func displayBalanceWholeUnits(_ cents: Int, locale: Locale) -> String {
        hideBalances
            ? Self.hiddenBalanceText
            : formatCurrencyWholeUnits(cents, locale: locale)
    }

    /// The clean row's "Spent" caption, from the signed net activity
    /// (negative = spending). Spending keeps the familiar positive amount,
    /// but a net inflow keeps a leading "+" so a category that only received
    /// deposits can't masquerade as spending (GH #102).
    func displaySpentCaption(_ spentCents: Int) -> String {
        guard !hideBalances else { return Self.hiddenBalanceText }
        let magnitude = spentCents > 0 ? spentCents : -spentCents
        let text = hideDecimalPlaces
            ? formatCurrencyWholeUnits(magnitude)
            : formatCurrency(magnitude)
        return spentCents > 0
            ? "+\(text)"
            : text
    }

    /// Toggles `hideBalances` in response to a device shake gesture if enabled.
    func handleDeviceShake() {
        guard shakeToHideBalances else { return }
        hideBalances.toggle()
        shakeFeedbackTrigger.toggle()
    }

    /// Whether transaction saves record the payee's location (GH #24).
    /// Persisted to UserDefaults, defaults to on. Off silences every
    /// recording path, including Shortcuts automations.
    @Published var recordPayeeLocations: Bool = true {
        didSet {
            UserDefaults.standard.set(recordPayeeLocations, forKey: "recordPayeeLocations")
        }
    }

    /// Where Add Transaction defaults Save Location off (GH #845), so
    /// entries made at home don't pin home to the payee. Device-only
    /// UserDefaults, never synced and never a payee location.
    @Published var homeLocation: Coordinates? {
        didSet {
            if let homeLocation {
                UserDefaults.standard.set(
                    [homeLocation.latitude, homeLocation.longitude], forKey: "homeLocation"
                )
            } else {
                UserDefaults.standard.removeObject(forKey: "homeLocation")
            }
        }
    }

    /// Transient toast text ("Posted N scheduled transaction(s)", what a
    /// photo import saved), set through `showNotice` and cleared
    /// automatically a few seconds later. Nil = no toast.
    @Published var schedulePostNotice: String?

    /// Count the Budget tab badge displays: the current month's overspent
    /// categories, or 0 when the badge is turned off in Settings.
    var overspentBadgeCount: Int {
        showOverspentBadge ? (currentBudgetMonth?.overspentCount(hidingDecimalPlaces: hideDecimalPlaces) ?? 0) : 0
    }

    // MARK: - User Preferences (per-budget, stored in UserDefaults)

    var defaultAccountId: String? {
        get {
            guard let budgetId = currentBudgetId else { return nil }
            return UserDefaults.standard.string(forKey: "defaultAccountId_\(budgetId)")
        }
        set {
            guard let budgetId = currentBudgetId else { return }
            if let value = newValue {
                UserDefaults.standard.set(value, forKey: "defaultAccountId_\(budgetId)")
            } else {
                UserDefaults.standard.removeObject(forKey: "defaultAccountId_\(budgetId)")
            }
            objectWillChange.send()
        }
    }

    /// Dashboard page the Reports tab opens on (GH #223). nil means the first
    /// live page, matching the web app's ReportsDashboardRouter.
    var defaultDashboardPageId: String? {
        get {
            guard let budgetId = currentBudgetId else { return nil }
            return UserDefaults.standard.string(forKey: "defaultDashboardPageId_\(budgetId)")
        }
        set {
            guard let budgetId = currentBudgetId else { return }
            if let value = newValue {
                UserDefaults.standard.set(value, forKey: "defaultDashboardPageId_\(budgetId)")
            } else {
                UserDefaults.standard.removeObject(forKey: "defaultDashboardPageId_\(budgetId)")
            }
            objectWillChange.send()
        }
    }

    /// Budget month last viewed in this budget. This stays on the device, like
    /// the account and dashboard defaults above, rather than syncing as budget data.
    var lastViewedBudgetMonth: String? {
        get {
            guard let budgetId = currentBudgetId else { return nil }
            return UserDefaults.standard.string(forKey: "lastViewedBudgetMonth_\(budgetId)")
        }
        set {
            guard let budgetId = currentBudgetId else { return }
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: "lastViewedBudgetMonth_\(budgetId)")
            } else {
                UserDefaults.standard.removeObject(forKey: "lastViewedBudgetMonth_\(budgetId)")
            }
        }
    }

    /// Sets keywords for an account and removes requested keywords in one batch write.
    /// An empty account ID removes the keywords.
    func setCardAccountMappings(accountId: String?, keywords: [String], removingKeywords: [String] = []) async {
        var updated = cardAccountMappings
        for key in removingKeywords + keywords {
            updated.removeValue(forKey: key)
            updated.removeValue(forKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let accountId, !accountId.isEmpty {
            for raw in keywords {
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    updated[cleaned] = accountId
                }
            }
        }
        await persistCardAccountMappings(updated)
    }

    /// Removes multiple card-to-account mappings in a single batch write.
    func deleteCardAccountMappings(keywords: [String]) async {
        guard !keywords.isEmpty else { return }
        var updated = cardAccountMappings
        for keyword in keywords {
            updated.removeValue(forKey: keyword)
            updated.removeValue(forKey: keyword.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        await persistCardAccountMappings(updated)
    }

    /// Publishes `updated` first, then persists it. A failed write rolls the
    /// published value back and surfaces the error.
    private func persistCardAccountMappings(_ updated: [String: String]) async {
        guard currentBudgetId != nil, updated != cardAccountMappings else { return }
        let previous = cardAccountMappings
        cardAccountMappings = updated
        guard let syncClient else {
            cardAccountMappings = previous
            error = String(localized: "Card mappings need sync configured for this budget.")
            return
        }
        do {
            try await syncClient.setCardAccountMappings(updated, replacing: previous)
        } catch {
            if cardAccountMappings == updated {
                cardAccountMappings = previous
            }
            self.error = error.localizedDescription
        }
    }

    /// Mappings from accountId -> statement closing day (1...31).
    /// Persisted per budget in the preferences table. An account with a statement day
    /// configured is treated as a credit card with that billing cycle in Actuali.
    var creditCardStatementDays: [String: Int] {
        creditCardConfigs.mapValues(\.statementDay)
    }

    /// Mappings from accountId -> days between statement closing and payment due.
    /// A card missing an entry predates the setting and falls back to
    /// `CreditCardCycle.defaultDueOffsetDays`.
    var creditCardDueOffsets: [String: Int] {
        creditCardConfigs.mapValues(\.dueOffsetDays)
    }

    /// Mappings from accountId -> credit limit in cents (positive). Optional per
    /// card: without one there is no available-credit figure to show.
    var creditCardLimits: [String: Int] {
        creditCardConfigs.compactMapValues(\.limit)
    }

    /// Statement days whose account still exists and is open — what the Credit
    /// Cards screen lists and what the Settings badge counts. Closed and deleted
    /// accounts keep their stored config (reopening restores the cycle) but drop
    /// out of both, so the two can never disagree.
    var activeCreditCardStatementDays: [String: Int] {
        let openAccountIds = Set(accounts.filter { !$0.closed }.map(\.id))
        return creditCardStatementDays.filter { openAccountIds.contains($0.key) }
    }

    /// Writes a card's cycle config and persists it through SyncClient.
    /// A nil `statementDay` stops tracking the account and clears everything stored for it.
    func setCreditCard(
        accountId: String,
        statementDay: Int?,
        paymentDue: CreditCardCycle.PaymentDue = .daysAfter(CreditCardCycle.defaultDueOffsetDays),
        limit: Int?,
        annualFee: Int? = nil,
        annualFeeRenewalDate: Int? = nil,
        addToSchedules: Bool = false
    ) async {
        guard let budgetId = currentBudgetId else { return }
        let previous = creditCardConfigs[accountId]
        if previous?.annualFeeScheduleId != nil, let scheduleLoadError {
            error = scheduleLoadError
            return
        }
        let existing = schedules.first { $0.id == previous?.annualFeeScheduleId && $0.accountId == accountId }
        let config: CreditCardConfig? = statementDay.map {
            switch paymentDue {
            case .daysAfter(let days):
                return CreditCardConfig(
                    statementDay: $0,
                    dueOffsetDays: days,
                    dueDay: nil,
                    limit: limit,
                    annualFee: annualFee,
                    annualFeeRenewalDate: annualFeeRenewalDate
                )
            case .dayOfMonth(let day):
                // Older builds ignore `dueDay` and fall back to `dueOffsetDays`.
                // Store the real gap so they stay close to the correct date.
                let cycle = CreditCardCycle(statementDay: $0, paymentDue: .dayOfMonth(day))
                let statement = cycle.previousStatementDate()
                let offset = max(1, statement.days(until: cycle.dueDate(forStatement: statement)))
                return CreditCardConfig(
                    statementDay: $0,
                    dueOffsetDays: offset,
                    dueDay: day,
                    limit: limit,
                    annualFee: annualFee,
                    annualFeeRenewalDate: annualFeeRenewalDate
                )
            }
        }
        guard let syncClient else {
            error = String(localized: "Credit card settings need sync configured for this budget.")
            return
        }
        var fields: ScheduleFormFields?
        if addToSchedules, let fee = config?.annualFee, fee > 0,
           let renewalDate = config?.annualFeeRenewalDate,
           let anchor = DayDate(yyyymmdd: renewalDate) {
            let name = accounts.first { $0.id == accountId }?.name ?? String(localized: "Credit Card")
            // Actual before 27.1.0 skips Feb 29 in short years, so use February's last day. Changing this
            // shape would also reset the next date of existing fee schedules when the card is saved again.
            let recurrence = anchor.month == 2 && anchor.day == 29
                ? RecurConfig(frequency: .monthly, interval: 12, start: anchor, patterns: [.init(type: "day", value: -1)])
                : RecurConfig(frequency: .yearly, start: anchor)
            fields = ScheduleFormFields(
                name: existing?.name ?? String(format: String(localized: "%@ Annual Fee"), name),
                payeeId: existing?.payeeId,
                accountId: accountId,
                amount: .fixed(-fee),
                amountOp: .isExactly,
                date: .recurring(recurrence),
                postsTransaction: existing?.postsTransaction ?? true,
                customUpcomingLength: existing?.customUpcomingLength
            )
        }
        do {
            let saved = try await syncClient.saveCreditCard(
                accountId: accountId, config: config, existing: existing, fields: fields
            )
            guard currentBudgetId == budgetId, self.syncClient === syncClient else { return }
            creditCardConfigs[accountId] = saved
        } catch {
            self.error = error.localizedDescription
            return
        }
        if existing != nil || fields != nil {
            await refreshDataOnly()
        }
        await loadCreditCardStatementDues()
        await scheduleCreditCardDueNotifications()
    }

    /// Loans whose account still exists and is open — what the Loans screen
    /// lists. Closed and deleted accounts keep their stored config (reopening
    /// restores the loan) but drop out, mirroring `activeCreditCardStatementDays`.
    var activeLoanConfigs: [String: LoanConfig] {
        let openAccountIds = Set(accounts.filter { !$0.closed }.map(\.id))
        return loanConfigs.filter { openAccountIds.contains($0.key) }
    }

    /// The config to *display* for an account: nil unless it is a tracked loan
    /// whose account still exists and is open. Every surface hides a closed
    /// loan through this one predicate rather than each re-deciding, the same
    /// contract `activeCreditCardCycle` holds for cards.
    func activeLoanConfig(for accountId: String) -> LoanConfig? {
        guard let account = accounts.first(where: { $0.id == accountId }), !account.closed else { return nil }
        return loanConfigs[accountId]
    }

    /// Accounts already tracked as a card, loan or deposit. One account is one
    /// instrument, so the loan and deposit editors offer only what's left.
    var trackedAccountIds: Set<String> {
        Set(creditCardConfigs.keys).union(loanConfigs.keys).union(depositConfigs.keys)
    }

    /// Writes a loan's config and persists it through SyncClient.
    /// A nil `config` stops tracking the account and clears everything stored for it.
    func setLoan(accountId: String, config: LoanConfig?) async {
        guard currentBudgetId != nil else { return }
        let previous = loanConfigs[accountId]
        loanConfigs[accountId] = config
        guard let syncClient else {
            loanConfigs[accountId] = previous
            error = String(localized: "Loan settings need sync configured for this budget.")
            return
        }
        do {
            try await syncClient.setLoanConfig(accountId: accountId, config: config)
        } catch {
            loanConfigs[accountId] = previous
            self.error = error.localizedDescription
        }
    }

    // MARK: - Deposits

    /// Deposits whose account still exists and is open — what the Deposits
    /// screen lists. Closed and deleted accounts keep their stored config
    /// (reopening restores the deposit) but drop out, the same predicate
    /// `activeLoanConfigs` holds for loans.
    var activeDepositConfigs: [String: DepositConfig] {
        let openAccountIds = Set(accounts.filter { !$0.closed }.map(\.id))
        return depositConfigs.filter { openAccountIds.contains($0.key) }
    }

    /// The config to *display* for an account: nil unless it is a tracked
    /// deposit whose account still exists and is open. Every surface hides a
    /// closed deposit through this one predicate rather than each re-deciding.
    ///
    /// Note that a *matured* deposit is still active — it has a final value
    /// worth showing until the account itself is closed.
    func activeDepositConfig(for accountId: String) -> DepositConfig? {
        guard let account = accounts.first(where: { $0.id == accountId }), !account.closed else { return nil }
        return depositConfigs[accountId]
    }

    /// Writes a deposit's config and persists it through SyncClient.
    /// A nil `config` stops tracking the account and clears everything stored
    /// for it. Optimistic with rollback, mirroring `setLoan`.
    func setDeposit(accountId: String, config: DepositConfig?) async {
        guard currentBudgetId != nil else { return }
        let previous = depositConfigs[accountId]
        depositConfigs[accountId] = config
        guard let syncClient else {
            depositConfigs[accountId] = previous
            error = String(localized: "Deposit settings need sync configured for this budget.")
            return
        }
        do {
            try await syncClient.setDepositConfig(accountId: accountId, config: config)
        } catch {
            depositConfigs[accountId] = previous
            self.error = error.localizedDescription
        }
    }

    /// Everything paid into the loan so far, interest and fees included —
    /// the Activity figure, against the principal-only progress the payoff
    /// ring shows. nil when it can't be read rather than 0, so the row hides
    /// instead of claiming nothing has been paid.
    ///
    /// Lives here rather than in `BudgetStore+Loans` because `database` is
    /// file-private to this one.
    func totalPaidIntoLoan(accountId: String) async -> Int? {
        guard let database else { return nil }
        return try? await database.totalPaidIntoAccount(accountId: accountId)
    }

    func creditCardCycle(for accountId: String) -> CreditCardCycle? {
        guard let config = creditCardConfigs[accountId] else { return nil }
        return CreditCardCycle(
            statementDay: config.statementDay,
            paymentDue: config.paymentDue
        )
    }

    /// The cycle to *display* for an account: nil unless it is a tracked card
    /// whose account still exists and is open. A closed card has no payment
    /// coming up, so every surface hides it through this one predicate rather
    /// than each re-deciding what counts as active.
    func activeCreditCardCycle(for accountId: String) -> CreditCardCycle? {
        guard let account = accounts.first(where: { $0.id == accountId }), !account.closed else { return nil }
        return creditCardCycle(for: accountId)
    }

    /// Schedules or cancels credit card payment due date reminder notifications
    /// based on the current accounts, credit card cycles, and user preference.
    func scheduleCreditCardDueNotifications() async {
        var cycles: [String: CreditCardCycle] = [:]
        for accountId in creditCardConfigs.keys {
            if let cycle = creditCardCycle(for: accountId) {
                cycles[accountId] = cycle
            }
        }
        await creditCardDueNotifier.scheduleNotifications(
            accounts: accounts,
            cycles: cycles,
            configs: creditCardConfigs,
            statementDues: creditCardStatementDues,
            currencyCode: currencyCode,
            narrowSymbol: useNarrowCurrencySymbol
        )
    }

    /// Credit still available on a tracked card: the limit less what is owed.
    /// Actual holds a card's balance negative while money is owed, so the two
    /// add. nil unless the account is an active tracked card with a limit set.
    func availableCredit(for accountId: String) -> Int? {
        guard let limit = creditCardLimits[accountId],
              activeCreditCardCycle(for: accountId) != nil,
              let account = accounts.first(where: { $0.id == accountId })
        else { return nil }
        return limit + account.balance
    }

    /// Resolves an account ID from a hint string (e.g. card digits "1234", bank name "HSBC",
    /// or account name). Matching is deliberately conservative — a missed match falls back
    /// to the default account or an error the user can act on, while a wrong match logs
    /// money to the wrong account silently.
    func resolveAccountId(hint: String) async -> String? {
        var mappings = cardAccountMappings
        if mappings.isEmpty {
            // Same fallback as accountsForIntent(): a cold headless launch has no
            // `database` yet, so open the budget file directly.
            let db = database ?? currentBudgetId.flatMap {
                fileManager.budgetExists($0)
                    ? try? BudgetDatabase(path: fileManager.databasePath(for: $0))
                    : nil
            }
            if let db {
                mappings = await (try? db.fetchCardAccountMappings()) ?? [:]
            }
        }
        return await Self.resolveAccountId(
            hint: hint,
            accounts: accountsForIntent(),
            cardMappings: mappings
        )
    }

    /// Pure-function account resolution shared by both the async path
    /// (`PendingImportApprover`) and the synchronous `@ViewBuilder` path
    /// (`PendingImportsView`). `nonisolated static` so unit tests can call
    /// it without a full store setup.
    nonisolated static func resolveAccountId(
        hint: String,
        accounts: [Account],
        cardMappings: [String: String]
    ) -> String? {
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        let activeAccounts = accounts.filter { !$0.closed }
        guard !activeAccounts.isEmpty else { return nil }
        let activeIds = Set(activeAccounts.map(\.id))

        // 1. Mapping keywords the hint contains. Longest key first so "1234" beats "12"
        //    and multi-match resolution is deterministic (Dictionary order isn't). Only
//    hint-contains-key: the reverse direction would let a one-character hint
//    match any keyword.
        let mappingsByLongestKey = cardMappings
            .map { (key: $0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                    accountId: $0.value) }
            .filter { !$0.key.isEmpty }
            .sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
        for mapping in mappingsByLongestKey
            where trimmed.contains(mapping.key) && activeIds.contains(mapping.accountId) {
            return mapping.accountId
        }

        // 2. Exact account name match.
        if let exact = activeAccounts.first(where: { $0.name.lowercased() == trimmed }) {
            return exact.id
        }

        // 3. Whole-word name match ("Checking Account" hint -> "Checking" account), but
        //    only when it's unambiguous: substring matching would send "HSBC cashback"
        //    to an account named "Cash".
        let hintWords = Set(trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }))
        let wordMatches = activeAccounts.filter { account in
            let nameWords = Set(account.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }))
            guard !nameWords.isEmpty else { return false }
            return nameWords.isSubset(of: hintWords) || hintWords.isSubset(of: nameWords)
        }
        return wordMatches.count == 1 ? wordMatches[0].id : nil
    }

    // MARK: - Private

    private var serverClient = ActualServerClient()
    private var savedSessionTask: Task<Void, Never>?
    private let intentWriterRegistry = BudgetTransactionWriterRegistry()
    private var diagnosticLog = DiagnosticLog.shared
    private var fileManager = BudgetFileManager.shared
    /// The budget currently held by the published database and sync client.
    /// currentBudgetId can change before its load completes, so it must not
    /// decide whether the singleton connection is ready for a write.
    private var loadedBudgetId: String?
    /// Counts loads because refreshes and budget switches can overlap for one id.
    private var budgetLoadCounts: [String: Int] = [:]
    private var budgetLoadWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// Budget files being replaced by a restore. Shortcuts must not reopen them
    /// between releasing the old connection and publishing the restored one.
    private var budgetFileReplacementsInProgress: Set<String> = []
    /// Identity of the file currently assigned to database, including the
    /// interval where its initial cache and SyncClient are still loading.
    private var databaseBudgetId: String?

    private var database: BudgetDatabase? {
        didSet {
            if database == nil {
                databaseBudgetId = nil
            }
            // The cached poster holds the database strongly; drop it whenever
            // the database identity changes so `database = nil` before a
            // re-import (downloadBudget) actually closes the GRDB connection.
            guard database !== oldValue else { return }
            dismissTransactionImpactCues()
            schedulePoster = nil
            publishSchedules(([], [:], [:]))
            schedulesLoaded = false
            scheduleLoadError = nil
        }
    }

    /// Read-only accessor for collaborators (e.g. TransactionLogger) that need
    /// direct DB access for queries that don't fit the @Published cache. The
    /// underlying `database` remains private to enforce that writes go through
    /// store methods.
    var databaseForLogger: BudgetDatabase? {
        database
    }

    /// Shared provider — one position cache for the whole app.
    static let locationProvider = LocationProvider()
    private var payeeLocationProvider = BudgetStore.locationProvider
    /// The latest fire-and-forget location write, so tests can await it.
    private(set) var payeeLocationTask: Task<Void, Never>?

    /// Nearby payees for the add-transaction form. Every failure path
    /// (no database, query error) degrades to "no suggestions".
    func fetchNearbyPayees(latitude: Double, longitude: Double) async -> [NearbyPayee] {
        guard let database else { return [] }
        do {
            return try await database.fetchNearbyPayees(latitude: latitude, longitude: longitude)
        } catch {
            logger.error("fetchNearbyPayees failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Most frequently used payees from the last 12 weeks, for the
    /// Add Transaction payee picker. Failures degrade to no suggestions.
    func fetchCommonPayees() async -> [Payee] {
        guard let database else { return [] }

        do {
            return try await database.fetchCommonPayees()
        } catch {
            logger.error(
                "fetchCommonPayees failed: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    /// Tombstone one recorded payee location (swipe-delete on a nearby
    /// suggestion, GH #24). Returns whether the delete stuck; failures are
    /// logged and reported as false so the row can stay visible.
    func deletePayeeLocation(_ location: PayeeLocation) async -> Bool {
        guard payeeLocationWritesEnabled, let syncClient else { return false }
        do {
            try await syncClient.deletePayeeLocation(location)
            return true
        } catch {
            logger.error("deletePayeeLocation failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Payees that have recorded locations, for the Payee Locations screen
    /// (GH #147). Degrades to "nothing recorded" on any failure.
    func fetchPayeesWithLocations() async -> [PayeeLocationSummary] {
        guard let database else { return [] }
        do {
            return try await database.fetchPayeesWithLocations()
        } catch {
            logger.error("fetchPayeesWithLocations failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// The recorded locations for one payee, newest first.
    func fetchPayeeLocations(payeeId: String) async -> [PayeeLocation] {
        guard let database else { return [] }
        do {
            return try await database.fetchPayeeLocations(payeeId: payeeId)
        } catch {
            logger.error("fetchPayeeLocations failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Tombstone several recorded payee locations ("Clear All Locations").
    /// Same server-version gate as `deletePayeeLocation`; returns whether the
    /// delete stuck so the rows can stay visible on failure.
    func deletePayeeLocations(_ locations: [PayeeLocation]) async -> Bool {
        guard payeeLocationWritesEnabled, let syncClient else { return false }
        do {
            try await syncClient.deletePayeeLocations(locations)
            return true
        } catch {
            logger.error("deletePayeeLocations failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    #if DEBUG
    /// Records two locations against a known demo payee so PayeeLocationsUITests
    /// can exercise the clear paths. A UI test can't record a real coordinate —
    /// Core Location isn't drivable from XCUITest — so the app stands one in,
    /// the same trick -stampBackgroundRefreshOnBackground uses.
    func seedDebugPayeeLocations(payeeName: String) async {
        // Read the payee from the database, not the @Published cache: the demo
        // load that populates the cache may still be settling.
        guard let database,
              let payees = try? await database.fetchPayees(),
              let payee = payees.first(where: {
                  !$0.tombstone && $0.name == payeeName
              }) else {
            logger.error("seedDebugPayeeLocations: payee \(payeeName, privacy: .public) not found")
            return
        }
        // Sydney Opera House and Melbourne — far enough apart to be distinct rows.
        let coordinates = [(-33.8568, 151.2153), (-37.8136, 144.9631)]
        for (index, coordinate) in coordinates.enumerated() {
            do {
                try database.insertPayeeLocation(PayeeLocation(
                    id: "debug-loc-\(index)",
                    payeeId: payee.id,
                    latitude: coordinate.0,
                    longitude: coordinate.1,
                    createdAt: 1_751_760_000_000 + Int64(index)
                ))
            } catch let error as BankSyncDatabaseError
                where error == .bankSyncMaterializationStale {
                // The link changed while this download was in flight. The
                // guarded write rejected it; do not stamp or count the old feed.
                continue
            } catch {
                logger.error("seedDebugPayeeLocations insert failed: \(error, privacy: .public)")
            }
        }
    }
    #endif

    /// Accounts for App Intents (the Log Transaction Shortcut).
    ///
    /// `LogTransactionIntent` runs with `openAppWhenRun = false`, so Shortcuts
    /// can launch the app *headless* to re-resolve the saved account parameter
    /// before the async budget load kicked off in `init()` has populated
    /// `accounts`. Reading the still-empty in-memory array there made the
    /// `AccountEntityQuery` return no match, and Shortcuts reported "Account is
    /// no longer available. Edit your shortcut to pick a different account."
    ///
    /// Fall back to a direct database read when the cache is empty so account
    /// resolution is correct on a cold launch. Returns `[]` only when there is
    /// genuinely no budget/database available.
    /// Ensure the saved budget is fully loaded — specifically that `syncClient`
    /// is created and configured — before a headless write.
    ///
    /// `LogTransactionIntent` runs with `openAppWhenRun = false`, so the app can
    /// be launched headless and reach the write path before the background
    /// `loadLocalBudget` started in `init()` has wired `syncClient`. Writing then
    /// throws `.syncNotConfigured` ("Couldn't save transaction"). Await the
    /// in-flight load here (or start one if none is running) so the write path
    /// sees a fully configured store.
    func ensureBudgetReady() async {
        guard let budgetId = currentBudgetId,
              fileManager.budgetExists(budgetId),
              !budgetFileReplacementsInProgress.contains(budgetId)
        else { return }
        if budgetLoadCounts[budgetId, default: 0] > 0 {
            #if DEBUG
            budgetReadinessWaitStartedForTesting?()
            #endif
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                budgetLoadWaiters[budgetId, default: []].append(continuation)
            }
            return
        }
        if loadedBudgetId == budgetId, database != nil, syncClient != nil {
            return
        }
        if let loadTask, loadTaskBudgetId == budgetId {
            await loadTask.value
            // A completed load can belong to a budget that was switched away
            // from while this caller was suspended. Only its matching writer
            // makes this intent ready.
            if currentBudgetId == budgetId, loadedBudgetId == budgetId,
               database != nil, syncClient != nil {
                return
            }
        }
        // A regular budget switch may be midway through opening this file;
        // let that load finish rather than start a second connection to it.
        if databaseBudgetId == budgetId {
            return
        }
        guard currentBudgetId == budgetId else { return }
        let task = Task { await loadLocalBudget(budgetId) }
        loadTaskBudgetId = budgetId
        loadTask = task
        await task.value
    }

    /// Resolve a shortcut's stable budget identifier to the local metadata ID
    /// used by SQLite. A server-only budget is downloaded without changing selection.
    func localBudgetIDForIntent(_ identifier: String) async throws -> String {
        await ensureSavedSessionReady()
        guard !isEndingServerSession, !(isConnected && identifier == DemoDataSeeder.budgetId) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }

        let localBudgets = fileManager.listLocalBudgets()
        let candidates = localBudgets.filter {
            $0.id == identifier || $0.cloudFileId == identifier
        }
        let local = candidates.first {
            $0.cloudFileId == identifier
                && fileManager.budgetExists($0.id)
                && $0.canWriteToLocally
        } ?? candidates.first {
            $0.id == identifier
                && fileManager.budgetExists($0.id)
                && $0.canWriteToLocally
        } ?? candidates.first
        if let local, !local.canWriteToLocally {
            // A restored copy contains local-only data. Only an explicit re-download
            // from the app may replace it with the older server snapshot.
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        let fileID = local?.cloudFileId ?? identifier
        if let local, fileManager.budgetExists(local.id), local.canWriteToLocally {
            guard hasShortcutBudgetEncryptionKey(local) else {
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            // If a previous headless download failed its first sync, its
            // snapshot may be stale. Resume catch-up before using it.
            let initialSyncKey = Self.intentInitialSyncKey(for: fileID)
            if UserDefaults.standard.bool(forKey: initialSyncKey) {
                let writer = try await transactionWriter(for: local.id)
                let caughtUp = await writer.catchUpDownloadedBudget()
                await releaseTransactionWriter(for: local.id)
                guard caughtUp else {
                    throw TransactionLogger.LoggerError.noBudgetLoaded
                }
                UserDefaults.standard.removeObject(forKey: initialSyncKey)
            }
            return local.id
        }

        guard isConnected, !isEndingServerSession else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        // The local path above needs no network. A missing remote file needs
        // just one list request, not two back-to-back requests. The shortcut
        // reports its own failure, so no alert may wait in the app.
        await fetchRemoteBudgets(inBackground: true)
        guard !isEndingServerSession,
              let remote = remoteBudgets.first(where: { $0.id == fileID }),
              remote.groupId?.isEmpty == false else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        if remote.isEncrypted, EncryptionKeyManager.load(fileId: remote.id) == nil {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }

        let metadata = try await importRemoteBudgetForIntent(remote)
        guard metadata.canWriteToLocally, fileManager.budgetExists(metadata.id) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        return metadata.id
    }

    /// Resolve the budget ID used by account/category references when a failure
    /// notification is built before normal intent routing has resolved the budget.
    func localBudgetIDForFailureNotification(_ identifier: String) async -> String? {
        let localBudgets = fileManager.listLocalBudgets()
        let localCopies = localBudgets.filter {
            $0.cloudFileId == identifier && fileManager.budgetExists($0.id)
        }

        if let active = localCopies.first(where: { $0.id == loadedBudgetId || $0.id == currentBudgetId }) {
            return active.id
        }
        if let local = localBudgets.first(where: {
            $0.id == identifier && fileManager.budgetExists($0.id)
        }) {
            return local.id
        }
        if let local = localCopies.first {
            return local.id
        }

        // Error reporting must never download or overwrite budget files.
        return nil
    }

    private static func intentInitialSyncKey(for cloudFileID: String) -> String {
        "shortcutInitialSync.\(cloudFileID)"
    }

    /// A completed normal sync replaces the headless first-sync guard.
    private func clearShortcutInitialSyncAfterSuccessfulSync(for budgetId: String?) {
        guard let budgetId, loadedBudgetId == budgetId,
              let metadata = fileManager.listLocalBudgets().first(where: { $0.id == budgetId }),
              let fileId = metadata.cloudFileId else { return }
        UserDefaults.standard.removeObject(forKey: Self.intentInitialSyncKey(for: fileId))
    }

    private var intentBudgetDownloads: [String: Task<BudgetMetadata, any Error>] = [:]
    /// Set synchronously at logout's entry, before the first suspension. A
    /// resumed shortcut may not import files into a session being cleared.
    private var isEndingServerSession = false
    private var localBudgetsBeingRemoved: Set<String> = []

    private func cancelIntentBudgetDownload(for cloudFileId: String) async {
        guard let task = intentBudgetDownloads[cloudFileId] else { return }
        task.cancel()
        _ = await task.result
        intentBudgetDownloads[cloudFileId] = nil
    }

    private func cancelIntentBudgetDownloads() async {
        let tasks = Array(intentBudgetDownloads.values)
        tasks.forEach { $0.cancel() }
        // The importer performs file operations after its network awaits. Join
        // every task before logout can delete the budgets it may have created.
        for task in tasks {
            _ = await task.result
        }
        intentBudgetDownloads.removeAll()
    }

    private func importRemoteBudgetForIntent(_ remote: RemoteBudget) async throws -> BudgetMetadata {
        guard !isEndingServerSession, downloadingBudgetId != remote.id,
              !localBudgetsBeingRemoved.contains(remote.id) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        if let task = intentBudgetDownloads[remote.id] {
            return try await task.value
        }
        let task = Task { try await self.downloadRemoteBudgetForIntent(remote) }
        intentBudgetDownloads[remote.id] = task
        do {
            let metadata = try await task.value
            intentBudgetDownloads[remote.id] = nil
            guard !isEndingServerSession else {
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            return metadata
        } catch {
            intentBudgetDownloads[remote.id] = nil
            throw error
        }
    }

    private func downloadRemoteBudgetForIntent(_ remote: RemoteBudget) async throws -> BudgetMetadata {
        var zipData = try await serverClient.downloadFile(fileId: remote.id)
        var encryptionKeyId: String?
        if remote.isEncrypted {
            guard let key = EncryptionKeyManager.load(fileId: remote.id) else {
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            encryptionKeyId = key.keyId
            let info = try await serverClient.getFileInfo(fileId: remote.id)
            guard let encryption = info.encryptMeta else {
                throw ActualServerError.invalidResponse
            }
            guard encryption.keyId == key.keyId else {
                try? EncryptionKeyManager.remove(fileId: remote.id)
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            guard let iv = encryption.iv, let authTag = encryption.authTag else {
                throw ActualServerError.invalidResponse
            }
            zipData = try SyncEncryption.decrypt(
                ciphertext: zipData,
                ivBase64: iv,
                authTagBase64: authTag,
                using: key.key
            )
        }
        try Task.checkCancellation()
        guard !isEndingServerSession, downloadingBudgetId != remote.id,
              !localBudgetsBeingRemoved.contains(remote.id) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        let initialSyncKey = Self.intentInitialSyncKey(for: remote.id)
        #if DEBUG
        await intentDownloadReadyToImportForTesting?()
        #endif
        try Task.checkCancellation()
        guard !isEndingServerSession, downloadingBudgetId != remote.id,
              !localBudgetsBeingRemoved.contains(remote.id) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        // Mark before installing so termination cannot leave an unchecked snapshot.
        // Undo a new marker if the installer rejects the archive.
        let wasMarked = UserDefaults.standard.bool(forKey: initialSyncKey)
        UserDefaults.standard.set(true, forKey: initialSyncKey)
        let metadata: BudgetMetadata
        do {
            metadata = try await fileManager.importBudget(
                from: zipData, fileId: remote.id, groupId: remote.groupId,
                encryptionKeyId: encryptionKeyId, replaceExisting: false
            )
        } catch {
            if !wasMarked {
                UserDefaults.standard.removeObject(forKey: initialSyncKey)
            }
            throw error
        }
        // A downloaded snapshot can lag behind the server message log. Catch it
        // up before the account/category picker or a shortcut write reads it.
        let writer = try await transactionWriter(for: metadata.id)
        let caughtUp = await writer.catchUpDownloadedBudget()
        await releaseTransactionWriter(for: metadata.id)
        try Task.checkCancellation()
        guard caughtUp, !isEndingServerSession else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        UserDefaults.standard.removeObject(forKey: initialSyncKey)
        return metadata
    }

    func accountsForIntent(in budgetId: String) async -> [Account] {
        guard !budgetFileReplacementsInProgress.contains(budgetId) else { return [] }
        if budgetId == loadedBudgetId {
            return await accountsForIntent()
        }
        guard fileManager.budgetExists(budgetId) else { return [] }
        do {
            let targetDatabase = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            return try await targetDatabase.fetchAccounts()
        } catch {
            logger.error(
                "accountsForIntent target DB failed: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    func categoriesForIntent(in budgetId: String) async -> [Category] {
        guard !budgetFileReplacementsInProgress.contains(budgetId) else { return [] }
        if budgetId == loadedBudgetId {
            return await categoriesForIntent()
        }
        guard fileManager.budgetExists(budgetId) else { return [] }
        do {
            let targetDatabase = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            let groups = try await targetDatabase.fetchCategoryGroups()
            return groups.flatMap(\.categories)
        } catch {
            logger.error(
                "categoriesForIntent target DB failed: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    func resolveAccountId(hint: String, in budgetId: String) async -> String? {
        guard !budgetFileReplacementsInProgress.contains(budgetId) else { return nil }
        if budgetId == loadedBudgetId {
            return await resolveAccountId(hint: hint)
        }
        guard fileManager.budgetExists(budgetId) else { return nil }
        do {
            let targetDatabase = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            let targetAccounts = try await targetDatabase.fetchAccounts()
            let fetchedMappings = try await targetDatabase.fetchCardAccountMappings()
            return resolveAccountId(
                hint: hint, accounts: targetAccounts,
                cardMappings: fetchedMappings, in: budgetId
            )
        } catch {
            logger.error(
                "resolveAccountId target DB failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    /// Keep saved card hints when the server has no mapping, but prefer synced values.
    func resolveAccountId(
        hint: String, accounts: [Account],
        cardMappings: [String: String], in budgetId: String
    ) -> String? {
        let saved = UserDefaults.standard.dictionary(
            forKey: "cardAccountMappings_\(budgetId)"
        ) as? [String: String] ?? [:]
        var mappings = cardMappings
        for (keyword, accountId) in saved {
            let cleaned = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, mappings[cleaned] == nil else { continue }
            mappings[cleaned] = accountId
        }
        return Self.resolveAccountId(hint: hint, accounts: accounts, cardMappings: mappings)
    }

    func defaultAccountId(for budgetId: String) -> String? {
        UserDefaults.standard.string(forKey: "defaultAccountId_\(budgetId)")
    }

    /// Reuse the active writer, or cache one independent CRDT writer for a
    /// locally available non-active budget without changing currentBudgetId.
    func transactionWriter(for budgetId: String) async throws -> BudgetTransactionWriter {
        guard !isEndingServerSession else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        return try await transactionWriter(for: budgetId, retriesLeft: 1)
    }

    private func transactionWriter(
        for budgetId: String, retriesLeft: Int
    ) async throws -> BudgetTransactionWriter {
        await ensureSavedSessionReady()
        if budgetId == currentBudgetId {
            await ensureBudgetReady()
        }
        guard !budgetFileReplacementsInProgress.contains(budgetId),
              budgetLoadCounts[budgetId, default: 0] == 0
        else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        // During a budget switch currentBudgetId can move before loadLocalBudget
        // replaces the published DB. Follow the connection owner, not selection.
        if budgetId == loadedBudgetId {
            guard let activeDatabase = database, let activeSyncClient = syncClient else {
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            let activeCurrencyCode = currencyCode
            let activeNumberFormat = numberFormat
            let categoryHistory = suggestCategoryFromPayeeHistory
            let writer = try await intentWriterRegistry.writer(for: budgetId) {
                BudgetTransactionWriter(
                    database: activeDatabase,
                    syncClient: activeSyncClient,
                    budgetId: budgetId,
                    currencyCode: activeCurrencyCode,
                    numberFormat: activeNumberFormat,
                    suggestCategoryFromPayeeHistory: categoryHistory,
                    ownsResources: false
                )
            }
            // Another load may have replaced the connection while this caller
            // waited for the registry's shared open.
            guard loadedBudgetId == budgetId,
                  database === activeDatabase,
                  syncClient === activeSyncClient else {
                await intentWriterRegistry.close(budgetId: budgetId)
                if currentBudgetId == budgetId {
                    await ensureBudgetReady()
                }
                guard !budgetFileReplacementsInProgress.contains(budgetId),
                      retriesLeft > 0
                else {
                    throw TransactionLogger.LoggerError.noBudgetLoaded
                }
                return try await transactionWriter(for: budgetId, retriesLeft: retriesLeft - 1)
            }
            await writer.updatePreferences(
                currencyCode: activeCurrencyCode,
                numberFormat: activeNumberFormat,
                suggestCategoryFromPayeeHistory: categoryHistory
            )
            return writer
        }

        // Don't open a second SyncClient while loadLocalBudget already owns
        // this same file but hasn't finished publishing its ready snapshot.
        if databaseBudgetId == budgetId, loadedBudgetId != budgetId {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        guard let metadata = fileManager.listLocalBudgets().first(where: { $0.id == budgetId }),
              fileManager.budgetExists(budgetId) else {
            throw TransactionLogger.LoggerError.noBudgetLoaded
        }
        let fileManager = self.fileManager
        let serverClient = self.serverClient
        let nodeId = Self.intentSyncNodeId()
        let categoryHistory = suggestCategoryFromPayeeHistory
        let cachedCurrencyCode = UserDefaults.standard.string(forKey: "currencyCode.\(budgetId)")
        let writer = try await intentWriterRegistry.writer(for: budgetId) {
            try await BudgetTransactionWriter.open(
                metadata: metadata,
                fileManager: fileManager,
                serverClient: serverClient,
                nodeId: nodeId,
                cachedCurrencyCode: cachedCurrencyCode,
                suggestCategoryFromPayeeHistory: categoryHistory
            )
        }
        // The user may switch to this budget while its isolated connection is
        // opening. Let the normal load own the file instead of returning both.
        if currentBudgetId == budgetId {
            await intentWriterRegistry.close(budgetId: budgetId)
            await ensureBudgetReady()
            guard !budgetFileReplacementsInProgress.contains(budgetId),
                  retriesLeft > 0
            else {
                throw TransactionLogger.LoggerError.noBudgetLoaded
            }
            return try await transactionWriter(for: budgetId, retriesLeft: retriesLeft - 1)
        }
        await writer.updatePreferences(
            currencyCode: nil,
            numberFormat: nil,
            suggestCategoryFromPayeeHistory: suggestCategoryFromPayeeHistory
        )
        return writer
    }

    /// Release the isolated SQLite/SyncClient owner once a headless intent ends.
    /// An active writer instead borrows the store connection and stays open.
    func releaseTransactionWriter(for budgetId: String) async {
        await intentWriterRegistry.release(budgetId: budgetId)
    }

    /// Entity queries also await saved credentials before deciding a cold launch is offline.
    func ensureSavedSessionReady() async {
        #if DEBUG
        savedSessionWaitStartedForTesting?()
        #endif
        if let savedSessionTask {
            await savedSessionTask.value
        }
    }

    func refreshAfterIntentTransaction(in budgetId: String) async {
        guard currentBudgetId == budgetId, loadedBudgetId == budgetId else { return }
        await refreshDataOnly()
    }

    private static func intentSyncNodeId() -> String {
        if let saved = UserDefaults.standard.string(forKey: "nodeId") {
            return saved
        }
        let generated = HybridLogicalClock.generateNodeId()
        UserDefaults.standard.set(generated, forKey: "nodeId")
        return generated
    }

    func accountsForIntent() async -> [Account] {
        if !accounts.isEmpty {
            return accounts
        }
        do {
            let db: BudgetDatabase
            if let database {
                db = database
            } else if let budgetId = currentBudgetId, fileManager.budgetExists(budgetId) {
                db = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            } else {
                return []
            }
            return try await db.fetchAccounts()
        } catch {
            logger.error("accountsForIntent DB fallback failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func categoriesForIntent() async -> [Category] {
        if !categoryGroups.isEmpty {
            return categoryGroups.flatMap(\.categories)
        }
        do {
            let db: BudgetDatabase
            if let database {
                db = database
            } else if let budgetId = currentBudgetId, fileManager.budgetExists(budgetId) {
                db = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            } else {
                return []
            }
            let groups = try await db.fetchCategoryGroups()
            return groups.flatMap(\.categories)
        } catch {
            logger.error("categoriesForIntent DB fallback failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// The payee's most recent category, or nil when the user turned the
    /// payee-history pick off. Every history pick goes through here.
    func payeeHistoryCategoryId(forPayeeId payeeId: String) async throws -> String? {
        guard suggestCategoryFromPayeeHistory, let database else { return nil }
        return try await database.mostRecentCategoryId(forPayeeId: payeeId)
    }

    /// Categories of the latest transactions, newest first, each once. Empty
    /// when the budget can't be read: suggestions are a shortcut, not data.
    func recentCategoryIds(limit: Int) async -> [String] {
        guard let database else { return [] }
        do {
            return try await database.recentCategoryIds(limit: limit)
        } catch {
            logger.error("recentCategoryIds failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// `id` if that category still exists, else nil — so a category deleted
    /// since a shortcut was configured is dropped instead of written as a
    /// dangling id.
    func existingCategoryId(_ id: String?) async -> String? {
        guard let id else { return nil }
        return await categoriesForIntent().contains { $0.id == id } ? id : nil
    }

    func categoryBudgetForIntent(categoryId: String) async -> CategoryBudget? {
        let currentMonth = currentMonthString()
        if let currentBudgetMonth, currentBudgetMonth.month == currentMonth, let found = currentBudgetMonth.categoryBudgets.first(where: { $0.categoryId == categoryId }) {
            return found
        }
        do {
            let db: BudgetDatabase
            if let database {
                db = database
            } else if let budgetId = currentBudgetId, fileManager.budgetExists(budgetId) {
                db = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            } else {
                return nil
            }
            // Read here: a background launch hasn't loaded `budgetMonths`.
            let monthBudget = try await db.fetchBudgetMonth(month: db.fetchBudgetMonths().currentMonth())
            return monthBudget.categoryBudgets.first(where: { $0.categoryId == categoryId })
        } catch {
            logger.error("categoryBudgetForIntent DB fallback failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func payeesForIntent() async -> [Payee] {
        if !payees.isEmpty {
            return payees
        }
        do {
            let db: BudgetDatabase
            if let database {
                db = database
            } else if let budgetId = currentBudgetId, fileManager.budgetExists(budgetId) {
                db = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            } else {
                return []
            }
            return try await db.fetchPayees()
        } catch {
            logger.error("payeesForIntent DB fallback failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private var syncClient: SyncClient?
    /// Catch-up sync started when a loaded budget contains durable local writes.
    /// Teardown owns this caller task as well as the SyncClient's push/retry tasks.
    private var budgetCatchUpTask: Task<Void, Never>?

    var canChangeBudgetType: Bool {
        currentBudgetId != nil && syncClient != nil
    }

    private var syncStateCancellable: AnyCancellable?

    // MARK: - Backups

    @Published private(set) var backups: [Backup] = []

    /// True while the user is viewing a restored backup — the revert baseline
    /// (db.latest.sqlite) exists. Taking a new backup consumes it, so the UI
    /// confirms first (backupOnBackground skips entirely for the same reason).
    var isViewingBackup: Bool {
        backups.contains(where: \.isLatest)
    }

    /// True when metadata carries a cloudFileId but no groupId (a backup was restored over a synced budget).
    /// Sync can't run again until the user re-downloads the server copy.
    @Published private(set) var syncDetachedByRestore = false

    private lazy var backupService = BackupService(fileManager: fileManager)

    /// Handle to the in-flight `loadLocalBudget` started in `init()`. App Intents
    /// can run before that background load has wired `syncClient`, so the headless
    /// write path awaits this via `ensureBudgetReady()`.
    private var loadTask: Task<Void, Never>?
    private var loadTaskBudgetId: String?

    struct RemoteBudget: Identifiable, Sendable {
        let id: String
        let name: String
        let groupId: String?
        let isEncrypted: Bool
    }

    /// Re-reads the open budget's metadata. Call after writing metadata.json
    /// without changing `currentBudgetId`.
    func refreshCurrentLocalBudget() {
        currentLocalBudget = currentBudgetId.flatMap { currentID in
            fileManager.listLocalBudgets().first { $0.id == currentID }
        }
    }

    func currentCloudFileId() -> String? {
        currentLocalBudget?.cloudFileId
    }

    /// Shortcut writes and notification recovery share the encryption-key check.
    private func hasShortcutBudgetEncryptionKey(_ metadata: BudgetMetadata) -> Bool {
        let fileID = metadata.cloudFileId ?? metadata.id
        let encrypted = metadata.encryptKeyId != nil
            || remoteBudgets.first(where: { $0.id == fileID })?.isEncrypted == true
        return !encrypted || EncryptionKeyManager.load(fileId: fileID) != nil
    }

    func nameForShortcutRecoveryBudget(_ budgetId: String) -> String? {
        guard let local = fileManager.listLocalBudgets().first(where: { $0.id == budgetId }),
              fileManager.budgetExists(local.id), local.canWriteToLocally,
              hasShortcutBudgetEncryptionKey(local) else { return nil }
        return local.budgetName ?? String(localized: "Budget")
    }

    func isReadyForShortcutRecovery(in budgetId: String?) -> Bool {
        guard isBudgetLoaded, let currentBudgetId, loadedBudgetId == currentBudgetId else {
            return false
        }
        return budgetId == nil || budgetId == currentBudgetId
    }

    /// Called only by the explicit "Switch to Budget" action on a failed
    /// transaction's notification. Never switches budgets in the App Intent.
    func switchToShortcutRecoveryBudget(_ budgetId: String) async -> Bool {
        guard !isEndingServerSession,
              nameForShortcutRecoveryBudget(budgetId) != nil else { return false }
        // Released before the id moves, as other switches do: a bank sync
        // running here must end before anything reads the new id.
        await releaseBudgetConnections()
        currentBudgetId = budgetId
        await loadLocalBudget(budgetId)
        return currentBudgetId == budgetId && loadedBudgetId == budgetId && isBudgetLoaded
    }

    /// Keeps the selected local budget visible while the server list is stale
    /// or unavailable.
    func selectedRemoteBudget() -> RemoteBudget? {
        guard let metadata = currentLocalBudget,
              let cloudFileId = metadata.cloudFileId
        else { return nil }

        if let budget = remoteBudgets.first(where: { $0.id == cloudFileId }) {
            return budget
        }
        return RemoteBudget(
            id: cloudFileId,
            name: metadata.budgetName ?? "Unknown",
            groupId: metadata.groupId,
            isEncrypted: metadata.encryptKeyId != nil
        )
    }

    /// Returns the budget if its encryption password is still needed;
    /// otherwise starts the download.
    func openRemoteBudget(_ budget: RemoteBudget) -> RemoteBudget? {
        guard downloadingBudgetId == nil else { return nil }
        if budget.isEncrypted, EncryptionKeyManager.load(fileId: budget.id) == nil {
            return budget
        }
        Task { await downloadBudget(budget) }
        return nil
    }

    // MARK: - Initialization

    @MainActor static let shared = BudgetStore()

    /// Builds a fresh ephemeral store for SwiftUI previews. Do NOT use in production code paths;
    /// production must use `BudgetStore.shared` so the database is single-writer.
    static func previewInstance() -> BudgetStore {
        BudgetStore(forPreview: ())
    }

    #if DEBUG
    static func previewInstanceLoadingPersistedPreferencesForTesting() -> BudgetStore {
        BudgetStore(forPreview: .loadPersistedPreferences)
    }
    #endif

    #if DEBUG
    /// Test-only: wire a database and sync client directly so write paths
    /// (e.g. `saveTransaction`) can be exercised end-to-end without the
    /// file-system and server plumbing in `loadLocalBudget`.
    func configureForTesting(database: BudgetDatabase, syncClient: SyncClient?) {
        // Keep device-level staging preferences from affecting the test fixture.
        _stagesBankImports = Published(initialValue: false)
        self.database = database
        self.syncClient = syncClient
        loadedBudgetId = currentBudgetId
        databaseBudgetId = currentBudgetId
        subscribeToSyncState()
    }

    /// Test-only: stand in for a `GET /info` probe of a server >= 26.9.0.
    func setAccountGroupWritesEnabledForTesting(_ enabled: Bool) {
        accountGroupWritesEnabled = enabled
    }

    /// Test-only: stand in for a `GET /info` probe of a server >= 26.4.0.
    func setPayeeLocationWritesEnabledForTesting(_ enabled: Bool) {
        payeeLocationWritesEnabled = enabled
    }

    /// Test-only: replace CoreLocation for the save-time location recorder.
    func setLocationProviderForTesting(_ provider: LocationProvider) {
        payeeLocationProvider = provider
    }

    /// Test-only: install an already-completed load task that produced no
    /// database, simulating an init()-time load that failed (actios-tq4w).
    func simulateFailedInitialLoadForTesting() {
        loadTaskBudgetId = currentBudgetId
        loadTask = Task {}
    }

    /// Test-only: swap in a server client wired to a stub transport so the
    /// login and probe paths can be exercised without a reachable server.
    func setServerClientForTesting(_ client: ActualServerClient) {
        serverClient = client
    }

    func setSavedSessionTaskForTesting(_ task: Task<Void, Never>?) {
        savedSessionTask = task
    }

    var savedSessionWaitStartedForTesting: (() -> Void)?

    /// Test-only: isolate diagnostic session state from the process-wide log.
    func setDiagnosticLogForTesting(_ log: DiagnosticLog) {
        diagnosticLog = log
    }

    /// Test-only: swap in a SimpleFIN client wired to a stub transport so the
    /// bank sync path can be exercised without a reachable bridge.
    func setSimpleFINClientForTesting(_ client: SimpleFINClient) {
        simpleFINClient = client
    }

    /// Test-only: avoid sharing the app's Keychain credential across parallel suites.
    func setSimpleFINAccessKeyForTesting(_ accessKey: SimpleFINAccessKey?) {
        simpleFINAccessKeyProvider = { accessKey }
    }

    /// Test-only: swap in a stub Wallet store so the FinanceKit sync path can
    /// be exercised off-device (the real store only answers on entitled
    /// iPhones).
    func setAppleWalletStoreForTesting(_ store: any AppleWalletReading) {
        appleWalletStore = store
    }

    /// Test-only: isolate device-local Wallet links from the app's defaults.
    func configureAppleWalletLinksForTesting(
        defaults: UserDefaults,
        budgetId: String,
        cloudFileId: String? = nil
    ) {
        appleWalletLinkDefaults = defaults
        _currentBudgetId = Published(initialValue: budgetId)
        // As a finished load leaves it, which a bank sync checks for.
        loadedBudgetId = budgetId
        refreshCurrentLocalBudget()
        if let cloudFileId {
            currentLocalBudget = BudgetMetadata(
                id: budgetId,
                budgetName: nil,
                cloudFileId: cloudFileId,
                groupId: nil,
                resetClock: nil,
                lastUploaded: nil,
                encryptKeyId: nil
            )
        }
    }

    /// Test-only: give the open database a budget id of its own, as a
    /// finished switch would leave it.
    func openBudgetIdForTesting(_ budgetId: String) {
        currentBudgetId = budgetId
        loadedBudgetId = budgetId
    }

    /// Test-only: swap in a file manager rooted at a temp directory so
    /// logout()'s full wipe can be exercised without touching the shared
    /// Budgets directory (parallel suites create real budgets there).
    func setFileManagerForTesting(_ manager: BudgetFileManager) {
        fileManager = manager
        backupService = BackupService(fileManager: manager)
    }

    func setBudgetFileReplacementInProgressForTesting(_ budgetId: String, inProgress: Bool) {
        if inProgress {
            budgetFileReplacementsInProgress.insert(budgetId)
        } else {
            budgetFileReplacementsInProgress.remove(budgetId)
        }
    }

    /// Test-only: whether loadLocalBudget wired a sync client (it must not
    /// for a budget detached by a backup restore).
    var isSyncConfiguredForTesting: Bool {
        syncClient != nil
    }

    /// Test-only: pause immediately after a budget load claims its target id.
    var budgetReadinessWaitStartedForTesting: (() -> Void)?
    var budgetLoadStartedForTesting: (() async -> Void)?
    /// Test-only: pause an intent download just before it imports a snapshot.
    var intentDownloadReadyToImportForTesting: (() async -> Void)?
    var logoutStartedForTesting: (() -> Void)?

    /// Test-only: pause a load after its month snapshots are fetched so a
    /// month request can race the final publish deterministically.
    var budgetMonthsFetchedForTesting: (() async -> Void)?

    /// Test-only: pause the first bank-account read before budget-local links
    /// are migrated or published.
    var bankSyncAccountsFetchedForTesting: (() async -> Void)?
    /// Test-only: pause link/unlink after the migration read to exercise a
    /// budget switch at the MainActor reentrancy point.
    var bankSyncMigrationForTesting: (() async -> Void)?
    var bankSyncUnlinkMarkerWrittenForTesting: (() async -> Void)?

    /// Test-only: release the open database and sync client the way the app's
    /// file-mutating paths (disconnect, downloadBudget) do, so a test can
    /// delete a budget's temp directory without unlinking db.sqlite out from
    /// under a live SQLite connection ("vnode unlinked while in use").
    func closeDatabaseForTesting() {
        syncStateCancellable?.cancel()
        syncStateCancellable = nil
        syncClient = nil
        database = nil
        loadedBudgetId = nil
        databaseBudgetId = nil
    }

    func closeTransactionWritersForTesting() async {
        await intentWriterRegistry.closeAll()
    }

    /// Await writer and active sync teardown before a test removes its budget files.
    func closeBudgetConnectionsForTesting() async {
        // Tests may cache writers for several non-active budgets; the normal
        // active-budget release list cannot discover those registry entries.
        await intentWriterRegistry.closeAll()
        await releaseBudgetConnections()
        syncStateCancellable?.cancel()
        syncStateCancellable = nil
        syncClient = nil
        database = nil
    }
    #endif

    static func loadPersistedBool(
        _ key: String,
        default defaultValue: Bool,
        from defaults: UserDefaults
    ) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }

    /// A `SyncedSettings` value for one budget. Until the budget has its own it
    /// starts from the app-wide value, where these settings used to live.
    static func loadBudgetSetting(_ key: String, default defaultValue: Bool, for budgetId: String?) -> Bool {
        let defaults = UserDefaults.standard
        let appWide = loadPersistedBool(key, default: defaultValue, from: defaults)
        guard let budgetId else { return appWide }
        return loadPersistedBool("\(key).\(budgetId)", default: appWide, from: defaults)
    }

    private func saveBudgetSetting(_ value: Bool, forKey key: String) {
        UserDefaults.standard.set(value, forKey: currentBudgetId.map { "\(key).\($0)" } ?? key)
    }

    private func loadBudgetSettings() {
        for setting in Self.syncedSettings {
            self[keyPath: setting.value] = Self.loadBudgetSetting(
                setting.key, default: setting.defaultValue, for: currentBudgetId
            )
        }
    }

    /// Drops a removed budget's settings and what it last synced, so a fresh
    /// copy of it takes the synced values.
    private func forgetBudgetSettings(for budgetId: String) {
        for setting in Self.syncedSettings {
            UserDefaults.standard.removeObject(forKey: "\(setting.key).\(budgetId)")
        }
        UserDefaults.standard.removeObject(forKey: Self.syncedSettingsBaseKey(for: budgetId))
    }

    private static func syncedSettingsBaseKey(for budgetId: String) -> String {
        "syncedSettingsBase.\(budgetId)"
    }

    static func loadAccountProgressBars() -> Bool {
        loadPersistedBool("showAccountProgressBars", default: true, from: .standard)
    }

    private init() {
        let defaults = UserDefaults.standard
        // Read stored Bool values and UI-test `YES`/`NO` launch overrides through the
        // same path. We migrated from `as? Bool` because NSArgumentDomain exposes those
        // overrides as strings; checking for existence first preserves non-false defaults.
        func persistedBool(_ key: String, default defaultValue: Bool) -> Bool {
            Self.loadPersistedBool(key, default: defaultValue, from: defaults)
        }
        func budgetSetting(_ key: String, default defaultValue: Bool) -> Bool {
            Self.loadBudgetSetting(key, default: defaultValue, for: defaults.string(forKey: "currentBudgetId"))
        }

        // Restore saved state. Preferences restore through the Published
        // backing storage (`_x = Published(initialValue:)`) rather than the
        // properties themselves: didSet DOES fire for wrapper-backed
        // properties even inside init, which would write every restored
        // value straight back to UserDefaults — permanently persisting
        // launch-argument (NSArgumentDomain) overrides like
        // `-startTab budget` from test runs (actios-96wa).
        _serverURL = Published(
            initialValue: defaults.string(forKey: "serverURL") ?? ""
        )
        _fallbackServerURL = Published(
            initialValue: defaults.string(forKey: "fallbackServerURL") ?? ""
        )
        // customHeaders intentionally assigns through the property: its
        // didSet also pushes the headers onto the live network client.
        customHeaders = Self.loadPersistedCustomHeaders()
        clientCertificate = Self.loadPersistedClientCertificate()
        _currentBudgetId = Published(
            initialValue: defaults.string(forKey: "currentBudgetId")
        )
        currentLocalBudget = currentBudgetId.flatMap { currentID in
            fileManager.listLocalBudgets().first { $0.id == currentID }
        }
        _monthStartRule = Published(initialValue: .load(for: defaults.string(forKey: "currentBudgetId")))
        _excludedFromSpentCategoryIds = Published(
            initialValue: Self.loadExcludedFromSpentCategoryIds(for: defaults.string(forKey: "currentBudgetId"))
        )
        _unreviewedTransactions = Published(
            initialValue: Self.loadUnreviewedTransactions(for: defaults.string(forKey: "currentBudgetId"))
        )
        _matchedTransactionIds = Published(
            initialValue: Self.loadMatchedTransactionIds(for: defaults.string(forKey: "currentBudgetId"))
        )
        _stagedBankTransactions = Published(
            initialValue: Self.loadStagedBankTransactions(for: defaults.string(forKey: "currentBudgetId"))
        )
        rejectedBankImportIds = Self.loadRejectedBankImportIds(for: defaults.string(forKey: "currentBudgetId"))
        _currencyCode = Published(
            initialValue: defaults.string(forKey: "currencyCode") ?? "USD"
        )
        _useNarrowCurrencySymbol = Published(
            initialValue: persistedBool("useNarrowCurrencySymbol", default: false)
        )
        if let raw = defaults.string(forKey: "appearanceMode"),
           let mode = AppearanceMode(rawValue: raw) {
            _appearanceMode = Published(initialValue: mode)
        }
        _accent = Published(initialValue: CatppuccinAccent.persisted)
        _startTab = Published(initialValue: AppTab.persistedStart)
        _tabBar = Published(initialValue: AppTab.persistedBar)
        _budgetDisplayStyle = Published(initialValue: BudgetDisplayStyle.resolved(
            from: defaults.string(forKey: "budgetDisplayStyle")
        ))
        _showCleanBudgetOverview = Published(
            initialValue: persistedBool("showCleanBudgetOverview", default: true)
        )
        _showCompactBudgetOverview = Published(
            initialValue: persistedBool("showCompactBudgetOverview", default: true)
        )
        _showCompactSpentColumn = Published(
            initialValue: persistedBool(
                "showCompactSpentColumn",
                default: BudgetStore.defaultShowCompactSpentColumn
            )
        )
        _showBudgetedAmounts = Published(
            initialValue: persistedBool("showBudgetedAmounts", default: true)
        )
        _transactionDisplayMode = Published(initialValue: TransactionDisplayMode.persisted)
        _uncategorizedTapAction = Published(initialValue: UncategorizedTapAction.persisted)
        _showBudgetProgressBars = Published(
            initialValue: budgetSetting("showBudgetProgressBars", default: true)
        )
        _showInverseBudgetProgressBars = Published(
            initialValue: persistedBool("showInverseBudgetProgressBars", default: false)
        )
        _hiddenBudgetProgressCategoryIDs = Published(
            initialValue: Self.loadHiddenBudgetProgressCategoryIDs(from: defaults)
        )
        _showCategoryStatusDots = Published(
            initialValue: persistedBool("showCategoryStatusDots", default: true)
        )
        _categoryStatusDotColors = Published(
            initialValue: Self.loadCategoryStatusDotColors(from: defaults)
        )
        _showGroupTotals = Published(
            initialValue: budgetSetting("showGroupTotals", default: true)
        )
        _showBudgetCheckInStrip = Published(
            initialValue: persistedBool("showBudgetCheckInStrip", default: true)
        )
        _showTransactionStatusFilters = Published(
            initialValue: persistedBool(
                TransactionStatusFilter.stripVisibilityDefaultsKey, default: true
            )
        )
        _transactionStatusFilter = Published(initialValue: TransactionStatusFilter.resolved(
            from: defaults.string(forKey: TransactionStatusFilter.defaultsKey)
        ))
        _showTransactionImpactCue = Published(
            initialValue: persistedBool("showTransactionImpactCue", default: true)
        )
        _showOverspentBadge = Published(
            initialValue: persistedBool("showOverspentBadge", default: true)
        )
        _showBalancePills = Published(
            initialValue: budgetSetting("showBalancePills", default: true)
        )
        _showGoalIcons = Published(
            initialValue: budgetSetting("showGoalIcons", default: true)
        )
        _showAccountProgressBars = Published(initialValue: Self.loadAccountProgressBars())
        _hideIncomeGroup = Published(
            initialValue: budgetSetting("hideIncomeGroup", default: false)
        )
        _conventionalAmountEntry = Published(
            initialValue: budgetSetting("conventionalAmountEntry", default: false)
        )
        _useCalculatorKeypad = Published(
            initialValue: persistedBool("useCalculatorKeypad", default: false)
        )
        _suggestCategoryFromPayeeHistory = Published(
            initialValue: persistedBool("suggestCategoryFromPayeeHistory", default: true)
        )
        _hideBalances = Published(
            initialValue: persistedBool("hideBalances", default: false)
        )
        _shakeToHideBalances = Published(
            initialValue: persistedBool("shakeToHideBalances", default: false)
        )
        _hideDecimalPlaces = Published(
            initialValue: persistedBool("hideDecimalPlaces", default: false)
        )
        _recordPayeeLocations = Published(
            initialValue: persistedBool("recordPayeeLocations", default: true)
        )
        _homeLocation = Published(initialValue: Self.loadHomeLocation(from: defaults))
        // bool(forKey:) defaults to false — the correct opt-in default.
        _hideZeroBudgetCategories = Published(initialValue: defaults
            .bool(forKey: "hideZeroBudgetCategories"))
        _showHiddenCategories = Published(
            initialValue: budgetSetting("showHiddenCategories", default: false)
        )
        _showAccountRunningBalance = Published(
            initialValue: budgetSetting("showAccountRunningBalance", default: true)
        )
        _hideClosedAccounts = Published(initialValue: defaults
            .bool(forKey: "hideClosedAccounts"))

        var token = loadAndMigrateAuthToken()
        // The Keychain outlives a deleted app and UserDefaults doesn't, so a
        // token with no server URL is what a reinstall leaves behind. It can't
        // reach any server, and the encryption keys beside it would open
        // budgets without asking for their password. Drop both and start
        // signed out.
        if token != nil, serverURL.isEmpty {
            try? Keychain.remove(for: "authToken")
            EncryptionKeyManager.removeAll()
            token = nil
        }

        // Configure the saved server session independently of the active-budget
        // load. App Intents can target a different local budget before that load
        // finishes, and its writer must not start syncing until credentials exist.
        let savedSessionTask: Task<Void, Never>? = if let token {
            Task { await configureSavedSession(token: token) }
        } else {
            nil
        }
        self.savedSessionTask = savedSessionTask

        // Load local budget if available. The saved session is configured first,
        // so the initial sync below is authenticated.
        if let budgetId = currentBudgetId, fileManager.budgetExists(budgetId) {
            // Set before the task so the very first render already knows the
            // numbers it is about to draw are provisional (GH #126).
            isInitialSyncing = true
            loadTaskBudgetId = budgetId
            loadTask = Task {
                await savedSessionTask?.value
                await loadLocalBudget(budgetId)
                // On a cold launch the scene becomes .active before
                // loadLocalBudget has wired syncClient, so the scenePhase
                // foreground sync no-ops. Sync here once the client exists.
                await syncOnForeground()
                isInitialSyncing = false
            }
        }
    }

    /// Configure server URL and token for sync to work on launch and app resume
    private func configureSavedSession(token: String) async {
        // Normalize here too: the field persists raw text per keystroke, and
        // only connect() normalizes — a value saved between connect and login
        // would otherwise fail validation on every subsequent launch.
        await applyConnectionOptionsToClientNow()
        try? await serverClient.configure(
            serverURL: serverURL,
            fallbackServerURL: Self.normalizedServerURL(fallbackServerURL)
        )
        await serverClient.setToken(token)
        isConnected = true
    }

    private init(forPreview: Void) {
        // Empty preview store — no UserDefaults reads, no auto-load.
    }

    #if DEBUG
    private enum PreviewMode {
        case loadPersistedPreferences
    }

    private init(forPreview mode: PreviewMode) {
        switch mode {
        case .loadPersistedPreferences:
            _categoryStatusDotColors = Published(
                initialValue: Self.loadCategoryStatusDotColors(from: UserDefaults.standard)
            )
            _hiddenBudgetProgressCategoryIDs = Published(
                initialValue: Self.loadHiddenBudgetProgressCategoryIDs(from: UserDefaults.standard)
            )
            clientCertificate = Self.loadPersistedClientCertificate()
        }
    }
    #endif

    // MARK: - Custom Headers

    private static let customHeadersKey = "customHeaders"

    /// Load persisted headers from the Keychain. Best-effort: returns empty on
    /// any decode failure so a corrupt entry never blocks startup.
    private static func loadPersistedCustomHeaders() -> [CustomHeader] {
        guard let json = Keychain.get(for: customHeadersKey),
              let data = json.data(using: .utf8),
              let headers = try? JSONDecoder().decode([CustomHeader].self, from: data) else {
            return []
        }
        return headers
    }

    private func persistCustomHeaders() {
        // Drop rows the user left completely blank so they don't accumulate.
        let meaningful = customHeaders.filter {
            !$0.name.trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard !meaningful.isEmpty else {
            try? Keychain.remove(for: Self.customHeadersKey)
            return
        }
        if let data = try? JSONEncoder().encode(meaningful),
           let json = String(data: data, encoding: .utf8) {
            try? Keychain.set(json, for: Self.customHeadersKey)
        }
    }

    /// The current header set in the representation used by ActualServerClient.
    /// Values stay in the Keychain-backed model and are never sent to diagnostics.
    private var currentCustomHeadersForClient: [(name: String, value: String)] {
        customHeaders
            .map { (name: $0.name.trimmingCharacters(in: .whitespaces),
                    value: $0.value.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.name.isEmpty }
    }

    /// Push the current header set to the network client for live edits.
    private func applyCustomHeadersToClient() {
        let headers = currentCustomHeadersForClient
        Task { await serverClient.setCustomHeaders(headers) }
    }

    /// Apply headers before configuring or probing a server, so the first request
    /// cannot race an asynchronous property update. The client certificate goes
    /// with them for the same reason: a proxy that requires one rejects the
    /// first request without it.
    private func applyConnectionOptionsToClientNow() async {
        await serverClient.setCustomHeaders(currentCustomHeadersForClient)
        await serverClient.setClientCertificate(clientCertificate)
    }

    // MARK: - Client Certificate

    private static let clientCertificateKey = "clientCertificate"

    /// Best-effort like the headers: a corrupt entry never blocks startup.
    private static func loadPersistedClientCertificate() -> ClientCertificate? {
        guard let json = Keychain.get(for: clientCertificateKey) else { return nil }
        return try? JSONDecoder().decode(ClientCertificate.self, from: Data(json.utf8))
    }

    /// Publish only after the Keychain succeeds. Otherwise a failed removal
    /// would appear to work until the old identity returns at next launch.
    func setClientCertificate(
        _ certificate: ClientCertificate?,
        persist: @MainActor (ClientCertificate?) throws -> Void = BudgetStore.persistClientCertificate
    ) throws {
        try persist(certificate)
        clientCertificate = certificate
        Task { await serverClient.setClientCertificate(certificate) }
    }

    private static func persistClientCertificate(_ certificate: ClientCertificate?) throws {
        if let certificate {
            let data = try JSONEncoder().encode(certificate)
            try Keychain.set(String(decoding: data, as: UTF8.self), for: clientCertificateKey)
        } else {
            try Keychain.remove(for: clientCertificateKey)
        }
    }

    // MARK: - Server Connection

    func connect() async {
        let normalized = Self.normalizedServerURL(serverURL)
        let normalizedFallback = Self.normalizedServerURL(fallbackServerURL)
        guard !normalized.isEmpty else {
            error = String(localized: "Please enter a server URL")
            return
        }
        if normalized != serverURL {
            serverURL = normalized
        }
        if normalizedFallback != fallbackServerURL {
            fallbackServerURL = normalizedFallback
        }

        isLoading = true
        error = nil

        do {
            await applyConnectionOptionsToClientNow()
            try await serverClient.configure(
                serverURL: normalized,
                fallbackServerURL: normalizedFallback
            )
        } catch {
            self.error = error.localizedDescription
            isLoading = false
            return
        }

        isLoading = false
    }

    /// Reconfigures an authenticated session without logging out or touching
    /// its downloaded budget. Publish the new addresses only after both URLs
    /// validate and the live client accepts them.
    func updateServerConnection(
        serverURL newServerURL: String,
        fallbackServerURL newFallbackServerURL: String
    ) async -> Bool {
        let normalized = Self.normalizedServerURL(newServerURL)
        let normalizedFallback = Self.normalizedServerURL(newFallbackServerURL)
        guard !normalized.isEmpty else {
            error = String(localized: "Please enter a server URL")
            return false
        }
        guard Self.isValidServerURL(normalized) else {
            error = ActualServerError.invalidURL.localizedDescription
            return false
        }
        guard normalizedFallback.isEmpty || Self.isValidServerURL(normalizedFallback) else {
            error = ActualServerError.invalidFallbackURL.localizedDescription
            return false
        }

        isLoading = true
        error = nil
        defer { isLoading = false }

        let previousServerURL = serverURL
        let previousFallbackServerURL = fallbackServerURL
        do {
            await applyConnectionOptionsToClientNow()
            if normalized != previousServerURL {
                // Probe the primary without fallback so an unreachable edit
                // cannot be accepted merely because its alternate responds.
                try await serverClient.configure(serverURL: normalized)
                do {
                    _ = try await serverClient.fetchLoginMethods()
                } catch let probeError as ActualServerError where probeError.isConnectionFailure {
                    // A transport failure means the replacement address cannot
                    // be used. Restore the live client before leaving the saved
                    // connection untouched.
                    try? await serverClient.configure(
                        serverURL: previousServerURL,
                        fallbackServerURL: previousFallbackServerURL
                    )
                    self.error = probeError.localizedDescription
                    return false
                } catch {
                    // A server that answers but lacks this endpoint is reachable;
                    // older Actual versions and route-stripping proxies are valid.
                }
            }
            try await serverClient.configure(
                serverURL: normalized,
                fallbackServerURL: normalizedFallback
            )
            serverURL = normalized
            fallbackServerURL = normalizedFallback
            refreshServerCapabilities()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Trims whitespace and prepends `https://` if the user omitted a scheme.
    /// Empty input stays empty so callers can still detect "missing URL".
    static func normalizedServerURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.range(of: "^[A-Za-z][A-Za-z0-9+\\-.]*://", options: .regularExpression) != nil {
            return trimmed
        }
        return "https://" + trimmed
    }

    private nonisolated static func isValidServerURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        return url.scheme != nil && url.host != nil
    }

    func login(password: String) async {
        isLoading = true
        error = nil

        do {
            let token = try await serverClient.login(password: password)
            try? Keychain.set(token, for: "authToken")
            isConnected = true
            await fetchRemoteBudgets()
        } catch {
            self.error = error.localizedDescription
            isConnected = false
        }

        isLoading = false
    }

    /// What Connect does on both sign-in screens: apply the address, find out
    /// how the server signs in, then sign in with the password when that's
    /// the active method. An OpenID server is left for its own button.
    func connectAndSignIn(password: String) async {
        await connect()
        guard error == nil else { return }
        // The probe can wait out a request timeout; keep Connect busy so a
        // second tap doesn't start a second sign-in.
        isLoading = true
        await checkLoginMethods()
        isLoading = false
        // A probe that couldn't reach the server has already explained why;
        // don't repeat the same failure as a login attempt.
        guard error == nil else { return }
        if passwordLoginActive, !password.isEmpty {
            await login(password: password)
        }
    }

    /// The login methods a server is assumed to offer when the probe can't tell
    /// us — password auth is the safe assumption and keeps the flow usable.
    private static let passwordOnlyLoginMethods = [
        LoginMethod(method: "password", displayName: "Password", active: 1),
    ]

    /// Probe the configured server for its available login methods so the UI can
    /// offer password and/or OpenID sign-in. Best-effort: on failure we fall back
    /// to password-only so the existing flow keeps working.
    func checkLoginMethods() async {
        do {
            availableLoginMethods = try await serverClient.fetchLoginMethods()
        } catch ActualServerError.authProxyBlocked {
            // Surface the actionable hint proactively rather than waiting for the
            // login attempt to fail with the same cryptic-looking response.
            error = ActualServerError.authProxyBlocked.localizedDescription
            availableLoginMethods = Self.passwordOnlyLoginMethods
        } catch let probeError as ActualServerError where probeError.isConnectionFailure {
            // The server isn't reachable, so falling back to password login
            // would fail identically. Say why now — otherwise tapping Connect
            // with an empty password looks like it did nothing at all.
            error = probeError.localizedDescription
            availableLoginMethods = Self.passwordOnlyLoginMethods
        } catch {
            // Reachable, but the probe was unusable: older servers without the
            // endpoint, or a proxy stripping the route. Stay quiet and let the
            // login attempt report anything that's actually wrong.
            logger.error("Failed to fetch login methods: \(error.localizedDescription, privacy: .public)")
            availableLoginMethods = Self.passwordOnlyLoginMethods
        }
        // Only relevant when OpenID is offered; cheap enough to always refresh.
        if supportsOpenIDLogin {
            ownerExists = await serverClient.fetchOwnerCreated()
        }
    }

    /// Quiet login-methods probe for the URL still being typed on the connect
    /// screen, so OpenID is offered before any password attempt — upstream
    /// fetches login methods as soon as the server URL is set. Leaves the
    /// field's text alone and stays quiet on failure: Connect re-probes through
    /// `checkLoginMethods()` and reports what's wrong.
    func discoverLoginMethods() async {
        let probedURL = serverURL
        let normalized = Self.normalizedServerURL(probedURL)
        guard !isConnected, Self.isValidServerURL(normalized) else { return }
        await applyConnectionOptionsToClientNow()
        // Same configuration connect() applies, so a probe that lands after
        // Connect can't drop the fallback from the live client.
        try? await serverClient.configure(
            serverURL: normalized,
            fallbackServerURL: Self.normalizedServerURL(fallbackServerURL)
        )
        let methods = try? await serverClient.fetchLoginMethods()
        // The user kept typing or connected meanwhile; this answer is stale.
        guard serverURL == probedURL, !isConnected else { return }
        // A failed probe says nothing about the server, so keep what the last
        // successful probe found rather than hiding a working OpenID button.
        guard let methods else { return }
        availableLoginMethods = methods
        if supportsOpenIDLogin {
            ownerExists = await serverClient.fetchOwnerCreated()
        }
    }

    /// Run the OpenID/OAuth browser sign-in flow end to end: ask the server for
    /// an authorization URL, present it via `ASWebAuthenticationSession`, then
    /// persist the returned token exactly like a password login.
    /// - Parameter firstTimePassword: only needed when the server also has
    ///   password auth and no users exist yet (first login).
    func loginWithOpenID(firstTimePassword: String?) async {
        // The address or fallback may have changed since the last probe.
        await connect()
        guard error == nil else { return }
        isLoading = true

        do {
            let authURL = try await serverClient.beginOpenIDLogin(
                returnURL: OpenIDAuthenticator.returnURL,
                firstTimePassword: requiresServerPassword ? firstTimePassword : nil
            )
            guard let authenticator = OpenIDAuthenticator.make() else {
                throw OpenIDAuthError.noWindow
            }
            let token = try await authenticator.authenticate(authorizationURL: authURL)

            await serverClient.setToken(token)
            try? Keychain.set(token, for: "authToken")
            isConnected = true
            await fetchRemoteBudgets()
        } catch OpenIDAuthError.cancelled {
            // User dismissed the browser sheet — not an error worth surfacing.
        } catch {
            self.error = error.localizedDescription
            isConnected = false
        }

        isLoading = false
    }

    /// Clear the server session and, by default, wipe all local budget data.
    /// - Parameter clearLocalData: pass `false` to keep budget files on disk
    ///   (the demo entry point clears the session without destroying data;
    ///   only an explicit Disconnect wipes it).
    func logout(clearLocalData: Bool = true) async {
        isEndingServerSession = true
        #if DEBUG
        logoutStartedForTesting?()
        #endif
        await cancelIntentBudgetDownloads()
        // Cancel an in-flight push before closing writers that may be waiting
        // for it; queued CRDT messages remain durable in SQLite.
        await syncClient?.cancelPendingSync()
        // Block new headless writers until every local budget file is safe to remove.
        await intentWriterRegistry.closeAll(rejectNewWriters: true)
        if let savedSessionTask {
            await savedSessionTask.value
        }
        await serverClient.setToken(nil)
        await diagnosticLog.clear()
        try? Keychain.remove(for: "authToken")
        // Defensively remove any legacy UserDefaults copy
        UserDefaults.standard.removeObject(forKey: "authToken")

        // Close the open database and sync client BEFORE touching files.
        // A deleted-but-open database stays readable through its fd (the
        // "vnode unlinked" hazard downloadBudget also guards against), and a
        // live sync client would let the next foreground refresh republish
        // the wiped budget's data from that orphaned connection.
        await closeCurrentBudget()

        if clearLocalData {
            // Wipe every locally-synced budget's database and metadata from
            // disk — disconnecting should leave nothing behind, not just the
            // auth token (GH: disconnect should clear local data). Encrypted
            // budgets' Keychain keys go too: they must not outlive the files
            // they unlock.
            for local in fileManager.listLocalBudgets() {
                if let fileId = local.cloudFileId {
                    try? EncryptionKeyManager.remove(fileId: fileId)
                }
                try? fileManager.deleteBudget(local.id)
                AccountIconCustomizationStore.shared.clear(budgetID: local.id)
                forgetCachedCurrencyCode(for: local.id)
                forgetAppleWalletLinks(for: local.id)
                forgetDeviceBankSyncLinks(for: local.cloudFileId ?? local.id)
                forgetBudgetSettings(for: local.id)
            }

            // The SimpleFIN access key goes too, for the same reason the
            // encryption keys above do: it's a bearer credential for live bank
            // data, and disconnecting should leave nothing behind that still
            // reaches the previous person's accounts.
            try? SimpleFINCredentials.clear()
            isSimpleFINConfigured = false
        }

        isConnected = false
        // A list request still in flight is for the server being left; the
        // next sign-in must not join it.
        remoteBudgetsFetch?.cancel()
        remoteBudgetsFetch = nil
        remoteBudgets = []
        remoteBudgetsLoadFailed = false
        // Re-probe on the next connection in case the server URL changes.
        availableLoginMethods = []
        ownerExists = true
        await intentWriterRegistry.allowNewWriters()
        isEndingServerSession = false
    }

    /// End a running bank sync, close intent writers and cancel sync before
    /// releasing or replacing database files.
    private func releaseBudgetConnections(alsoClosing budgetId: String? = nil) async {
        let budgetIds = Set(
            [loadedBudgetId, databaseBudgetId, currentBudgetId, budgetId].compactMap(\.self)
        )
        let syncClientToClose = syncClient
        let catchUpTask = budgetCatchUpTask
        budgetCatchUpTask = nil
        loadedBudgetId = nil
        bankSyncSetupFailed = false
        // Before the budget's connections close: a bank sync writes through them.
        await endRunningBankSync()

        catchUpTask?.cancel()
        // A headless write can be awaiting its network push. Cancel that push
        // before joining writer.close(), or an offline server stalls a switch.
        await syncClientToClose?.cancelPendingSync()
        for id in budgetIds {
            await intentWriterRegistry.close(budgetId: id)
        }
        await catchUpTask?.value
    }

    /// Close whatever budget is open and return to the "select a budget" empty
    /// state, leaving the server session alone. Tears down the database and
    /// sync client first (see logout's vnode-unlink comment) and then clears
    /// everything loaded in memory, so nothing from the old budget lingers in
    /// the UI. The dataVersion bump makes views that cache their own fetches
    /// drop them.
    private func closeCurrentBudget() async {
        await releaseBudgetConnections()
        syncStateCancellable?.cancel()
        syncStateCancellable = nil
        syncClient = nil
        database = nil

        backups = []
        syncDetachedByRestore = false
        currentBudgetId = nil
        requestedBudgetMonth = nil
        currentBudgetMonth = nil
        goalProgressTargets = [:]
        widgetBudgetMonth = nil
        widgetMonthToDateSpending = nil
        accounts = []
        accountGroups = []
        transactions = []
        uncategorizedCount = 0
        categoryGroups = []
        payees = []
        tags = []
        tagSummaries = []
        schedulesLoaded = false
        scheduleLoadError = nil
        syncStatus.state = .idle
        syncStatus.lastSyncTime = nil
        // No budget left to catch up — an in-flight initial sync's banner must
        // not outlive the budget it described.
        isInitialSyncing = false
        dataVersion += 1
        clearWidgetSnapshot()
        // Delivery is device-wide FinanceKit state, and with no budget loaded
        // autoSyncAppleWalletAccounts can't run to turn it off; the next
        // budget's first sync turns it back on if that budget has Wallet links.
        updateWalletBackgroundDelivery(enabled: false)
    }

    // MARK: - Budget Deletion

    /// Delete a budget's local copy — database, metadata, and backups — and
    /// any device-side state for it, leaving the server file untouched so it
    /// can be downloaded again. Deleting the currently open budget closes it
    /// and returns the app to the "select a budget" empty state.
    func removeLocalBudget(cloudFileId: String) async {
        localBudgetsBeingRemoved.insert(cloudFileId)
        defer { localBudgetsBeingRemoved.remove(cloudFileId) }
        await cancelIntentBudgetDownload(for: cloudFileId)
        guard let local = fileManager.listLocalBudgets().first(
            where: { $0.cloudFileId == cloudFileId }
        ) else {
            try? EncryptionKeyManager.remove(fileId: cloudFileId)
            forgetDeviceBankSyncLinks(for: cloudFileId)
            return
        }
        // Reject new shortcut writers before closing the current one. Otherwise a
        // caller waiting on an opening writer could reopen it just before deletion.
        await intentWriterRegistry.closeAndReject(budgetId: local.id)
        // The derived encryption key must not outlive the budget.
        try? EncryptionKeyManager.remove(fileId: cloudFileId)

        if local.id == currentBudgetId {
            // Best-effort push of unsynced local edits before the database
            // holding them is destroyed; offline they're still lost, which the
            // confirmation dialog warns about. Only the open budget has a live
            // sync client — a closed budget's pending messages can't be sent.
            await flushPendingSync()
            // Close before deleting files — same vnode-unlink hazard as logout.
            await closeCurrentBudget()
        } else if local.id == databaseBudgetId {
            // currentBudgetId may already point at the next budget while the
            // previous database is still attached during its load transition.
            await releaseBudgetConnections(alsoClosing: local.id)
            syncStateCancellable?.cancel()
            syncStateCancellable = nil
            syncClient = nil
            database = nil
        }

        do {
            try fileManager.deleteBudget(local.id)
            AccountIconCustomizationStore.shared.clear(budgetID: local.id)
        } catch {
            await intentWriterRegistry.allowWriters(for: local.id)
            logger.error(
                "Failed to remove local budget \(local.id, privacy: .private): \(error.localizedDescription, privacy: .public)"
            )
            return
        }
        await intentWriterRegistry.allowWriters(for: local.id)
        forgetCachedCurrencyCode(for: local.id)
        forgetAppleWalletLinks(for: local.id)
        forgetDeviceBankSyncLinks(for: cloudFileId)
        forgetBudgetSettings(for: local.id)
    }

    /// Delete a budget's file on the Actual server — for every client — then
    /// remove this device's copy and its list row. Returns nil on success, or
    /// a user-facing message so the confirmation sheet can stay open (see
    /// `error`: form-local failures stay in the presenting view).
    func deleteServerBudget(_ remoteBudget: RemoteBudget) async -> String? {
        do {
            try await serverClient.deleteFile(fileId: remoteBudget.id)
        } catch ActualServerError.fileNotFound {
            // Already gone on the server (deleted from another client) —
            // finish the local half below so the stale row heals.
        } catch {
            return error.localizedDescription
        }
        await removeLocalBudget(cloudFileId: remoteBudget.id)
        remoteBudgets.removeAll { $0.id == remoteBudget.id }
        return nil
    }

    /// Load the auth token, migrating from UserDefaults to Keychain on first run.
    private func loadAndMigrateAuthToken() -> String? {
        if let token = Keychain.get(for: "authToken") {
            return token
        }
        if let legacyToken = UserDefaults.standard.string(forKey: "authToken") {
            try? Keychain.set(legacyToken, for: "authToken")
            UserDefaults.standard.removeObject(forKey: "authToken")
            return legacyToken
        }
        return nil
    }

    // MARK: - Budget Management

    /// `inBackground` is for a request nobody asked for: its failure only sets
    /// `remoteBudgetsLoadFailed`, so working offline isn't met with an alert.
    func fetchRemoteBudgets(inBackground: Bool = false) async {
        await ensureSavedSessionReady()
        #if DEBUG
        // This UI test seeds a connected session without a server behind it.
        // Keep the production view lifecycle intact while avoiding a request
        // that can only time out and raise an unrelated alert.
        if CommandLine.arguments.contains("-connectedServerSettings") {
            return
        }
        #endif
        // Signing in and the budget section appearing both ask for the list
        // at the same moment. Share one request, so the first to finish can't
        // clear the spinner or the error out from under the other.
        if let remoteBudgetsFetch {
            // Someone is now waiting on what started in the background.
            if !inBackground {
                remoteBudgetsFetchReportsError = true
            }
            return await remoteBudgetsFetch.value
        }
        remoteBudgetsFetchReportsError = !inBackground
        let fetch = Task {
            await loadRemoteBudgets()
            // Cleared here, not by the caller: a refresh arriving before the
            // caller resumed would join a fetch that has already finished. A
            // cancelled fetch was dropped by logout and may have a successor.
            if !Task.isCancelled {
                remoteBudgetsFetch = nil
            }
        }
        remoteBudgetsFetch = fetch
        await fetch.value
    }

    private var remoteBudgetsFetch: Task<Void, Never>?

    /// Whether the running budget list request shows its failure to the user.
    private var remoteBudgetsFetchReportsError = true

    /// Set while `loadDemoData` swaps an open budget for the demo, when no
    /// budget is open only in passing.
    @Published private(set) var isReplacingBudgetWithDemo = false

    /// Whether the last request for the server's budget list failed, so the
    /// budget section can tell "couldn't ask" apart from "the server has none".
    @Published private(set) var remoteBudgetsLoadFailed = false

    private func loadRemoteBudgets() async {
        isLoading = true
        if remoteBudgetsFetchReportsError {
            error = nil
        }

        do {
            let files = try await serverClient.listFiles()
            try Task.checkCancellation()
            remoteBudgets = files.map { file in
                RemoteBudget(
                    id: file.fileId,
                    name: file.name,
                    groupId: file.groupId,
                    isEncrypted: file.encryptKeyId != nil
                )
            }
            remoteBudgetsLoadFailed = false
        } catch {
            // Cancelled by logout: this answer belongs to the old session.
            if !Task.isCancelled {
                if remoteBudgetsFetchReportsError {
                    self.error = error.localizedDescription
                }
                remoteBudgetsLoadFailed = true
            }
        }

        isLoading = false
    }

    func downloadBudget(_ remoteBudget: RemoteBudget) async {
        // Outside the download spinner: the budget is on screen from here, it
        // just isn't caught up yet.
        if await downloadAndOpen(remoteBudget) {
            await runInitialSync()
        } else {
            await reopenCurrentBudgetAfterFailedDownload(of: remoteBudget.id)
        }
    }

    // MARK: - Sync reset

    /// The budget the download-again question is on screen for. Answering it
    /// is the consent to lose what hasn't synced.
    @Published var budgetIdToRedownload: String?

    /// The budget already asked about unprompted, so it is asked once.
    private var redownloadPromptedBudgetId: String?

    /// Asks unprompted, once whatever is on screen is closed.
    private func askToDownloadAgainWhenIdle() async {
        let budgetId = currentBudgetId
        while UIApplication.shared.isPresentingModally {
            try? await Task.sleep(for: .seconds(1))
        }
        guard budgetId == currentBudgetId, syncStatus.state == .needsRedownload else { return }
        budgetIdToRedownload = budgetId
    }

    /// Replaces the open budget with the server's current copy, keeping a
    /// backup of this one. Returns the budget instead when its new encryption
    /// password is needed first.
    func downloadAgain(_ budgetId: String) async -> RemoteBudget? {
        guard budgetId == currentBudgetId, downloadingBudgetId == nil, let database,
              let fileId = currentLocalBudget?.cloudFileId else { return nil }
        do {
            let info = try await serverClient.getFileInfo(fileId: fileId)
            // Halfway through a reset there is no sync group yet, and a copy
            // taken now could never sync.
            guard info.deleted == 0, let groupId = info.groupId else { throw ActualServerError.fileNotFound }
            // Unconditional: a freshly reset file has no sync watermark, so after
            // a relaunch unsynced changes can't be told from synced ones.
            // Nothing is replaced unless this succeeds.
            try await backupService.makeBackup(budgetId: budgetId, database: database)
            await refreshBackups()
            let budget = RemoteBudget(
                id: fileId, name: info.name, groupId: groupId, isEncrypted: info.encryptMeta != nil
            )
            if let keyId = info.encryptMeta?.keyId, EncryptionKeyManager.load(fileId: fileId)?.keyId != keyId {
                return budget
            }
            await downloadBudget(budget)
        } catch {
            self.error = error.localizedDescription
        }
        return nil
    }

    private func reopenCurrentBudgetAfterFailedDownload(of fileId: String) async {
        guard database == nil, let budgetId = currentBudgetId,
              currentLocalBudget?.cloudFileId == fileId else { return }
        let failure = error
        await loadLocalBudget(budgetId)
        error = failure
    }

    /// Downloads, imports and loads a budget. Returns whether it actually got
    /// opened, so the initial sync runs only when there is something to catch
    /// up.
    private func downloadAndOpen(_ remoteBudget: RemoteBudget) async -> Bool {
        guard !isEndingServerSession else { return false }
        // An explicit UI download supersedes any headless download of this
        // file. Wait for it to release the importer before replacing the DB.
        downloadingBudgetId = remoteBudget.id
        if let task = intentBudgetDownloads[remoteBudget.id] {
            task.cancel()
            _ = await task.result
        }
        let targetLocalBudgetID = fileManager.listLocalBudgets()
            .first(where: { $0.cloudFileId == remoteBudget.id })?.id
        await releaseBudgetConnections(alsoClosing: targetLocalBudgetID)
        isLoading = true
        error = nil

        // Close existing database before importing (prevents "vnode unlinked" error)
        syncStateCancellable?.cancel()
        syncStateCancellable = nil
        syncClient = nil
        database = nil

        var opened = false

        do {
            var loadedKey: LoadedKey?
            if remoteBudget.isEncrypted {
                guard let key = EncryptionKeyManager.load(fileId: remoteBudget.id) else {
                    self.error = String(localized: "This budget is encrypted. Enter its encryption password to open it.")
                    isLoading = false
                    downloadingBudgetId = nil
                    return false
                }
                loadedKey = key
            }

            // Download the (possibly encrypted) ZIP blob.
            var zipData = try await serverClient.downloadFile(fileId: remoteBudget.id)

            // Decrypt the whole blob for encrypted budgets.
            if let loadedKey {
                let info = try await serverClient.getFileInfo(fileId: remoteBudget.id)
                guard let meta = info.encryptMeta else {
                    throw ActualServerError.invalidResponse
                }
                guard meta.keyId == loadedKey.keyId else {
                    try? EncryptionKeyManager.remove(fileId: remoteBudget.id)
                    self.error = String(localized: "This budget's encryption key has changed. Re-enter the password.")
                    isLoading = false
                    downloadingBudgetId = nil
                    return false
                }
                guard let iv = meta.iv, let authTag = meta.authTag else {
                    throw ActualServerError.invalidResponse
                }
                zipData = try SyncEncryption.decrypt(
                    ciphertext: zipData, ivBase64: iv, authTagBase64: authTag, using: loadedKey.key
                )
            }

            if let targetLocalBudgetID {
                await preserveDeviceBankSyncLinksBeforeBudgetReplacement(for: targetLocalBudgetID)
            }

            let metadata = try await fileManager.importBudget(
                from: zipData, fileId: remoteBudget.id, groupId: remoteBudget.groupId,
                encryptionKeyId: loadedKey?.keyId
            )
            currentBudgetId = metadata.id
            isInitialSyncing = true
            opened = true
            redownloadPromptedBudgetId = nil
            // The initial sync below can pull weeks of history, and this file's
            // messages_crdt rowids come from whichever client uploaded it, so a
            // watermark left by a previous copy of the same budget points at
            // unrelated messages — high enough to pass the detector's guard, low
            // enough to announce all that history as new transactions.
            NewTransactionDetector.forgetWatermark(budgetId: metadata.id)
            await loadLocalBudget(metadata.id)
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
        downloadingBudgetId = nil
        return opened
    }

    /// Preserve device-local identities before import deletes the previous SQLite file.
    /// The scoped connection is released before BudgetFileManager replaces db.sqlite.
    private func preserveDeviceBankSyncLinksBeforeBudgetReplacement(for budgetId: String) async {
        guard fileManager.budgetExists(budgetId) else { return }
        do {
            let existingDatabase = try BudgetDatabase(path: fileManager.databasePath(for: budgetId))
            // A budget not opened since the app-owned store was added has its
            // links in this table alone, with no legacy key to migrate.
            try await persistDeviceBankSyncLinks(
                existingDatabase.fetchBankSyncLocalLinks(),
                for: bankSyncBudgetFileId(for: budgetId)
            )
            try await migrateLegacyAppleWalletLinksIfNeeded(
                database: existingDatabase,
                budgetId: budgetId
            )
        } catch {
            // The downloaded copy is the recovery path for a damaged local DB.
            // Keep any device-owned mappings already saved and never block import.
            logger.warning(
                "Could not preserve Wallet links from the previous database: \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    /// The first sync after a budget is opened. A downloaded budget is a server
    /// snapshot that can trail the server's message log by hours or days, so
    /// catch it up immediately instead of leaving those figures on screen until
    /// the next foreground or pull-to-refresh — which is how "outdated numbers"
    /// survived a fresh setup (GH #126).
    private func runInitialSync() async {
        defer { isInitialSyncing = false }
        guard syncClient != nil else { return }
        await sync()
    }

    /// Validate an encryption password for a budget, persist the derived key, then download it.
    /// Returns nil on success, or a user-facing error message on failure (so the sheet can stay open).
    func unlockAndOpen(_ remoteBudget: RemoteBudget, password: String) async -> String? {
        do {
            let keyInfo = try await serverClient.getKeyInfo(fileId: remoteBudget.id)
            let loaded = try await EncryptionKeyManager.deriveAndValidate(password: password, keyInfo: keyInfo)
            try EncryptionKeyManager.store(loaded, fileId: remoteBudget.id)
        } catch let e as EncryptionKeyError {
            return e.errorDescription
        } catch {
            return error.localizedDescription
        }
        // The sheet waits for the budget to open, not for its initial sync:
        // that catch-up can run for minutes on a long history, and holding
        // the sheet for it left the user on a frozen form with no way out.
        if await downloadAndOpen(remoteBudget) {
            Task { await runInitialSync() }
        } else {
            // Loading the budget reads the key back from the Keychain, so it
            // has to be stored before the download — but a key that opened
            // nothing must not stay behind, or the next attempt would skip
            // the password and retry on its own.
            try? EncryptionKeyManager.remove(fileId: remoteBudget.id)
            await reopenCurrentBudgetAfterFailedDownload(of: remoteBudget.id)
        }
        return error // any download error surfaced by downloadAndOpen
    }

    /// Mirror of upstream's validateBudgetName (util/budget-name.ts:23),
    /// checked against the names already on the server (and local files).
    nonisolated static func budgetNameError(_ name: String, existingNames: [String]) -> String? {
        if name.isEmpty {
            return String(localized: "Budget name cannot be blank")
        }
        if name.count > 100 {
            return String(localized: "Budget name is too long (max length 100)")
        }
        if existingNames.contains(name) {
            return String(format: String(localized: "\u{201C}%@\u{201D} already exists"), name)
        }
        return nil
    }

    /// Create a new empty budget file from the bundled blank template,
    /// register it on the server, and open it. Mirrors upstream's
    /// createBudget followed by cloudStorage.upload (budgetfiles/app.ts:400,
    /// cloud-storage.ts:289): the upload's fresh cloudFileId plus the groupId
    /// the server assigns is what makes desktop and web treat the file as one
    /// of their own.
    ///
    /// ponytail: creation requires the server to be reachable. Upstream
    /// tolerates a failed upload because possiblyUpload retries later, but
    /// Actuali has no re-upload path yet, so a local-only file would be
    /// stranded unsyncable — instead a failed registration fails the whole
    /// create and removes the local files. The upgrade path is a general
    /// upload-on-sync retry.
    func createBudget(named rawName: String) async {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingNames = remoteBudgets.map(\.name)
            + fileManager.listLocalBudgets().compactMap(\.budgetName)
        if let message = Self.budgetNameError(name, existingNames: existingNames) {
            error = message
            return
        }
        guard let templateURL = Bundle.main.url(forResource: "blank-budget", withExtension: "sqlite") else {
            error = String(localized: "The blank budget template is missing from the app bundle.")
            return
        }

        isLoading = true
        error = nil

        // Whether /sync/upload-user-file completed: past that point the server
        // durably has the file, so a later local failure must not read as "the
        // create failed" — the budget exists and can simply be downloaded.
        var registeredOnServer = false
        var uploadOutcomeUnknown = false

        do {
            let metadata = try fileManager.createBudget(named: name, templateURL: templateURL)
            let cloudFileId = UUID().uuidString.lowercased()
            var uploadStarted = false
            func saveRegistration(groupId: String) throws {
                let registered = BudgetMetadata(
                    id: metadata.id,
                    budgetName: name,
                    cloudFileId: cloudFileId,
                    groupId: groupId,
                    resetClock: nil,
                    lastUploaded: Self.yearMonthDayFormatter.string(from: Date()),
                    encryptKeyId: nil
                )
                try JSONEncoder().encode(registered)
                    .write(to: fileManager.metadataPath(for: metadata.id))
            }
            do {
                let zipData = try fileManager.makeUploadArchive(for: metadata.id)
                uploadStarted = true
                let groupId = try await serverClient.uploadFile(
                    zipData: zipData, fileId: cloudFileId, name: name
                )
                registeredOnServer = true
                try saveRegistration(groupId: groupId)
            } catch {
                let uploadError = error
                let files: [ListFilesResponse.RemoteFile]? = if uploadStarted {
                    try? await serverClient.listFiles()
                } else {
                    []
                }
                if let remote = files?.first(where: { $0.fileId == cloudFileId }) {
                    registeredOnServer = true
                    guard let groupId = remote.groupId else { throw uploadError }
                    try saveRegistration(groupId: groupId)
                } else {
                    // The local copy is still blank. Remove it even when the
                    // server result is unknown: a committed copy can be
                    // downloaded later, while an unregistered local copy is
                    // invisible and permanently blocks this budget name.
                    uploadOutcomeUnknown = files == nil
                    try? fileManager.deleteBudget(metadata.id)
                    throw uploadError
                }
            }

            // Close the previous budget before switching, same as downloadBudget.
            await releaseBudgetConnections()
            syncStateCancellable?.cancel()
            syncStateCancellable = nil
            syncClient = nil
            database = nil

            currentBudgetId = metadata.id
            await loadLocalBudget(metadata.id)
            let loadError = error
            await fetchRemoteBudgets()
            if let loadError {
                self.error = loadError
            }
        } catch {
            if registeredOnServer {
                // The file exists server-side; surface it in the picker so one
                // tap downloads it instead of leaving an invisible orphan.
                await fetchRemoteBudgets()
                self.error = String(format: String(localized: "\u{201C}%@\u{201D} was created on your server, but couldn't be finished on this device: %@ Select it in Budget Selection to download it."), name, error.localizedDescription)
            } else if uploadOutcomeUnknown {
                self.error = String(localized: "The connection stopped before Actuali received the upload result. Reopen Connection & Data before you try again.")
            } else {
                self.error = error.localizedDescription
            }
        }

        isLoading = false
    }

    func loadLocalBudget(_ budgetId: String) async {
        budgetLoadCounts[budgetId, default: 0] += 1
        defer {
            let remaining = (budgetLoadCounts[budgetId] ?? 1) - 1
            if remaining > 0 {
                budgetLoadCounts[budgetId] = remaining
            } else {
                budgetLoadCounts[budgetId] = nil
                let waiters = budgetLoadWaiters.removeValue(forKey: budgetId) ?? []
                waiters.forEach { $0.resume() }
            }
        }
        #if DEBUG
        await budgetLoadStartedForTesting?()
        #endif
        // Release both the previously active writer and any cached writer for
        // this target before opening the file. A budget switch may have changed
        // currentBudgetId while the old connection is still the loaded one.
        await releaseBudgetConnections(alsoClosing: budgetId)
        if budgetId != DemoDataSeeder.budgetId {
            do {
                try DemoDataSeeder.removeSamplePendingImport()
            } catch {
                logger.error("Demo pending import cleanup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        isLoading = true
        isBudgetLoaded = false
        error = nil
        schedulesLoaded = false
        scheduleLoadError = nil
        let monthRequestGenerationBeforeLoad = budgetMonthRequestGeneration
        var published = false

        var db: BudgetDatabase?
        do {
            let dbPath = fileManager.databasePath(for: budgetId)
            let openedDb = try BudgetDatabase(path: dbPath)
            db = openedDb
            database = openedDb
            databaseBudgetId = budgetId

            // Fetch all data into locals first, then publish in one batch so
            // the UI never sees a torn snapshot if another load interleaves
            // at a suspension point.
            // Nil means the budget has no currency preference; an empty value
            // is Actual's explicit "None" setting.
            let fetchedCurrencyCode = try await openedDb.fetchCurrencyCode()
            let fetchedNumberFormat = try await openedDb.fetchPreference(id: "numberFormat")
            let budgetTypePreference = try await openedDb.fetchPreference(id: "budgetType")
            let fetchedBudgetType = BudgetType.fromPreference(budgetTypePreference)
            let fetchedUpcomingLength = try await openedDb.fetchUpcomingScheduledTransactionLength()
            let fetchedCreditCards = try await openedDb.fetchCreditCardConfigs()
            let fetchedLoans = try await openedDb.fetchLoanConfigs()
            let fetchedDeposits = try await openedDb.fetchDepositConfigs()
            let fetchedCardMappings = try await openedDb.fetchCardAccountMappings()
            let fetchedAccounts = try await openedDb.fetchAccounts()
            let fetchedAccountGroups = try await openedDb.fetchAccountGroups()
            let fetchedTransactions = try await openedDb.fetchTransactions()
            let fetchedUncategorizedCount = try await openedDb.fetchUncategorizedCount()
            let fetchedGroups = try await openedDb.fetchCategoryGroups()
            let fetchedPayees = try await openedDb.fetchPayees()
            let fetchedTags = await (try? openedDb.fetchTags(includeHidden: true)) ?? []
            // The widget snapshot published below lists upcoming bills, so
            // schedules must be in hand before it is written.
            let fetchedSchedules: ([ScheduleSummary], [String: ScheduleStatus], [String: Set<DayDate>])?
            let fetchedScheduleError: String?
            do {
                fetchedSchedules = try await fetchSchedules(database: openedDb, upcomingLength: fetchedUpcomingLength)
                fetchedScheduleError = nil
            } catch {
                fetchedSchedules = nil
                fetchedScheduleError = error.localizedDescription
            }
            let fetchedBudgetMonths = try await openedDb.fetchBudgetMonths()
            let currentMonth = fetchedBudgetMonths.currentMonth()
            let displayedMonth = budgetMonthRequestGeneration == monthRequestGenerationBeforeLoad
                ? lastViewedBudgetMonth ?? currentMonth
                : requestedBudgetMonth ?? lastViewedBudgetMonth ?? currentMonth
            let fetchedBudgetMonth = try await openedDb.fetchBudgetMonth(month: displayedMonth)
            let fetchedWidgetBudgetMonth = displayedMonth == currentMonth
                ? fetchedBudgetMonth
                : try await openedDb.fetchBudgetMonth(month: currentMonth)
            // A failed comparison read only drops the comparison, not the load.
            let fetchedWidgetMonthToDate = try? await Self.monthToDateSpending(
                in: openedDb, categoryIds: fetchedWidgetBudgetMonth.categoryBudgets.map(\.categoryId), now: Date(),
                months: spendingMonths(budget: fetchedBudgetMonths), budgetMonths: fetchedBudgetMonths
            )
            #if DEBUG
            await budgetMonthsFetchedForTesting?()
            #endif
            let fetchedGoalTemplatesFlag = try await openedDb.fetchPreference(
                id: "flags.goalTemplatesEnabled"
            ) == "true"
            let fetchedTargets = fetchedGoalTemplatesFlag
                ? await Self.goalTargets(database: openedDb, schedules: fetchedSchedules?.0 ?? [])
                : [:]
            let fetchedGoalTemplatesUIFlag = try await openedDb.fetchPreference(
                id: "flags.goalTemplatesUIEnabled"
            ) == "true"
            let fetchedCurrencyFlag = try await openedDb.fetchPreference(
                id: "flags.currency"
            ) == "true"

            // If a concurrent load replaced the database while we were
            // fetching (e.g. demo seed during launch), drop our stale snapshot.
            // Return without touching isLoading — the winning load owns the
            // spinner and clears it when it finishes.
            guard database === openedDb else { return }

            // The database stays authoritative whenever it has an answer, so a
            // currency changed on another client always wins here. The cache
            // only covers the gap: a freshly downloaded snapshot can predate
            // the CRDT preference messages that carry the setting, and without
            // it the previous budget's currency would stay on screen until the
            // first sync lands (GH #297).
            isPublishingReload = true
            if let fetchedCurrencyCode {
                currencyCode = fetchedCurrencyCode
                cacheCurrencyCode(fetchedCurrencyCode, for: budgetId)
            } else if let cached = cachedCurrencyCode(for: budgetId) {
                currencyCode = cached
            }
            if let fetchedNumberFormat,
               let parsedNumberFormat = ActualNumberFormat(rawValue: fetchedNumberFormat) {
                numberFormat = parsedNumberFormat
            } else {
                numberFormat = .commaDot
            }
            budgetType = fetchedBudgetType
            budgetMonths = fetchedBudgetMonths

            upcomingScheduledTransactionLength = fetchedUpcomingLength

            // Read the legacy keys on every load. A card already in the synced table
            // wins; the rest still migrate, so a partial failure really does retry.
            var legacyConfigs: [String: CreditCardConfig] = [:]
            let legacyDays = UserDefaults.standard.dictionary(forKey: "creditCardStatementDays_\(budgetId)") as? [String: Int] ?? [:]
            let legacyOffsets = UserDefaults.standard.dictionary(forKey: "creditCardDueOffsets_\(budgetId)") as? [String: Int] ?? [:]
            let legacyLimits = UserDefaults.standard.dictionary(forKey: "creditCardLimits_\(budgetId)") as? [String: Int] ?? [:]
            for (accountId, statementDay) in legacyDays where fetchedCreditCards[accountId] == nil {
                legacyConfigs[accountId] = CreditCardConfig(
                    statementDay: statementDay,
                    dueOffsetDays: legacyOffsets[accountId] ?? CreditCardCycle.defaultDueOffsetDays,
                    limit: legacyLimits[accountId]
                )
            }
            creditCardConfigs = fetchedCreditCards.merging(legacyConfigs) { synced, _ in synced }
            loanConfigs = fetchedLoans
            depositConfigs = fetchedDeposits

            var legacyCardMappings: [String: String] = [:]
            let savedCardMappings = UserDefaults.standard.dictionary(forKey: "cardAccountMappings_\(budgetId)") as? [String: String] ?? [:]
            for (keyword, accountId) in savedCardMappings {
                let cleaned = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                if fetchedCardMappings[cleaned] == nil {
                    legacyCardMappings[cleaned] = accountId
                }
            }
            cardAccountMappings = fetchedCardMappings.merging(legacyCardMappings) { synced, _ in synced }

            accounts = fetchedAccounts
            AccountIconCustomizationStore.shared.prune(
                accounts: Set(fetchedAccounts.map(\.id)), budgetID: budgetId
            )
            accountGroups = fetchedAccountGroups
            // Let observers establish their baseline before the transaction
            // publication is visible as a user change.
            isBudgetLoaded = true
            transactions = fetchedTransactions
            uncategorizedCount = fetchedUncategorizedCount
            categoryGroups = fetchedGroups
            payees = fetchedPayees
            // A month selected while the database reads were in flight is
            // newer than this initial current-month snapshot. Leave that
            // request and its fetch result intact instead of replacing it.
            if budgetMonthRequestGeneration == monthRequestGenerationBeforeLoad {
                requestedBudgetMonth = displayedMonth
                currentBudgetMonth = fetchedBudgetMonth
            }
            widgetMonthToDateSpending = fetchedWidgetMonthToDate
            widgetBudgetMonth = fetchedWidgetBudgetMonth
            publishSchedules(fetchedSchedules ?? ([], [:], [:]))
            schedulesLoaded = true
            scheduleLoadError = fetchedScheduleError
            assignIfChanged(\.goalProgressTargets, fetchedTargets)
            goalTemplatesEnabled = fetchedGoalTemplatesFlag
            goalTemplatesUIEnabled = fetchedGoalTemplatesUIFlag
            tags = fetchedTags
            dataVersion += 1
            isPublishingReload = false
            publishWidgetSnapshot()
            published = true
            Task { [weak self] in
                await self?.refreshTagSummaries()
            }

            // Linked feeds drive the sync buttons in the accounts UI. Without
            // this, a fresh launch hides them until something else happens to
            // refresh the data.
            await loadBankSyncAccounts()
            // A switch or close can happen while bank-link state is fetched.
            // Do not let this stale load configure sync for a database that no
            // longer belongs to the store.
            guard database === openedDb else { return }

            // Get file metadata for groupId
            // Note: budgetId is the internal ID (from metadata.json), but remoteBudgets uses server fileId
            // So we need to load the local metadata to get the cloudFileId for lookup
            let metadataPath = fileManager.metadataPath(for: budgetId)
            var groupId = ""
            var fileId: String = budgetId
            var encryptKeyId: String?

            if let metadataData = try? Data(contentsOf: metadataPath),
               let metadata = try? JSONDecoder().decode(BudgetMetadata.self, from: metadataData) {
                fileId = metadata.cloudFileId ?? budgetId
                groupId = metadata.groupId ?? ""
                encryptKeyId = metadata.encryptKeyId
                syncDetachedByRestore = (metadata.cloudFileId != nil && groupId.isEmpty)
            } else {
                syncDetachedByRestore = false
                logger.notice("Could not load metadata for budget \(budgetId, privacy: .private)")
            }

            if syncDetachedByRestore {
                // A restored backup: the server still has the old sync group,
                // so any sync with our nulled groupId earns a 400
                // file-has-reset and an endless retry loop. Leave sync
                // unconfigured until a re-download writes a fresh groupId.
                syncStateCancellable?.cancel()
                syncStateCancellable = nil
                syncClient = nil
                syncStatus.state = .idle
                logger.notice("Budget detached by restore - sync not configured")
            } else {
                logger.info("Configuring sync with fileId: \(fileId, privacy: .private), groupId: \(groupId, privacy: .private)")
                let nodeId = UserDefaults.standard.string(forKey: "nodeId") ?? {
                    let id = HybridLogicalClock.generateNodeId()
                    UserDefaults.standard.set(id, forKey: "nodeId")
                    return id
                }()

                syncClient = SyncClient(serverClient: serverClient, nodeId: nodeId)

                if let db = database {
                    let loadedKey = EncryptionKeyManager.load(fileId: fileId)
                    try await syncClient?.configure(
                        database: db,
                        fileId: fileId,
                        groupId: groupId,
                        encryptionKey: loadedKey?.key,
                        keyId: loadedKey?.keyId ?? encryptKeyId
                    )
                    guard database === openedDb, self.syncClient === syncClient else {
                        return
                    }
                    logger.info("Sync configuration successful (encrypted: \(loadedKey != nil, privacy: .public))")
                } else {
                    logger.error("Database is nil, cannot configure sync")
                }

                subscribeToSyncState()

                if let syncClient {
                    // Resume durable local messages left by a non-active Wallet
                    // write when this budget is next opened.
                    let hasPendingWrites = await syncClient.hasPendingLocalWrites()
                    // releaseBudgetConnections() may have run while the query
                    // was crossing to the SyncClient actor. Never install a
                    // catch-up task for a connection that has since been closed.
                    guard database === openedDb, self.syncClient === syncClient else {
                        return
                    }
                    if hasPendingWrites {
                        budgetCatchUpTask = Task {
                            guard !Task.isCancelled else { return }
                            await syncClient.automaticSync()
                        }
                    }
                    var allWritten = true
                    for (accountId, config) in legacyConfigs {
                        do {
                            try await syncClient.setCreditCardConfig(accountId: accountId, config: config)
                        } catch {
                            allWritten = false
                            logger.error("Credit card migration failed for \(accountId, privacy: .public): \(error.localizedDescription)")
                        }
                        guard database === openedDb, self.syncClient === syncClient else {
                            return
                        }
                    }
                    // Erase the legacy keys once the synced table holds every card,
                    // even when there was nothing to write. A card deleted on another
                    // device leaves a NULL preference row, and stale defaults here
                    // would re-create it on the next load.
                    if allWritten {
                        for prefix in ["creditCardStatementDays_", "creditCardDueOffsets_", "creditCardLimits_"] {
                            UserDefaults.standard.removeObject(forKey: prefix + budgetId)
                        }
                    }

                    if !legacyCardMappings.isEmpty {
                        do {
                            try await syncClient.setCardAccountMappings(cardAccountMappings, replacing: fetchedCardMappings)
                            guard database === openedDb, self.syncClient === syncClient else {
                                return
                            }
                            UserDefaults.standard.removeObject(forKey: "cardAccountMappings_\(budgetId)")
                        } catch {
                            logger.error("Card mappings migration failed: \(error.localizedDescription, privacy: .public)")
                        }
                        guard database === openedDb, self.syncClient === syncClient else {
                            return
                        }
                    } else if !savedCardMappings.isEmpty {
                        UserDefaults.standard.removeObject(forKey: "cardAccountMappings_\(budgetId)")
                    }

                    // Upstream compatibility: Actual web/desktop resets
                    // `defaultCurrencyCode` if `flags.currency` is not enabled (GH #668).
                    // Gate on the budget's own preference row: the published
                    // `currencyCode` falls back to a global default and to the previous
                    // budget's value, so it cannot stand in for "a currency is configured".
                    if let fetchedCurrencyCode, !fetchedCurrencyCode.isEmpty, !fetchedCurrencyFlag {
                        do {
                            try await syncClient.setPreference(key: "flags.currency", value: "true")
                        } catch {
                            logger.error("Currency flag migration failed: \(error.localizedDescription, privacy: .public)")
                        }
                        guard database === openedDb, self.syncClient === syncClient else {
                            return
                        }
                    }
                }
            }

            refreshServerCapabilities()
            await scheduleCreditCardDueNotifications()
            guard database === openedDb else { return }
            loadedBudgetId = budgetId
            await reconcileSyncedAppearance()

        } catch {
            // If a concurrent load replaced our database mid-fetch, this
            // failure belongs to a stale load — don't clobber the winner's
            // error or clear its spinner.
            guard db == nil || database === db else { return }
            bankSyncSetupFailed = published
            if !published {
                // Keep the opened connection, as before this change, so callers
                // that only need the file (ParseAndQueue, actios-tq4w retries)
                // still have it. Clearing the owner lets the next readiness
                // check start a fresh load instead of waiting on this one.
                loadedBudgetId = nil
                databaseBudgetId = nil
                syncStateCancellable?.cancel()
                syncStateCancellable = nil
                syncClient = nil
                requestedBudgetMonth = nil
                currentBudgetMonth = nil
                budgetType = .envelope
                goalProgressTargets = [:]
                widgetBudgetMonth = nil
                widgetMonthToDateSpending = nil
                accounts = []
                accountGroups = []
                transactions = []
                uncategorizedCount = 0
                categoryGroups = []
                payees = []
                tags = []
                tagSummaries = []
                dataVersion += 1
                clearWidgetSnapshot()
            }
            self.error = String(format: String(localized: "Failed to load budget: %@"), error.localizedDescription)
        }

        isLoading = false
    }

    /// Seed the version-gated write flags from the last cached answer for the
    /// configured server, then probe `GET /info` in the background. A failed
    /// probe (unreachable, 404, parse error) keeps the cached answer; a
    /// successful one overwrites it. Never blocks or fails budget load.
    private func refreshServerCapabilities() {
        let capturedURL = serverURL
        let key = "payeeLocationWritesEnabled_\(capturedURL)"
        let groupsKey = "accountGroupWritesEnabled_\(capturedURL)"
        let conditionsKey = "actual271ConditionsEnabled_\(capturedURL)"
        payeeLocationWritesEnabled = UserDefaults.standard.bool(forKey: key)
        accountGroupWritesEnabled = UserDefaults.standard.bool(forKey: groupsKey)
        actual271ConditionsEnabled = UserDefaults.standard.bool(forKey: conditionsKey)
        Task { [weak self] in
            guard let self else { return }
            guard let version = await self.serverClient.fetchServerVersion() else {
                return // capabilities unknown — keep the cached answer
            }
            // The user may have switched servers while the probe was in
            // flight; a stale answer must not flip the flag for — or be
            // persisted under — a server other than the one probed.
            guard self.serverURL == capturedURL else { return }
            let supported = ServerVersion.supportsPayeeLocations(version)
            self.payeeLocationWritesEnabled = supported
            UserDefaults.standard.set(supported, forKey: key)
            let groupsSupported = ServerVersion.supportsAccountGroups(version)
            self.accountGroupWritesEnabled = groupsSupported
            UserDefaults.standard.set(groupsSupported, forKey: groupsKey)
            let conditionsSupported = ServerVersion.supportsActual271Conditions(version)
            self.actual271ConditionsEnabled = conditionsSupported
            UserDefaults.standard.set(conditionsSupported, forKey: conditionsKey)
        }
    }

    /// Populate a local "demo" budget with curated data, for screenshots and for
    /// letting users (and App Review) explore the app without configuring a server.
    /// Logs out any active server session so sync cannot fire against a real server.
    func loadDemoData(
        tracking: Bool = false,
        seedUncategorized: Bool = false,
        seedUnsupportedBankSync: Bool = false,
        goalTemplatesEnabled: Bool = false,
        pendingImports: PendingImportStore = .shared
    ) async {
        // Signing out below leaves no budget open for a moment. Say a
        // budget is being replaced, or the root would flash onboarding
        // between the old budget and the demo.
        isReplacingBudgetWithDemo = currentBudgetId != nil
        defer { isReplacingBudgetWithDemo = false }
        // Log out any active session so sync doesn't try to fire against a
        // real server — but keep local budget files: trying the demo must
        // never destroy a user's synced data.
        await logout(clearLocalData: false)
        do {
            try DemoDataSeeder.seed(
                tracking: tracking,
                seedUncategorized: seedUncategorized,
                seedUnsupportedBankSync: seedUnsupportedBankSync,
                goalTemplatesEnabled: goalTemplatesEnabled
            )
            // Before the id moves, which loads them.
            forgetBudgetSettings(for: DemoDataSeeder.budgetId)
            currentBudgetId = DemoDataSeeder.budgetId
            // Reseeding rebuilds the budget directory, but history and the
            // last viewed month persist in UserDefaults keyed by budget id and
            // survive it. Clear both so a reseeded demo opens pristine (this
            // also keeps UI tests deterministic: they share the simulator's
            // defaults across launches, and earlier tests record demo-budget
            // history and browse other months).
            HistoryStore.shared.clearPersistedActions(budgetID: DemoDataSeeder.budgetId)
            lastViewedBudgetMonth = nil
            UserDefaults.standard.removeObject(
                forKey: Self.excludedFromSpentDefaultsKey(for: DemoDataSeeder.budgetId)
            )
            // The reseed mints new transaction ids, so old marks would only
            // inflate the tray count.
            markAllReviewed()
            // The reseeded accounts have new ids, so what was waiting on the
            // old ones could never be approved.
            stagedBankTransactions = []
            rejectedBankImportIds = [:]
            await loadLocalBudget(DemoDataSeeder.budgetId)
            #if DEBUG
            if CommandLine.arguments.contains("-seedRuleSuggestions"), let snapshot = try? await fetchAllLiveTransactions() {
                let rows = Array(snapshot.transactions.filter { $0.payeeName == "Blue Bottle Coffee" && $0.categoryName == "Coffee" }.prefix(3))
                let before = rows.map { row in
                    var old = row
                    old.categoryId = nil
                    old.categoryName = nil
                    return old
                }
                HistoryStore.shared.recordSnapshots(budgetID: DemoDataSeeder.budgetId, kind: .edited, before: before, after: rows)
            }
            #endif
            do {
                try DemoDataSeeder.seedPendingImports(store: pendingImports)
            } catch {
                logger.error("Demo pending import seed failed: \(error.localizedDescription, privacy: .public)")
            }
            // The seeder recreates the budget directory mid-launch, so any
            // loadLocalBudget already running from init() may have captured an
            // I/O error. A successful demo seed supersedes it.
            self.error = nil
        } catch {
            self.error = String(format: String(localized: "Failed to seed demo data: %@"), error.localizedDescription)
        }
    }

    private func assignIfChanged<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<BudgetStore, T>, _ value: T) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    /// Refresh just the data without recreating SyncClient
    /// Use this after local changes to update the UI
    private func refreshDataOnly() async {
        guard let database else { return }
        let budgetId = currentBudgetId
        let currencyCodeBefore = currencyCode
        let numberFormatBefore = numberFormat
        let budgetTypeBefore = budgetType
        let creditCardsBefore = creditCardConfigs
        let loansBefore = loanConfigs
        let depositsBefore = depositConfigs
        let cardMappingsBefore = cardAccountMappings
        let targetsBefore = goalProgressTargets
        let goalTemplatesFlagBefore = goalTemplatesEnabled
        let goalTemplatesUIFlagBefore = goalTemplatesUIEnabled
        let goalTemplateWritesBefore = flagWritesInFlight[FlagPreference.goalTemplates] ?? 0
        let goalTemplateUIWritesBefore = flagWritesInFlight[FlagPreference.goalTemplatesUI] ?? 0
        do {
            // Fetch into locals, then publish in one batch (no suspension
            // points between assignments) so overlapping refreshes can't
            // leave the UI with a mixed snapshot.
            let fetchedAccounts = try await database.fetchAccounts()
            let fetchedAccountGroups = try await database.fetchAccountGroups()
            let fetchedTransactions = try await database.fetchTransactions()
            let fetchedUncategorizedCount = try await database.fetchUncategorizedCount()
            let fetchedGroups = try await database.fetchCategoryGroups()
            let fetchedPayees = try await database.fetchPayees()
            let fetchedTags = await (try? database.fetchTags(includeHidden: true)) ?? []
            let fetchedTagSummaries = await (try? database.fetchTagSummaries()) ?? []
            let fetchedBudgetMonths = try await database.fetchBudgetMonths()
            guard self.database === database, currentBudgetId == budgetId else { return }
            adoptBudgetMonths(fetchedBudgetMonths)
            let currentMonth = currentMonthString()
            // `currentBudgetMonth` follows the month BudgetView is browsing.
            // Foreground sync must not silently replace a historical month
            // with the current calendar month while the toolbar still shows
            // the user's selection (GH #328).
            let displayedMonth = requestedBudgetMonth ?? currentMonth
            let fetchedBudgetMonth = try await database.fetchBudgetMonth(month: displayedMonth)
            let fetchedWidgetBudgetMonth: BudgetMonth = if displayedMonth == currentMonth {
                fetchedBudgetMonth
            } else {
                try await database.fetchBudgetMonth(month: currentMonth)
            }
            // A failed comparison read only drops the comparison, not the refresh.
            let fetchedWidgetMonthToDate = try? await Self.monthToDateSpending(
                in: database, categoryIds: fetchedWidgetBudgetMonth.categoryBudgets.map(\.categoryId), now: Date(),
                months: spendingMonths(budget: fetchedBudgetMonths), budgetMonths: fetchedBudgetMonths
            )
            // Re-read here as well as on load: a sync can bring in a changed
            // upcoming window, and the status badges below are computed from it.
            let fetchedUpcomingLength = try await database.fetchUpcomingScheduledTransactionLength()
            let fetchedCreditCards = try await database.fetchCreditCardConfigs()
            let fetchedLoans = try await database.fetchLoanConfigs()
            let fetchedDeposits = try await database.fetchDepositConfigs()
            let fetchedCardMappings = try await database.fetchCardAccountMappings()
            // Re-read here too: a sync can bring in a currency set on another
            // client, and nothing else republishes it (GH #297).
            let fetchedCurrencyCode = try await database.fetchCurrencyCode()
            let fetchedNumberFormat = try await database.fetchPreference(id: "numberFormat")
            let budgetTypePreference = try await database.fetchPreference(id: "budgetType")
            let fetchedBudgetType = BudgetType.fromPreference(budgetTypePreference)
            // Same story for the goal-templates flags — the web's Experimental
            // settings toggles arrive as synced preferences.
            let fetchedGoalTemplatesFlag = try await database.fetchPreference(
                id: "flags.goalTemplatesEnabled"
            ) == "true"
            let fetchedGoalTemplatesUIFlag = try await database.fetchPreference(
                id: "flags.goalTemplatesUIEnabled"
            ) == "true"

            let fetchedSchedules: ([ScheduleSummary], [String: ScheduleStatus], [String: Set<DayDate>])?
            let fetchedScheduleError: String?
            do {
                fetchedSchedules = try await fetchSchedules(
                    database: database,
                    upcomingLength: fetchedUpcomingLength
                )
                fetchedScheduleError = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                fetchedSchedules = nil
                fetchedScheduleError = error.localizedDescription
            }
            let fetchedTargets = fetchedGoalTemplatesFlag
                ? await Self.goalTargets(database: database, schedules: fetchedSchedules?.0 ?? [])
                : [:]
            let duesConfigs = creditCardConfigs == creditCardsBefore ? fetchedCreditCards : creditCardConfigs
            let fetchedDues = await fetchCreditCardStatementDues(database: database, accounts: fetchedAccounts,
                                                                 configs: duesConfigs)
            let fetchedBankAccounts = await fetchBankSyncAccounts(fallbackAccounts: fetchedAccounts)

            // If the budget was switched while we were fetching, this
            // snapshot belongs to the old database — drop it.
            guard self.database === database, self.currentBudgetId == budgetId else { return }

            isPublishingReload = true

            // A card saved while these reads were in flight is newer than
            // this snapshot; its write comes back on the next refresh.
            if creditCardConfigs == creditCardsBefore {
                assignIfChanged(\.creditCardConfigs, fetchedCreditCards)
            }
            if loanConfigs == loansBefore {
                assignIfChanged(\.loanConfigs, fetchedLoans)
            }
            if depositConfigs == depositsBefore {
                assignIfChanged(\.depositConfigs, fetchedDeposits)
            }
            if cardAccountMappings == cardMappingsBefore {
                assignIfChanged(\.cardAccountMappings, fetchedCardMappings)
            }

            assignIfChanged(\.accounts, fetchedAccounts)
            assignIfChanged(\.accountGroups, fetchedAccountGroups)
            assignIfChanged(\.transactions, fetchedTransactions)
            assignIfChanged(\.uncategorizedCount, fetchedUncategorizedCount)
            assignIfChanged(\.categoryGroups, fetchedGroups)
            assignIfChanged(\.payees, fetchedPayees)
            assignIfChanged(\.tags, fetchedTags)
            assignIfChanged(\.tagSummaries, fetchedTagSummaries)
            // A month selected while these reads were in flight owns the
            // Budget tab now. Its fetch publishes separately, while the rest
            // of this valid refresh snapshot must still reach the app.
            if requestedBudgetMonth == displayedMonth {
                assignIfChanged(\.currentBudgetMonth, fetchedBudgetMonth)
            }
            widgetMonthToDateSpending = fetchedWidgetMonthToDate
            widgetBudgetMonth = fetchedWidgetBudgetMonth
            assignIfChanged(\.upcomingScheduledTransactionLength, fetchedUpcomingLength)
            // A flag whose write was in flight at any point during these
            // reads is newer than this snapshot, and that write publishes it.
            if goalTemplateWritesBefore == 0,
               (flagWritesInFlight[FlagPreference.goalTemplates] ?? 0) == 0,
               goalTemplatesEnabled == goalTemplatesFlagBefore {
                if goalProgressTargets == targetsBefore {
                    assignIfChanged(\.goalProgressTargets, fetchedTargets)
                }
                assignIfChanged(\.goalTemplatesEnabled, fetchedGoalTemplatesFlag)
            }
            if goalTemplateUIWritesBefore == 0,
               (flagWritesInFlight[FlagPreference.goalTemplatesUI] ?? 0) == 0,
               goalTemplatesUIEnabled == goalTemplatesUIFlagBefore {
                assignIfChanged(\.goalTemplatesUIEnabled, fetchedGoalTemplatesUIFlag)
            }
            // Keep a currency chosen while the reads were in flight. The
            // widget publishes once below, after the entire batch is applied.
            if let fetchedCurrencyCode, currencyCode == currencyCodeBefore {
                assignIfChanged(\.currencyCode, fetchedCurrencyCode)
                if let budgetId {
                    cacheCurrencyCode(fetchedCurrencyCode, for: budgetId)
                }
            }
            if let fetchedNumberFormat, numberFormat == numberFormatBefore {
                let parsed = ActualNumberFormat(rawValue: fetchedNumberFormat) ?? .commaDot
                assignIfChanged(\.numberFormat, parsed)
            }
            publishSchedules(fetchedSchedules ?? ([], [:], [:]))
            assignIfChanged(\.schedulesLoaded, true)
            assignIfChanged(\.scheduleLoadError, fetchedScheduleError)
            if creditCardConfigs == duesConfigs {
                assignIfChanged(\.creditCardStatementDues, fetchedDues)
            }
            if let fetchedBankAccounts {
                assignIfChanged(\.bankSyncAccounts, fetchedBankAccounts)
            }
            if budgetType == budgetTypeBefore {
                budgetType = fetchedBudgetType
            }
            dataVersion += 1
            isPublishingReload = false
            publishWidgetSnapshot()
            await scheduleCreditCardDueNotifications()
            await reconcileSyncedAppearance()
        } catch is CancellationError {
            // The caller's task was cancelled (e.g. a .refreshable task the
            // system tore down). Nothing failed — never alarm the user.
        } catch {
            // If the budget was switched mid-fetch, the failure belongs to
            // the old database — don't surface it over the new budget.
            guard self.database === database else { return }
            self.error = String(format: String(localized: "Failed to refresh data: %@"), error.localizedDescription)
        }
    }

    // MARK: - Backup Actions

    func refreshBackups() async {
        guard let budgetId = currentBudgetId else {
            backups = []
            return
        }
        backups = await backupService.availableBackups(budgetId: budgetId)
    }

    func makeBackupNow() async {
        guard let budgetId = currentBudgetId else { return }
        do {
            try await backupService.makeBackup(budgetId: budgetId, database: database)
            await refreshBackups()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Automatic backup on app-background. Skipped while viewing a backup.
    /// Backgrounding happens seconds after a restore (the user checks another app),
    /// and makeBackup's first step would destroy the revert baseline.
    func backupOnBackground() {
        guard let budgetId = currentBudgetId, let database else { return }
        let viewingBackup = FileManager.default.fileExists(
            atPath: fileManager.latestDatabasePath(for: budgetId).path
        )
        guard !viewingBackup else { return }
        let service = backupService
        Task { [weak self] in
            try? await service.makeBackup(budgetId: budgetId, database: database)
            await self?.refreshBackups()
        }
    }

    func restoreBackup(_ backupId: String) async {
        guard let budgetId = currentBudgetId,
              !budgetFileReplacementsInProgress.contains(budgetId)
        else { return }
        budgetFileReplacementsInProgress.insert(budgetId)
        defer { budgetFileReplacementsInProgress.remove(budgetId) }
        isLoading = true
        error = nil

        // Close cached shortcut writers and cancel the old sync client before
        // swapping files. Keep the DB reference for BackupService's serialized
        // baseline snapshot; no network push is needed for a local restore.
        let openDatabase = database
        await releaseBudgetConnections(alsoClosing: budgetId)
        syncStateCancellable?.cancel()
        syncStateCancellable = nil
        syncClient = nil
        database = nil

        do {
            try await backupService.loadBackup(
                budgetId: budgetId, backupId: backupId, database: openDatabase
            )
        } catch {
            self.error = error.localizedDescription
        }

        // Reopen even after a failure: the live files are still (or again) a
        // valid budget, and the UI needs a database either way.
        await loadLocalBudget(budgetId)
        await refreshBackups()
        isLoading = false
    }

    /// On-disk location of a stored backup archive, so the user can export it via the share sheet (Save to Files, AirDrop, etc.) and import it into
    /// Actual on the web or desktop . The archive is already in Actual's import format (db.sqlite + metadata.json, CRDT state stripped).
    func backupFileURL(_ backupId: String) -> URL? {
        guard let budgetId = currentBudgetId else { return nil }
        return fileManager.backupPath(for: budgetId, name: backupId)
    }

    func revertToLatest() async {
        await restoreBackup(Backup.latest.id)
    }

    // MARK: - Payees

    /// Recheck both sides of a reviewed suggestion after possible sync edits.
    func applyPayeeCleanup(_ suggestion: PayeeCleanup.Suggestion, match: Payee? = nil) async throws -> Bool {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let currentPayees = try await database.fetchPayees()
        let original = suggestion.transaction
        let cleanup = PayeeCleanup(payees: currentPayees)
        guard cleanup.suggestion(for: original) == suggestion,
              try await database.fetchTransaction(id: suggestion.id) == original,
              self.database === database else { return false }
        let target: Payee
        if let match {
            guard cleanup.matching(match.name, for: original) == match else { return false }
            target = match
        } else if let existing = suggestion.payee {
            target = existing
        } else {
            guard existingPayee(named: suggestion.name) == nil else { return false }
            target = try await findOrCreatePayee(name: suggestion.name)
            guard try await database.fetchTransaction(id: suggestion.id) == original,
                  self.database === database else { return false }
        }
        var updated = original
        updated.payeeId = target.id
        updated.payeeName = target.name
        try await updateTransaction(updated, original: original)
        return true
    }

    /// Existing payee with this name (case-insensitive)
    func existingPayee(named name: String) -> Payee? {
        payees.first { $0.name.lowercased() == name.lowercased() }
    }

    /// Find an existing payee by name (case-insensitive) or create a new one
    func findOrCreatePayee(name: String) async throws -> Payee {
        if let existing = existingPayee(named: name) {
            return existing
        }

        // Create new payee
        let newPayee = Payee(
            id: UUID().uuidString.lowercased(),
            name: name,
            transferAccountId: nil,
            tombstone: false
        )

        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        try await syncClient.createPayee(newPayee)

        // Add to local list immediately (optimistic)
        payees.append(newPayee)

        return newPayee
    }

    // MARK: - Tags

    /// Creates a new managed tag. Validates name, checks uniqueness, saves to DB,
    /// emits CRDT messages, and triggers background sync.
    @discardableResult
    func createTag(
        name: String,
        color: String? = nil,
        description: String? = nil
    ) async throws -> Tag {
        let normalized = Tag.normalizeTagName(name)
        guard Tag.isValidTagName(normalized) else {
            throw BudgetStoreError.invalidTagName
        }
        if tags.contains(where: { $0.tag.lowercased() == normalized.lowercased() }) {
            throw BudgetStoreError.tagAlreadyExists
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        do {
            let tag = try await syncClient.createTag(
                name: normalized,
                color: color,
                description: description
            )
            await refreshDataOnly()
            return tag
        } catch {
            throw BudgetStoreError.tagCreationFailed(error.localizedDescription)
        }
    }

    /// Updates metadata (color, description, hidden status) for an existing tag.
    func updateTag(_ tag: Tag) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        do {
            try await syncClient.updateTag(tag)
            await refreshDataOnly()
        } catch {
            throw BudgetStoreError.tagUpdateFailed(error.localizedDescription)
        }
    }

    /// Soft-deletes a tag from the managed list without altering existing transaction notes.
    func deleteTag(id: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        do {
            try await syncClient.deleteTag(id: id)
            await refreshDataOnly()
        } catch {
            throw BudgetStoreError.tagUpdateFailed(error.localizedDescription)
        }
    }

    /// Renames a tag and rewrites all occurrences of `#oldName` to `#newName` in transaction notes.
    func renameTag(id: String, oldName: String, newName: String) async throws {
        let normalizedNew = Tag.normalizeTagName(newName)
        guard Tag.isValidTagName(normalizedNew) else {
            throw BudgetStoreError.invalidTagName
        }
        if tags.contains(where: { $0.id != id && $0.tag.lowercased() == normalizedNew.lowercased() }) {
            throw BudgetStoreError.tagAlreadyExists
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        do {
            try await syncClient.renameTag(id: id, oldName: oldName, newName: normalizedNew)
            await refreshDataOnly()
        } catch {
            throw BudgetStoreError.tagUpdateFailed(error.localizedDescription)
        }
    }

    /// Discovers any `#tag` patterns used in transaction notes that aren't yet in the managed tags table.
    @discardableResult
    func discoverTags() async throws -> [Tag] {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        let created = try await syncClient.importDiscoveredTags()
        if !created.isEmpty {
            await refreshDataOnly()
        }
        return created
    }

    /// Refresh tag summaries without a full budget reload.
    func refreshTagSummaries() async {
        guard let database else { return }
        let fetched = await (try? database.fetchTagSummaries()) ?? []
        guard self.database === database else { return }
        assignIfChanged(\.tagSummaries, fetched)
    }

    /// Transactions carrying the given tag in their notes.
    func fetchTransactions(taggedWith tag: String) async -> [Transaction] {
        guard let database else { return [] }
        return await (try? database.fetchTransactions(taggedWith: tag)) ?? []
    }

    // MARK: - Accounts

    func createAccountGroup(name: String, assignTo account: Account? = nil) async throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard accountGroupWritesEnabled, !clean.isEmpty, let syncClient else { return }
        let id = UUID().uuidString
        try await syncClient.createAccountGroup(id: id, name: clean)
        if let account {
            try await syncClient.setAccountGroup(accountId: account.id, groupId: id)
        }
        await refreshDataOnly()
    }

    func renameAccountGroup(_ group: AccountGroup, name: String) async throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard accountGroupWritesEnabled, !clean.isEmpty, let syncClient else { return }
        try await syncClient.updateAccountGroup(id: group.id, name: clean)
        await refreshDataOnly()
    }

    func deleteAccountGroup(_ group: AccountGroup) async throws {
        guard accountGroupWritesEnabled, let syncClient else { return }
        try await syncClient.deleteAccountGroup(id: group.id)
        await refreshDataOnly()
    }

    func setAccountGroup(_ account: Account, groupId: String?) async throws {
        guard accountGroupWritesEnabled, let syncClient else { return }
        try await syncClient.setAccountGroup(accountId: account.id, groupId: groupId)
        await refreshDataOnly()
    }

    /// Close an account the way upstream `closeAccount` does (loot-core
    /// `server/accounts/app.ts`): unlink bank sync first, delete the account
    /// outright when it has no transactions, otherwise mark it closed and, for
    /// a non-zero balance, move that balance to `transferAccountId` with a
    /// "Closing account" transfer dated today. Force-closing an account that
    /// still has transactions is not supported.
    func closeAccount(_ account: Account, transferAccountId: String?, categoryId: String? = nil) async throws {
        guard let syncClient, let database else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard !account.closed else { return }
        let balance = account.balance
        if balance != 0 {
            guard let transferAccountId else { throw BudgetStoreError.missingTransferDestination }
            guard transferAccountId != account.id else { throw BudgetStoreError.transferAccountsMatch }
        }

        try await unlinkBankAccount(accountId: account.id)

        guard try await database.hasLiveTransactions(accountId: account.id) else {
            try await syncClient.deleteAccount(id: account.id)
            await refreshDataOnly()
            return
        }

        if balance != 0, let transferAccountId {
            // A negative balance (credit card, loan) is cleared by money
            // arriving, so the transfer runs the other way. The transfer goes
            // first: if it throws (e.g. a missing transfer payee) the account
            // stays open, and if the close then fails, a retry sees balance 0.
            try await createTransfer(
                fromAccountId: balance > 0 ? account.id : transferAccountId,
                toAccountId: balance > 0 ? transferAccountId : account.id,
                amountCents: abs(balance),
                date: Transaction.yyyymmdd(from: Date()),
                // Upstream's literal: notes are synced data, so a translated
                // value would fork per device language.
                notes: "Closing account",
                cleared: false,
                categoryId: categoryId
            )
        }
        try await syncClient.setAccountClosed(accountId: account.id, closed: true)
        await refreshDataOnly()
    }

    /// Delete an account together with all its transactions (upstream
    /// `closeAccount(forced: true)`). Transfer partners in other accounts
    /// stay, minus their payee and link. Not undoable.
    func forceCloseAccount(_ account: Account) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        guard !account.closed else { return }
        try await unlinkBankAccount(accountId: account.id)
        try await syncClient.forceCloseAccount(id: account.id)
        await refreshDataOnly()
    }

    func setAccountType(_ account: Account, type: AccountType) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        guard account.type != type else { return }
        try await syncClient.setAccountType(accountId: account.id, type: type)
        await refreshDataOnly()
    }

    func reopenAccount(_ account: Account) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setAccountClosed(accountId: account.id, closed: false)
        await refreshDataOnly()
    }

    func moveAccountGroup(id: String, before targetId: String?) async throws {
        guard canReorderAccountGroups else { return }
        if currentBudgetId == DemoDataSeeder.budgetId {
            guard let database else { return }
            _ = try database.moveAccountGroup(id: id, before: targetId)
        } else {
            guard let syncClient else { return }
            try await syncClient.moveAccountGroup(id: id, before: targetId)
        }
        await refreshDataOnly()
    }

    /// Move an account to `index` within a displayed run of accounts that
    /// share a group (`peers`, top to bottom), the way List reports a drop.
    func dropAccount(_ accountId: String, at index: Int, among peers: [Account], groupId: String?) async throws {
        guard let source = accounts.first(where: { $0.id == accountId }),
              let section = peers.first,
              source.offBudget == section.offBudget,
              source.closed == section.closed,
              // Group assignment stays server-gated for synced budgets. The demo
              // is local-only and may reorder its seeded groups without sync.
              accountGroupWritesEnabled || currentBudgetId == DemoDataSeeder.budgetId || source.groupId == groupId
        else { return }

        // The first peer at or below the drop point, skipping the dragged
        // account itself; nil appends, which is what a drop at the end means.
        let beforeAccountId = peers.dropFirst(index).first { $0.id != accountId }?.id
        if currentBudgetId == DemoDataSeeder.budgetId {
            guard let database else { return }
            _ = try database.moveAccount(accountId: accountId, toGroupId: groupId, beforeAccountId: beforeAccountId)
        } else {
            guard let syncClient else { return }
            try await syncClient.moveAccount(accountId: accountId, toGroupId: groupId, beforeAccountId: beforeAccountId)
        }
        await refreshDataOnly()
    }

    /// Rename an account by changing only its synced name field.
    func renameAccount(id: String, name: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidAccountName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        try await syncClient.renameAccount(id: id, name: trimmedName)
        await refreshDataOnly()
    }

    /// Create a new local (manually-added) account, matching the PWA's own
    /// "Create local account" flow (loot-core `createAccount`): an accounts
    /// row, the account's transfer payee (the empty-named payee carrying
    /// `transfer_acct` that every transfer to or from this account resolves
    /// through), and — only for a nonzero balance, like the PWA — an
    /// opening-balance transaction from the shared "Starting Balance" payee
    /// (Actual has no separate stored-balance field — every account's balance
    /// is always the sum of its transactions, so this transaction IS the
    /// starting balance, not a display shortcut).
    @discardableResult
    func createAccount(
        name: String,
        offBudget: Bool,
        startingBalanceCents: Int,
        type: AccountType = .checking
    ) async throws -> Account {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidAccountName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        // New accounts sort after existing ones, same convention as new
        // transactions (Transaction.sortOrder) — a millisecond timestamp
        // keeps concurrent creates from colliding.
        let sortOrder = Int(Date().timeIntervalSince1970 * 1000)

        let account = Account(
            id: UUID().uuidString.lowercased(),
            name: trimmedName,
            type: type,
            offBudget: offBudget,
            closed: false,
            sortOrder: sortOrder,
            balance: startingBalanceCents
        )

        let transferPayee = Payee(
            id: UUID().uuidString.lowercased(),
            name: "",
            transferAccountId: account.id,
            tombstone: false
        )

        do {
            var startingBalanceTransaction: Transaction?
            if startingBalanceCents != 0 {
                let startingBalancePayee = try await findOrCreatePayee(name: "Starting Balance")

                // An on-budget opening balance is income the budget can
                // allocate, so it takes the income category the PWA picks
                // ("Starting Balances", else the first income category).
                // Off-budget money never enters the budget, so no category.
                let category = offBudget ? nil : startingBalanceCategory()

                startingBalanceTransaction = Transaction(
                    id: UUID().uuidString,
                    accountId: account.id,
                    date: Transaction.yyyymmdd(from: Date()),
                    amount: startingBalanceCents,
                    payeeId: startingBalancePayee.id,
                    payeeName: startingBalancePayee.name,
                    categoryId: category?.id,
                    categoryName: category?.name,
                    notes: nil,
                    cleared: true,
                    reconciled: false,
                    transferId: nil,
                    isParent: false,
                    parentId: nil,
                    tombstone: false,
                    sortOrder: nil,
                    importedPayee: nil,
                    startingBalanceFlag: true
                )
            }

            try await syncClient.createAccount(
                account,
                transferPayee: transferPayee,
                startingBalanceTransaction: startingBalanceTransaction
            )
        } catch let error as BudgetStoreError {
            throw error
        } catch {
            throw BudgetStoreError.accountCreationFailed(error.localizedDescription)
        }

        // Refresh local data (without recreating SyncClient, which would
        // cancel the scheduled sync) so the new account appears immediately.
        await refreshDataOnly()

        return account
    }

    /// The category an on-budget opening balance lands in, mirroring the
    /// PWA's `getStartingBalancePayee`: the income category named "Starting
    /// Balances" when the budget has one, else any income category, else nil
    /// (the transaction stays uncategorized, same as upstream).
    private func startingBalanceCategory() -> Category? {
        let incomeCategories = categoryGroups.flatMap(\.categories).filter(\.isIncome)
        return incomeCategories.first { $0.name.lowercased() == "starting balances" }
            ?? incomeCategories.first
    }

    /// Create a category group, mirroring the web UI's "Add group": it lands
    /// after every existing group and starts out empty. Duplicate names are
    /// refused the way upstream refuses them.
    @discardableResult
    func createCategoryGroup(name: String) async throws -> CategoryGroup {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidCategoryGroupName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        let group: CategoryGroup
        do {
            group = try await syncClient.createCategoryGroup(
                id: UUID().uuidString.lowercased(),
                name: trimmedName
            )
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch {
            throw BudgetStoreError.categoryGroupCreationFailed(error.localizedDescription)
        }

        await refreshDataOnly()

        return group
    }

    /// Create a category at the top of `groupId`, where the web UI puts it.
    /// The new category inherits the group's income and hidden flags, so an
    /// income group gets an income category.
    @discardableResult
    func createCategory(name: String, groupId: String) async throws -> Category {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidCategoryName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        let category: Category
        do {
            category = try await syncClient.createCategory(
                id: UUID().uuidString.lowercased(),
                name: trimmedName,
                categoryGroupId: groupId
            )
        } catch let error as BudgetDatabase.CategoryWriteError {
            // Already phrased for the person who typed the name.
            throw error
        } catch {
            throw BudgetStoreError.categoryCreationFailed(error.localizedDescription)
        }

        await refreshDataOnly()

        return category
    }

    /// Rename a category without changing its group, sort order, budget, or
    /// transactions. `month` is the month the caller is displaying: the shared
    /// refresh below republishes the *current calendar* month, so a caller
    /// browsing any other month has to have it restored — otherwise its rows
    /// and its title disagree and the next amount edit lands on the wrong
    /// month.
    func renameCategory(id: String, name: String, month: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidCategoryName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.renameCategory(id: id, name: trimmedName)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    /// Move a category into a group, immediately before `targetId` (last when
    /// nil). `month` is restored afterwards for the same reason as in
    /// `renameCategory`.
    func moveCategory(id: String, toGroup groupId: String, before targetId: String?, month: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.moveCategory(id: id, categoryGroupId: groupId, before: targetId)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    /// Move a category group before `targetId` (last when nil). `month` is
    /// restored afterwards, as in `moveCategory`.
    func moveCategoryGroup(id: String, before targetId: String?, month: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.moveCategoryGroup(id: id, before: targetId)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    func renameCategoryGroup(id: String, name: String, month: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw BudgetStoreError.invalidCategoryGroupName
        }
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.renameCategoryGroup(id: id, name: trimmedName)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch {
            throw BudgetStoreError.categoryGroupUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    func setCategoryHidden(id: String, hidden: Bool, month: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.setCategoryHidden(id: id, hidden: hidden)
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    func setCategoryGroupHidden(id: String, hidden: Bool, month: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        do {
            try await syncClient.setCategoryGroupHidden(id: id, hidden: hidden)
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    /// Whether deleting a category needs a transfer destination. If this
    /// preflight fails, the UI should fail closed rather than risk discarding
    /// transaction history or a budget balance.
    func categoryRequiresTransfer(id: String) async throws -> Bool {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        return try await database.categoryRequiresTransfer(id: id)
    }

    func categoryGroupRequiresTransfer(id: String) async throws -> Bool {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let groups = try await database.fetchCategoryGroups()
        guard let group = groups.first(where: { $0.id == id }) else {
            throw BudgetDatabase.CategoryWriteError.groupNotFound
        }
        for category in group.categories {
            if try await database.categoryRequiresTransfer(id: category.id) {
                return true
            }
        }
        return false
    }

    func deleteCategory(id: String, transferToId: String?, month: String) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        do {
            try await syncClient.deleteCategory(id: id, transferToId: transferToId)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch let error as BudgetStoreError {
            throw error
        } catch {
            throw BudgetStoreError.categoryUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    func deleteCategoryGroup(id: String, transferToId: String?, month: String) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        do {
            try await syncClient.deleteCategoryGroup(id: id, transferToId: transferToId)
        } catch let error as BudgetDatabase.CategoryWriteError {
            throw error
        } catch let error as BudgetStoreError {
            throw error
        } catch {
            throw BudgetStoreError.categoryGroupUpdateFailed(error.localizedDescription)
        }

        await refreshDataOnly()
        await fetchBudgetMonth(month)
    }

    /// Money in and out across every account for one YYYYMMDD date range (the
    /// current month or report period), for the accounts tab's summary group
    /// (GH #256). Nil when there's no budget open or the query failed, so the
    /// card keeps its last figures rather than flashing zeroes.
    func fetchAccountsMonthSummary(dates: ClosedRange<Int>) async -> BudgetDatabase.AccountsMonthSummary? {
        do {
            return try await database?.fetchAccountsMonthSummary(
                dates: dates,
                excludingCategoryIds: excludedFromSpentCategoryIds
            )
        } catch is CancellationError {
            // The caller's task was cancelled (tab switch, a superseded
            // refresh). Nothing failed — never alarm the user.
            return nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    // MARK: - Transactions

    /// One page of transactions (newest first), optionally scoped to an
    /// account and/or filtered by free-text search. See
    /// BudgetDatabase.fetchTransactions for the exact semantics.
    func fetchTransactions(
        accountId: String? = nil,
        accountIds: [String]? = nil,
        startDate: Int? = nil,
        endDate: Int? = nil,
        limit: Int = BudgetDatabase.transactionPageSize,
        offset: Int = 0,
        search: String? = nil,
        statusFilter: TransactionStatusFilter = .all,
        runningBalanceStartingAt: Int? = nil
    ) async -> [Transaction] {
        do {
            return try await database?.fetchTransactions(
                accountId: accountId, accountIds: accountIds,
                startDate: startDate, endDate: endDate,
                limit: limit, offset: offset, search: search,
                statusFilter: statusFilter,
                runningBalanceStartingAt: runningBalanceStartingAt
            ) ?? []
        } catch is CancellationError {
            // The caller's task was cancelled (e.g. a superseded .task(id:)
            // search reload). Nothing failed — never alarm the user.
            return []
        } catch {
            self.error = error.localizedDescription
            return []
        }
    }

    /// Every transaction counting toward a category's spend, optionally
    /// narrowed to one "yyyy-MM" month (see
    /// BudgetDatabase.fetchCategoryTransactions for the exact filter).
    func fetchCategoryTransactions(categoryId: String, month: String? = nil) async -> [Transaction] {
        do {
            return try await database?.fetchCategoryTransactions(categoryId: categoryId, month: month) ?? []
        } catch is CancellationError {
            // The caller's task was cancelled (a superseded reload, a push).
            // Nothing failed — never alarm the user.
            return []
        } catch {
            self.error = error.localizedDescription
            return []
        }
    }

    /// All transactions still needing a category (see
    /// BudgetDatabase.fetchUncategorizedTransactions for the exact filter).
    func fetchUncategorizedTransactions() async -> [Transaction] {
        do {
            return try await database?.fetchUncategorizedTransactions() ?? []
        } catch {
            self.error = error.localizedDescription
            return []
        }
    }

    func categorySuggestions(for transactions: [Transaction]) async -> [String: Category] {
        guard !transactions.isEmpty, let database else { return [:] }
        do {
            let prepared = try await syncClient?.prepareRules()
            let history = suggestCategoryFromPayeeHistory
                ? try await database.fetchCategorySuggestionHistory() : []
            guard database === self.database else { return [:] }
            let suggestions = await CategorySuggestions.suggest(
                for: transactions, history: history, groups: categoryGroups,
                accountIds: Set(accounts.filter { !$0.offBudget }.map(\.id)),
                rules: prepared?.rules ?? [], context: prepared?.context ?? .empty
            )
            return database === self.database ? suggestions : [:]
        } catch {
            // Suggestions are optional. Keep manual categorization available.
            return [:]
        }
    }

    /// Create a new transaction (optimistic local-first)
    @discardableResult
    func createTransaction(
        _ transaction: Transaction,
        preserveCategory: Bool = false,
        resolvePayeeName: Bool = false,
        showImpact: Bool = false
    ) async throws -> SyncClient.TransactionCreateResult {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        // Use the same rules snapshot for the cue and the write: rules can
        // change the category, account and date before insertion.
        let prepared = if showImpact, showTransactionImpactCue, !hideBalances {
            try await syncClient.prepareRules()
        } else {
            nil as SyncClient.PreparedRules?
        }
        var targets = Set<TransactionImpactTarget>()
        if let prepared {
            var final = RulesEngine.apply(transaction, rules: prepared.rules, context: prepared.context).transaction
            if preserveCategory {
                final.categoryId = transaction.categoryId
            }
            targets = await impactTargets(for: [final])
        }
        return try await withImpactCue(touching: targets) {
            let result = try await syncClient.createTransaction(
                transaction,
                applyRules: true,
                prepared: prepared,
                preserveCategory: preserveCategory,
                resolvePayeeName: resolvePayeeName
            )

            // Publish the persisted row before the full refresh so local observers
            // such as History see the transaction immediately.
            if let database, let saved = try? await database.fetchTransaction(id: transaction.id) {
                transactions.removeAll { $0.id == saved.id }
                transactions.append(saved)
            }

            // Refresh local data (without recreating SyncClient, which would cancel the scheduled sync)
            await refreshDataOnly()
            return result
        }
    }

    struct WalletImportResult: Equatable {
        var imported: Int
        var skippedDuplicates: Int
    }

    /// Import Wallet transactions picked via the FinanceKit transaction
    /// picker into an account (GH #55, Tier 1). Candidates whose
    /// `financial_id` already exists on the account are skipped, so
    /// re-importing an overlapping selection is safe. Each import runs the
    /// rules pass, same as manual entry.
    func importWalletTransactions(
        _ candidates: [WalletImportCandidate],
        accountId: String
    ) async throws -> WalletImportResult {
        guard let database, let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        var existing = try database.existingFinancialIds(accountId: accountId)

        // One rules/context fetch for the whole import, not one per row.
        let prepared = try await syncClient.prepareRules()

        var imported = 0
        var skipped = 0
        for candidate in candidates {
            guard !existing.contains(candidate.id) else {
                skipped += 1
                continue
            }
            let payeeName = candidate.payeeName.isEmpty ? nil : candidate.payeeName
            let payeeId = try await resolvePayeeId(name: candidate.payeeName, editing: nil)
            let transaction = Transaction(
                id: UUID().uuidString,
                accountId: accountId,
                date: Transaction.yyyymmdd(from: candidate.date),
                amount: candidate.amountCents,
                payeeId: payeeId,
                payeeName: payeeName,
                categoryId: nil,
                categoryName: nil,
                notes: nil,
                cleared: candidate.cleared,
                reconciled: false,
                transferId: nil,
                isParent: false,
                parentId: nil,
                tombstone: false,
                sortOrder: nil, // Set to Date.now() during insert
                importedPayee: payeeName,
                financialId: candidate.id
            )
            switch try await syncClient.createTransaction(transaction, prepared: prepared) {
            case .inserted:
                existing.insert(candidate.id)
                imported += 1
            case .duplicate:
                existing.insert(candidate.id)
                skipped += 1
            case .suppressedByRule:
                break
            }
        }
        await refreshDataOnly()
        return WalletImportResult(imported: imported, skippedDuplicates: skipped)
    }

    /// Dedup keys already on an account, for marking picker selections that
    /// were imported before. Read-only convenience for `WalletImportView`.
    func walletFinancialIds(accountId: String) -> Set<String> {
        (try? database?.existingFinancialIds(accountId: accountId)) ?? []
    }

    // MARK: - Bank Sync (SimpleFIN & Apple Wallet)

    /// Talks to a SimpleFIN bridge directly, with a key claimed on this
    /// device. Only used when the server has no SimpleFIN of its own — see
    /// `makeBankSyncProvider`.
    private var simpleFINClient = SimpleFINClient()
    private var simpleFINAccessKeyProvider = { SimpleFINCredentials.accessKey }

    /// Reads Wallet (FinanceKit) accounts and transactions. Only answers on
    /// iPhones with Wallet data and the FinanceKit entitlement; everywhere
    /// else `availability()` says so and the Wallet half of bank sync stays
    /// out of the way.
    private var appleWalletStore: any AppleWalletReading = FinanceKitWalletStore()

    /// FinanceKit identifiers are meaningful only on this device. This
    /// app-owned store survives replacement of a budget's SQLite file; the
    /// budget's `bank_sync_local_links` table is only its working mirror.
    private var appleWalletLinkDefaults = UserDefaults.standard

    private func bankSyncBudgetFileId(for budgetId: String) -> String {
        let metadata: BudgetMetadata? = if currentBudgetId == budgetId {
            currentLocalBudget
        } else {
            fileManager.listLocalBudgets().first { $0.id == budgetId }
        }
        return metadata?.cloudFileId ?? metadata?.id ?? budgetId
    }

    private func deviceBankSyncLinksKey(for budgetFileId: String) -> String {
        "deviceBankSyncLinks_\(budgetFileId)"
    }

    private func deviceBankSyncUnlinksKey(for budgetFileId: String) -> String {
        "deviceBankSyncUnlinks_\(budgetFileId)"
    }

    private func deviceLinks(key: String) -> [String: ExpectedBankSyncLink] {
        guard let data = appleWalletLinkDefaults.data(forKey: key),
              let links = try? JSONDecoder().decode([ExpectedBankSyncLink].self, from: data)
        else { return [:] }

        return Dictionary(links.map { ($0.accountId, $0) }, uniquingKeysWith: { _, last in last })
    }

    private func saveDeviceLinks(_ links: [String: ExpectedBankSyncLink], key: String) {
        let records = links.values.sorted { $0.accountId < $1.accountId }
        guard !records.isEmpty, let data = try? JSONEncoder().encode(records) else {
            appleWalletLinkDefaults.removeObject(forKey: key)
            return
        }
        appleWalletLinkDefaults.set(data, forKey: key)
    }

    private func deviceBankSyncUnlinks(for budgetFileId: String) -> [String: ExpectedBankSyncLink] {
        deviceLinks(key: deviceBankSyncUnlinksKey(for: budgetFileId))
    }

    private func saveDeviceBankSyncUnlinks(
        _ links: [String: ExpectedBankSyncLink],
        for budgetFileId: String
    ) {
        saveDeviceLinks(links, key: deviceBankSyncUnlinksKey(for: budgetFileId))
    }

    private func deviceBankSyncLinks(for budgetFileId: String) -> [String: ExpectedBankSyncLink] {
        let unlinks = deviceBankSyncUnlinks(for: budgetFileId)
        return deviceLinks(key: deviceBankSyncLinksKey(for: budgetFileId))
            .filter { unlinks[$0.key] != $0.value }
    }

    private func saveDeviceBankSyncLinks(
        _ links: [String: ExpectedBankSyncLink],
        for budgetFileId: String
    ) {
        saveDeviceLinks(links, key: deviceBankSyncLinksKey(for: budgetFileId))
    }

    /// SQLite wins when it has a row: it may contain a newer relink made just
    /// before a download or process interruption. Missing rows are restored
    /// from this app-owned copy when a budget file is opened again.
    private func persistDeviceBankSyncLinks(
        _ links: [ExpectedBankSyncLink],
        for budgetFileId: String
    ) {
        var stored = deviceBankSyncLinks(for: budgetFileId)
        var unlinks = deviceBankSyncUnlinks(for: budgetFileId)
        for link in links where link.source == BankSyncSource.financeKit.rawValue {
            if let unlink = unlinks[link.accountId], unlink != link {
                unlinks.removeValue(forKey: link.accountId)
            }
            guard unlinks[link.accountId] != link else {
                stored.removeValue(forKey: link.accountId)
                continue
            }
            stored[link.accountId] = link
        }
        saveDeviceBankSyncUnlinks(unlinks, for: budgetFileId)
        saveDeviceBankSyncLinks(stored, for: budgetFileId)
    }

    private func storeDeviceBankSyncLink(_ link: ExpectedBankSyncLink, for budgetFileId: String) {
        guard link.source == BankSyncSource.financeKit.rawValue else { return }
        clearDeviceBankSyncUnlink(forAccountId: link.accountId, budgetFileId: budgetFileId)
        var stored = deviceBankSyncLinks(for: budgetFileId)
        stored[link.accountId] = link
        saveDeviceBankSyncLinks(stored, for: budgetFileId)
    }

    private func markDeviceBankSyncLinkUnlinked(_ link: ExpectedBankSyncLink, for budgetFileId: String) {
        guard link.source == BankSyncSource.financeKit.rawValue else { return }
        var unlinks = deviceBankSyncUnlinks(for: budgetFileId)
        unlinks[link.accountId] = link
        saveDeviceBankSyncUnlinks(unlinks, for: budgetFileId)
        removeDeviceBankSyncLink(link, for: budgetFileId)
    }

    private func clearDeviceBankSyncUnlink(forAccountId accountId: String, budgetFileId: String) {
        var unlinks = deviceBankSyncUnlinks(for: budgetFileId)
        unlinks.removeValue(forKey: accountId)
        saveDeviceBankSyncUnlinks(unlinks, for: budgetFileId)
    }

    /// Exact-match deletion keeps a stale unlink from erasing a newer relink.
    private func removeDeviceBankSyncLink(_ link: ExpectedBankSyncLink, for budgetFileId: String) {
        var stored = deviceLinks(key: deviceBankSyncLinksKey(for: budgetFileId))
        guard stored[link.accountId] == link else { return }
        stored.removeValue(forKey: link.accountId)
        saveDeviceBankSyncLinks(stored, for: budgetFileId)
    }

    private func forgetDeviceBankSyncLinks(for budgetFileId: String) {
        appleWalletLinkDefaults.removeObject(forKey: deviceBankSyncLinksKey(for: budgetFileId))
        appleWalletLinkDefaults.removeObject(forKey: deviceBankSyncUnlinksKey(for: budgetFileId))
    }

    private func appleWalletLinksKey(for budgetId: String) -> String {
        "appleWalletLinks_\(budgetId)"
    }

    // MARK: - Import start day

    /// The setting shares the wallet links' defaults store — both are
    /// per-budget, device-local state that must not reach the synced file.
    private func bankSyncImportStartKey(for budgetId: String) -> String {
        "bankSyncImportStart_\(budgetId)"
    }

    /// The person's chosen import start day (`YYYYMMDD`), or nil to follow
    /// the default.
    private var storedBankSyncImportStartDay: Int? {
        guard let budgetId = currentBudgetId else { return nil }
        return appleWalletLinkDefaults
            .object(forKey: bankSyncImportStartKey(for: budgetId)) as? Int
    }

    func setBankSyncImportStartDay(_ day: Int) {
        guard let budgetId = currentBudgetId else { return }
        appleWalletLinkDefaults.set(day, forKey: bankSyncImportStartKey(for: budgetId))
    }

    /// The day imports reach back to for an account with no history of its
    /// own: the person's chosen day, else the day the budget file began, else
    /// the 90-day lookback several bank integrations won't serve more than.
    func resolvedBankSyncImportStartDay() async -> Int {
        if let chosen = storedBankSyncImportStartDay {
            return chosen
        }
        if let began = try? await database?.earliestMessageDay() {
            return began
        }
        return DayDate.today().adding(days: -Self.bankSyncMaxLookbackDays).yyyymmdd
    }

    private func forgetAppleWalletLinks(for budgetId: String) {
        appleWalletLinkDefaults.removeObject(forKey: appleWalletLinksKey(for: budgetId))
    }

    private func migrateLegacyAppleWalletLinksIfNeeded(
        database: BudgetDatabase,
        budgetId: String,
        storedWalletLinks: [String: String]
    ) throws -> BankSyncLocalLinkMigrationResult {
        let links = storedWalletLinks.map { accountId, externalAccountId in
            ExpectedBankSyncLink(
                accountId: accountId,
                externalAccountId: externalAccountId,
                source: BankSyncSource.financeKit.rawValue
            )
        }
        return try database.migrateBankSyncLocalLinks(links)
    }

    private func removeMigratedAppleWalletLinks(
        budgetId: String,
        result: BankSyncLocalLinkMigrationResult
    ) {
        let resolvedAccountIds = result.staleAccountIds
            .union(result.adoptedAccountIds)
            .union(result.missingAccountIds)
        var remainingWalletLinks = appleWalletLinkDefaults.dictionary(
            forKey: appleWalletLinksKey(for: budgetId)
        ) as? [String: String] ?? [:]
        for accountId in resolvedAccountIds {
            remainingWalletLinks.removeValue(forKey: accountId)
        }
        if remainingWalletLinks.isEmpty {
            forgetAppleWalletLinks(for: budgetId)
        } else {
            appleWalletLinkDefaults.set(
                remainingWalletLinks,
                forKey: appleWalletLinksKey(for: budgetId)
            )
        }
    }

    private func migrateLegacyAppleWalletLinksIfNeeded(
        database: BudgetDatabase,
        budgetId: String
    ) async throws {
        let storedWalletLinks = appleWalletLinkDefaults.dictionary(
            forKey: appleWalletLinksKey(for: budgetId)
        ) as? [String: String] ?? [:]
        guard !storedWalletLinks.isEmpty else { return }
        let capturedBudgetFileId = bankSyncBudgetFileId(for: budgetId)
        let result = try migrateLegacyAppleWalletLinksIfNeeded(
            database: database,
            budgetId: budgetId,
            storedWalletLinks: storedWalletLinks
        )
        let localLinks = try await database.fetchBankSyncLocalLinks()
        #if DEBUG
        await bankSyncMigrationForTesting?()
        #endif
        var durableLinks = localLinks
        let existingLocalAccountIds = Set(localLinks.map(\.accountId))
        durableLinks += storedWalletLinks.compactMap { accountId, externalAccountId in
            guard result.missingAccountIds.contains(accountId),
                  !existingLocalAccountIds.contains(accountId) else { return nil }
            return ExpectedBankSyncLink(
                accountId: accountId,
                externalAccountId: externalAccountId,
                source: BankSyncSource.financeKit.rawValue
            )
        }
        persistDeviceBankSyncLinks(durableLinks, for: capturedBudgetFileId)
        for accountId in result.staleAccountIds {
            guard let externalAccountId = storedWalletLinks[accountId] else { continue }
            removeDeviceBankSyncLink(
                ExpectedBankSyncLink(
                    accountId: accountId,
                    externalAccountId: externalAccountId,
                    source: BankSyncSource.financeKit.rawValue
                ),
                for: capturedBudgetFileId
            )
        }
        removeMigratedAppleWalletLinks(
            budgetId: budgetId,
            result: result
        )
    }

    /// Whether Wallet data can be read here, as of the last check. Drives
    /// which of the setup screen's Wallet states shows.
    @Published private(set) var appleWalletAvailability: AppleWalletAvailability = .unsupported

    func refreshAppleWalletAvailability() async {
        appleWalletAvailability = await appleWalletStore.availability()
    }

    /// Ask the person for read access to Wallet. Returns whether it was
    /// granted — FinanceKit shows its own consent sheet, so all that's left
    /// here is remembering the answer.
    @discardableResult
    func connectAppleWallet() async throws -> Bool {
        let granted = try await appleWalletStore.requestAccess()
        appleWalletAvailability = await appleWalletStore.availability()
        return granted
    }

    /// Every Wallet account (Apple Card, Apple Cash, Savings), for the
    /// linking screen.
    func fetchAppleWalletAccounts() async throws -> [AppleWalletAccount] {
        try await appleWalletStore.accounts()
    }

    /// The last-resort import lookback, when no day was chosen and the budget
    /// has no messages to date it by. 89 days ago through today inclusive is
    /// 90 days, the window upstream settled on because several bank
    /// integrations won't serve more.
    private static let bankSyncMaxLookbackDays = 89

    /// What one run of `syncBankAccounts` did.
    struct BankSyncResult: Equatable {
        var accountsSynced = 0
        var added = 0
        var updated = 0
        /// The rows this run inserted (opening balances excluded), so the
        /// automatic Wallet sync can post the new-transaction notification —
        /// the detector behind `notifyAboutSyncedTransactions` only sees rows
        /// authored by *other* devices, which imports made here are not.
        var importedTransactions: [Transaction] = []
        /// Transactions the budget already had that this run matched and
        /// updated, as transaction id → account id.
        var matchedTransactions: [String: String] = [:]
        /// New transactions held for approval instead of imported.
        var staged = 0
        /// Anything worth telling the person about: a bank connection that
        /// needs re-authenticating, an account SimpleFIN no longer knows.
        /// A run can succeed for some accounts and report problems for others.
        var problems: [String] = []

        static func conflictProblem(
            accountName: String,
            count: Int,
            locale: Locale = .autoupdatingCurrent,
            bundle: Bundle = .main
        ) -> String {
            ReportStrings.localized(
                "\(accountName): Skipped \(count) transactions because the bank returned conflicting details for the same transaction.",
                locale: locale,
                bundle: bundle
            )
        }

        /// The message for linked accounts Actuali can't refresh — a run that
        /// finds only those should explain why instead of claiming nothing is
        /// linked. `nil` when a supported account is present (the run syncs it)
        /// or nothing is linked, leaving the usual messages in charge.
        static func unsupportedSourceMessage(
            for accounts: [BankSyncAccount],
            locale: Locale = .autoupdatingCurrent,
            bundle: Bundle = .main
        ) -> String? {
            guard !accounts.isEmpty, accounts.allSatisfy({ $0.source == nil }) else { return nil }
            // Upstream writes exactly 'goCardless' into account_sync_source
            // (app.ts); pluggyai, akahu and future sources
            // stay generic rather than guess a provider name.
            if Set(accounts.map(\.syncSource)) == ["goCardless"] {
                return ReportStrings.text(
                    "Actuali can't refresh GoCardless accounts yet. Refresh them from the Actual web app.",
                    locale: locale,
                    bundle: bundle
                )
            }
            return ReportStrings.text(
                "Actuali can't refresh accounts from this bank provider yet. Refresh them from the Actual web app.",
                locale: locale,
                bundle: bundle
            )
        }

        /// What to show when the run finishes. Problems come last so the
        /// counts above them still read as what did work.
        var summary: String {
            summary(locale: .autoupdatingCurrent, bundle: .main)
        }

        /// `summary` on one line, for a toast or a footer.
        var oneLineSummary: String {
            summary.replacingOccurrences(of: "\n\n", with: " ")
        }

        func summary(locale: Locale, bundle: Bundle) -> String {
            var lines: [String] = []
            if added > 0 {
                lines.append(ReportStrings.localized("Imported \(added) transactions", locale: locale, bundle: bundle) + ".")
            }
            if updated > 0 {
                lines.append(ReportStrings.localized("Matched \(updated) transactions you already had.", locale: locale, bundle: bundle))
            }
            if staged > 0 {
                lines.append(ReportStrings.localized("\(staged) transactions waiting for approval.", locale: locale, bundle: bundle))
            }
            // Only claim there was nothing to do when nothing went wrong
            // either — otherwise the problems below say what happened.
            if lines.isEmpty, problems.isEmpty {
                lines.append(accountsSynced == 0
                    ? ReportStrings.text("No linked accounts to sync.", locale: locale, bundle: bundle)
                    : ReportStrings.text("Everything is already up to date.", locale: locale, bundle: bundle))
            }
            return (lines + problems).joined(separator: "\n\n")
        }
    }

    /// A clean bank sync's outcome, shown as a toast that goes away by
    /// itself. A sync with problems goes to `bankSyncSummary` instead, whose
    /// alert waits to be read.
    struct BankSyncNotice: Equatable {
        let text: String
        /// Whether the sync left something in Review: transactions it marked
        /// new, or ones it is holding for approval.
        let offersReview: Bool
    }

    @Published private(set) var bankSyncNotice: BankSyncNotice?
    private var bankSyncNoticeDismissTask: Task<Void, Never>?

    func dismissBankSyncNotice() {
        bankSyncNoticeDismissTask?.cancel()
        bankSyncNotice = nil
    }

    private func showBankSyncNotice(_ notice: BankSyncNotice) {
        bankSyncNoticeDismissTask?.cancel()
        bankSyncNotice = notice
        bankSyncNoticeDismissTask = Task { [weak self] in
            // Longer when there is something to tap.
            try? await Task.sleep(for: .seconds(notice.offersReview ? 8 : 4))
            guard !Task.isCancelled else { return }
            self?.bankSyncNotice = nil
        }
    }

    /// The last bank sync's outcome, waiting to be shown. Held here rather
    /// than in a view because the sync is kicked off from a toolbar menu that
    /// is gone by the time it finishes.
    @Published var bankSyncSummary: String?

    /// Whether the Actual server has a SimpleFIN connection of its own, as of
    /// the last check. Refreshed by `refreshBankSyncSource()` and by every
    /// sync.
    @Published private(set) var serverProvidesBankSync = false

    /// Whether a bank sync can run at all — through the server's connection or
    /// one claimed on this device.
    var canSyncBanks: Bool {
        serverProvidesBankSync || isSimpleFINConfigured
    }

    /// Ask the server whether it does SimpleFIN, so the setup screen knows
    /// which half of itself to show. Failures leave the flag alone: an
    /// unreachable server isn't evidence either way.
    func refreshBankSyncSource() async {
        if let configured = try? await serverClient.simpleFINStatus(fileId: currentCloudFileId()) {
            serverProvidesBankSync = configured == true
        }
    }

    /// Where this sync's data comes from.
    ///
    /// The server's own connection wins whenever it has one. The two
    /// credentials can't be shared — Actual keeps the server's access key in
    /// its secrets store, deliberately out of the budget file — so preferring
    /// the server is what keeps the web UI and this app in agreement: nobody
    /// needs a second setup token, and a link made here is one the server can
    /// actually service.
    private func makeBankSyncProvider() async throws -> any BankSyncProvider {
        let deviceKey = simpleFINAccessKeyProvider()
        do {
            // nil means the route isn't served here — an older server, or a
            // proxy that strips it. Not a failure, just not an option.
            let fileId = currentCloudFileId()
            if try await serverClient.simpleFINStatus(fileId: fileId) == true {
                serverProvidesBankSync = true
                return ActualServerBankSyncProvider(client: serverClient, fileId: fileId)
            }
            serverProvidesBankSync = false
        } catch {
            // The server couldn't be answered for. A key claimed on this
            // device still reaches the bridge, so use it rather than failing.
            guard let deviceKey else {
                // With no key either: a server we genuinely couldn't reach is
                // worth saying so, but anything else (no server configured, no
                // session) just means bank sync isn't set up here.
                if let serverError = error as? ActualServerError, serverError.isConnectionFailure {
                    throw error
                }
                throw BudgetStoreError.bankSyncNotConfigured
            }
            return SimpleFINDirectProvider(client: simpleFINClient, accessKey: deviceKey)
        }
        guard let deviceKey else { throw BudgetStoreError.bankSyncNotConfigured }
        return SimpleFINDirectProvider(client: simpleFINClient, accessKey: deviceKey)
    }

    /// Run a sync and leave its outcome in `bankSyncNotice`, or in
    /// `bankSyncSummary` when something went wrong. The button-shaped entry
    /// point — `syncBankAccounts` is the one that throws.
    func runBankSync(accountIds: [String] = []) async {
        // A tap that lands while a sync is already running does nothing: this
        // call's empty result would read as nothing new, or clobber the
        // running sync's own summary.
        guard !isBankSyncing else { return }
        do {
            let result = try await syncBankAccounts(accountIds: accountIds)
            // A budget change waited for this run: its outcome belongs to
            // the budget being left, not over the next one.
            guard isOpenBudgetLoaded else { return }
            if result.problems.isEmpty {
                showBankSyncNotice(BankSyncNotice(
                    // One line: the toast is a capsule.
                    text: result.oneLineSummary,
                    offersReview: result.staged > 0
                        || result.importedTransactions.contains { unreviewedTransactions[$0.id] != nil }
                        || result.matchedTransactions.keys.contains { unreviewedTransactions[$0] != nil }
                ))
            } else {
                bankSyncSummary = result.summary
            }
        } catch where !isOpenBudgetLoaded && !bankSyncSetupFailed {
            // A budget change stopped it, or waited for it to fail. The budget
            // being left records its own status; its next sync brings the rows.
        } catch {
            bankSyncSummary = error.localizedDescription
        }
    }

    /// Exchange a SimpleFIN setup token for an access key this device keeps.
    /// Only needed when the server has no SimpleFIN connection of its own.
    /// Setup tokens are single-use, so this runs once per token.
    func connectSimpleFIN(setupToken: String) async throws {
        let accessKey = try await simpleFINClient.claimAccessKey(setupToken: setupToken)
        try SimpleFINCredentials.save(accessKey)
        isSimpleFINConfigured = true
    }

    /// Forget this device's access key. Accounts stay linked — the link lives
    /// in the budget file, so the web UI (and this device, once a new token is
    /// claimed) can still sync them.
    func disconnectSimpleFIN() throws {
        try SimpleFINCredentials.clear()
        isSimpleFINConfigured = false
    }

    /// Every account the active connection covers, for the linking screen.
    func fetchBankAccounts() async throws -> [SimpleFINAccount] {
        try await makeBankSyncProvider().accounts()
    }

    func enableBankingStatus() async throws -> Bool? {
        try await serverClient.enableBankingStatus()
    }

    /// When each linked account was last linked, keyed by budget account id.
    func bankLinkDates() async -> [String: Date] {
        await (try? database?.fetchBankLinkDates()) ?? [:]
    }

    func enableBankingRedirectURL() async -> URL? {
        await serverClient.enableBankingRedirectURL()
    }

    func enableBankingBanks(country: String) async throws -> [EnableBankingBank] {
        try await serverClient.enableBankingBanks(country: country)
    }

    func startEnableBankingAuthorization(
        bank: EnableBankingBank,
        psuType: String
    ) async throws -> EnableBankingAuthorization {
        try await serverClient.enableBankingStartAuthorization(bank: bank, psuType: psuType)
    }

    private static let enableBankingPollPause: Duration = .seconds(1)
    private static let enableBankingPollDeadline: Duration = .seconds(600)
    /// Just under the session's 300 s resource cap; the last poll is capped
    /// at the time left instead.
    private static let enableBankingPollRequestTimeout: Duration = .seconds(280)

    /// Whether asking the server again can still get an answer. Approval often
    /// happens in a banking app, so iOS suspends this app and the open request
    /// dies; a reverse proxy in front of the server (nginx closes at 60 s,
    /// Cloudflare at 100 s) can also end it with a gateway status while the
    /// person is still at their bank. Anything else (a TLS or certificate
    /// failure, a bad URL, any other HTTP status) won't change on a retry.
    private static func isRecoverablePollFailure(_ error: any Error) -> Bool {
        switch error {
        case ActualServerError.networkError(let error as URLError):
            [
                .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .dataNotAllowed,
            ].contains(error.code)
        case ActualServerError.httpError(let statusCode, _):
            [408, 502, 503, 504, 524].contains(statusCode)
        default:
            false
        }
    }

    /// Waits for the person to finish at their bank, which can take minutes.
    /// The server keeps a finished result for 30 s, so asking again after a
    /// dropped request, a gateway timeout or a client-side timeout (280 s)
    /// usually still collects it (see `isRecoverablePollFailure`). Anything
    /// else, including cancellation, propagates. The deadline is checked before
    /// every poll and caps that poll's timeout, so a request can't outlive it.
    func awaitEnableBankingAuthorization(state: String) async throws -> [BankSyncRemoteAccount] {
        let deadline = ContinuousClock.now.advanced(by: Self.enableBankingPollDeadline)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw EnableBankingAuthError.timedOut }
            do {
                return try await serverClient.enableBankingPollAuthorization(
                    state: state,
                    timeout: min(Self.enableBankingPollRequestTimeout, remaining) / .seconds(1)
                ).map(\.remoteAccount)
            } catch where Self.isRecoverablePollFailure(error) {
                // Also ends the loop if the task is cancelled during the pause.
                try await Task.sleep(for: Self.enableBankingPollPause)
            }
        }
    }

    /// The links a new authorization of `bankName` renews, as the returned
    /// account for each budget account id. An account that was linked before
    /// comes back under a new id, so it has to be recognised: by the
    /// transactions it already imported, and, when `accountId` is being
    /// reauthorized, by what is unambiguous about the rest. Connecting a bank
    /// goes by the transactions alone: someone else's sign-in at the same bank
    /// must never be taken for an account that is already linked.
    func enableBankingRenewals(
        of remotes: [BankSyncRemoteAccount],
        bankName: String,
        reauthorizing accountId: String?
    ) async -> [String: BankSyncRemoteAccount] {
        let linked = bankSyncAccounts
        let open = EnableBankingLinks.unsettled(of: remotes, bankName: bankName, linked: linked)
        var proven: [String: BankSyncRemoteAccount] = [:]
        // One account on each side of a reauthorization leaves nothing to
        // compare, and skipping it keeps the usual case quick.
        let isPlain = accountId != nil && open.links.count == 1 && open.remotes.count == 1
        if !open.links.isEmpty, !isPlain {
            proven = await enableBankingMatches(for: open.links, among: open.remotes)
        }
        guard let accountId else { return proven }
        return EnableBankingLinks.renewals(
            of: remotes, reauthorizing: accountId, bankName: bankName, linked: linked, proven: proven
        )
    }

    /// Which budget account each returned bank account already feeds, judged
    /// by the transactions themselves. A new authorization gives every
    /// account a new id, so nothing about a link says which returned account
    /// it was made to. The bank keeps its transaction ids, though, so the
    /// account a budget account imported from is the one that returns its
    /// transactions again. Budget account id to returned account, and only
    /// where one account clearly wins.
    func enableBankingMatches(
        for links: [BankSyncAccount],
        among remotes: [BankSyncRemoteAccount]
    ) async -> [String: BankSyncRemoteAccount] {
        guard let database, !remotes.isEmpty else { return [:] }
        var imported: [String: Set<String>] = [:]
        for link in links {
            let ids = (try? database.existingFinancialIds(accountId: link.id)) ?? []
            if !ids.isEmpty {
                imported[link.id] = ids
            }
        }
        // Nothing imported is nothing to recognise, so the bank isn't asked.
        guard !imported.isEmpty else { return [:] }
        // As far back as an ordinary sync reaches, which is where the
        // transactions a link imported can be found again.
        let startDay = DayDate.today().adding(days: -Self.bankSyncMaxLookbackDays).yyyymmdd
        let downloads = await EnableBankingProvider(client: serverClient).download(remotes.map {
            BankSyncTarget(externalId: $0.id, startDay: startDay, institutionName: $0.institutionName)
        })
        // An account whose download failed could be the one a link belongs to,
        // and "shares the most" among the rest would hand it to another.
        guard downloads.byAccount.values.allSatisfy(\.accountDataReceived) else { return [:] }
        let returned = downloads.byAccount.mapValues { Set($0.candidates.map(\.importedId)) }
        return Self.accountMatches(imported: imported, returned: returned)
            .compactMapValues { remoteId in remotes.first { $0.id == remoteId } }
    }

    /// Pairs each budget account with the returned account that shares the
    /// most transaction ids with it. A transfer between two of a bank's
    /// accounts carries one id on both sides, so sharing an id is not enough:
    /// an account has to share more than any other does, and no two budget
    /// accounts may end up with the same one.
    nonisolated static func accountMatches(
        imported: [String: Set<String>],
        returned: [String: Set<String>]
    ) -> [String: String] {
        var winners: [String: String] = [:]
        for (accountId, ids) in imported {
            let shared = returned.mapValues { $0.intersection(ids).count }.filter { $0.value > 0 }
            guard let most = shared.values.max(), shared.values.count(where: { $0 == most }) == 1 else { continue }
            winners[accountId] = shared.first { $0.value == most }?.key
        }
        let claims = Dictionary(grouping: winners, by: \.value)
        return winners.filter { claims[$0.value]?.count == 1 }
    }

    func loadBankSyncAccounts() async {
        if let fetched = await fetchBankSyncAccounts() {
            assignIfChanged(\.bankSyncAccounts, fetched)
        }
    }

    private func fetchBankSyncAccounts(fallbackAccounts: [Account]? = nil) async -> [BankSyncAccount]? {
        let capturedDatabase = database
        let capturedBudgetId = currentBudgetId
        let capturedBudgetFileId = capturedBudgetId.map { bankSyncBudgetFileId(for: $0) }
        bankSyncLoadGeneration += 1
        let capturedGeneration = bankSyncLoadGeneration
        guard let database = capturedDatabase else {
            guard capturedDatabase === self.database,
                  currentBudgetId == capturedBudgetId,
                  bankSyncLoadGeneration == capturedGeneration else { return nil }
            return []
        }
        func isCurrentRequest() -> Bool {
            self.database === capturedDatabase
                && self.currentBudgetId == capturedBudgetId
                && self.bankSyncLoadGeneration == capturedGeneration
        }

        var synced = await (try? database.fetchBankSyncAccounts()) ?? []
        #if DEBUG
        await bankSyncAccountsFetchedForTesting?()
        #endif
        guard isCurrentRequest() else { return nil }

        // UserDefaults was the original Wallet-link store. Its legacy key is
        // removed only after the app-owned copy has been saved.
        if let capturedBudgetId {
            do {
                guard isCurrentRequest() else { return nil }
                try await migrateLegacyAppleWalletLinksIfNeeded(
                    database: database,
                    budgetId: capturedBudgetId
                )
            } catch {
                // Keep the legacy key so a later load can retry the batch.
            }
        }

        var localLinks = await (try? database.fetchBankSyncLocalLinks()) ?? []
        guard isCurrentRequest() else { return nil }

        if let capturedBudgetId, let capturedBudgetFileId {
            // Finish an unlink whose durable marker landed before the app stopped.
            let pendingUnlinks = deviceBankSyncUnlinks(for: capturedBudgetFileId)
            for link in localLinks where pendingUnlinks[link.accountId] == link {
                guard isCurrentRequest() else { return nil }
                try? database.removeBankSyncLocalLink(link)
            }
            localLinks = await (try? database.fetchBankSyncLocalLinks()) ?? localLinks
            guard isCurrentRequest() else { return nil }
            let currentUnlinks = deviceBankSyncUnlinks(for: capturedBudgetFileId)
            localLinks.removeAll { currentUnlinks[$0.accountId] == $0 }

            // Existing DB rows are authoritative over a possibly older device
            // copy. This also captures a link committed just before a crash.
            persistDeviceBankSyncLinks(localLinks, for: capturedBudgetFileId)
            let currentAccountIds = Set(localLinks.map(\.accountId))
            for saved in deviceBankSyncLinks(for: capturedBudgetFileId).values
                where !currentAccountIds.contains(saved.accountId) {
                guard isCurrentRequest() else { return nil }
                do {
                    try database.setBankSyncLocalLink(saved)
                } catch let error as BankSyncDatabaseError
                    where error == .bankSyncMaterializationStale {
                    // A downloaded snapshot can omit an account that the initial CRDT
                    // catch-up will restore. Only a tombstone proves it was deleted.
                    let isTombstoned = await (try? database.isBankSyncAccountTombstoned(
                        accountId: saved.accountId
                    )) ?? false
                    if isTombstoned {
                        removeDeviceBankSyncLink(saved, for: capturedBudgetFileId)
                    }
                } catch {
                    // Keep the device copy; the next load can retry the mirror.
                }
            }
            localLinks = await (try? database.fetchBankSyncLocalLinks()) ?? localLinks
            guard isCurrentRequest() else { return nil }
        }

        // Early builds wrote FinanceKit links into synced columns, where the
        // ids mean nothing to another device. Adopt still-linked identities
        // locally and clear the old columns, but let durable unlink markers win.
        let strays = synced.filter { $0.source == .financeKit }
        if !strays.isEmpty, capturedBudgetId != nil {
            // An older app wrote FinanceKit identities into synced columns.
            // A durable unlink for that exact identity must win over adoption:
            // otherwise this compatibility migration would undo the user's choice.
            let pendingUnlinks = capturedBudgetFileId.map {
                deviceBankSyncUnlinks(for: $0)
            } ?? [:]
            let explicitlyUnlinkedIds = Set(strays.compactMap { stray -> String? in
                let expectedLink = ExpectedBankSyncLink(
                    accountId: stray.id,
                    externalAccountId: stray.externalAccountId,
                    source: BankSyncSource.financeKit.rawValue
                )
                return pendingUnlinks[stray.id] == expectedLink ? stray.id : nil
            })
            let linksToAdopt = strays.filter { !explicitlyUnlinkedIds.contains($0.id) }
            let strayLinks = linksToAdopt.map {
                ExpectedBankSyncLink(
                    accountId: $0.id,
                    externalAccountId: $0.externalAccountId,
                    source: BankSyncSource.financeKit.rawValue
                )
            }

            var adoptedIds = Set<String>()
            do {
                guard isCurrentRequest() else { return nil }
                _ = try database.migrateBankSyncLocalLinks(strayLinks)
                let persistedLinks = try await database.fetchBankSyncLocalLinks()
                guard isCurrentRequest() else { return nil }
                adoptedIds = Set(linksToAdopt.filter { stray in
                    persistedLinks.contains { link in
                        link.accountId == stray.id
                            && link.source == BankSyncSource.financeKit.rawValue
                    }
                }.map(\.id))
            } catch {
                // Keep unadopted synchronized columns intact so a later load can retry.
            }

            // Even when a link is intentionally suppressed, clear its old
            // synchronized columns when the sync client is available.
            let idsToClear = adoptedIds.union(explicitlyUnlinkedIds)
            if let syncClient {
                for stray in strays where idsToClear.contains(stray.id) {
                    guard isCurrentRequest() else { return nil }
                    let expectedLink = ExpectedBankSyncLink(
                        accountId: stray.id,
                        externalAccountId: stray.externalAccountId,
                        source: BankSyncSource.financeKit.rawValue
                    )
                    try? await syncClient.unlinkAccount(
                        accountId: stray.id,
                        expectedLink: expectedLink
                    )
                    guard isCurrentRequest() else { return nil }
                }
                synced = await (try? database.fetchBankSyncAccounts()) ?? []
                guard isCurrentRequest() else { return nil }
                synced.removeAll { explicitlyUnlinkedIds.contains($0.id) }
            } else {
                // Hide both adopted and explicitly unlinked legacy rows while
                // leaving their synced columns for a later load with a client.
                synced.removeAll { idsToClear.contains($0.id) }
            }

            localLinks = await (try? database.fetchBankSyncLocalLinks()) ?? localLinks
            guard isCurrentRequest() else { return nil }
        }

        // A synchronized non-FinanceKit identity outranks a hidden local
        // FinanceKit identity. Remove only the exact local row observed by
        // this load; if it changed concurrently, refetch instead of deleting
        // the newer local identity.
        let synchronizedById = Dictionary(uniqueKeysWithValues: synced.map { ($0.id, $0) })
        var refetchedAfterStaleCleanup = false
        for link in localLinks where link.source == BankSyncSource.financeKit.rawValue {
            guard let synchronized = synchronizedById[link.accountId], synchronized.source != .financeKit else {
                continue
            }
            guard isCurrentRequest() else { return nil }
            let removed = (try? database.removeBankSyncLocalLinkIfSynchronizedProviderWins(link)) ?? false
            if removed {
                localLinks.removeAll { $0 == link }
                if let capturedBudgetFileId {
                    removeDeviceBankSyncLink(link, for: capturedBudgetFileId)
                }
            } else if !refetchedAfterStaleCleanup {
                refetchedAfterStaleCleanup = true
                synced = await (try? database.fetchBankSyncAccounts()) ?? synced
                localLinks = await (try? database.fetchBankSyncLocalLinks()) ?? localLinks
                guard isCurrentRequest() else { return nil }
            }
        }

        if let capturedBudgetFileId {
            // Keep the durable copy aligned with any concurrent SQLite relink.
            persistDeviceBankSyncLinks(localLinks, for: capturedBudgetFileId)
        }
        let walletLinks = Dictionary(
            uniqueKeysWithValues: localLinks.map { ($0.accountId, $0.externalAccountId) }
        )
        func stamped(_ linked: [BankSyncAccount]) async -> [BankSyncAccount] {
            let stamps = await (try? database.fetchBankSyncStamps()) ?? [:]
            return linked.map {
                var account = $0
                account.lastSync = stamps[$0.id]?.lastSync
                account.status = stamps[$0.id]?.status
                return account
            }
        }
        guard !walletLinks.isEmpty else {
            let result = await stamped(synced)
            guard isCurrentRequest() else { return nil }
            return result
        }
        let syncedById = Dictionary(uniqueKeysWithValues: synced.map { ($0.id, $0) })
        let budgetAccounts = await (try? database.fetchAccounts()) ?? fallbackAccounts ?? accounts
        let result = await stamped(budgetAccounts.compactMap { account in
            if let linked = syncedById[account.id] {
                return linked
            }
            guard let externalId = walletLinks[account.id] else { return nil }
            return BankSyncAccount(
                id: account.id,
                name: account.name,
                externalAccountId: externalId,
                syncSource: BankSyncSource.financeKit.rawValue,
                offBudget: account.offBudget,
                closed: account.closed
            )
        })
        guard isCurrentRequest() else { return nil }
        return result
    }

    /// The bank feed an account is wired up to, if any.
    func bankSyncAccount(forAccountId accountId: String) -> BankSyncAccount? {
        bankSyncAccounts.first { $0.id == accountId }
    }

    /// Import new Wallet transactions without a button press. Runs where a
    /// refresh already happens — foregrounding, pull-to-refresh, background —
    /// and only for FinanceKit accounts: their reads are local and free, while
    /// bank downloads wait for an explicit sync or `autoSyncBanksIfDue`. Quiet
    /// on purpose: no summary alert for a sync nobody asked for, and a device
    /// that can't serve the feed skips; a manual sync still reports problems.
    @discardableResult
    func autoSyncAppleWalletAccounts() async -> [Transaction] {
        let capturedBudgetId = currentBudgetId
        let capturedDatabase = database
        let capturedSyncClient = syncClient
        let walletIds = bankSyncAccounts
            .filter { $0.source == .financeKit && !$0.closed }
            .map(\.id)
        let authorized = walletIds.isEmpty ? false : await appleWalletStore.availability() == .authorized
        func isCurrentSession() -> Bool {
            isCurrentBankSyncSession(
                database: capturedDatabase, syncClient: capturedSyncClient, budgetId: capturedBudgetId
            )
        }
        guard isCurrentSession() else { return [] }
        updateWalletBackgroundDelivery(enabled: authorized)
        guard authorized,
              let result = try? await syncBankAccounts(accountIds: walletIds),
              isCurrentSession(),
              !result.importedTransactions.isEmpty else { return [] }

        return result.importedTransactions
    }

    // MARK: - Automatic bank sync

    /// Upstream's synced `bank-sync-interval` preference: whole minutes
    /// between automatic bank syncs, shared with the web app. Unset or 0 is
    /// off.
    nonisolated static let bankSyncIntervalPreference = "bank-sync-interval"

    /// Upstream's `MIN_CUSTOM_INTERVAL_MINUTES`: banks rate-limit refreshes,
    /// and syncing more often mostly burns that allowance.
    nonisolated static let minimumBankSyncIntervalMinutes = 15

    /// Any client can write the preference, so a value past `Int32` (over
    /// 4,000 years) reads as off rather than overflowing the arithmetic on it.
    func bankSyncIntervalMinutes() async -> Int {
        let stored = try? await database?.fetchPreference(id: Self.bankSyncIntervalPreference)
        return max(Int(Int32(stored ?? "") ?? 0), 0)
    }

    private var bankSyncIntervalWrite: Task<Void, any Error>?

    /// Every write is synced to all devices, so one held for `delay` is
    /// replaced by a newer call: holding the custom interval's stepper writes
    /// one change, not one per step. Writes land in the order they were
    /// asked for, and a replaced one returns without error.
    func setBankSyncIntervalMinutes(_ minutes: Int, after delay: Duration = .zero) async throws {
        guard syncClient != nil else { throw BudgetStoreError.syncNotConfigured }
        let budgetId = currentBudgetId
        let previous = bankSyncIntervalWrite
        previous?.cancel()
        let write = Task {
            // One already inside `setPreference` can't be stopped; waiting
            // for it keeps its older value from landing last.
            _ = await previous?.result
            try await Task.sleep(for: delay)
            try Task.checkCancellation()
            // A budget opened in the meantime has its own interval.
            guard currentBudgetId == budgetId, let syncClient else { return }
            try await syncClient.setPreference(id: Self.bankSyncIntervalPreference, value: String(minutes))
        }
        bankSyncIntervalWrite = write
        do {
            try await write.value
        } catch is CancellationError {}
    }

    private static func importNotesPreference(_ accountId: String) -> String {
        "sync-import-notes-\(accountId)"
    }

    /// Actual's per-account preference, read from the synced budget so a value
    /// changed in Actual or on another device is reflected here.
    func bankSyncImportNotesEnabled(for accountId: String) async throws -> Bool {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let value = try await database.fetchPreference(
            id: Self.importNotesPreference(accountId)
        )
        return (value ?? "true") == "true"
    }

    /// Write the same preference Actual uses, rather than a device-local setting.
    func setBankSyncImportNotesEnabled(_ enabled: Bool, for accountId: String) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setPreference(
            id: Self.importNotesPreference(accountId),
            value: enabled ? "true" : "false"
        )
    }

    /// Port of upstream's `isAutomaticSyncDue` (desktop-client
    /// `hooks/useAutomaticBankSync.ts`). The oldest `last_sync` is the
    /// reference, so one fresh account can't hold the rest back, and because
    /// `last_sync` is synced, a sync from the web app or another device
    /// counts. `lastAutomaticRun` is this device's last attempt, successful
    /// or not: a failing bank is retried once per interval, not every refresh.
    nonisolated static func isAutomaticBankSyncDue(
        now: Date,
        intervalMinutes: Int,
        lastAutomaticRun: Date?,
        accounts: [BankSyncAccount]
    ) -> Bool {
        // Another client can store a shorter interval, which upstream would
        // follow. Here it counts as the floor, so it can't burn the bank's
        // refresh allowance, while settings still show the shared value.
        let interval = TimeInterval(intervalMinutes > 0 ? max(intervalMinutes, minimumBankSyncIntervalMinutes) : 0) * 60
        guard interval > 0,
              let oldestSync = accounts.filter(syncsAutomatically).map({ $0.lastSync ?? .distantPast }).min()
        else { return false }
        if let lastAutomaticRun, now.timeIntervalSince(lastAutomaticRun) < interval {
            return false
        }
        return now.timeIntervalSince(oldestSync) >= interval
    }

    /// Wallet already imports on every refresh, and a provider Actuali can't
    /// refresh would never move its `last_sync`, leaving the sync due on
    /// every check.
    private nonisolated static func syncsAutomatically(_ account: BankSyncAccount) -> Bool {
        !account.closed && (account.source == .simpleFin || account.source == .enableBanking)
    }

    /// Upstream's automatic bank sync, run after a budget sync with someone
    /// using the app: opening it, pull-to-refresh, or Sync Now in settings,
    /// as upstream runs only while Actual is open. Never from background
    /// refresh: the server would still forward this device's address,
    /// telling an Enable Banking bank the person is present when they
    /// aren't, and iOS's short window can end mid-download.
    /// Quiet, with no toast, alert or notification, as upstream posts none
    /// for imports: an account whose download fails shows it on its sync
    /// status, and imports are marked new like any bank sync's.
    /// - Parameter budgetId: the budget that just synced.
    func autoSyncBanksIfDue(in budgetId: String) async {
        let intervalMinutes = await bankSyncIntervalMinutes()
        // Device-local and per budget, like upstream's local pref.
        let lastRunKey = "bankSyncLastAutomaticRun_\(budgetId)"
        let now = Date()
        // A bank sync already running would make this download a no-op, and
        // the stamp below would then hold the next attempt off a whole interval.
        // Another budget opened since the sync hasn't synced itself.
        guard !isBankSyncing, isOpenBudgetLoaded, currentBudgetId == budgetId, Self.isAutomaticBankSyncDue(
            now: now,
            intervalMinutes: intervalMinutes,
            lastAutomaticRun: appleWalletLinkDefaults.object(forKey: lastRunKey) as? Date,
            accounts: bankSyncAccounts
        ) else { return }
        // Recorded before the download, with no suspension since the check,
        // so a refresh racing this one finds the sync no longer due.
        appleWalletLinkDefaults.set(now, forKey: lastRunKey)
        let accountIds = bankSyncAccounts.filter(Self.syncsAutomatically).map(\.id)
        _ = try? await syncBankAccounts(accountIds: accountIds)
    }

    /// The download the last refresh started, for tests to wait on.
    private(set) var automaticBankSync: Task<Void, Never>?

    /// Started, not awaited, like upstream's: a bank download can take a
    /// minute, and the refresh it rides on is for the budget. Syncing
    /// accounts show their own progress.
    /// - Parameter budgetSynced: whether this budget's sync just before
    ///   succeeded. Upstream downloads only after one, so imports reconcile
    ///   against what other devices already imported. Offline doesn't count
    ///   as an attempt, so the sync runs at the first refresh once the
    ///   server is back.
    private func startAutomaticBankSyncIfDue(budgetSynced: Bool) {
        guard budgetSynced, !isAppInBackground, let budgetId = currentBudgetId else { return }
        // The budget that synced, since another can open before this starts.
        automaticBankSync = Task {
            await autoSyncBanksIfDue(in: budgetId)
        }
    }

    /// iOS also launches the app for background refresh and Shortcuts, and
    /// those launches end in the launch refresh too. `.inactive` still
    /// counts as in use: a system alert over the app on a cold launch would
    /// otherwise skip the only refresh that launch gets.
    private var isAppInBackground: Bool {
        #if DEBUG
        if let applicationStateForTesting {
            return applicationStateForTesting == .background
        }
        #endif
        return UIApplication.shared.applicationState == .background
    }

    #if DEBUG
    /// Test-only: the app state the automatic bank sync checks.
    var applicationStateForTesting: UIApplication.State?
    #endif

    /// Whether this device last turned FinanceKit background delivery on.
    static let walletBackgroundDeliveryKey = "walletBackgroundDeliveryEnabled"

    /// FinanceKit background delivery wakes the Wallet delivery extension,
    /// which asks iOS to run this sync in the background (WalletDelivery).
    /// FinanceKit is only called when the wanted state changes, so budgets
    /// without Wallet accounts never touch it.
    private func updateWalletBackgroundDelivery(enabled: Bool) {
        let defaults = appleWalletLinkDefaults
        guard defaults.bool(forKey: Self.walletBackgroundDeliveryKey) != enabled,
              appleWalletStore.setBackgroundDelivery(enabled: enabled) else { return }
        defaults.set(enabled, forKey: Self.walletBackgroundDeliveryKey)
    }

    private func isCurrentBankSyncSession(
        database capturedDatabase: BudgetDatabase?,
        syncClient capturedSyncClient: SyncClient?,
        budgetId capturedBudgetId: String?
    ) -> Bool {
        database === capturedDatabase
            && syncClient === capturedSyncClient
            && currentBudgetId == capturedBudgetId
    }

    private func requireCurrentBankSyncSession(
        database capturedDatabase: BudgetDatabase?,
        syncClient capturedSyncClient: SyncClient?,
        budgetId capturedBudgetId: String?
    ) throws {
        guard isCurrentBankSyncSession(
            database: capturedDatabase,
            syncClient: capturedSyncClient,
            budgetId: capturedBudgetId
        ) else { throw CancellationError() }
    }

    func linkBankAccount(accountId: String, to remote: BankSyncRemoteAccount) async throws {
        let capturedDatabase = database
        let capturedSyncClient = syncClient
        let capturedBudgetId = currentBudgetId
        let capturedBudgetFileId = capturedBudgetId.map { bankSyncBudgetFileId(for: $0) }
        let expectedOldLink = bankSyncAccount(forAccountId: accountId).map {
            ExpectedBankSyncLink(
                accountId: accountId,
                externalAccountId: $0.externalAccountId,
                source: $0.syncSource
            )
        }

        if let capturedDatabase, let capturedBudgetId {
            do {
                try await migrateLegacyAppleWalletLinksIfNeeded(
                    database: capturedDatabase,
                    budgetId: capturedBudgetId
                )
            } catch let error as BankSyncDatabaseError
                where error == .bankSyncMaterializationStale {
                try requireCurrentBankSyncSession(
                    database: capturedDatabase,
                    syncClient: capturedSyncClient,
                    budgetId: capturedBudgetId
                )
                await loadBankSyncAccounts()
                throw error
            }
        }
        try requireCurrentBankSyncSession(
            database: capturedDatabase,
            syncClient: capturedSyncClient,
            budgetId: capturedBudgetId
        )

        if remote.source == .financeKit {
            guard let capturedSyncClient else { throw BudgetStoreError.syncNotConfigured }
            do {
                try await capturedSyncClient.linkFinanceKitAccount(
                    accountId: accountId,
                    externalAccountId: remote.id,
                    expectedOldLink: expectedOldLink
                )
            } catch let error as BankSyncDatabaseError
                where error == .bankSyncMaterializationStale {
                try requireCurrentBankSyncSession(
                    database: capturedDatabase,
                    syncClient: capturedSyncClient,
                    budgetId: capturedBudgetId
                )
                await loadBankSyncAccounts()
                throw error
            }
            if let capturedBudgetFileId {
                storeDeviceBankSyncLink(
                    ExpectedBankSyncLink(
                        accountId: accountId,
                        externalAccountId: remote.id,
                        source: BankSyncSource.financeKit.rawValue
                    ),
                    for: capturedBudgetFileId
                )
            }
            guard isCurrentBankSyncSession(
                database: capturedDatabase,
                syncClient: capturedSyncClient,
                budgetId: capturedBudgetId
            ) else { return }
            await loadBankSyncAccounts()
            return
        }

        guard let capturedSyncClient else { throw BudgetStoreError.syncNotConfigured }
        do {
            try await capturedSyncClient.linkAccount(
                accountId: accountId,
                externalAccountId: remote.id,
                source: remote.source,
                institutionId: remote.institutionId,
                institutionName: remote.institutionName,
                expectedOldLink: expectedOldLink,
                verifyExpectedOldLink: true
            )
        } catch let error as BankSyncDatabaseError
            where error == .bankSyncMaterializationStale {
            try requireCurrentBankSyncSession(
                database: capturedDatabase,
                syncClient: capturedSyncClient,
                budgetId: capturedBudgetId
            )
            await loadBankSyncAccounts()
            throw error
        }
        if let expectedOldLink,
           expectedOldLink.source == BankSyncSource.financeKit.rawValue,
           let capturedBudgetFileId {
            removeDeviceBankSyncLink(expectedOldLink, for: capturedBudgetFileId)
        }
        guard isCurrentBankSyncSession(
            database: capturedDatabase,
            syncClient: capturedSyncClient,
            budgetId: capturedBudgetId
        ) else { return }
        await refreshDataOnly()
    }

    func unlinkBankAccount(accountId: String) async throws {
        guard let linked = bankSyncAccount(forAccountId: accountId),
              !linked.syncSource.isEmpty else {
            return
        }

        let capturedDatabase = database
        let capturedSyncClient = syncClient
        let capturedBudgetId = currentBudgetId
        let capturedBudgetFileId = capturedBudgetId.map { bankSyncBudgetFileId(for: $0) }
        let expectedLink = ExpectedBankSyncLink(
            accountId: accountId,
            externalAccountId: linked.externalAccountId,
            source: linked.syncSource
        )

        if let capturedDatabase, let capturedBudgetId {
            do {
                try await migrateLegacyAppleWalletLinksIfNeeded(
                    database: capturedDatabase,
                    budgetId: capturedBudgetId
                )
            } catch let error as BankSyncDatabaseError
                where error == .bankSyncMaterializationStale {
                try requireCurrentBankSyncSession(
                    database: capturedDatabase,
                    syncClient: capturedSyncClient,
                    budgetId: capturedBudgetId
                )
                await loadBankSyncAccounts()
                throw error
            }
        }
        try requireCurrentBankSyncSession(
            database: capturedDatabase,
            syncClient: capturedSyncClient,
            budgetId: capturedBudgetId
        )

        if linked.syncSource == BankSyncSource.financeKit.rawValue {
            guard let capturedDatabase else { throw BudgetStoreError.syncNotConfigured }
            if let capturedBudgetFileId {
                markDeviceBankSyncLinkUnlinked(expectedLink, for: capturedBudgetFileId)
            }
            #if DEBUG
            await bankSyncUnlinkMarkerWrittenForTesting?()
            #endif
            do {
                try capturedDatabase.removeBankSyncLocalLink(expectedLink)
            } catch let error as BankSyncDatabaseError
                where error == .bankSyncMaterializationStale {
                try requireCurrentBankSyncSession(
                    database: capturedDatabase,
                    syncClient: capturedSyncClient,
                    budgetId: capturedBudgetId
                )
                await loadBankSyncAccounts()
                try requireCurrentBankSyncSession(
                    database: capturedDatabase,
                    syncClient: capturedSyncClient,
                    budgetId: capturedBudgetId
                )
                guard let refreshed = bankSyncAccount(forAccountId: accountId) else {
                    return
                }
                guard refreshed.syncSource == BankSyncSource.financeKit.rawValue,
                      refreshed.externalAccountId == expectedLink.externalAccountId else {
                    throw error
                }
                try capturedDatabase.removeBankSyncLocalLink(expectedLink)
            }
            guard isCurrentBankSyncSession(
                database: capturedDatabase,
                syncClient: capturedSyncClient,
                budgetId: capturedBudgetId
            ) else { return }
            await loadBankSyncAccounts()
            return
        }

        guard let capturedSyncClient else { throw BudgetStoreError.syncNotConfigured }
        do {
            try await capturedSyncClient.unlinkAccount(accountId: accountId, expectedLink: expectedLink)
        } catch let error as BankSyncDatabaseError
            where error == .bankSyncMaterializationStale {
            try requireCurrentBankSyncSession(
                database: capturedDatabase,
                syncClient: capturedSyncClient,
                budgetId: capturedBudgetId
            )
            await loadBankSyncAccounts()
            throw error
        }
        guard isCurrentBankSyncSession(
            database: capturedDatabase,
            syncClient: capturedSyncClient,
            budgetId: capturedBudgetId
        ) else { return }
        await refreshDataOnly()
    }

    /// `syncBankAccounts`, once no other sync is running. Starting on top of
    /// one returns an empty result, and dropping the request would leave an
    /// account linked meanwhile without its history until someone finds Sync
    /// Now. A budget change still stops it, as it does any run.
    func syncBankAccountsWhenIdle(accountIds: [String]) async throws -> BankSyncResult {
        // Checked again after every wait: several callers can be waiting on
        // one sync, and only the first to resume finds the store idle.
        while isBankSyncing {
            try Task.checkCancellation()
            for await syncing in $bankSyncingAccountIds.values where syncing.isEmpty {
                break
            }
        }
        return try await syncBankAccounts(accountIds: accountIds)
    }

    /// Download and import transactions for the linked accounts.
    /// - Parameter accountIds: which accounts to sync; empty syncs every
    ///   linked one, which is what the accounts tab's sync button does.
    @discardableResult
    func syncBankAccounts(accountIds: [String] = [], stageNew: Bool? = nil) async throws -> BankSyncResult {
        var bankSyncHook: (() -> Void)?
        #if DEBUG
        bankSyncHook = bankSyncBeforeMaterializationHook
        bankSyncBeforeMaterializationHook = nil
        #endif
        func takeBankSyncHook() -> (() -> Void)? {
            defer { bankSyncHook = nil }
            return bankSyncHook
        }
        guard !bankSyncSetupFailed else { throw BudgetStoreError.syncNotConfigured }
        // Mid-switch, this stops the way a cancelled run does, so callers
        // treat both alike. Checked first: a switch may have closed the
        // database already.
        guard isOpenBudgetLoaded else { throw CancellationError() }
        guard let database, let syncClient else { throw BudgetStoreError.syncNotConfigured }
        // A second run on top of the first would re-download the same window
        // and race the first one's writes.
        guard !isBankSyncing else { return BankSyncResult() }

        let linked = bankSyncAccounts.filter {
            !$0.closed && (accountIds.isEmpty || accountIds.contains($0.id))
        }
        let simpleFinTargets = linked.filter { $0.source == .simpleFin }
        let enableBankingTargets = linked.filter { $0.source == .enableBanking }
        var walletTargets = linked.filter { $0.source == .financeKit }
        guard !(simpleFinTargets.isEmpty && enableBankingTargets.isEmpty && walletTargets.isEmpty) else {
            if let message = BankSyncResult.unsupportedSourceMessage(for: linked) {
                return BankSyncResult(problems: [message])
            }
            return BankSyncResult()
        }

        // Nothing may suspend between the isBankSyncing guard above and this
        // write — an await in that window would let a second call slip past
        // the guard and import everything twice.
        bankSyncingAccountIds = Set((simpleFinTargets + enableBankingTargets + walletTargets).map(\.id))
        defer { bankSyncingAccountIds = [] }
        // An account's first download is its history, not news.
        let firstSyncAccountIds = Set(linked.filter { $0.lastSync == nil }.map(\.id))

        var result = BankSyncResult()
        let staging: BankSyncStaging = stageNew ?? stagesBankImports ? .holdNew : .importAll

        // Wallet links and Wallet data both live only on this device. Where
        // FinanceKit can't serve them, skip quietly unless access was revoked.
        if !walletTargets.isEmpty {
            switch await appleWalletStore.availability() {
            case .authorized:
                break
            case .denied:
                result.problems.append(
                    "Wallet access is turned off. Allow Actuali to read Wallet in Settings, then sync again."
                )
                walletTargets = []
            case .unsupported, .notDetermined:
                walletTargets = []
            }
        }

        let targets = simpleFinTargets + enableBankingTargets + walletTargets
        guard !targets.isEmpty else { return result }

        // Three windows. A first import (no history) starts where the person
        // chose — by default, the day the budget file began. An account whose
        // history doesn't reach that day yet asks for it again every run until
        // it does; dedup keeps the overlap safe, and deriving the reach this
        // way means no run has to be the one that lands it. Ongoing syncs only
        // need the stretch since the account's earliest transaction, still
        // capped at the rolling 90-day floor — history already covers
        // everything older, so re-scanning it buys nothing.
        let importStart = await resolvedBankSyncImportStartDay()
        let lookbackFloor = DayDate.today()
            .adding(days: -Self.bankSyncMaxLookbackDays).yyyymmdd
        var oldestDates: [String: Int] = [:]
        var emptiedAccountIds: Set<String> = []
        var targetStartDays: [String: Int] = [:]
        for target in targets {
            // A nil oldest collapses "the read failed" and "no live
            // transactions left"; which window that becomes is decided below,
            // where an account that still has rows (deleted or future-dated)
            // is treated as emptied rather than a first import.
            oldestDates[target.id] = await (try? database.oldestTransactionDate(accountId: target.id)) ?? nil
            if oldestDates[target.id] == nil,
               await (try? database.hasAnyTransactionRow(accountId: target.id)) == true {
                emptiedAccountIds.insert(target.id)
            }
        }
        func downloadTargets(_ accounts: [BankSyncAccount]) -> [BankSyncTarget] {
            accounts.map {
                let startDay: Int
                if let oldest = oldestDates[$0.id] {
                    let incremental = max(lookbackFloor, oldest)
                    // SimpleFIN matches upstream's `getAccountSyncStartDate`.
                    // Reaching back to the chosen day would download
                    // transactions the person deleted, which the web never
                    // asks for again and which come back as new rows when the
                    // bank has changed their ids (GH #665).
                    //
                    // Wallet reaches past existing history while the chosen
                    // day sits below it. Note this is not
                    // `min(importStart, incremental)`: the default day is older
                    // than the 90-day floor for any budget past its first
                    // quarter, and that form would widen every ongoing sync.
                    startDay = $0.source == .financeKit && importStart < oldest
                        ? importStart : incremental
                } else if $0.source != .financeKit, emptiedAccountIds.contains($0.id) {
                    // Only deleted rows left: upstream's window, since the
                    // chosen day would download every one of them again.
                    startDay = lookbackFloor
                } else if $0.source == .enableBanking {
                    // Upstream's `getAccountSyncStartDate` never asks a bank for
                    // more than its 90-day window by default, and banks may
                    // reject an older `date_from`.
                    // ponytail: no deeper history on a first import; honour the
                    // chosen day once per-bank limits are handled.
                    startDay = max(importStart, lookbackFloor)
                } else {
                    startDay = importStart
                }
                targetStartDays[$0.id] = startDay
                return BankSyncTarget(
                    externalId: $0.externalAccountId,
                    startDay: startDay,
                    institutionName: $0.institutionName
                )
            }
        }

        // Each source downloads on its own; with both in play, one failing is
        // that source's problem, not the sync's — its targets fall through the
        // loop below as "failed" while the other source's still import.
        var downloaded = BankSyncDownloadSet()
        var simpleFinProblems: [String] = []
        var walletProblems: [String] = []
        var simpleFinFailureIsDeviceLocal = false
        if !simpleFinTargets.isEmpty {
            do {
                let targets = downloadTargets(simpleFinTargets)
                // Choosing the provider asks the server too.
                let set = try await bankSyncDownload {
                    try await self.makeBankSyncProvider().download(targets)
                }
                downloaded.byAccount.merge(set.byAccount) { first, _ in first }
                simpleFinProblems += set.problems
            } catch let error as CancellationError {
                throw error
            } catch {
                simpleFinFailureIsDeviceLocal =
                    (error as? BudgetStoreError) == .bankSyncNotConfigured
                guard !(walletTargets.isEmpty && enableBankingTargets.isEmpty) else {
                    if !simpleFinFailureIsDeviceLocal {
                        try? await syncClient.recordBankSyncStatus(simpleFinTargets.map {
                            (
                                accountId: $0.id,
                                lastSync: nil,
                                status: "failed",
                                expectedLink: ExpectedBankSyncLink(
                                    accountId: $0.id,
                                    externalAccountId: $0.externalAccountId,
                                    source: $0.syncSource
                                )
                            )
                        })
                    }
                    throw error
                }
                simpleFinProblems.append(error.localizedDescription)
            }
        }
        if !enableBankingTargets.isEmpty {
            let targets = downloadTargets(enableBankingTargets)
            let set = try await bankSyncDownload { [serverClient] in
                await EnableBankingProvider(client: serverClient).download(targets)
            }
            downloaded.byAccount.merge(set.byAccount) { first, _ in first }
        }
        if !walletTargets.isEmpty {
            do {
                let set = try await AppleWalletProvider(store: appleWalletStore)
                    .download(downloadTargets(walletTargets))
                downloaded.byAccount.merge(set.byAccount) { first, _ in first }
                walletProblems += set.problems
            } catch {
                guard !(simpleFinTargets.isEmpty && enableBankingTargets.isEmpty) else { throw error }
                walletProblems.append(error.localizedDescription)
            }
        }

        result.problems += simpleFinProblems + walletProblems
        // One rules/context fetch for the whole run, not one per row.
        let prepared = try await syncClient.prepareRules()
        let syncedAt = String(Int64(Date().timeIntervalSince1970 * 1000))
        var statuses: [(accountId: String, lastSync: String?, status: String, expectedLink: ExpectedBankSyncLink)] = []

        for target in targets {
            guard let download = downloaded.byAccount[target.externalAccountId] else {
                // A connection-level problem already explains why nothing came
                // back; don't also tell them to relink an account that's fine.
                // Only SimpleFIN targets read this; both checks below exclude
                // Wallet, and Enable Banking always has a download entry.
                let sourceHasProblems = !simpleFinProblems.isEmpty
                if target.source == .simpleFin, !sourceHasProblems {
                    result.problems.append(
                        "\(target.name): SimpleFIN didn't return this account. Unlink it and link it again."
                    )
                }
                // Missing Wallet data is device-local state, so don't stamp it
                // into synced status columns. SimpleFIN is a shared feed, so
                // its missing/failed state belongs there.
                if target.source == .simpleFin, !simpleFinFailureIsDeviceLocal {
                    statuses.append((
                        target.id, nil, sourceHasProblems ? "failed" : "account-missing",
                        ExpectedBankSyncLink(
                            accountId: target.id,
                            externalAccountId: target.externalAccountId,
                            source: target.syncSource
                        )
                    ))
                }
                continue
            }
            // A problem doesn't mean nothing came through — import whatever
            // did, and say what went wrong alongside it.
            if let problem = download.problem {
                result.problems.append("\(target.name): \(problem)")
            }
            do {
                let outcome: BankSyncImportOutcome
                do {
                    outcome = try await importBankSync(
                        download,
                        into: target,
                        existingOldestDay: oldestDates[target.id],
                        startingDay: targetStartDays[target.id]!,
                        prepared: prepared,
                        staging: staging,
                        bankSyncHook: takeBankSyncHook()
                    )
                } catch let error as BankSyncDatabaseError where error == .bankSyncRulesChanged {
                    let retryPrepared = try await syncClient.prepareRules()
                    outcome = try await importBankSync(
                        download,
                        into: target,
                        existingOldestDay: oldestDates[target.id],
                        startingDay: targetStartDays[target.id]!,
                        prepared: retryPrepared,
                        staging: staging,
                        bankSyncHook: nil
                    )
                }
                result.staged += outcome.staged
                for id in outcome.matchedIds {
                    result.matchedTransactions[id] = target.id
                }
                result.added += outcome.added
                result.updated += outcome.updated
                result.importedTransactions += outcome.inserted
                if outcome.rejectedConflicts > 0 {
                    result.problems.append(
                        BankSyncResult.conflictProblem(
                            accountName: target.name,
                            count: outcome.rejectedConflicts
                        )
                    )
                }
                result.accountsSynced += 1
                // Upstream `handleSyncResponse` stamps both columns after a
                // completed download, while `persistBankSyncError` preserves
                // `last_sync` (`packages/loot-core/src/server/accounts/app.ts`).
                // SimpleFIN may attach an attention warning to a complete
                // account payload, so that case still completed.
                let completedDownload = download.status == "ok"
                    || (download.status == "attention-required" && download.accountDataReceived)
                statuses.append((
                    target.id, completedDownload ? syncedAt : nil, download.status,
                    ExpectedBankSyncLink(
                        accountId: target.id,
                        externalAccountId: target.externalAccountId,
                        source: target.syncSource
                    )
                ))
            } catch {
                result.problems.append("\(target.name): \(error.localizedDescription)")
                if target.source != .financeKit {
                    statuses.append((
                        target.id, nil, "failed",
                        ExpectedBankSyncLink(
                            accountId: target.id,
                            externalAccountId: target.externalAccountId,
                            source: target.syncSource
                        )
                    ))
                }
            }
        }

        // The same two columns every other Actual client stamps, so the web
        // UI's "last synced" and status badge reflect this run. Never worth
        // failing the sync over — the transactions are already in.
        try? await syncClient.recordBankSyncStatus(statuses)

        markUnreviewed(result.importedTransactions.filter { !firstSyncAccountIds.contains($0.accountId) })
        markMatched(result.matchedTransactions.filter { !firstSyncAccountIds.contains($0.value) })
        await refreshDataOnly()
        return result
    }

    /// What an import does with downloads the budget doesn't have yet.
    private enum BankSyncStaging {
        /// Insert them, as a sync always did.
        case importAll
        /// Leave them in `stagedBankTransactions` for approval.
        case holdNew
        /// Insert them: these are staged rows the person just approved.
        case approving
    }

    private typealias BankSyncImportOutcome = (
        added: Int, updated: Int, inserted: [Transaction], rejectedConflicts: Int, staged: Int,
        matchedIds: Set<String>
    )

    /// Fold one account's download into the budget: match what we already
    /// have, insert what we don't.
    private func importBankSync(
        _ download: BankSyncDownload,
        into target: BankSyncAccount,
        existingOldestDay: Int?,
        startingDay: Int,
        prepared: SyncClient.PreparedRules,
        staging: BankSyncStaging,
        bankSyncHook: (() -> Void)?
    ) async throws -> BankSyncImportOutcome {
        guard let database, let syncClient else { throw BudgetStoreError.syncNotConfigured }

        // The provider already dropped anything older than this account's own
        // start day — one request covers every account, so it reaches back as
        // far as the hungriest of them.
        var candidates = download.candidates
        // Match Actual's synced per-account setting; an absent preference defaults to true.
        let importNotesEnabled = try await bankSyncImportNotesEnabled(for: target.id)
        if !importNotesEnabled {
            for index in candidates.indices {
                candidates[index].notes = nil
            }
        }
        // The web UI's "Investment Account" checkbox writes this synced
        // preference: the balance syncs, the bank's transactions don't.
        // Upstream reads it in `processBankSyncDownload` and passes
        // `reconcileTransactions` an empty list, so an account that already
        // has history comes out untouched. Upstream's initial sync ignores the
        // preference; here a first import lands only its opening balance, as
        // the setting asks (GH #734).
        let importTransactions = try await (database.fetchPreference(
            id: "sync-import-transactions-\(target.id)"
        ) ?? "true") == "true"
        if !importTransactions {
            candidates = []
            // Nothing can import these now, so approving them would do nothing.
            stagedBankTransactions.removeAll { $0.accountId == target.id }
        }
        // Upstream `normalizeBankSyncTransactions` reads this synced
        // per-account preference (default true) and drops anything the bank
        // hasn't booked; it imports on the sync after it posts.
        let importPending = try await (database.fetchPreference(
            id: "sync-import-pending-\(target.id)"
        ) ?? "true") == "true"
        let skippedPending = importPending ? 0 : candidates.lazy
            .filter { !$0.cleared }.reduce(0) { $0 + $1.amount }
        if !importPending {
            candidates.removeAll { !$0.cleared }
        }

        guard !candidates.isEmpty || !download.rejectedIds.isEmpty || existingOldestDay == nil else {
            return (0, 0, [], 0, 0, [])
        }
        // With imports off the opening holds today's reported balance, so it
        // is dated today, as upstream dates an opening with nothing to import
        // (`currentDay()`). `startingDay` can be the budget's first day, and an
        // opening dated there books the balance as income in a past month.
        let earliest = candidates.map(\.date).min()
            ?? (importTransactions ? startingDay : DayDate.today().yyyymmdd)
        let latest = candidates.map(\.date).max() ?? startingDay

        // Resolve payees by name without creating any: the payee pass compares
        // ids, and a name the budget doesn't have yet can't match anything.
        // The payees the inserts need are created below, once it's settled
        // which downloads are actually new.
        //
        // One async read for the whole account rather than a synchronous
        // `payee(named:)` per candidate — this runs on the main actor, and a
        // 90-day first sync is hundreds of rows. Keyed case-insensitively, the
        // same way `findOrCreatePayee` and upstream's `getPayeeByName` match,
        // so a bank that shouts "AMAZON" still resolves the budget's "Amazon".
        let payeeIdsByName = await Dictionary(
            (try? database.fetchPayees())?.map { ($0.name.lowercased(), $0.id) } ?? [],
            uniquingKeysWith: { first, _ in first }
        )
        for index in candidates.indices {
            candidates[index].payeeId = payeeIdsByName[candidates[index].payeeName.lowercased()]
        }

        let radius = BankSyncReconciler.fuzzyMatchDayRadius
        // Actual stores this as a synced per-account preference. Its default
        // is true for backwards compatibility, so an absent preference keeps
        // the existing reimport behavior — except for Wallet accounts: the
        // web UI only offers the toggle to accounts it linked, and a
        // FinanceKit link is device-local, so nothing could ever turn
        // reimports off there. A Wallet transaction id is a stable UUID, so a
        // deleted row with the same id *is* that transaction (GH #435).
        //
        // ponytail: with the default flipped, nothing in the app turns
        // reimports back on for a Wallet account — a deleted Wallet row can't
        // be recovered through sync, and unlink/relink doesn't help because
        // the tombstone keeps its financial_id and still matches by exact id.
        // Upgrade path: a per-account toggle on the Wallet setup screen that
        // writes this same preference, which this lookup already honors.
        let reimportDefault = target.source == .financeKit ? "false" : "true"
        let reimportDeleted = try await (database.fetchPreference(
            id: "sync-reimport-deleted-\(target.id)"
        ) ?? reimportDefault) == "true"
        var window = try await database.bankSyncWindow(
            accountId: target.id,
            from: DayDate(yyyymmdd: earliest)?.adding(days: -radius).yyyymmdd ?? earliest,
            to: DayDate(yyyymmdd: latest)?.adding(days: radius).yyyymmdd ?? latest,
            importedIds: Set(candidates.map(\.importedId))
        )
        if staging == .approving {
            // An approval replays only the queue, so a charge imported earlier
            // has no download here to claim its row. Left in, an identical
            // later charge would take that row instead of being inserted.
            let approvedIds = Set(candidates.map(\.importedId))
            window.removeAll { row in row.importedId.map { !approvedIds.contains($0) } ?? false }
        }

        var plan = BankSyncReconciler.plan(
            candidates: candidates,
            existing: window,
            reimportDeleted: reimportDeleted
        )
        let staged = settleStagedBankTransactions(
            plan: &plan, download: download, candidates: candidates,
            target: target, startingDay: startingDay,
            // An account's first download is its history and sets its opening
            // balance from what it inserts, so it is never held back.
            staging: staging == .holdNew && existingOldestDay == nil ? .importAll : staging
        )

        let expectedLink = ExpectedBankSyncLink(
            accountId: target.id,
            externalAccountId: target.externalAccountId,
            source: target.syncSource
        )
        // Oldest first: sort_order is stamped at insert, so inserting in date
        // order leaves the newest transaction at the top of the account.
        var preparedInserts: [PreparedBankSyncInsert] = []
        var pendingPayeesByName: [String: Payee] = [:]
        for candidate in plan.inserts.sorted(by: { $0.date < $1.date }) {
            let transaction = Transaction(
                id: UUID().uuidString,
                accountId: target.id,
                date: candidate.date,
                amount: candidate.amount,
                payeeId: candidate.payeeId,
                payeeName: candidate.payeeName,
                categoryId: nil,
                categoryName: nil,
                notes: candidate.notes,
                cleared: candidate.cleared,
                reconciled: false,
                transferId: nil,
                isParent: false,
                parentId: nil,
                tombstone: false,
                sortOrder: nil, // Set to Date.now() during insert
                importedPayee: candidate.payeeName,
                financialId: candidate.importedId
            )
            let maxOccurrences = target.source == .financeKit
                ? 1
                : candidates.count { $0 == candidate }
            if let result = try await syncClient.prepareBankSyncTransaction(
                transaction,
                prepared: prepared,
                pendingPayeesByName: pendingPayeesByName
            ) {
                pendingPayeesByName = result.pendingPayeesByName
                preparedInserts.append(PreparedBankSyncInsert(
                    transaction: result.transaction,
                    messages: result.messages,
                    pendingPayees: result.pendingPayees,
                    maxLiveFinancialIdOccurrences: maxOccurrences
                ))
            }
        }

        var expectedMaterializedInserts: [PreparedBankSyncInsert] = []
        var expectedOccurrences: [String: Int] = [:]
        for prepared in preparedInserts {
            guard let financialId = prepared.transaction.financialId else {
                expectedMaterializedInserts.append(prepared)
                continue
            }
            let key = "\(prepared.transaction.accountId)|\(financialId)"
            let occurrence = expectedOccurrences[key, default: 0]
            guard occurrence < prepared.maxLiveFinancialIdOccurrences else { continue }
            expectedOccurrences[key] = occurrence + 1
            expectedMaterializedInserts.append(prepared)
        }
        let preparedIds = Set(expectedMaterializedInserts.map(\.transaction.id))
        var openingInsert: BankSyncOpeningInsert?
        if existingOldestDay == nil,
           let balance = download.currentBalanceCents {
            // The reported balance still includes skipped pending charges;
            // leave them out so they aren't counted twice once they post.
            let openingAmount = balance - skippedPending - expectedMaterializedInserts
                .filter { $0.transaction.accountId == target.id }
                .reduce(0) { $0 + $1.transaction.amount }
            if openingAmount != 0 {
                let payee = try await database.fetchPayees().first {
                    $0.name.caseInsensitiveCompare("Starting Balance") == .orderedSame
                } ?? Payee(id: UUID().uuidString.lowercased(), name: "Starting Balance", transferAccountId: nil)
                let category = target.offBudget ? nil : startingBalanceCategory()
                let transaction = Transaction(
                    id: UUID().uuidString,
                    accountId: target.id,
                    date: earliest,
                    amount: openingAmount,
                    payeeId: payee.id,
                    payeeName: payee.name,
                    categoryId: category?.id,
                    categoryName: category?.name,
                    notes: nil,
                    cleared: true,
                    reconciled: false,
                    transferId: nil,
                    isParent: false,
                    parentId: nil,
                    tombstone: false,
                    sortOrder: nil,
                    importedPayee: nil,
                    startingBalanceFlag: true
                )
                openingInsert = try await syncClient.prepareBankSyncOpeningInsert(
                    transaction, payee: payee, expectedInsertedIds: preparedIds
                )
            }
        }

        var openingUpdate: BankSyncOpeningUpdate?
        if let existingOldestDay,
           let openingId = try await database.startingBalanceTransactionId(accountId: target.id),
           var opening = try await database.fetchTransaction(id: openingId) {
            let carried = expectedMaterializedInserts
                .filter { $0.transaction.accountId == target.id && $0.transaction.date < existingOldestDay }
                .reduce(0) { $0 + $1.transaction.amount }
            if carried != 0 {
                let expectedAmount = opening.amount
                opening.amount -= carried
                openingUpdate = try await syncClient.prepareBankSyncOpeningUpdate(
                    opening, expectedAmount: expectedAmount, expectedInsertedIds: preparedIds
                )
            }
        }

        bankSyncHook?()
        let materialized = try await syncClient.materializeBankSync(
            updates: plan.updates,
            inserts: preparedInserts,
            openingInsert: openingInsert,
            openingUpdate: openingUpdate,
            expectedLink: expectedLink,
            preparedRulesFingerprint: prepared.fingerprint
        )
        // A charge the provider later rejects (a voided hold) never moved money,
        // but its pending row would otherwise stay forever. Remove it while it
        // is still pending and unreconciled, so nothing the person confirmed
        // is touched. Read after the writes above: a reissued charge may have
        // just claimed the row, and then it no longer carries the rejected id.
        // An empty date range (0...0) makes this an id-only lookup.
        let rejectedRows = download.rejectedIds.isEmpty ? [] : try await database.bankSyncWindow(
            accountId: target.id, from: 0, to: 0, importedIds: download.rejectedIds
        )
        var voided: [Transaction] = []
        for row in rejectedRows where !row.tombstone && !row.cleared && !row.reconciled {
            if let transaction = try await database.fetchTransaction(id: row.id) {
                voided.append(transaction)
            }
        }
        if !voided.isEmpty {
            await performDeleteTransactions(voided)
        }

        let added = materialized.inserted.count + (openingInsert == nil ? 0 : 1)
        return (
            added, materialized.updatedIds.count, materialized.inserted, plan.rejectedConflicts, staged,
            materialized.updatedIds
        )
    }

    /// Bring the approval queue in line with one account's download, and take
    /// out of `plan` whatever isn't to be inserted now. Returns how many
    /// transactions this left newly waiting.
    private func settleStagedBankTransactions(
        plan: inout BankSyncPlan,
        download: BankSyncDownload,
        candidates: [BankSyncCandidate],
        target: BankSyncAccount,
        startingDay: Int,
        staging: BankSyncStaging
    ) -> Int {
        // Turned down once is turned down for good, whatever the setting is now.
        let rejected = rejectedBankImportIds[target.id] ?? []
        plan.inserts.removeAll { rejected.contains($0.importedId) }
        let newIds = Set(plan.inserts.map(\.importedId))
        let downloadedIds = Set(candidates.map(\.importedId))
        // A complete download lists everything the bank still has from
        // `startingDay` on; an approval replays the queue, not the bank.
        let complete = staging != .approving && download.status == "ok" && download.accountDataReceived
        let sentIds = Set(download.candidates.map(\.importedId))

        var queue = stagedBankTransactions
        let waitingBefore = Set(queue.filter { $0.accountId == target.id }.map(\.importedId))
        // Gone from the queue: what the bank voided, what has since matched a
        // transaction the budget has, what is being inserted right now, and
        // what the bank stopped sending inside the stretch it covers. That
        // last is most often a pending charge that posted under a new id;
        // kept, approving both copies would import the charge twice.
        queue.removeAll {
            $0.accountId == target.id && (
                download.rejectedIds.contains($0.importedId)
                    || (downloadedIds.contains($0.importedId) && !newIds.contains($0.importedId))
                    || (staging != .holdNew && newIds.contains($0.importedId))
                    || (complete && $0.date > startingDay && !sentIds.contains($0.importedId))
            )
        }
        var newlyWaiting = 0
        if staging == .holdNew {
            // The latest copy wins: a pending charge may have posted, or
            // settled for a different amount, since it was first held.
            queue.removeAll { $0.accountId == target.id && newIds.contains($0.importedId) }
            for importedId in newIds.sorted() {
                let copies = plan.inserts.filter { $0.importedId == importedId }
                queue.append(StagedBankTransaction(
                    accountId: target.id, candidate: copies[0], occurrences: copies.count
                ))
            }
            newlyWaiting = newIds.subtracting(waitingBefore).count
            plan.inserts = []
        }
        stagedBankTransactions = queue.sorted { ($0.date, $0.id) > ($1.date, $1.id) }

        // ponytail: a rejected id is remembered until the bank stops sending
        // it, read off complete downloads only. A feed that drops a row and
        // later brings it back would offer it again.
        if complete, !rejected.isEmpty {
            let stillSent = rejected.intersection(download.candidates.map(\.importedId))
            rejectedBankImportIds[target.id] = stillSent.isEmpty ? nil : stillSent
        }
        return newlyWaiting
    }

    /// Import staged transactions the person approved, through the same
    /// matching and rules as a sync: one entered by hand in the meantime is
    /// matched, not duplicated.
    func approveStagedBankTransactions(_ items: [StagedBankTransaction]) async throws {
        // The same guards a sync takes, and for the same reasons; first, as
        // there, since a switch may have closed the database already.
        // Mid-switch the rows stay queued in their budget, without the alert
        // a thrown error would show over Review.
        guard !bankSyncSetupFailed else { throw BudgetStoreError.syncNotConfigured }
        guard !isBankSyncing, isOpenBudgetLoaded else { return }
        guard let database, let syncClient else { throw BudgetStoreError.syncNotConfigured }
        let byAccount = Dictionary(grouping: items, by: \.accountId)
        bankSyncingAccountIds = Set(byAccount.keys)
        defer { bankSyncingAccountIds = [] }

        var firstError: (any Error)?
        for (accountId, staged) in byAccount {
            do {
                guard let target = bankSyncAccount(forAccountId: accountId) else {
                    throw BudgetStoreError.bankSyncAccountNotLinked
                }
                let download = BankSyncDownload(
                    candidates: staged.flatMap { Array(repeating: $0.candidate, count: $0.occurrences) },
                    accountDataReceived: true
                )
                let oldest = try await database.oldestTransactionDate(accountId: accountId)
                let startingDay = staged.map(\.date).min() ?? DayDate.today().yyyymmdd
                do {
                    _ = try await importBankSync(
                        download, into: target, existingOldestDay: oldest, startingDay: startingDay,
                        prepared: syncClient.prepareRules(), staging: .approving, bankSyncHook: nil
                    )
                } catch let error as BankSyncDatabaseError where error == .bankSyncRulesChanged {
                    _ = try await importBankSync(
                        download, into: target, existingOldestDay: oldest, startingDay: startingDay,
                        prepared: syncClient.prepareRules(), staging: .approving, bankSyncHook: nil
                    )
                }
            } catch {
                // The import writes in one transaction, so a failure left these
                // out of the budget. The queue dropped them before the write.
                let waiting = Set(stagedBankTransactions.map(\.id))
                stagedBankTransactions = (stagedBankTransactions + staged.filter { !waiting.contains($0.id) })
                    .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
                firstError = firstError ?? error
            }
        }
        await refreshDataOnly()
        if let firstError {
            throw firstError
        }
    }

    /// Drop staged transactions and remember them, so the next download
    /// doesn't bring them back.
    func rejectStagedBankTransactions(_ items: [StagedBankTransaction]) {
        guard !items.isEmpty else { return }
        var rejected = rejectedBankImportIds
        for item in items {
            rejected[item.accountId, default: []].insert(item.importedId)
        }
        rejectedBankImportIds = rejected
        let ids = Set(items.map(\.id))
        stagedBankTransactions.removeAll { ids.contains($0.id) }
    }

    /// Keep a backfill balance-neutral. Without this the account drifts from
    /// the bank by the sum of everything the backfill reached, permanently —
    /// the opening balance was already standing in for those rows.
    ///
    /// Only an opening balance can have absorbed them, so an account without
    /// one is left alone: there, the older rows are money nothing ever counted
    /// and the balance is right to move. Nor does the opening's date change —
    /// it carries income for an on-budget account, and moving it would rewrite
    /// a past budget month to tidy up a running balance.
    /// Create a paired transfer between two accounts. Writes both legs with linked
    /// `transferId`s and uses the existing transfer payee for each side.
    /// - Parameters:
    ///   - fromAccountId: account the money leaves (negative leg)
    ///   - toAccountId: account the money arrives in (positive leg)
    ///   - amountCents: positive cents amount
    ///   - date: YYYYMMDD
    ///   - notes: shared notes (applied to both legs)
    ///   - cleared: applied to both legs
    /// `categoryId` is applied to whichever leg may carry one — Actual allows
    /// a category only on an on-budget leg whose partner account is
    /// off-budget, the same rule `updateTransfer` enforces — and dropped
    /// otherwise. That is the shape a loan payment takes: budgeted money
    /// leaving a checking account for an off-budget loan.
    func createTransfer(
        fromAccountId: String,
        toAccountId: String,
        amountCents: Int,
        date: Int,
        notes: String?,
        cleared: Bool,
        categoryId: String? = nil,
        openedLegIsSource: Bool = true,
        sourceId: String? = nil,
        financialId: String? = nil
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        let (fromTransferPayee, toTransferPayee) = try transferPayees(
            fromAccountId: fromAccountId,
            toAccountId: toAccountId,
            amountCents: amountCents
        )

        let sourceId = sourceId ?? UUID().uuidString
        let targetId = UUID().uuidString

        let offBudgetIds = offBudgetAccountIds
        func categorizable(_ accountId: String, partner: String) -> String? {
            Self.transferLegTakesCategory(leg: accountId, partner: partner, offBudgetAccountIds: offBudgetIds)
                ? categoryId : nil
        }

        // A one-off receipt belongs to the row the user entered, as in updateTransfer.
        let partnerNotes = PurchaseNote(notes ?? "").copyingText(to: nil)
        var source = Transaction(
            id: sourceId,
            accountId: fromAccountId,
            date: date,
            amount: -amountCents,
            payeeId: toTransferPayee.id,
            payeeName: toTransferPayee.name,
            categoryId: categorizable(fromAccountId, partner: toAccountId),
            categoryName: nil,
            notes: openedLegIsSource ? notes : partnerNotes,
            cleared: cleared,
            reconciled: false,
            transferId: targetId,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )
        source.financialId = financialId

        let target = Transaction(
            id: targetId,
            accountId: toAccountId,
            date: date,
            amount: amountCents,
            payeeId: fromTransferPayee.id,
            payeeName: fromTransferPayee.name,
            categoryId: categorizable(toAccountId, partner: fromAccountId),
            categoryName: nil,
            notes: openedLegIsSource ? partnerNotes : notes,
            cleared: cleared,
            reconciled: false,
            transferId: sourceId,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )

        try await syncClient.createTransfer(source: source, target: target)
        await publishTransactionsImmediately([sourceId, targetId])
        await refreshDataOnly()
    }

    /// Everything that can refuse a `createTransfer`, checked without writing
    /// anything — so a caller posting other rows alongside one
    /// (`recordLoanPayment`) can fail before the first of them lands.
    func transferPayees(
        fromAccountId: String,
        toAccountId: String,
        amountCents: Int
    ) throws -> (from: Payee, to: Payee) {
        guard syncClient != nil else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard fromAccountId != toAccountId else {
            throw BudgetStoreError.transferAccountsMatch
        }
        guard amountCents > 0 else {
            throw BudgetStoreError.transferAmountNotPositive
        }
        guard let from = transferPayee(forAccountId: fromAccountId),
              let to = transferPayee(forAccountId: toAccountId) else {
            throw BudgetStoreError.transferPayeeMissing
        }
        return (from, to)
    }

    func transferPayee(forAccountId accountId: String) -> Payee? {
        payees.first { $0.transferAccountId == accountId && !$0.tombstone }
    }

    /// Ids of the off-budget accounts, for the category rules shared by the
    /// transaction rows, the sync notification and transfer saves.
    var offBudgetAccountIds: Set<String> {
        Set(accounts.filter(\.offBudget).map(\.id))
    }

    /// Actual's rule: a transfer leg carries a category only when its account
    /// is on-budget and its partner's is off-budget — money entering or
    /// leaving the budget. Two on-budget (or two off-budget) accounts never
    /// do (`clearCategory` in loot-core's transfer.ts). A missing account
    /// (partner not picked yet) takes none.
    nonisolated static func transferLegTakesCategory(
        leg: String?,
        partner: String?,
        offBudgetAccountIds: Set<String>
    ) -> Bool {
        guard let leg, let partner else { return false }
        return !offBudgetAccountIds.contains(leg) && offBudgetAccountIds.contains(partner)
    }

    /// Link two existing opposite ledger entries as a transfer. This keeps both
    /// transaction ids, creates no rows, and requires confirmation for reconciled
    /// entries without changing their reconciled state.
    @discardableResult
    func makeTransfer(
        _ first: Transaction,
        _ second: Transaction,
        confirmedReconciled: Bool = false
    ) async -> Bool {
        guard let syncClient, let database else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return false
        }
        do {
            // Selection values can predate a sync or another local edit.
            guard let first = try await database.fetchTransaction(id: first.id),
                  let second = try await database.fetchTransaction(id: second.id),
                  TransactionBulkEdit.canMakeTransfer(first, second) else {
                self.error = BudgetStoreError.invalidTransferSelection.localizedDescription
                await refreshDataOnly()
                return false
            }
            guard confirmedReconciled || !TransactionBulkEdit.requiresReconciledConfirmation([first, second]) else {
                self.error = BudgetStoreError.reconciledTransferNeedsConfirmation.localizedDescription
                await refreshDataOnly()
                return false
            }
            guard let firstTransferPayee = transferPayee(forAccountId: first.accountId),
                  let secondTransferPayee = transferPayee(forAccountId: second.accountId) else {
                self.error = BudgetStoreError.transferPayeeMissing.localizedDescription
                return false
            }

            let offBudgetIds = offBudgetAccountIds
            // Linking existing entries follows Actual's batch action: clear both
            // categories for accounts with the same budget status, but preserve
            // both when one account is on-budget and the other is off-budget.
            let accountsShareBudgetStatus =
                offBudgetIds.contains(first.accountId) == offBudgetIds.contains(second.accountId)

            var updatedFirst = first
            updatedFirst.payeeId = secondTransferPayee.id
            updatedFirst.transferId = second.id

            var updatedSecond = second
            updatedSecond.payeeId = firstTransferPayee.id
            updatedSecond.transferId = first.id

            if accountsShareBudgetStatus {
                updatedFirst.categoryId = nil
                updatedFirst.categoryName = nil
                updatedSecond.categoryId = nil
                updatedSecond.categoryName = nil
            }

            // One SyncClient write keeps both reciprocal links in the same SQLite transaction.
            let updates = [
                (transaction: updatedFirst,
                 changedFields: Self.changedFields(original: first, updated: updatedFirst)),
                (transaction: updatedSecond,
                 changedFields: Self.changedFields(original: second, updated: updatedSecond)),
            ]
            try await withImpactCue(for: [first, second]) {
                try await syncClient.updateTransactions(updates)
                await refreshDataOnly()
            }
            return true
        } catch {
            self.error = error.localizedDescription
            await refreshDataOnly()
            return false
        }
    }

    /// Re-save an existing transfer: both legs take the new accounts, amount,
    /// date, notes and cleared state, with payees remapped to the (possibly
    /// re-targeted) accounts' transfer payees. `original` is whichever leg the
    /// user opened, on the source side when `openedLegIsSource`; its partner
    /// is fetched through `transferId`. A category survives only on an
    /// on-budget leg whose partner account is off-budget
    /// (Actual's rule — money leaving the budget still needs a category);
    /// every other configuration clears it.
    func updateTransfer(
        original: Transaction,
        fromAccountId: String,
        toAccountId: String,
        openedLegIsSource: Bool,
        amountCents: Int,
        date: Int,
        notes: String?,
        cleared: Bool,
        categoryId: String?
    ) async throws {
        guard let syncClient, let database else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard fromAccountId != toAccountId else {
            throw BudgetStoreError.transferAccountsMatch
        }
        guard amountCents > 0 else {
            throw BudgetStoreError.transferAmountNotPositive
        }
        guard let partnerId = original.transferId,
              let partner = try await database.fetchTransaction(id: partnerId) else {
            throw BudgetStoreError.transferPartnerMissing
        }
        let fromTransferPayee = transferPayee(forAccountId: fromAccountId)
        let toTransferPayee = transferPayee(forAccountId: toAccountId)
        guard let fromTransferPayee, let toTransferPayee else {
            throw BudgetStoreError.transferPayeeMissing
        }

        let offBudgetIds = offBudgetAccountIds
        // The edited leg takes the form's category, the partner keeps its own —
        // then both are cleared unless that leg is the categorizable side.
        func resolvedCategory(for leg: Transaction, accountId: String,
                              otherAccountId: String) -> String? {
            guard Self.transferLegTakesCategory(
                leg: accountId, partner: otherAccountId, offBudgetAccountIds: offBudgetIds
            ) else { return nil }
            return leg.id == original.id ? categoryId : leg.categoryId
        }

        // The form says which side the opened row is on, so a reversal flips
        // the amounts in place as Actual's updateTransfer does (GH #844).
        let (sourceLeg, targetLeg) = openedLegIsSource
            ? (original, partner) : (partner, original)

        let partnerNotes = PurchaseNote(notes ?? "").copyingText(to: partner.notes)
        var source = sourceLeg
        source.accountId = fromAccountId
        source.amount = -amountCents
        source.payeeId = toTransferPayee.id
        source.categoryId = resolvedCategory(for: sourceLeg, accountId: fromAccountId,
                                             otherAccountId: toAccountId)
        source.date = date
        source.notes = openedLegIsSource ? notes : partnerNotes
        source.cleared = cleared

        var target = targetLeg
        target.accountId = toAccountId
        target.amount = amountCents
        target.payeeId = fromTransferPayee.id
        target.categoryId = resolvedCategory(for: targetLeg, accountId: toAccountId,
                                             otherAccountId: fromAccountId)
        target.date = date
        target.notes = openedLegIsSource ? partnerNotes : notes
        target.cleared = cleared

        // One write for both legs: another device must never sync half a
        // reversal or a transfer whose amounts disagree.
        let updates = [(source, sourceLeg), (target, targetLeg)]
            .map { (transaction: $0.0, changedFields: Self.changedFields(original: $0.1, updated: $0.0)) }
            .filter { !$0.changedFields.isEmpty }
        try await syncClient.updateTransactions(updates)
        await refreshDataOnly()
    }

    /// Update an existing transaction (optimistic local-first)
    func updateTransaction(_ updated: Transaction, original: Transaction) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        let changedFields = Self.changedFields(original: original, updated: updated)
        try await syncClient.updateTransaction(updated, changedFields: changedFields)
        await refreshDataOnly()
    }

    /// Update several transaction rows as one sync write: one SQLite write,
    /// clock save and reload for the whole set instead of one per row.
    ///
    /// Batches by distinct changed-field set rather than sending one union of
    /// fields for every row: a row whose amount didn't change must not have
    /// `amount` rewritten just because another row in the same batch changed
    /// its amount — that would stamp a fresh HLC timestamp on an unchanged
    /// value and could clobber a concurrent edit from another device.
    private func updateTransactions(
        _ transactions: [Transaction],
        originals: [Transaction]
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        var batches: [Set<String>: [Transaction]] = [:]
        for (updated, original) in zip(transactions, originals) {
            let fields = Self.changedFields(original: original, updated: updated)
            guard !fields.isEmpty else { continue }
            batches[fields, default: []].append(updated)
        }
        guard !batches.isEmpty else { return }

        for (fields, rows) in batches {
            try await syncClient.updateTransactions(rows, changedFields: fields)
        }
        await refreshDataOnly()
    }

    /// Publish rows that have just been committed before the normal refresh.
    /// History observes `transactions`, so this keeps every creation shape
    /// consistent without changing the database's authoritative read path.
    private func publishTransactionsImmediately(_ ids: [String]) async {
        guard let database else { return }
        for id in ids {
            guard let saved = try? await database.fetchTransaction(id: id) else { continue }
            transactions.removeAll { $0.id == saved.id }
            transactions.append(saved)
        }
    }

    /// Children share their parent's account, date and cleared state; keep
    /// them aligned after a parent edit (mirrors desktop split behavior —
    /// reports read the children, so a stale child date would misfile them).
    /// A payee change follows Actual's rule: children whose payee matched
    /// the parent's old payee follow it; per-line overrides keep theirs.
    private func cascadeSharedFieldsToChildren(
        of parent: Transaction,
        originalPayeeId: String?
    ) async throws {
        guard let database else { return }
        let children = try await database.fetchChildTransactions(parentId: parent.id)
        let updated = children.map { child in
            var updated = child
            updated.accountId = parent.accountId
            updated.date = parent.date
            updated.cleared = parent.cleared
            if child.payeeId == originalPayeeId {
                updated.payeeId = parent.payeeId
            }
            return updated
        }
        try await updateTransactions(updated, originals: children)
    }

    /// Split children of a parent, for the edit sheet's editable split lines.
    /// Failures collapse to an empty list — the sheet then behaves like the
    /// old read-only form (amount/category protected by the standard path).
    func fetchSplitChildren(parentId: String) async -> [Transaction] {
        guard let database else { return [] }
        return await (try? database.fetchChildTransactions(parentId: parentId)) ?? []
    }

    /// Every live transaction, for History: `transactions` holds only the
    /// newest page. `remoteChangesAfter` also reports the rows other devices
    /// wrote since that messages_crdt id.
    func fetchAllLiveTransactions(
        remoteChangesAfter watermark: Int64? = nil
    ) async throws -> BudgetDatabase.LiveTransactionSnapshot {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        return try await database.fetchAllLiveTransactions(
            remoteChangesAfter: watermark,
            localNode: syncClient?.nodeId
        )
    }

    /// Soft-delete a transaction by setting its tombstone flag (CRDT-compatible).
    /// Failures surface through the published `error` string.
    func deleteTransaction(_ transaction: Transaction) async {
        await deleteTransactions([transaction])
    }

    /// Bulk soft-delete a list of transactions in one batch write — one
    /// merkle/clock save and one sync for the whole selection, like
    /// `lockClearedTransactions`.
    func deleteTransactions(_ transactions: [Transaction]) async {
        let transactions = skippingSplitChildren(transactions)
        guard !transactions.isEmpty else { return }
        await withImpactCue(for: transactions) {
            await performDeleteTransactions(transactions)
        }
    }

    private func performDeleteTransactions(_ transactions: [Transaction]) async {
        guard let syncClient else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return
        }
        var deleted: [Transaction] = []
        var unlinked: [Transaction] = []
        for tx in transactions {
            // Deleting a split deletes its children too — orphaned children
            // would be invisible in the list but still feed reports.
            if tx.isParent, let database {
                do {
                    for child in try await database.fetchChildTransactions(parentId: tx.id) {
                        var deletedChild = child
                        deletedChild.tombstone = true
                        deleted.append(deletedChild)
                        if let partnerId = child.transferId,
                           var partner = try await database.fetchTransaction(id: partnerId) {
                            partner.tombstone = true
                            deleted.append(partner)
                        }
                    }
                } catch {
                    // Skip the parent when its children couldn't be read —
                    // tombstoning it anyway would orphan them.
                    self.error = String(format: String(localized: "Failed to delete transaction: %@"), error.localizedDescription)
                    continue
                }
            }
            // A transfer takes its other leg with it, as upstream's
            // transfer.ts removeTransfer does. A split-child leg is unlinked
            // instead: deleting it would break its split, and leaving the link
            // would make the split's next save fail with transferPartnerMissing.
            if !tx.isParent, let partnerId = tx.transferId, let database {
                do {
                    if var partner = try await database.fetchTransaction(id: partnerId) {
                        partner.tombstone = true
                        deleted.append(partner)
                    } else if var child = try await database.fetchSplitChild(id: partnerId) {
                        child.transferId = nil
                        child.payeeId = nil
                        child.payeeName = nil
                        unlinked.append(child)
                    }
                } catch {
                    self.error = String(format: String(localized: "Failed to delete transaction: %@"), error.localizedDescription)
                    continue
                }
            }
            var copy = tx
            copy.tombstone = true
            deleted.append(copy)
        }
        // Selecting both legs of a transfer reaches each row twice. Deletes
        // come first, so a child that is also deleted is not just unlinked.
        var seen = Set<String>()
        let updates = deleted.filter { seen.insert($0.id).inserted }.map { ($0, Set(["tombstone"])) }
            + unlinked.filter { seen.insert($0.id).inserted }.map { ($0, Set(["transferred_id", "description"])) }
        do {
            try await syncClient.updateTransactions(updates)
        } catch {
            self.error = String(format: String(localized: "Failed to delete transaction: %@"), error.localizedDescription)
        }
        await refreshDataOnly()
    }

    /// Duplicate a transaction (and its split children if parent, or paired transfer if transfer).
    func duplicateTransaction(_ transaction: Transaction) async {
        await duplicateTransactions([transaction])
    }

    /// Duplicate multiple transactions.
    func duplicateTransactions(_ transactions: [Transaction]) async {
        let transactions = skippingSplitChildren(transactions)
        guard !transactions.isEmpty else { return }
        await withImpactCue(for: transactions) {
            await performDuplicateTransactions(transactions)
        }
    }

    private func performDuplicateTransactions(_ transactions: [Transaction]) async {
        guard syncClient != nil else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return
        }
        let baseSortOrder = Date().timeIntervalSince1970 * 1000
        var handledTransferIds = Set<String>()
        for (index, tx) in transactions.enumerated() {
            // The partner leg may already have been copied as part of its
            // pair — test this first: a half-linked leg (upstream files can
            // contain them) carries no transferId of its own.
            if handledTransferIds.contains(tx.id) {
                continue
            }
            if let transferId = tx.transferId, !transferId.isEmpty {
                handledTransferIds.insert(transferId)
            }
            do {
                try await duplicateSingleTransaction(tx, sortOrder: baseSortOrder + Double(index))
            } catch {
                self.error = String(format: String(localized: "Failed to duplicate transaction: %@"), error.localizedDescription)
            }
        }
        await refreshDataOnly()
    }

    private func makeDuplicateTransaction(
        from source: Transaction,
        id: String = UUID().uuidString,
        sortOrder: Double
    ) -> Transaction {
        Transaction(
            id: id,
            accountId: source.accountId,
            date: source.date,
            amount: source.amount,
            payeeId: source.payeeId,
            payeeName: source.payeeName,
            categoryId: source.categoryId,
            categoryName: source.categoryName,
            // A one-off receipt stays on the row the order was recorded on.
            notes: PurchaseNote(source.notes ?? "").copyingText(to: nil),
            cleared: false,
            reconciled: false,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: sortOrder,
            importedPayee: source.importedPayee,
            schedule: nil
        )
    }

    private func duplicateSingleTransaction(
        _ transaction: Transaction,
        sortOrder: Double
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        // Handle transfers: duplicate both legs. A missing partner falls
        // through to the standard branch (the copy can't keep the transfer
        // link); a read error must surface, not silently degrade the copy.
        if let transferId = transaction.transferId, !transferId.isEmpty, let database, let partner = try await database.fetchTransaction(id: transferId) {
            let newSourceId = UUID().uuidString
            let newTargetId = UUID().uuidString

            var newSource = makeDuplicateTransaction(from: transaction, id: newSourceId, sortOrder: sortOrder)
            newSource.transferId = newTargetId

            var newTarget = makeDuplicateTransaction(from: partner, id: newTargetId, sortOrder: sortOrder)
            newTarget.transferId = newSourceId

            try await syncClient.createTransfer(source: newSource, target: newTarget)
            return
        }

        // Handle split parent
        if transaction.isParent, let database {
            let newParentId = UUID().uuidString
            let children = try await database.fetchChildTransactions(parentId: transaction.id)
            let newChildren = children.enumerated().map { index, child in
                // Fractional offsets keep children just below their parent
                // without landing on the integer slots bulk duplication hands
                // to its other items.
                var newChild = makeDuplicateTransaction(from: child, sortOrder: sortOrder - Double(index + 1) * 0.001)
                newChild.parentId = newParentId
                // A transfer-leg child loses its partner in the copy, so it
                // can't keep the transfer payee either (same as the standard
                // branch below).
                if child.transferAcct != nil {
                    newChild.payeeId = nil
                    newChild.payeeName = nil
                }
                return newChild
            }
            var newParent = makeDuplicateTransaction(from: transaction, id: newParentId, sortOrder: sortOrder)
            newParent.isParent = true
            try await syncClient.createSplit(parent: newParent, children: newChildren)
            return
        }

        // Standard transaction: a row with a transfer payee but no partner leg
        // can't keep that payee on the copy. transferAcct comes through
        // payee_mapping, so it survives payee merges.
        var newTx = makeDuplicateTransaction(from: transaction, sortOrder: sortOrder)
        if transaction.transferAcct != nil {
            newTx.payeeId = nil
            newTx.payeeName = nil
        }
        // Rules are skipped, same as createTransfer/createSplit — every field
        // of the copy comes from the source row.
        try await syncClient.createTransaction(newTx, applyRules: false)
    }

    /// Bulk update the cleared status of transactions in one batch write.
    /// Reconciled rows are locked. Split children resolve to their parent so
    /// changing one child keeps the parent and its other editable children in
    /// sync, all in the same merkle/clock save.
    func setClearedStatus(transactions: [Transaction], cleared: Bool) async {
        guard let syncClient else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return
        }

        var roots: [Transaction] = []
        var rootIds = Set<String>()
        var splitParentIds = Set<String>()
        var lockedIds = Set<String>()

        for tx in transactions {
            guard !tx.reconciled else {
                if tx.cleared != cleared {
                    lockedIds.insert(tx.id)
                }
                continue
            }

            if let parentId = tx.parentId {
                guard let database else {
                    self.error = BudgetStoreError.syncNotConfigured.localizedDescription
                    continue
                }
                do {
                    guard let parent = try await database.fetchTransaction(id: parentId) else {
                        continue
                    }
                    guard !parent.reconciled else {
                        if tx.cleared != cleared || parent.cleared != cleared {
                            lockedIds.insert(parent.id)
                        }
                        continue
                    }
                    splitParentIds.insert(parent.id)
                    if rootIds.insert(parent.id).inserted {
                        roots.append(parent)
                    }
                } catch {
                    self.error = String(format: String(localized: "Failed to update cleared status: %@"), error.localizedDescription)
                }
            } else if rootIds.insert(tx.id).inserted {
                roots.append(tx)
            }
        }

        var updated: [Transaction] = []
        for tx in roots {
            let updatesParent = tx.cleared != cleared
            let updatesChildren = tx.isParent && (updatesParent || splitParentIds.contains(tx.id))
            guard updatesParent || updatesChildren else { continue }

            var batch: [Transaction] = []
            if updatesParent {
                var copy = tx
                copy.cleared = cleared
                batch.append(copy)
            }
            if updatesChildren {
                guard let database else {
                    self.error = BudgetStoreError.syncNotConfigured.localizedDescription
                    continue
                }
                do {
                    // Reconciled children stay locked even when their parent
                    // or a sibling was the selected row.
                    for child in try await database.fetchChildTransactions(parentId: tx.id)
                        where !child.reconciled && child.cleared != cleared {
                        var childCopy = child
                        childCopy.cleared = cleared
                        batch.append(childCopy)
                    }
                } catch {
                    // Skip the whole split when its children can't be read.
                    self.error = String(format: String(localized: "Failed to update cleared status: %@"), error.localizedDescription)
                    continue
                }
            }
            updated.append(contentsOf: batch)
        }

        if !lockedIds.isEmpty {
            self.error = Self.lockedReconciledMessage(count: lockedIds.count)
        }
        guard !updated.isEmpty else { return }
        do {
            try await syncClient.updateTransactions(updated, changedFields: ["cleared"])
        } catch {
            self.error = String(format: String(localized: "Failed to update cleared status: %@"), error.localizedDescription)
        }
        await refreshDataOnly()
    }

    /// Set (or clear, with nil) the category of several transactions as one
    /// sync write. Reconciled rows stay locked, as do split parents and
    /// transfers whose legs don't take a category; skipped rows are reported
    /// through `error`.
    func setCategory(_ categoryId: String?, for transactions: [Transaction]) async {
        guard let syncClient else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return
        }
        let name = categoryGroups.flatMap(\.categories).first { $0.id == categoryId }?.name
        let offBudgetIds = offBudgetAccountIds
        var originals: [Transaction] = []
        var updated: [Transaction] = []
        var locked = 0
        var unsupported = 0
        for tx in transactions where tx.categoryId != categoryId {
            if tx.reconciled {
                locked += 1
            } else if tx.isParent ||
                ((tx.transferId != nil || tx.transferAcct != nil)
                    && !Self.transferLegTakesCategory(
                        leg: tx.accountId,
                        partner: tx.transferAcct,
                        offBudgetAccountIds: offBudgetIds
                    )) {
                unsupported += 1
            } else {
                originals.append(tx)
                var copy = tx
                copy.categoryId = categoryId
                copy.categoryName = name
                updated.append(copy)
            }
        }
        reportSkipped(locked: locked, unsupported: unsupported)
        guard !updated.isEmpty else { return }
        await withImpactCue(for: originals + updated) {
            do {
                try await syncClient.updateTransactions(updated, changedFields: ["category"])
            } catch {
                self.error = String(format: String(localized: "Failed to categorize transaction: %@"), error.localizedDescription)
            }
            await refreshDataOnly()
        }
    }

    /// Add a `#tag` to the note of several transactions as one sync write,
    /// leaving rows that already carry it alone. Reconciled rows stay locked
    /// and are reported through `error`.
    func addTag(_ tag: String, to transactions: [Transaction]) async {
        guard let syncClient else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return
        }
        guard Tag.isValidTagName(tag) else { return }
        var updated: [Transaction] = []
        var locked = 0
        for tx in transactions {
            guard let notes = TransactionBulkEdit.notes(adding: tag, to: tx.notes) else { continue }
            if tx.reconciled {
                locked += 1
            } else {
                var copy = tx
                copy.notes = notes
                updated.append(copy)
            }
        }
        reportSkipped(locked: locked, unsupported: 0)
        guard !updated.isEmpty else { return }
        do {
            try await syncClient.updateTransactions(updated, changedFields: ["notes"])
        } catch {
            self.error = String(format: String(localized: "Failed to add tag: %@"), error.localizedDescription)
        }
        await refreshDataOnly()
    }

    /// Merge two matching transactions, preserving a transfer's paired leg
    /// when one is present and merging both sides when both are transfers.
    /// All row changes and their CRDT messages land in one atomic write.
    @discardableResult
    func mergeTransactions(_ first: Transaction, _ second: Transaction) async -> Bool {
        guard let syncClient, let database else {
            self.error = BudgetStoreError.syncNotConfigured.localizedDescription
            return false
        }
        do {
            // Selection values can predate a sync or another local edit.
            guard let first = try await database.fetchTransaction(id: first.id),
                  let second = try await database.fetchTransaction(id: second.id),
                  TransactionBulkEdit.canMerge(first, second) else {
                self.error = ReportStrings.localized(
                    "Only two transactions in the same account with the same amount can be merged.",
                    locale: .current, bundle: .main
                )
                return false
            }

            let firstPartner = try await transferPartner(for: first, in: database)
            let secondPartner = try await transferPartner(for: second, in: database)
            for (transaction, partner) in [(first, firstPartner), (second, secondPartner)]
                where transaction.transferId != nil {
                guard let partner, TransactionBulkEdit.isValidTransferPair(transaction, partner) else {
                    self.error = BudgetStoreError.transferPartnerMissing.localizedDescription
                    return false
                }
            }
            // ponytail: merging split-child partners also requires updating
            // both parent split totals. Keep transfer merges top-level until
            // those parent adjustments can be included in this same atomic write.
            if let firstPartner, let secondPartner,
               firstPartner.parentId != nil || secondPartner.parentId != nil {
                self.error = BudgetStoreError.transferPartnerIsSplitChild.localizedDescription
                return false
            }

            let imported = try await database.importedTransactionIds(among: [first.id, second.id])
            let (keep, drop) = TransactionBulkEdit.keepAndDrop(first, second, importedIds: imported)
            let keepChildren = keep.isParent ? try await database.fetchChildTransactions(parentId: keep.id) : []
            let dropChildren = drop.isParent ? try await database.fetchChildTransactions(parentId: drop.id) : []

            var merged = TransactionBulkEdit.merged(keep: keep, drop: drop)
            var updates: [(transaction: Transaction, changedFields: Set<String>)] = []
            var deleted = [drop]

            if let firstPartner, let secondPartner {
                let partnerImported = try await database.importedTransactionIds(
                    among: [firstPartner.id, secondPartner.id]
                )
                let (partnerKeep, partnerDrop) = TransactionBulkEdit.keepAndDrop(
                    firstPartner, secondPartner, importedIds: partnerImported
                )
                var mergedPartner = TransactionBulkEdit.merged(keep: partnerKeep, drop: partnerDrop)
                mergedPartner.transferId = keep.id

                // Preserve categories only on the on-budget side of an
                // on-budget/off-budget transfer, matching transfer saves.
                if !Self.transferLegTakesCategory(
                    leg: merged.accountId,
                    partner: first.transferAcct,
                    offBudgetAccountIds: offBudgetAccountIds
                ) {
                    merged.categoryId = nil
                    merged.categoryName = nil
                }
                if !Self.transferLegTakesCategory(
                    leg: mergedPartner.accountId,
                    partner: merged.accountId,
                    offBudgetAccountIds: offBudgetAccountIds
                ) {
                    mergedPartner.categoryId = nil
                    mergedPartner.categoryName = nil
                }

                merged.transferId = partnerKeep.id

                var partnerFields = Self.changedFields(original: partnerKeep, updated: mergedPartner)
                if partnerKeep.schedule != mergedPartner.schedule {
                    partnerFields.insert("schedule")
                }
                if !partnerFields.isEmpty {
                    updates.append((mergedPartner, partnerFields))
                }
                deleted.append(partnerDrop)
            } else if let transferPartner = firstPartner ?? secondPartner {
                let transfer = firstPartner == nil ? second : first
                merged.transferId = transferPartner.id
                merged.payeeId = transfer.payeeId
                merged.payeeName = transfer.payeeName
                if !Self.transferLegTakesCategory(
                    leg: merged.accountId,
                    partner: transfer.transferAcct,
                    offBudgetAccountIds: offBudgetAccountIds
                ) {
                    merged.categoryId = nil
                    merged.categoryName = nil
                }

                // The ordinary transaction may survive, so point the existing
                // partner at it instead of leaving a link to the tombstone.
                if transferPartner.transferId != keep.id {
                    var relinkedPartner = transferPartner
                    relinkedPartner.transferId = keep.id
                    updates.append((relinkedPartner, ["transferred_id"]))
                }
            }

            if keepChildren.isEmpty, !dropChildren.isEmpty {
                // The split moves over; the kept row becomes its parent.
                merged.isParent = true
                merged.categoryId = nil
                merged.categoryName = nil
                for child in dropChildren {
                    var moved = child
                    moved.parentId = keep.id
                    updates.append((moved, ["parent_id"]))
                }
            } else {
                for child in dropChildren {
                    deleted.append(child)
                    // Split transfers must lose both legs, as in deleteTransactions.
                    if let partnerId = child.transferId,
                       let partner = try await database.fetchTransaction(id: partnerId) {
                        deleted.append(partner)
                    }
                }
            }

            var keepFields = Self.changedFields(original: keep, updated: merged)
            if keep.schedule != merged.schedule {
                keepFields.insert("schedule")
            }
            if !keepFields.isEmpty {
                updates.insert((merged, keepFields), at: 0)
            }
            for var gone in deleted {
                gone.tombstone = true
                updates.append((gone, ["tombstone"]))
            }
            try await syncClient.updateTransactions(updates)
        } catch {
            self.error = String(format: String(localized: "Failed to merge transactions: %@"), error.localizedDescription)
            await refreshDataOnly()
            return false
        }
        await refreshDataOnly()
        return true
    }

    private func transferPartner(
        for transaction: Transaction,
        in database: BudgetDatabase
    ) async throws -> Transaction? {
        guard let partnerId = transaction.transferId else { return nil }
        if let partner = try await database.fetchTransaction(id: partnerId) {
            return partner
        }
        return try await database.fetchSplitChild(id: partnerId)
    }

    /// A split child is a line of its parent, not a transaction of its own:
    /// deleting it leaves a split that no longer adds up, and a copy would
    /// count its amount twice. Skipped children are reported through `error`.
    private func skippingSplitChildren(_ transactions: [Transaction]) -> [Transaction] {
        let kept = transactions.filter { $0.parentId == nil }
        reportSkipped(locked: 0, unsupported: transactions.count - kept.count)
        return kept
    }

    /// Tell the user which part of a batch edit stayed as it was.
    private func reportSkipped(locked: Int, unsupported: Int) {
        var messages: [String] = []
        if locked > 0 {
            messages.append(Self.lockedReconciledMessage(count: locked))
        }
        if unsupported > 0 {
            messages.append(Self.skippedTransfersAndSplitsMessage(count: unsupported))
        }
        if !messages.isEmpty {
            self.error = messages.joined(separator: "\n")
        }
    }

    nonisolated static func skippedTransfersAndSplitsMessage(
        count: Int,
        locale: Locale = .current,
        bundle: Bundle = .main
    ) -> String {
        ReportStrings.localized(
            "\(count) transfer or split transaction was left as it is.",
            locale: locale,
            bundle: bundle
        )
    }

    nonisolated static func lockedReconciledMessage(
        count: Int,
        locale: Locale = .current,
        bundle: Bundle = .main
    ) -> String {
        ReportStrings.localized(
            "\(count) reconciled transaction stayed locked. Unlock from the status dot to change it.",
            locale: locale,
            bundle: bundle
        )
    }

    // MARK: - Reconciliation

    /// Toggle a transaction's cleared status from the list's status dot.
    /// A reconciled (locked) transaction unlocks instead — callers confirm
    /// that first — and keeps its cleared flag, matching Actual's desktop
    /// behavior. Failures surface through the published `error` string.
    func toggleCleared(_ transaction: Transaction) async {
        do {
            var updated = transaction
            if transaction.reconciled {
                updated.reconciled = false
            } else {
                updated.cleared.toggle()
            }
            try await updateTransaction(updated, original: transaction)
            if updated.isParent {
                try await cascadeSharedFieldsToChildren(
                    of: updated, originalPayeeId: transaction.payeeId
                )
            }
        } catch {
            self.error = String(format: String(localized: "Failed to update cleared status: %@"), error.localizedDescription)
        }
    }

    /// Even a one-cent adjustment must be visible before the user creates it.
    func reconciliationAmount(_ cents: Int, signed: Bool = false) -> String {
        guard !hideBalances else { return Self.hiddenBalanceText }
        return (signed && cents > 0 ? "+" : "") + formatCurrency(cents)
    }

    /// Cleared balance for one account — the figure reconciliation compares
    /// against the bank. Nil when no budget is open or the read fails.
    func clearedBalance(accountId: String, through: Int = .max) async -> Int? {
        guard let database else { return nil }
        do {
            return try await database.clearedBalance(accountId: accountId, through: through)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Cleared / uncleared / reconciled totals for the account-detail
    /// balance breakdown (GH #134). Nil when no budget is open or the read
    /// fails — the breakdown is silently omitted rather than surfacing an
    /// error for a purely informational row.
    func balanceBreakdown(accountId: String) async -> AccountBalanceBreakdown? {
        guard let database else { return nil }
        return try? await database.balanceBreakdown(accountId: accountId)
    }

    /// Total charges in cents for an account within a billing cycle window.
    func fetchCycleSpend(accountId: String, start: DayDate, end: DayDate) async -> Int {
        guard let database else { return 0 }
        return await (try? database.fetchAccountSpend(
            accountId: accountId,
            fromDate: start.yyyymmdd,
            toDate: end.yyyymmdd
        )) ?? 0
    }

    /// Closed statements for a credit card account (up to 3), filtered to those with recorded data.
    func fetchRecentStatements(accountId: String) async -> [CreditCardCycle.StatementRecord] {
        guard let database,
              let cycle = activeCreditCardCycle(for: accountId),
              let account = accounts.first(where: { $0.id == accountId }) else { return [] }
        let cycles = cycle.recentStatementCycles()
        return await (try? database.fetchRecentStatements(
            accountId: accountId,
            cycles: cycles,
            liveBalance: account.balance
        )) ?? []
    }

    /// Transactions within a credit card billing statement date range [startDate, endDate].
    func fetchStatementTransactions(accountId: String, startDate: Int, endDate: Int) async -> [Transaction] {
        guard let database,
              let start = DayDate(yyyymmdd: startDate),
              let end = DayDate(yyyymmdd: endDate) else { return [] }
        return await (try? database.fetchTransactions(
            accountId: accountId,
            limit: .max,
            creditCardCycle: (start: start, end: end)
        )) ?? []
    }

    /// Finish reconciling: lock every cleared, not-yet-reconciled transaction
    /// in the account (reconciled = true), like upstream's lockTransactions.
    /// A successful no-op is distinct from a failed read or sync write.
    @discardableResult
    func lockClearedTransactions(accountId: String) async -> Bool {
        do {
            guard let database else {
                throw BudgetStoreError.syncNotConfigured
            }
            let transactions = try await database.fetchClearedUnreconciledTransactions(
                accountId: accountId
            )
            guard !transactions.isEmpty else { return true }
            guard let syncClient else {
                throw BudgetStoreError.syncNotConfigured
            }

            let locked = transactions.map { transaction in
                var locked = transaction
                locked.reconciled = true
                return locked
            }
            try await syncClient.updateTransactions(locked, changedFields: ["reconciled"])
            await refreshDataOnly()
            return true
        } catch {
            self.error = String(format: String(localized: "Failed to lock transactions: %@"), error.localizedDescription)
            return false
        }
    }

    /// Create the balance-adjustment transaction reconciliation offers when
    /// the cleared balance doesn't match the bank: a cleared, uncategorized
    /// entry for the difference, same shape as upstream's. Returns false
    /// with `error` set on failure.
    @discardableResult
    func createReconciliationAdjustment(accountId: String, amountCents: Int) async -> Bool {
        do {
            let adjustment = Transaction(
                id: UUID().uuidString,
                accountId: accountId,
                date: Transaction.yyyymmdd(from: Date()),
                amount: amountCents,
                payeeId: nil,
                payeeName: nil,
                categoryId: nil,
                categoryName: nil,
                notes: "Reconciliation balance adjustment",
                cleared: true,
                reconciled: false,
                transferId: nil,
                isParent: false,
                parentId: nil,
                tombstone: false,
                sortOrder: Date().timeIntervalSince1970 * 1000,
                importedPayee: nil
            )
            try await createTransaction(adjustment)
            return true
        } catch {
            self.error = String(format: String(localized: "Failed to create adjustment: %@"), error.localizedDescription)
            return false
        }
    }

    // MARK: - Statement Reconciliation

    struct StatementApplyResult: Sendable, Equatable {
        var updated: Int
        var added: Int
        var deleted: Int
    }

    /// Fetches non-tombstone transactions within `[periodStart - matchDayRadius, periodEnd + matchDayRadius]`
    /// and any known `financial_id` values for exact UTR matching.
    func fetchStatementReconcileWindow(
        accountId: String,
        statement: StatementDocument
    ) async throws -> (transactions: [Transaction], financialIds: [String: String]) {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let radius = StatementReconciler.matchDayRadius
        let fromDate = DayDate(yyyymmdd: statement.periodStart)?.adding(days: -radius).yyyymmdd ?? statement.periodStart
        let toDate = DayDate(yyyymmdd: statement.periodEnd)?.adding(days: radius).yyyymmdd ?? statement.periodEnd

        let rows = try await database.fetchTransactions(
            accountId: accountId,
            startDate: fromDate,
            endDate: toDate,
            limit: .max
        )

        let refs = Set(statement.lines.compactMap(\.reference).filter { !$0.isEmpty })
        var financialIds: [String: String] = [:]
        if !refs.isEmpty,
           let window = try? await database.bankSyncWindow(
               accountId: accountId,
               from: fromDate,
               to: toDate,
               importedIds: refs
           ) {
            for row in window {
                if let ref = row.importedId {
                    financialIds[row.id] = ref
                }
            }
        }
        return (rows, financialIds)
    }

    /// Applies a reviewed `StatementReconcileDraft` in one cohesive batch:
    /// clears (and optionally locks) matched rows, inserts missing statement
    /// rows, and soft-deletes rows explicitly marked `.delete`.
    @discardableResult
    func applyStatementReconciliation(
        accountId: String,
        draft: StatementReconcileDraft
    ) async throws -> StatementApplyResult {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }

        var updatedRows: [Transaction] = []
        var originalRows: [Transaction] = []
        var parentsChanged: [(parent: Transaction, originalPayeeId: String?)] = []

        for pair in draft.matched where pair.isIncluded && !pair.existing.reconciled {
            var updated = pair.existing
            updated.cleared = true
            if draft.lockReconciled {
                updated.reconciled = true
            }
            // A transfer's legs are written together everywhere else; moving one
            // on its own leaves the pair on different days (see updateTransfer).
            if draft.useStatementDates, pair.existing.transferId == nil {
                updated.date = pair.statementLine.date
            }
            guard !Self.changedFields(original: pair.existing, updated: updated).isEmpty else { continue }
            updatedRows.append(updated)
            originalRows.append(pair.existing)
            if updated.isParent {
                parentsChanged.append((updated, pair.existing.payeeId))
            }
        }

        if !updatedRows.isEmpty {
            try await updateTransactions(updatedRows, originals: originalRows)
        }
        for item in parentsChanged {
            try await cascadeSharedFieldsToChildren(of: item.parent, originalPayeeId: item.originalPayeeId)
        }

        let toAdd = draft.missingInActuali.filter(\.shouldAdd).sorted { $0.line.date < $1.line.date }
        let prepared = try await syncClient.prepareRules()
        var added = 0
        for item in toAdd {
            let tx = Transaction(
                id: UUID().uuidString,
                accountId: accountId,
                date: item.line.date,
                amount: item.line.amountCents,
                payeeId: nil,
                payeeName: item.line.payee,
                categoryId: nil,
                categoryName: nil,
                notes: item.line.rawDescription.isEmpty ? nil : item.line.rawDescription.replacingOccurrences(of: "#", with: "##"),
                cleared: true,
                reconciled: draft.lockReconciled,
                transferId: nil,
                isParent: false,
                parentId: nil,
                tombstone: false,
                sortOrder: nil,
                importedPayee: item.line.rawDescription.isEmpty ? item.line.payee : item.line.rawDescription,
                financialId: item.line.reference
            )
            // A rule can suppress the row, and its bank reference can already exist.
            if case .inserted = try await syncClient.createTransaction(tx, prepared: prepared, resolvePayeeName: true) {
                added += 1
            }
        }

        let toDelete = draft.missingOnStatement
            .filter { $0.action == .delete && !$0.transaction.reconciled }
            .map(\.transaction)
        if !toDelete.isEmpty {
            await performDeleteTransactions(toDelete)
        }

        await refreshDataOnly()
        return StatementApplyResult(
            updated: updatedRows.count,
            added: added,
            deleted: toDelete.count
        )
    }

    // MARK: - Transaction Form

    struct AutomaticCategoryPreview: Equatable {
        var sourceCategoryId: String?
        var resultCategoryId: String?
    }

    /// Input gathered by the add/edit transaction form (`AddTransactionView`).
    /// `amount` is the raw field text, always unsigned — `type` determines
    /// the sign and whether the save is a transfer.
    struct TransactionForm {
        var accountId: String
        var type: TransactionType
        var amount: String
        var payeeName: String
        var transferToAccountId: String?
        var categoryId: String?
        var notes: String
        var date: Date
        var cleared: Bool
        var splits: [SplitLineForm] = []
        /// The edit form's "Remove Split": the user asked to collapse an
        /// existing split parent into a single transaction. Only meaningful
        /// when editing a parent; ignored otherwise (the view never sets it
        /// for the add flow or plain transactions).
        var collapseSplit: Bool = false
        /// Per-save opt-out for payee location recording (GH #24). Defaults
        /// on so Shortcuts and existing callers keep recording. Only new
        /// transactions record: an edit happens wherever the phone is now,
        /// not where the transaction did (GH #794).
        var recordLocation: Bool = true
        /// False skips recording when the phone is near Home (GH #845). The
        /// form's at-home default can lose a race with a fast save, so the
        /// recorder checks again; only a user who turned Save Location on
        /// passes true. Defaults on so other callers are unchanged.
        var recordLocationNearHome: Bool = true
        var reviewConfirmations: Set<PendingImportReviewRequirement> = []
        /// True for a picker choice or prefill; false for payee-history suggestions.
        var categoryIsExplicit: Bool = false
        var automaticCategoryPreview: AutomaticCategoryPreview?
        /// For an existing transfer, whether the opened leg is the source. The
        /// from/to pair can't say which end holds the opened row once both
        /// accounts move, and the sign is the direction (GH #844).
        var transferOpenedLegIsSource: Bool = true

        /// Category the rules pass starts from: an explicit pick stands, and an
        /// untouched preview reverts to its pre-rule source so rules run once.
        var ruleInputCategoryId: String? {
            guard !categoryIsExplicit, let preview = automaticCategoryPreview else { return categoryId }
            return preview.sourceCategoryId
        }
    }

    /// Category the add form should show before the user makes an explicit
    /// choice: payee history first, then the same rules pass used on save.
    func automaticCategoryPreview(
        for form: TransactionForm,
        applyRules: Bool = true
    ) async throws -> AutomaticCategoryPreview {
        guard form.type != .transfer,
              form.splits.isEmpty,
              !offBudgetAccountIds.contains(form.accountId) else {
            return AutomaticCategoryPreview(sourceCategoryId: nil, resultCategoryId: nil)
        }

        let trimmedPayee = form.payeeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let payeeId = payees.first {
            !$0.tombstone && $0.transferAccountId == nil &&
                $0.name.caseInsensitiveCompare(trimmedPayee) == .orderedSame
        }?.id
        let historyCategoryId: String? = if let payeeId {
            try await payeeHistoryCategoryId(forPayeeId: payeeId)
        } else {
            nil
        }

        let unsignedCents = Double(form.amount)
            .flatMap(Transaction.cents(fromDollars:)) ?? 0
        let amountCents = form.type == .income ? unsignedCents : -unsignedCents
        let payeeName = trimmedPayee.isEmpty ? nil : trimmedPayee
        let transaction = Transaction(
            id: "category-preview",
            accountId: form.accountId,
            date: Transaction.yyyymmdd(from: form.date),
            amount: amountCents,
            payeeId: payeeId,
            payeeName: payeeName,
            categoryId: historyCategoryId,
            categoryName: nil,
            notes: form.notes.isEmpty ? nil : form.notes,
            cleared: form.cleared,
            reconciled: false,
            transferId: nil,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: payeeName
        )
        guard applyRules, let syncClient else {
            return AutomaticCategoryPreview(
                sourceCategoryId: historyCategoryId,
                resultCategoryId: historyCategoryId
            )
        }
        let prepared = try await syncClient.prepareRules()
        let resultCategoryId = RulesEngine.apply(
            transaction,
            rules: prepared.rules,
            context: prepared.context
        ).transaction.categoryId
        return AutomaticCategoryPreview(
            sourceCategoryId: historyCategoryId,
            resultCategoryId: resultCategoryId
        )
    }

    /// One line of a split entered in the form. `amount` is raw field text,
    /// unsigned like `TransactionForm.amount`; `isOpposite` runs the line
    /// against the transaction's direction — a refund inside a spend split
    /// (GH #216). An empty `payeeName` means the line inherits the
    /// transaction's payee (Actual's makeChild rule). `childId` links the
    /// line to an existing child row when editing a split parent; nil means
    /// the line is new.
    struct SplitLineForm: Identifiable, Equatable {
        let id: UUID
        var childId: String?
        var categoryId: String?
        var amount: String
        var isOpposite: Bool
        var notes: String
        var payeeName: String
        var payeeId: String?

        var editableNotes: String {
            get { PurchaseNote(notes).userText }
            set { notes = PurchaseNote(notes).replacingUserText(newValue) }
        }

        init(id: UUID = UUID(), childId: String? = nil, categoryId: String? = nil, amount: String = "", isOpposite: Bool = false, notes: String = "", payeeName: String = "", payeeId: String? = nil) {
            self.id = id
            self.childId = childId
            self.categoryId = categoryId
            self.amount = amount
            self.isOpposite = isOpposite
            self.notes = notes
            self.payeeName = payeeName
            self.payeeId = payeeId
        }
    }

    /// A validated split line: signed cents, ready to become a child row.
    /// `payeeName` nil means inherit the parent's payee.
    struct SplitPlanLine: Equatable {
        var categoryId: String?
        var amountCents: Int
        var notes: String?
        var payeeName: String?
        var payeeId: String?
        var childId: String?
    }

    /// The store-side action a form resolves to. Validation and routing are
    /// pure so they can be tested without a configured sync client.
    enum TransactionFormPlan: Equatable {
        case transfer(toAccountId: String, amountCents: Int)
        case standard(amountCents: Int)
        case split(amountCents: Int, lines: [SplitPlanLine])
    }

    nonisolated static func plan(for form: TransactionForm) throws -> TransactionFormPlan {
        guard let dollars = Double(form.amount),
              let unsignedCents = Transaction.cents(fromDollars: dollars) else {
            throw BudgetStoreError.invalidAmount
        }
        switch form.type {
        case .transfer:
            guard let toAccountId = form.transferToAccountId else {
                throw BudgetStoreError.missingTransferDestination
            }
            return .transfer(toAccountId: toAccountId, amountCents: unsignedCents)
        case .expense:
            return try planStandardOrSplit(form, amountCents: -unsignedCents, sign: -1)
        case .income:
            return try planStandardOrSplit(form, amountCents: unsignedCents, sign: 1)
        }
    }

    /// Resolve an expense/income form to `.standard`, or `.split` when split
    /// lines are present: every line must parse to a non-negative amount (a 0
    /// line is valid, as in Actual — GH #815) and the lines must add up
    /// exactly to the total. An `isOpposite` line runs
    /// against the transaction's direction — a refund inside a spend
    /// (GH #216).
    private nonisolated static func planStandardOrSplit(
        _ form: TransactionForm,
        amountCents: Int,
        sign: Int
    ) throws -> TransactionFormPlan {
        guard !form.splits.isEmpty else {
            return .standard(amountCents: amountCents)
        }
        guard form.splits.count >= 2 else {
            throw BudgetStoreError.splitNeedsTwoLines
        }
        let lines = try form.splits.map { line in
            guard let dollars = Double(line.amount),
                  let cents = Transaction.cents(fromDollars: dollars),
                  cents >= 0 else {
                throw BudgetStoreError.invalidAmount
            }
            let payeeName = line.payeeName.trimmingCharacters(in: .whitespacesAndNewlines)
            return SplitPlanLine(
                categoryId: line.categoryId,
                amountCents: sign * (line.isOpposite ? -cents : cents),
                notes: line.notes.isEmpty ? nil : line.notes,
                payeeName: payeeName.isEmpty ? nil : payeeName,
                payeeId: line.payeeId,
                childId: line.childId
            )
        }
        guard lines.map(\.amountCents).reduce(0, +) == amountCents else {
            throw BudgetStoreError.splitAmountMismatch
        }
        return .split(amountCents: amountCents, lines: lines)
    }

    /// Save the add/edit form: transfers become a paired transfer, everything
    /// else resolves its payee and creates or (when `original` is non-nil)
    /// updates the transaction. `newId` and `financialId` stamp a created row
    /// (a transfer's source leg, a split's parent): the pending-import editor
    /// passes its import's so a retry finds the row. Edits ignore both.
    @discardableResult
    func saveTransaction(
        _ form: TransactionForm,
        editing original: Transaction? = nil,
        newId: String? = nil,
        financialId: String? = nil
    ) async throws -> String? {
        // New plain rows collect their target after resolving the payee and
        // applying rules in createTransaction; edits and splits skip rules.
        if original == nil, form.type != .transfer, form.splits.isEmpty {
            return try await performSaveTransaction(form, editing: original, newId: newId, financialId: financialId)
        }
        var targets = impactTargets(for: form)
        if let original {
            await targets.formUnion(impactTargets(for: [original]))
        }
        return try await withImpactCue(touching: targets) {
            try await performSaveTransaction(form, editing: original, newId: newId, financialId: financialId)
        }
    }

    private func performSaveTransaction(
        _ form: TransactionForm,
        editing original: Transaction?,
        newId: String?,
        financialId: String?
    ) async throws -> String? {
        var form = form
        // The form hides categories for off-budget accounts; normalize
        // here too so stale picker or split state cannot bypass that rule.
        if form.type != .transfer, offBudgetAccountIds.contains(form.accountId) {
            form.categoryId = nil
            form.splits = []
            form.collapseSplit = original?.isParent == true
        }
        let date = Transaction.yyyymmdd(from: form.date)
        let notes = form.notes.isEmpty ? nil : form.notes

        switch try Self.plan(for: form) {
        case .transfer(let toAccountId, let amountCents):
            if let original {
                // An existing transfer re-saves both of its legs; an ordinary
                // row is converted in place (GH #259) — pairing it into a
                // brand new transfer would orphan it (actios-7u6).
                guard original.transferId != nil else {
                    try await convertToTransfer(
                        original: original, form: form, otherAccountId: toAccountId,
                        amountCents: amountCents, date: date, notes: notes
                    )
                    return nil
                }
                try await updateTransfer(
                    original: original,
                    fromAccountId: form.accountId,
                    toAccountId: toAccountId,
                    openedLegIsSource: form.transferOpenedLegIsSource,
                    amountCents: amountCents,
                    date: date,
                    notes: notes,
                    cleared: form.cleared,
                    categoryId: form.categoryId
                )
                return nil
            }
            try await createTransfer(
                fromAccountId: form.accountId,
                toAccountId: toAccountId,
                amountCents: amountCents,
                date: date,
                notes: notes,
                cleared: form.cleared,
                categoryId: form.categoryId,
                openedLegIsSource: form.transferOpenedLegIsSource,
                sourceId: newId,
                financialId: financialId
            )
            return nil

        case .split(let amountCents, let lines):
            if let original {
                if original.isParent {
                    // Editing an existing split parent: reconcile its children
                    // against the form's lines.
                    try await updateSplit(
                        original: original, form: form,
                        amountCents: amountCents, lines: lines,
                        date: date, notes: notes
                    )
                    return nil
                }
                // Editing a plain transaction into a split: the original row
                // becomes the parent and the form's lines its children.
                // Transfers and split children stay refused — see
                // convertToSplit.
                try await convertToSplit(
                    original: original, form: form,
                    amountCents: amountCents, lines: lines,
                    date: date, notes: notes
                )
                return nil
            }
            let payeeId = try await resolvePayeeId(name: form.payeeName, editing: nil)
            let payeeName = form.payeeName.isEmpty ? nil : form.payeeName
            let parentId = newId ?? UUID().uuidString
            // Explicit sort orders keep the children in entry order under the parent
            let parentSort = Date().timeIntervalSince1970 * 1000
            var parent = Transaction(
                id: parentId,
                accountId: form.accountId,
                date: date,
                amount: amountCents,
                payeeId: payeeId,
                payeeName: payeeName,
                categoryId: nil, // split parents never carry a category
                categoryName: nil,
                notes: notes,
                cleared: form.cleared,
                reconciled: false,
                transferId: nil,
                isParent: true,
                parentId: nil,
                tombstone: false,
                sortOrder: parentSort,
                importedPayee: payeeName
            )
            parent.financialId = financialId
            var children: [Transaction] = []
            var transferPartners: [Transaction] = []
            for (index, line) in lines.enumerated() {
                // Children inherit the parent's payee unless the line names
                // its own (Actual's makeChild semantics).
                let childPayeeId: String?
                let childPayeeName: String?
                if let selectedPayeeId = line.payeeId {
                    childPayeeId = selectedPayeeId
                    childPayeeName = line.payeeName
                } else if let lineName = line.payeeName, lineName != payeeName {
                    childPayeeId = try await resolvePayeeId(name: lineName, editing: nil)
                    childPayeeName = lineName
                } else {
                    childPayeeId = payeeId
                    childPayeeName = payeeName
                }
                let childId = UUID().uuidString
                let transferAccountId = childPayeeId.flatMap { selectedId in
                    payees.first { $0.id == selectedId }?.transferAccountId
                }
                let partnerId = transferAccountId.map { _ in UUID().uuidString }
                let childCategoryId = transferAccountId.map { destinationId in
                    Self.transferLegTakesCategory(
                        leg: form.accountId, partner: destinationId, offBudgetAccountIds: offBudgetAccountIds
                    ) ? line.categoryId : nil
                } ?? line.categoryId
                children.append(Transaction(
                    id: childId,
                    accountId: form.accountId,
                    date: date,
                    amount: line.amountCents,
                    payeeId: childPayeeId,
                    payeeName: childPayeeName,
                    categoryId: childCategoryId,
                    categoryName: nil,
                    notes: line.notes,
                    cleared: form.cleared,
                    reconciled: false,
                    transferId: partnerId,
                    isParent: false,
                    parentId: parentId,
                    tombstone: false,
                    sortOrder: parentSort - Double(index + 1),
                    importedPayee: nil
                ))
                if let transferAccountId, let partnerId {
                    guard transferAccountId != form.accountId else {
                        throw BudgetStoreError.transferAccountsMatch
                    }
                    guard let sourcePayee = transferPayee(forAccountId: form.accountId) else {
                        throw BudgetStoreError.transferPayeeMissing
                    }
                    transferPartners.append(Transaction(
                        id: partnerId,
                        accountId: transferAccountId,
                        date: date,
                        amount: -line.amountCents,
                        payeeId: sourcePayee.id,
                        payeeName: nil,
                        categoryId: nil,
                        categoryName: nil,
                        notes: PurchaseNote(line.notes ?? "").copyingText(to: nil),
                        cleared: form.cleared,
                        reconciled: false,
                        transferId: childId,
                        isParent: false,
                        parentId: nil,
                        tombstone: false,
                        sortOrder: nil,
                        importedPayee: nil
                    ))
                }
            }
            guard let syncClient else {
                throw BudgetStoreError.syncNotConfigured
            }
            try await syncClient.createSplit(
                parent: parent,
                children: children,
                transferPartners: transferPartners
            )
            await publishTransactionsImmediately([parent.id])
            await refreshDataOnly()
            if form.recordLocation, let payeeId {
                recordPayeeLocationIfAppropriate(payeeId: payeeId, nearHome: form.recordLocationNearHome)
            }
            return nil

        case .standard(let amountCents):
            let payeeId = try await resolvePayeeId(name: form.payeeName, editing: original)
            let payeeName = form.payeeName.isEmpty ? nil : form.payeeName

            if let original {
                // "Remove Split": collapse the parent into a single
                // transaction — demote the parent and tombstone its
                // children in the same save.
                if original.isParent, form.collapseSplit {
                    try await collapseSplit(
                        original: original, form: form,
                        amountCents: amountCents, date: date, notes: notes
                    )
                    return nil
                }
                // Split parents: the amount is the children's sum and the
                // category lives on the children — never overwrite either
                // from the form.
                let updated = Transaction(
                    id: original.id,
                    accountId: form.accountId,
                    date: date,
                    amount: original.isParent ? original.amount : amountCents,
                    payeeId: payeeId,
                    payeeName: payeeName,
                    categoryId: original.isParent ? nil : form.categoryId,
                    categoryName: nil,
                    notes: notes,
                    cleared: form.cleared,
                    reconciled: original.reconciled,
                    transferId: original.transferId,
                    isParent: original.isParent,
                    parentId: original.parentId,
                    tombstone: original.tombstone,
                    sortOrder: original.sortOrder
                )
                try await updateTransaction(updated, original: original)
                if original.isParent {
                    try await cascadeSharedFieldsToChildren(
                        of: updated, originalPayeeId: original.payeeId
                    )
                }
                return nil
            } else {
                let categoryId = form.ruleInputCategoryId
                let transaction = Transaction(
                    id: newId ?? UUID().uuidString,
                    accountId: form.accountId,
                    date: date,
                    amount: amountCents,
                    payeeId: payeeId,
                    payeeName: payeeName,
                    categoryId: categoryId,
                    categoryName: nil,
                    notes: notes,
                    cleared: form.cleared,
                    reconciled: false,
                    transferId: nil,
                    isParent: false,
                    parentId: nil,
                    tombstone: false,
                    sortOrder: nil, // Set to Date.now() during insert
                    importedPayee: payeeName,
                    financialId: financialId
                )
                try await createTransaction(
                    transaction,
                    preserveCategory: form.categoryIsExplicit,
                    showImpact: true
                )
                if form.recordLocation, let payeeId {
                    recordPayeeLocationIfAppropriate(payeeId: payeeId, nearHome: form.recordLocationNearHome)
                }
                return transaction.id
            }
        }
    }

    private func resolveSplitPayee(
        _ line: SplitPlanLine,
        inheritedId: String?,
        inheritedName: String?,
        editing: Transaction?
    ) async throws -> (id: String?, name: String?, transferAccountId: String?) {
        var resolved = knownSplitPayee(
            line, inheritedId: inheritedId, inheritedName: inheritedName, editing: editing
        )
        if resolved.id == nil, let name = line.payeeName, name != inheritedName {
            resolved.id = try await resolvePayeeId(name: name, editing: editing)
        }
        return (
            resolved.id,
            resolved.name,
            splitTransferAccountId(payeeId: resolved.id, editing: editing)
        )
    }

    private func knownSplitPayee(
        _ line: SplitPlanLine,
        inheritedId: String?,
        inheritedName: String?,
        editing: Transaction?
    ) -> (id: String?, name: String?) {
        if let id = line.payeeId {
            return (id, line.payeeName)
        }
        if let name = line.payeeName, name != inheritedName {
            if name == editing?.payeeName {
                return (editing?.payeeId, name)
            }
            return (payees.first { $0.name.lowercased() == name.lowercased() }?.id, name)
        }
        return (inheritedId, inheritedName)
    }

    private func splitTransferAccountId(payeeId: String?, editing: Transaction?) -> String? {
        guard let payeeId else { return nil }
        return payees.first { $0.id == payeeId }?.transferAccountId
            ?? (editing?.payeeId == payeeId ? editing?.transferAcct : nil)
    }

    private func splitTransferPartner(
        id: String,
        child: Transaction,
        destinationAccountId: String
    ) throws -> Transaction {
        guard destinationAccountId != child.accountId else {
            throw BudgetStoreError.transferAccountsMatch
        }
        guard let sourcePayee = transferPayee(forAccountId: child.accountId) else {
            throw BudgetStoreError.transferPayeeMissing
        }
        return Transaction(
            id: id,
            accountId: destinationAccountId,
            date: child.date,
            amount: -child.amount,
            payeeId: sourcePayee.id,
            payeeName: nil,
            categoryId: nil,
            categoryName: nil,
            notes: PurchaseNote(child.notes ?? "").copyingText(to: nil),
            cleared: child.cleared,
            reconciled: false,
            transferId: child.id,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )
    }

    /// Apply an edited split form to an existing split parent: the parent
    /// takes the form's total/payee/notes/date/cleared, lines with a
    /// `childId` update their child row, lines without one become new
    /// children, and children missing from the form are tombstoned.
    private func updateSplit(
        original: Transaction,
        form: TransactionForm,
        amountCents: Int,
        lines: [SplitPlanLine],
        date: Int,
        notes: String?
    ) async throws {
        guard let syncClient, let database else {
            throw BudgetStoreError.syncNotConfigured
        }

        let existingChildren = try await database.fetchChildTransactions(parentId: original.id)
        let childrenById = Dictionary(uniqueKeysWithValues: existingChildren.map { ($0.id, $0) })
        var existingPartners: [String: Transaction] = [:]
        let inheritedName = form.payeeName.isEmpty ? nil : form.payeeName
        let inheritedId: String? = if form.payeeName.isEmpty {
            nil
        } else if form.payeeName == original.payeeName {
            original.payeeId
        } else {
            payees.first { $0.name.lowercased() == form.payeeName.lowercased() }?.id
        }
        let transferLines = lines.compactMap { line -> (SplitPlanLine, String)? in
            let editing = line.childId.flatMap { childrenById[$0] }
            let payee = knownSplitPayee(
                line, inheritedId: inheritedId, inheritedName: inheritedName, editing: editing
            )
            guard let destinationId = splitTransferAccountId(
                payeeId: payee.id, editing: editing
            ) else {
                return nil
            }
            return (line, destinationId)
        }
        if !transferLines.isEmpty,
           transferPayee(forAccountId: form.accountId) == nil {
            throw BudgetStoreError.transferPayeeMissing
        }
        for (line, destinationId) in transferLines {
            guard destinationId != form.accountId else {
                throw BudgetStoreError.transferAccountsMatch
            }
            guard let childId = line.childId,
                  let partnerId = childrenById[childId]?.transferId else { continue }
            guard let partner = try await database.fetchTransaction(id: partnerId) else {
                throw BudgetStoreError.transferPartnerMissing
            }
            existingPartners[partnerId] = partner
        }

        let payeeId = try await resolvePayeeId(name: form.payeeName, editing: original)
        let payeeName = form.payeeName.isEmpty ? nil : form.payeeName
        let parent = Transaction(
            id: original.id,
            accountId: form.accountId,
            date: date,
            amount: amountCents,
            payeeId: payeeId,
            payeeName: payeeName,
            categoryId: nil, // split parents never carry a category
            categoryName: nil,
            notes: notes,
            cleared: form.cleared,
            reconciled: original.reconciled,
            transferId: original.transferId,
            isParent: true,
            parentId: nil,
            tombstone: original.tombstone,
            sortOrder: original.sortOrder
        )
        let parentChanges = Self.changedFields(original: original, updated: parent)
        if !parentChanges.isEmpty {
            try await syncClient.updateTransaction(parent, changedFields: parentChanges)
        }

        // Existing children keep their sort_order (updates never move rows);
        // new lines slot in below the current minimum, preserving the order
        // they were appended in the form.
        var nextNewSort = (existingChildren.compactMap(\.sortOrder).min()
            ?? original.sortOrder
            ?? Date().timeIntervalSince1970 * 1000)

        for line in lines {
            let existing = line.childId.flatMap { childrenById[$0] }
            // Children inherit the parent's payee unless the line names its
            // own (Actual's makeChild semantics). A line whose payee matched
            // the parent's loads back as "inherit", so a parent payee edit
            // follows through here just like cascadeSharedFieldsToChildren.
            let resolvedPayee = try await resolveSplitPayee(
                line, inheritedId: payeeId, inheritedName: payeeName, editing: existing
            )
            if existing == nil {
                nextNewSort -= 1
            }
            var updated = Transaction(
                id: existing?.id ?? UUID().uuidString,
                accountId: form.accountId,
                date: date,
                amount: line.amountCents,
                payeeId: resolvedPayee.id,
                payeeName: resolvedPayee.name,
                categoryId: resolvedPayee.transferAccountId.map { destinationId in
                    Self.transferLegTakesCategory(
                        leg: form.accountId, partner: destinationId, offBudgetAccountIds: offBudgetAccountIds
                    ) ? line.categoryId : nil
                } ?? line.categoryId,
                categoryName: nil,
                notes: line.notes,
                cleared: form.cleared,
                reconciled: existing?.reconciled ?? false,
                transferId: existing?.transferId,
                isParent: false,
                parentId: original.id,
                tombstone: false,
                sortOrder: existing?.sortOrder ?? nextNewSort,
                importedPayee: nil
            )

            if let destinationAccountId = resolvedPayee.transferAccountId {
                guard destinationAccountId != form.accountId else {
                    throw BudgetStoreError.transferAccountsMatch
                }
                guard let sourcePayee = transferPayee(forAccountId: form.accountId) else {
                    throw BudgetStoreError.transferPayeeMissing
                }
                let partnerId = existing?.transferId ?? UUID().uuidString
                updated.transferId = partnerId
                if let existing, let existingPartnerId = existing.transferId {
                    guard let originalPartner = existingPartners[existingPartnerId] else {
                        throw BudgetStoreError.transferPartnerMissing
                    }
                    var partner = originalPartner
                    partner.accountId = destinationAccountId
                    partner.amount = -updated.amount
                    partner.payeeId = sourcePayee.id
                    partner.date = date
                    partner.notes = PurchaseNote(line.notes ?? "").copyingText(to: originalPartner.notes)
                    partner.cleared = form.cleared
                    let changes = Self.changedFields(original: existing, updated: updated)
                    if !changes.isEmpty {
                        try await syncClient.updateTransaction(updated, changedFields: changes)
                    }
                    let partnerChanges = Self.changedFields(
                        original: originalPartner,
                        updated: partner
                    )
                    if !partnerChanges.isEmpty {
                        try await syncClient.updateTransaction(partner, changedFields: partnerChanges)
                    }
                } else {
                    let partner = try splitTransferPartner(
                        id: partnerId, child: updated,
                        destinationAccountId: destinationAccountId
                    )
                    if let existing {
                        try await syncClient.convertToTransfer(
                            leg: updated,
                            changedFields: Self.changedFields(original: existing, updated: updated),
                            partner: partner
                        )
                    } else {
                        try await syncClient.createTransfer(source: updated, target: partner)
                    }
                }
            } else if let existing {
                updated.transferId = nil
                let changes = Self.changedFields(original: existing, updated: updated)
                if !changes.isEmpty {
                    try await syncClient.updateTransaction(updated, changedFields: changes)
                }
                if let partnerId = existing.transferId,
                   var partner = try await database.fetchTransaction(id: partnerId) {
                    partner.tombstone = true
                    try await syncClient.updateTransaction(partner, changedFields: ["tombstone"])
                }
            } else {
                // Rules are skipped, matching createSplit — the user just
                // spelled out every field on this line explicitly.
                try await syncClient.createTransaction(updated, applyRules: false)
            }
        }

        // Lines removed from the form tombstone their child rows — orphaned
        // children would be invisible in the list but still feed reports.
        let keptIds = Set(lines.compactMap(\.childId))
        for child in existingChildren where !keptIds.contains(child.id) {
            var deleted = child
            deleted.tombstone = true
            try await syncClient.updateTransaction(deleted, changedFields: ["tombstone"])
            if let partnerId = child.transferId,
               var partner = try await database.fetchTransaction(id: partnerId) {
                partner.tombstone = true
                try await syncClient.updateTransaction(partner, changedFields: ["tombstone"])
            }
        }

        await refreshDataOnly()
    }

    /// Convert an ordinary transaction into one leg of a transfer (GH #259):
    /// the row keeps its id and history (reconciled, sort order, imported
    /// payee), its payee becomes the other account's transfer payee, and a
    /// new partner leg is created in that account for the opposite amount.
    /// Mirrors upstream `addTransfer` (packages/loot-core/src/server/
    /// transactions/transfer.ts), where converting is likewise "point the
    /// payee at another account" — the edited row itself is never replaced.
    ///
    /// The row keeps its direction too: an imported outflow stays an outflow,
    /// so the amount the bank reported can't flip sign under the user. Split
    /// parents and children are refused, matching upstream's `is_parent`
    /// bail-out (a parent's amount is its children's, and a child has no row
    /// of its own to pair).
    private func convertToTransfer(
        original: Transaction,
        form: TransactionForm,
        otherAccountId: String,
        amountCents: Int,
        date: Int,
        notes: String?
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard !original.isParent, original.parentId == nil else {
            throw BudgetStoreError.cannotConvertToTransfer
        }
        guard form.accountId != otherAccountId else {
            throw BudgetStoreError.transferAccountsMatch
        }
        guard amountCents > 0 else {
            throw BudgetStoreError.transferAmountNotPositive
        }
        guard let legTransferPayee = transferPayee(forAccountId: form.accountId),
              let otherTransferPayee = transferPayee(forAccountId: otherAccountId) else {
            throw BudgetStoreError.transferPayeeMissing
        }

        let signedAmount = original.amount < 0 ? -amountCents : amountCents
        // The new partner leg has no category of its own to keep either way.
        let legCategoryId = Self.transferLegTakesCategory(
            leg: form.accountId, partner: otherAccountId, offBudgetAccountIds: offBudgetAccountIds
        ) ? form.categoryId : nil

        let partnerId = UUID().uuidString
        var leg = original
        leg.accountId = form.accountId
        leg.amount = signedAmount
        leg.payeeId = otherTransferPayee.id
        leg.categoryId = legCategoryId
        leg.date = date
        leg.notes = notes
        leg.cleared = form.cleared
        leg.transferId = partnerId

        let partner = Transaction(
            id: partnerId,
            accountId: otherAccountId,
            date: date,
            amount: -signedAmount,
            payeeId: legTransferPayee.id,
            payeeName: nil,
            categoryId: nil,
            categoryName: nil,
            notes: PurchaseNote(notes ?? "").copyingText(to: nil),
            // Upstream's addTransfer inserts the partner uncleared: it's a row
            // the bank never reported, whatever the imported side says.
            cleared: false,
            reconciled: false,
            transferId: original.id,
            isParent: false,
            parentId: nil,
            tombstone: false,
            sortOrder: nil,
            importedPayee: nil
        )

        // Both rows commit together: an edited row whose transferred_id
        // outlived a failed partner insert would be a half-transfer, already
        // on its way to the server.
        try await syncClient.convertToTransfer(
            leg: leg,
            changedFields: Self.changedFields(original: original, updated: leg),
            partner: partner
        )
        await refreshDataOnly()
    }

    /// Convert an ordinary (non-split) transaction into a split: the
    /// original row becomes the parent — no category of its own, amount set
    /// to the children's sum, history (reconciled, sort order, imported
    /// payee) preserved — and the form's lines become its children, slotting
    /// in below the parent like new lines in `updateSplit`. Transfers are
    /// refused because the paired row in the other account references this
    /// one through `transferId`, and splitting would orphan that link;
    /// split children are refused because there is no row of their own to
    /// promote to parent.
    private func convertToSplit(
        original: Transaction,
        form: TransactionForm,
        amountCents: Int,
        lines: [SplitPlanLine],
        date: Int,
        notes: String?
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard original.transferId == nil, original.parentId == nil else {
            throw BudgetStoreError.cannotConvertToSplit
        }

        let payeeId = try await resolvePayeeId(name: form.payeeName, editing: original)
        let payeeName = form.payeeName.isEmpty ? nil : form.payeeName

        let parent = Transaction(
            id: original.id,
            accountId: form.accountId,
            date: date,
            amount: amountCents,
            payeeId: payeeId,
            payeeName: payeeName,
            categoryId: nil, // split parents never carry a category
            categoryName: nil,
            notes: notes,
            cleared: form.cleared,
            reconciled: original.reconciled,
            transferId: nil,
            isParent: true,
            parentId: nil,
            tombstone: original.tombstone,
            sortOrder: original.sortOrder,
            importedPayee: original.importedPayee
        )
        let parentChanges = Self.changedFields(original: original, updated: parent)
        if !parentChanges.isEmpty {
            try await syncClient.updateTransaction(parent, changedFields: parentChanges)
        }

        // Children inherit the parent's payee unless the line names its own
        // (Actual's makeChild semantics). Rules are skipped, matching
        // createSplit/updateSplit — every field came from the form.
        var nextSort = original.sortOrder ?? Date().timeIntervalSince1970 * 1000
        for line in lines {
            nextSort -= 1
            let resolvedPayee = try await resolveSplitPayee(
                line, inheritedId: payeeId, inheritedName: payeeName, editing: nil
            )
            let partnerId = resolvedPayee.transferAccountId.map { _ in UUID().uuidString }
            let child = Transaction(
                id: UUID().uuidString,
                accountId: form.accountId,
                date: date,
                amount: line.amountCents,
                payeeId: resolvedPayee.id,
                payeeName: resolvedPayee.name,
                categoryId: resolvedPayee.transferAccountId.map { destinationId in
                    Self.transferLegTakesCategory(
                        leg: form.accountId, partner: destinationId, offBudgetAccountIds: offBudgetAccountIds
                    ) ? line.categoryId : nil
                } ?? line.categoryId,
                categoryName: nil,
                notes: line.notes,
                cleared: form.cleared,
                reconciled: false,
                transferId: partnerId,
                isParent: false,
                parentId: original.id,
                tombstone: false,
                sortOrder: nextSort,
                importedPayee: nil
            )
            if let destinationAccountId = resolvedPayee.transferAccountId,
               let partnerId {
                try await syncClient.createTransfer(
                    source: child,
                    target: splitTransferPartner(
                        id: partnerId, child: child,
                        destinationAccountId: destinationAccountId
                    )
                )
            } else {
                try await syncClient.createTransaction(child, applyRules: false)
            }
        }

        await refreshDataOnly()
    }

    /// Collapse a split parent back into a single transaction (the edit
    /// form's "Remove Split"): the parent row keeps its id and history
    /// (reconciled, sort order, imported payee), picks up the form's amount
    /// and category, and is demoted (isParent = false). Every live child is
    /// tombstoned in the same save — orphaned children would be invisible in
    /// the list but still feed reports, so leaving them would double-count
    /// the collapsed amount. Mirrors Actual's desktop "un-split".
    private func collapseSplit(
        original: Transaction,
        form: TransactionForm,
        amountCents: Int,
        date: Int,
        notes: String?
    ) async throws {
        guard let syncClient, let database else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard original.isParent else { return }

        let payeeId = try await resolvePayeeId(name: form.payeeName, editing: original)
        let payeeName = form.payeeName.isEmpty ? nil : form.payeeName

        let updated = Transaction(
            id: original.id,
            accountId: form.accountId,
            date: date,
            amount: amountCents,
            payeeId: payeeId,
            payeeName: payeeName,
            categoryId: form.categoryId,
            categoryName: nil,
            notes: notes,
            cleared: form.cleared,
            reconciled: original.reconciled,
            transferId: original.transferId,
            isParent: false,
            parentId: nil,
            tombstone: original.tombstone,
            sortOrder: original.sortOrder,
            importedPayee: original.importedPayee
        )
        let changes = Self.changedFields(original: original, updated: updated)
        if !changes.isEmpty {
            try await syncClient.updateTransaction(updated, changedFields: changes)
        }

        for child in try await database.fetchChildTransactions(parentId: original.id) {
            var deleted = child
            deleted.tombstone = true
            try await syncClient.updateTransaction(deleted, changedFields: ["tombstone"])
            if let partnerId = child.transferId,
               var partner = try await database.fetchTransaction(id: partnerId) {
                partner.tombstone = true
                try await syncClient.updateTransaction(partner, changedFields: ["tombstone"])
            }
        }

        await refreshDataOnly()
    }

    /// Payee id for a standard (non-transfer) save: an empty name clears the
    /// payee, a name unchanged from the transaction being edited keeps it,
    /// and anything else is matched case-insensitively or created.
    func resolvePayeeId(name: String, editing original: Transaction?) async throws -> String? {
        if name.isEmpty {
            return nil
        }
        if name == original?.payeeName {
            return original?.payeeId
        }
        do {
            return try await findOrCreatePayee(name: name).id
        } catch {
            throw BudgetStoreError.payeeCreationFailed(error.localizedDescription)
        }
    }

    /// Record only when no existing location for the payee is within 500 m
    /// (upstream dedupe rule).
    static func shouldRecordLocation(at position: Coordinates, existing: [PayeeLocation]) -> Bool {
        !existing.contains { location in
            LocationUtils.calculateDistanceMeters(
                lat1: position.latitude, lon1: position.longitude,
                lat2: location.latitude, lon2: location.longitude
            ) <= LocationUtils.defaultMaxDistanceMeters
        }
    }

    /// Fixed radius for a first version: wide enough for indoor GPS drift,
    /// narrow enough to spare the shop down the street.
    static let homeRadiusMeters: Double = 150

    static func loadHomeLocation(from defaults: UserDefaults) -> Coordinates? {
        guard let pair = defaults.array(forKey: "homeLocation") as? [Double], pair.count == 2 else { return nil }
        return Coordinates(latitude: pair[0], longitude: pair[1])
    }

    static func isNearHome(_ position: Coordinates, home: Coordinates?) -> Bool {
        guard let home else { return false }
        return LocationUtils.calculateDistanceMeters(
            lat1: position.latitude, lon1: position.longitude,
            lat2: home.latitude, lon2: home.longitude
        ) <= homeRadiusMeters
    }

    /// Whether a new transaction should default Save Location off. Never
    /// prompts for permission: without a Home there is nothing to check.
    /// Skips the server gate on purpose: it settles only after budget load,
    /// later than the Add form's first appearance, and hides the toggle anyway.
    func isAtHome() async -> Bool {
        guard recordPayeeLocations, let homeLocation else { return false }
        let provider = payeeLocationProvider
        guard await provider.authorizationStatus() == .granted,
              let position = try? await provider.currentPosition() else {
            return false
        }
        return Self.isNearHome(position, home: homeLocation)
    }

    /// Set Home to the current position, asking for permission on first
    /// use. False when no valid fix is available.
    func setHomeToCurrentLocation() async -> Bool {
        let provider = payeeLocationProvider
        if await provider.authorizationStatus() == .notDetermined {
            _ = await provider.requestPermission()
        }
        guard let position = try? await provider.currentPosition(),
              LocationUtils.isValidCoordinate(latitude: position.latitude, longitude: position.longitude) else {
            return false
        }
        homeLocation = position
        return true
    }

    /// Fire-and-forget: attach the current position to `payeeId`. All guards
    /// and failures collapse to "do nothing" — recording a location must
    /// never affect the save that triggered it.
    func recordPayeeLocationIfAppropriate(payeeId: String, nearHome: Bool = true) {
        guard payeeLocationWritesEnabled, recordPayeeLocations else { return }
        payeeLocationTask = Task { [weak self] in
            guard let self else { return }
            let provider = self.payeeLocationProvider
            guard await provider.authorizationStatus() == .granted,
                  let position = try? await provider.currentPosition(),
                  LocationUtils.isValidCoordinate(
                      latitude: position.latitude, longitude: position.longitude
                  ),
                  nearHome || !Self.isNearHome(position, home: self.homeLocation),
                  let database = self.database,
                  let existing = try? await database.fetchPayeeLocations(payeeId: payeeId),
                  Self.shouldRecordLocation(at: position, existing: existing),
                  let syncClient = self.syncClient else {
                return
            }
            let location = PayeeLocation(
                id: UUID().uuidString,
                payeeId: payeeId,
                latitude: position.latitude,
                longitude: position.longitude,
                createdAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            do {
                try await syncClient.createPayeeLocation(location)
                logger.debug("Recorded payee location for \(payeeId, privacy: .private)")
            } catch {
                logger.error("Failed to record payee location: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func changedFields(original: Transaction, updated: Transaction) -> Set<String> {
        var changed = Set<String>()
        if original.accountId != updated.accountId {
            changed.insert("acct")
        }
        if original.date != updated.date {
            changed.insert("date")
        }
        if original.payeeId != updated.payeeId {
            changed.insert("description")
        }
        if original.categoryId != updated.categoryId {
            changed.insert("category")
        }
        if original.amount != updated.amount {
            changed.insert("amount")
        }
        if original.notes != updated.notes {
            changed.insert("notes")
        }
        if original.cleared != updated.cleared {
            changed.insert("cleared")
        }
        if original.reconciled != updated.reconciled {
            changed.insert("reconciled")
        }
        if original.transferId != updated.transferId {
            changed.insert("transferred_id")
        }
        if original.isParent != updated.isParent {
            changed.insert("isParent")
        }
        if original.parentId != updated.parentId {
            changed.insert("parent_id")
        }
        if original.tombstone != updated.tombstone {
            changed.insert("tombstone")
        }
        return changed
    }

    // MARK: - Sync

    /// Force immediate sync
    func sync() async {
        // Pull-to-refresh runs this inside SwiftUI's .refreshable task, which
        // the system cancels on further scroll interaction or when the
        // hosting scroll view goes away (tab switch). Run the pipeline in an
        // unstructured task so a UI-driven cancellation can't abort a sync
        // mid-flight or poison the refresh reads with CancellationError.
        let syncBudgetId = currentBudgetId
        let client = syncClient
        let work = Task {
            logger.info("sync() called")
            if client == nil {
                logger.notice("syncClient is nil, cannot sync!")
            }
            let success = await client?.syncNow() ?? false
            guard currentBudgetId == syncBudgetId, syncClient === client else { return }
            // Read here as well as at the end: a refresh iOS froze in the
            // background can resume hours later in the foreground, with this
            // budget sync long out of date.
            let syncedInUse = success && !isAppInBackground
            if success {
                clearShortcutInitialSyncAfterSuccessfulSync(for: syncBudgetId)
            }
            syncStatus.lastSyncTime = Date()
            logger.debug("sync() completed, refreshing data...")
            await refreshDataOnly()
            guard currentBudgetId == syncBudgetId, syncClient === client else { return }
            // Pull-to-refresh doubles as the Wallet feed's refresh, and starts
            // the automatic bank sync once it is due.
            let walletTransactions = await autoSyncAppleWalletAccounts()
            guard currentBudgetId == syncBudgetId, syncClient === client else { return }
            await notifyAboutSyncedTransactions(additional: walletTransactions)
            guard currentBudgetId == syncBudgetId, syncClient === client else { return }
            startAutomaticBankSyncIfDue(budgetSynced: syncedInUse)
        }
        await work.value
    }

    /// Discard local sync state and re-adopt the server's Merkle tree.
    /// Used to recover when the client is stuck in a divergent state.
    func resetSyncState() async {
        logger.notice("resetSyncState() called from BudgetStore")
        await syncClient?.resetSyncState()
        syncStatus.lastSyncTime = Date()
        await refreshDataOnly()
    }

    /// Wait for the background push a local write kicked off (see
    /// `SyncClient.scheduleAutomaticSync`). Only headless callers that can be
    /// suspended right after writing need this — interactive flows must never
    /// block on the network (issue #125).
    func flushPendingSync() async {
        await syncClient?.flushPendingSync()
    }

    /// Whether local writes are still waiting to reach the server. Meaningful
    /// straight after `flushPendingSync()`: true there means the push failed and
    /// the rows live only on this device until the next successful sync.
    func hasPendingLocalWrites() async -> Bool {
        await syncClient?.hasPendingLocalWrites() ?? false
    }

    func hasPendingLocalWrites(dataset: String, row: String) async -> Bool {
        await syncClient?.hasPendingLocalWrites(dataset: dataset, row: row) ?? false
    }

    /// Sync when app enters foreground - only if a budget is loaded
    /// Uses rate-limited automatic sync to avoid redundant syncs
    func syncOnForeground() async {
        // After a failover, probe whether the primary recovered while we were
        // backgrounded. Fire-and-forget: the sync below proceeds on whichever
        // address is currently active and never waits on the probe.
        Task { await serverClient.retryPrimaryIfRecovered() }
        guard let client = syncClient else {
            logger.debug("syncOnForeground() skipped - no budget loaded")
            return
        }
        let syncBudgetId = currentBudgetId
        logger.info("syncOnForeground() - app became active, syncing...")
        let success = await client.automaticSync()
        // As in `sync()`: a launch for background refresh can be frozen
        // mid-refresh and resume once someone opens the app.
        let syncedInUse = success && !isAppInBackground
        syncStatus.lastSyncTime = Date()
        // Post due schedules between the sync and the data refresh so any
        // posted transactions appear in the same refresh. Only after a
        // successful sync: posting against stale data risks double-posting
        // an occurrence another client already covered.
        if success {
            if syncBudgetId == currentBudgetId, syncClient === client {
                clearShortcutInitialSyncAfterSuccessfulSync(for: syncBudgetId)
            }
            await postDueSchedulesIfNeeded()
            await advancePaidSchedules()
        }
        await refreshDataOnly()
        // Coming to the foreground is when Wallet has new purchases to hand
        // over, so the feeds import here without anyone pressing sync.
        let walletTransactions = await autoSyncAppleWalletAccounts()
        await notifyAboutSyncedTransactions(additional: walletTransactions)
        startAutomaticBankSyncIfDue(
            budgetSynced: syncedInUse && currentBudgetId == syncBudgetId && syncClient === client
        )
    }

    /// Headless sync for background refresh. On a cold background launch the
    /// scene never activates, so ensure the saved budget is loaded (same path
    /// App Intents use) before syncing. Returns false when no budget is
    /// configured; true means a loaded budget attempted a sync — the server
    /// may still have been unreachable (SyncClient logs and retries later).
    func syncInBackground() async -> Bool {
        await ensureBudgetReady()
        guard let client = syncClient else {
            logger.debug("syncInBackground() skipped - no budget configured")
            return false
        }
        await client.automaticSync()
        syncStatus.lastSyncTime = Date()
        await refreshDataOnly()
        // Wallet feeds import in the same background window, so a purchase
        // reaches the budget — and can notify — without the app being opened.
        let walletTransactions = await autoSyncAppleWalletAccounts()
        await notifyAboutSyncedTransactions(additional: walletTransactions)
        // Drain the didSet badge writes before BackgroundRefresh calls
        // setTaskCompleted and iOS suspends us.
        await badgeWrite?.value
        return true
    }

    /// Single transaction by id (cache first, then database) for notification
    /// tap-through. Nil when it no longer exists.
    func transaction(withId id: String) async -> Transaction? {
        if let cached = transactions.first(where: { $0.id == id }) {
            return cached
        }
        guard let database else { return nil }
        return await (try? database.fetchTransaction(id: id)) ?? nil
    }

    /// Detect transactions that arrived via the sync just completed, combine
    /// them with any locally imported Wallet rows, and post one summary
    /// notification. Shared by the foreground and
    /// background sync paths so behavior is uniform: a foreground sync posts
    /// the same notification a background refresh would (NotificationRouter's
    /// willPresent shows it as a banner in-app) instead of silently consuming
    /// it. Opt-in and permission are enforced inside NewTransactionNotifier.
    func notifyAboutSyncedTransactions(additional: [Transaction] = []) async {
        await notifyAboutTransactions(detectNewTransactionsForNotification() + additional)
    }

    private func notifyAboutTransactions(_ fresh: [Transaction]) async {
        // The sync that just ran refreshed the accounts cache, so names are
        // current even on a cold background launch.
        let accountNames = accounts.reduce(into: [String: String]()) {
            $0[$1.id] = $1.name
        }
        await NewTransactionNotifier.notify(
            about: fresh,
            currencyCode: currencyCode,
            narrowSymbol: useNarrowCurrencySymbol,
            numberFormat: numberFormat,
            accountNames: accountNames,
            offBudgetAccountIds: offBudgetAccountIds
        )
    }

    /// Transactions that arrived via sync since the last check (advances the
    /// notification watermark). Errors are logged, not thrown — a failed
    /// detection must never take down the background refresh.
    func detectNewTransactionsForNotification() async -> [Transaction] {
        guard let database, let syncClient, let budgetId = currentBudgetId else { return [] }
        do {
            return try await NewTransactionDetector().detectNewTransactions(
                in: database, budgetId: budgetId, localNode: syncClient.nodeId
            )
        } catch {
            logger.error("New-transaction detection failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    // MARK: - Scheduled Transaction Posting

    /// One poster held per database, NOT one per call: `syncOnForeground()`
    /// can run twice concurrently (the cold-launch loadTask calls it while
    /// the scenePhase .active handler fires its own Task), and the poster's
    /// double-post reentrancy guard is per-instance. Cleared by `database`'s
    /// didSet whenever the database identity changes (budget switch, or the
    /// defensive close before re-import), so it can never pin a stale GRDB
    /// connection open.
    private var schedulePoster: SchedulePoster?
    private var scheduleNoticeDismissTask: Task<Void, Never>?

    /// The toast copy for a completed posting pass.
    static func schedulePostNoticeText(
        count: Int,
        locale: Locale = .autoupdatingCurrent,
        bundle: Bundle = .main
    ) -> String {
        ReportStrings.localized("Posted \(count) scheduled transactions", locale: locale, bundle: bundle)
    }

    /// Mirror sync state into the status object, and post due schedules
    /// whenever a sync completes successfully (.syncing → .idle; performSync
    /// is the only sender of that transition). loot-core runs its schedule
    /// service on every sync completion event, so posting must not depend on
    /// WHICH sync succeeded: before this hook existed the only trigger was
    /// inline in syncOnForeground(), and a foreground attempt that failed
    /// (network not up yet at wake) with the retry ladder succeeding seconds
    /// later — or a pull-to-refresh / background-push sync — never posted
    /// anything (GH #97).
    private func subscribeToSyncState() {
        syncStateCancellable = syncClient?.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                // The subject replays its current value on subscription; a
                // same-value write would still redraw the Settings sync section.
                guard let self, syncStatus.state != state else { return }
                let wasSyncing = syncStatus.state == .syncing
                syncStatus.state = state
                if state == .needsRedownload, redownloadPromptedBudgetId != currentBudgetId {
                    redownloadPromptedBudgetId = currentBudgetId
                    Task { await self.askToDownloadAgainWhenIdle() }
                }
                if wasSyncing, state == .idle {
                    Task { await self.postDueSchedulesAfterSync() }
                }
            }
    }

    /// Sink-triggered posting for syncs that finish outside
    /// syncOnForeground() — that path refreshes after posting itself; here
    /// nothing else would republish the register, so refresh when anything
    /// posted or advanced.
    private func postDueSchedulesAfterSync() async {
        let posted = await postDueSchedulesIfNeeded()
        let advanced = await advancePaidSchedules()
        if posted > 0 || advanced > 0 {
            await refreshDataOnly()
        }
    }

    @discardableResult
    private func advancePaidSchedules() async -> Int {
        await activeSchedulePoster()?.advancePaidSchedules() ?? 0
    }

    private func activeSchedulePoster() -> SchedulePoster? {
        guard let client = syncClient, let database else { return nil }
        // Lazy-create; no suspension between this check and the cache write,
        // so two MainActor-interleaved calls still share one instance.
        if let schedulePoster {
            return schedulePoster
        }
        let poster = SchedulePoster(database: database, actions: client)
        schedulePoster = poster
        return poster
    }

    @discardableResult
    private func postDueSchedulesIfNeeded() async -> Int {
        guard let budgetId = currentBudgetId,
              let poster = activeSchedulePoster() else { return 0 }
        let count = await poster.runIfNeeded(budgetId: budgetId)
        guard count > 0 else { return 0 }
        showNotice(Self.schedulePostNoticeText(count: count))
        return count
    }

    /// Shows `text` as the toast at the top of the screen for a few seconds.
    func showNotice(_ text: String) {
        schedulePostNotice = text
        scheduleNoticeDismissTask?.cancel()
        scheduleNoticeDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.schedulePostNotice = nil
        }
    }

    // MARK: - Scheduled Transactions

    /// Refresh the schedules cache and recompute every status. Statuses depend
    /// on today's date as well as on transactions, so they are derived here on
    /// every refresh rather than cached against a schedule row.
    func loadSchedules() async {
        scheduleLoadError = nil
        guard let database else {
            publishSchedules(([], [:], [:]))
            schedulesLoaded = true
            return
        }

        do {
            let fetched = try await fetchSchedules(
                database: database,
                upcomingLength: upcomingScheduledTransactionLength
            )
            guard self.database === database else { return }
            publishSchedules(fetched)
            schedulesLoaded = true
            await refreshGoalProgress()
        } catch is CancellationError {
            return
        } catch {
            guard self.database === database else { return }
            publishSchedules(([], [:], [:]))
            scheduleLoadError = error.localizedDescription
            schedulesLoaded = true
        }
    }

    func upcomingRegisterEntries(accountId: String? = nil) -> [UpcomingScheduleEntry] {
        ScheduleRegisterProjection.upcomingEntries(
            schedules: schedules,
            statuses: scheduleStatuses,
            accountId: accountId,
            activeAccountIds: Set(accounts.filter { !$0.closed }.map(\.id)),
            transferPayeeIds: Set(accountId.map { id in payees.filter { $0.transferAccountId == id }.map(\.id) } ?? []),
            startingBalance: accountId.flatMap { id in accounts.first { $0.id == id }?.balance },
            upcomingLength: upcomingScheduledTransactionLength
        )
    }

    private func publishSchedules(_ fetched: ([ScheduleSummary], [String: ScheduleStatus], [String: Set<DayDate>])) {
        assignIfChanged(\.schedules, fetched.0)
        assignIfChanged(\.scheduleStatuses, fetched.1)
        assignIfChanged(\.schedulePaymentDates, fetched.2)
    }

    private func fetchSchedules(database: BudgetDatabase, upcomingLength: String?) async throws
        -> ([ScheduleSummary], [String: ScheduleStatus], [String: Set<DayDate>]) {
        let loaded = try await database.fetchSchedules()
        let today = DayDate.today()
        let paid = try await database.fetchPaidScheduleIds(for: loaded, today: today)
        let paymentDates = try await database.fetchSchedulePaymentDates(for: loaded)
        var statuses: [String: ScheduleStatus] = [:]
        for schedule in loaded {
            statuses[schedule.id] = ScheduleStatusCalculator.status(
                nextDate: schedule.nextDate,
                completed: schedule.completed,
                hasTransaction: paid.contains(schedule.id),
                upcomingLength: schedule.customUpcomingLength ?? upcomingLength,
                today: today
            )
        }
        return (loaded.sorted(by: Self.scheduleOrder), statuses, paymentDates)
    }

    /// Loads the latest statement dues for all active credit cards.
    func loadCreditCardStatementDues(today: DayDate = .today()) async {
        guard let database else {
            assignIfChanged(\.creditCardStatementDues, [:])
            return
        }
        let fetched = await fetchCreditCardStatementDues(database: database, accounts: accounts,
                                                         configs: creditCardConfigs, today: today)
        guard self.database === database else { return }
        assignIfChanged(\.creditCardStatementDues, fetched)
    }

    private func fetchCreditCardStatementDues(database: BudgetDatabase, accounts: [Account],
                                              configs: [String: CreditCardConfig], today: DayDate = .today()) async
        -> [String: [CreditCardCycle.StatementDue]] {
        var requests: [(accountId: String, statementDate: DayDate, dueDate: DayDate, liveBalance: Int)] = []
        for account in accounts where !account.closed {
            guard let config = configs[account.id] else { continue }
            let cycle = CreditCardCycle(statementDay: config.statementDay, paymentDue: config.paymentDue)
            // Keep recent closed statements for the Bills history. The 60-day
            // maximum means these three cover every statement still pending.
            let recentStatements = cycle.recentStatementCycles(today: today).reversed()
            for statement in recentStatements {
                requests.append((account.id, statement.end, statement.dueDate, account.balance))
            }
            if !recentStatements.contains(where: { today <= $0.dueDate }) {
                requests.append((account.id, cycle.cycleRange(for: today).end, cycle.openCycleDueDate(for: today), account.balance))
            }
        }
        guard !requests.isEmpty else {
            return [:]
        }
        do {
            return try await database.fetchCreditCardStatementDues(for: requests, today: today)
        } catch {
            logger.error("Failed to load credit card statement dues: \(error, privacy: .public)")
            return [:]
        }
    }

    /// Explicit `sort_order` first (the web's manual ordering), then soonest
    /// next date, then name — so a budget that has never been reordered still
    /// reads sensibly.
    private static func scheduleOrder(_ a: ScheduleSummary, _ b: ScheduleSummary) -> Bool {
        switch (a.sortOrder, b.sortOrder) {
        case (let x?, let y?) where x != y: return x < y
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
        switch (a.nextDate, b.nextDate) {
        case (let x?, let y?) where x != y: return x < y
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
        return (a.name ?? "").localizedCaseInsensitiveCompare(b.name ?? "") == .orderedAscending
    }

    @discardableResult
    func createSchedule(fields: ScheduleFormFields) async throws -> String {
        try await createSchedules([fields])[0]
    }

    /// Create one or more schedules, refreshing once at the end. "Find
    /// schedules" creates a whole selection at a time, and a full refresh per
    /// schedule re-reads every account, transaction and payee for nothing.
    @discardableResult
    func createSchedules(_ fields: [ScheduleFormFields]) async throws -> [String] {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }

        var ids: [String] = []
        do {
            for field in fields {
                try await ids.append(syncClient.createSchedule(fields: field))
            }
        } catch {
            // Whatever got through is already on the server; show it before
            // surfacing the failure.
            await refreshDataOnly()
            throw error
        }
        await refreshDataOnly()
        return ids
    }

    func updateSchedule(
        _ schedule: ScheduleSummary,
        fields: ScheduleFormFields,
        resetNextDate: Bool = false
    ) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.updateSchedule(
            schedule, fields: fields, resetNextDate: resetNextDate
        )
        await refreshDataOnly()
    }

    func deleteSchedule(_ schedule: ScheduleSummary) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.deleteSchedule(schedule)
        // Removed here rather than pruned on load, so a schedule that merely hasn't loaded keeps its tile.
        AccountIconCustomizationStore.shared.setScheduleTile(
            icon: nil, tint: nil, budgetID: currentBudgetId, scheduleID: schedule.id
        )
        // The refresh re-reads the synced rows. Without this wait it can read the row before the clear lands
        // and apply the old tile back over the one just removed.
        await iconPushTask?.value
        await refreshDataOnly()
    }

    func skipScheduleNextDate(_ schedule: ScheduleSummary) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.skipScheduleNextDate(schedule)
        await refreshDataOnly()
    }

    func postScheduleTransaction(_ schedule: ScheduleSummary, today: Bool) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.postScheduleTransaction(schedule, today: today)
        // Right away rather than after the next sync, so this works offline.
        await advancePaidSchedules()
        await refreshDataOnly()
    }

    func setScheduleCompleted(_ schedule: ScheduleSummary, completed: Bool) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setScheduleCompleted(schedule, completed: completed)
        await refreshDataOnly()
    }

    func fetchScheduleTransactions(_ scheduleId: String) async -> [Transaction] {
        guard let database else { return [] }
        return (try? database.fetchTransactions(scheduleId: scheduleId)) ?? []
    }

    /// Link transactions to a schedule, or unlink them by passing nil.
    /// `transactions.schedule` is already a syncable field, so this needs no
    /// new write path. Reconciled rows stay locked, as in the other bulk edits.
    func linkTransactions(_ transactions: [Transaction], to scheduleId: String?) async throws {
        guard let database, let syncClient else { throw BudgetStoreError.syncNotConfigured }
        let editable = transactions.filter { !$0.reconciled }
        reportSkipped(locked: transactions.count - editable.count, unsupported: 0)
        guard !editable.isEmpty else { return }

        try database.setTransactionSchedule(
            transactionIds: editable.map(\.id), scheduleId: scheduleId
        )

        let updated = editable.map { transaction -> Transaction in
            var copy = transaction
            copy.schedule = scheduleId
            return copy
        }
        try await syncClient.updateTransactions(updated, changedFields: ["schedule"])
        await refreshDataOnly()
    }

    /// Scan transaction history for repeating payments.
    func discoverSchedules() async -> [ScheduleDiscovery.Proposal] {
        guard let database else { return [] }
        return await Self.runDiscovery(accounts: accounts, database: database)
    }

    /// The sweep is CPU-bound and would stutter the UI on the main actor.
    /// `@concurrent` hops it to the concurrent executor — under
    /// NONISOLATED_NONSENDING_BY_DEFAULT a plain `nonisolated async` function
    /// would inherit the caller's (main) actor. `BudgetDatabase` serialises
    /// its own reads through GRDB's queue, so calling it from here is safe.
    @concurrent
    private nonisolated static func runDiscovery(
        accounts: [Account],
        database: BudgetDatabase
    ) async -> [ScheduleDiscovery.Proposal] {
        (try? ScheduleDiscovery.discover(
            accounts: accounts,
            loadCandidates: { accountId, notBefore in
                try database.fetchDiscoveryTransactions(
                    accountId: accountId, notBefore: notBefore
                )
            },
            latestDate: { try database.latestTransactionDate(accountId: $0) }
        ))
            ?? []
    }

    // MARK: - Budget

    /// Most recently requested budget month. BudgetView owns the selected
    /// month (@State); this mirrors the latest request so an older in-flight
    /// fetch can't publish over a newer one after its await.
    private var requestedBudgetMonth: String?
    private var budgetMonthRequestGeneration = 0

    func fetchBudgetMonth(_ month: String) async {
        budgetMonthRequestGeneration += 1
        requestedBudgetMonth = month
        do {
            let fetched = try await database?.fetchBudgetMonth(month: month)
            // If a newer month was requested while we were fetching (rapid
            // month flips), this result is stale — drop it.
            guard requestedBudgetMonth == month else { return }
            currentBudgetMonth = fetched
        } catch is CancellationError {
            // Hosting view task cancelled (rapid month flips) — not an error.
        } catch {
            guard requestedBudgetMonth == month else { return }
            self.error = error.localizedDescription
        }
    }

    // MARK: - Budget Amounts

    /// One month's budget read without moving the Budget tab's
    /// `currentBudgetMonth`; nil when there is no database or the read fails.
    func budgetMonth(_ month: String) async -> BudgetMonth? {
        try? await database?.fetchBudgetMonth(month: month)
    }

    /// Prior category-month rows used for Quick Assign suggestions. Reading
    /// history never changes the displayed month or introduces new storage.
    func budgetHistory(for category: CategoryBudget, monthCount: Int = 3) async -> [CategoryBudget] {
        guard let database, monthCount > 0 else { return [] }
        var result: [CategoryBudget] = []
        var month = category.month
        for _ in 0..<monthCount {
            guard let previous = Self.shiftBudgetMonth(month, by: -1) else { break }
            month = previous
            guard let budget = try? await database.fetchBudgetMonth(month: previous),
                  let priorCategory = budget.allCategoryBudgets.first(where: {
                      $0.categoryId == category.categoryId
                  }) else { continue }
            result.append(priorCategory)
        }
        return result
    }

    /// Shift a "yyyy-MM" month key. Also backs the budget tab's month picker
    /// (`BudgetView.shiftMonth`), so the format logic lives in one place.
    /// Pure computation, so it stays callable off the main actor.
    nonisolated static func shiftBudgetMonth(_ month: String, by offset: Int) -> String? {
        let parts = month.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let monthNumber = Int(parts[1]),
              let date = Calendar.current.date(from: DateComponents(
                  year: year, month: monthNumber, day: 1
              )),
              let shifted = Calendar.current.date(byAdding: .month, value: offset, to: date)
        else { return nil }
        let components = Calendar.current.dateComponents([.year, .month], from: shifted)
        guard let shiftedYear = components.year, let shiftedMonth = components.month else { return nil }
        return String(format: "%04d-%02d", shiftedYear, shiftedMonth)
    }

    /// Parse the budget edit field ("25.50") into cents. Negative amounts
    /// (intentional overdraw, as Actual's web client allows) are only valid
    /// where the caller opts in — a transfer, for instance, must stay
    /// non-negative or it would silently reverse direction.
    static func budgetAmountCents(from string: String, allowNegative: Bool = false) throws -> Int {
        guard let dollars = Double(string),
              let cents = Transaction.cents(fromDollars: dollars),
              allowNegative || cents >= 0 else {
            throw BudgetStoreError.invalidAmount
        }
        return cents
    }

    /// Set the budgeted amount for a category, then refetch the month so the
    /// published Available/carryover figures recompute from the new value.
    func setBudgetAmount(month: String, categoryId: String, amountCents: Int) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        try await syncClient.setBudgetAmount(month: month, categoryId: categoryId, amount: amountCents)
        await fetchBudgetMonth(month)
    }

    /// Copy the visible budgeted amounts from the previous month. Tracking
    /// budgets also budget income categories; envelope budgets do not.
    func copyPreviousMonthBudget(month: String) async throws {
        guard let database, let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard let previousMonth = Self.shiftBudgetMonth(month, by: -1) else { return }
        let previous = try await database.fetchBudgetMonth(month: previousMonth)
        let budgets = previous.categoryBudgets.map {
            GoalTemplateEngine.BudgetWrite(category: $0.categoryId, amount: $0.budgeted)
        } + (previous.isTrackingBudget ? previous.incomeCategories.map {
            GoalTemplateEngine.BudgetWrite(category: $0.categoryId, amount: $0.budgeted)
        } : [])
        try await syncClient.applyGoalTemplateWrites(month: month, budgets: budgets, goals: [])
        await fetchBudgetMonth(requestedBudgetMonth ?? month)
    }

    /// Match upstream `budget/set-zero`: clear every live category, including
    /// hidden ones, but leave income alone unless this is a tracking budget.
    func setBudgetsToZero(month: String) async throws {
        guard let database, let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        let budget = try await database.fetchBudgetMonth(month: month)
        let categoryIds = budget.allCategoryBudgets.map(\.categoryId)
            + (budget.isTrackingBudget ? budget.allIncomeCategories.map(\.categoryId) : [])
        try await syncClient.applyGoalTemplateWrites(
            month: month,
            budgets: categoryIds.map { .init(category: $0, amount: 0) },
            goals: []
        )
        await fetchBudgetMonth(requestedBudgetMonth ?? month)
    }

    /// Turn "rollover overspending" on or off for a category (GH #372), then
    /// refetch the month so the published flag and Available recompute.
    /// Mirrors the web's balance menu: the flag is written from this month
    /// through the last month the web would have created, so both clients
    /// agree on which rows carry it. `now` pins the range's end for tests.
    func setBudgetCarryover(month: String, categoryId: String, enabled: Bool, now: Date = Date()) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        try await syncClient.setBudgetCarryover(
            months: Self.carryoverMonths(from: month, now: now, budgetMonths: budgetMonths), categoryIds: [categoryId], flag: enabled
        )
        await fetchBudgetMonth(month)
    }

    /// The months upstream `setCategoryCarryover` flags: `month` through the
    /// latest month in the web's sheet, which `createAllBudgets` extends to
    /// twelve months past today (`getBudgetRange`). A month already beyond
    /// that gets flagged alone. Pure, so it stays callable off the main actor.
    nonisolated static func carryoverMonths(
        from month: String, now: Date = Date(), budgetMonths: BudgetMonths = .calendar
    ) -> [String] {
        let latest = BudgetMonthMath.addMonths(budgetMonths.currentMonth(now), 12)
        let count = max(BudgetMonthMath.differenceInCalendarMonths(latest, month), 0)
        return (0...count).map { BudgetMonthMath.addMonths(month, $0) }
    }

    /// Hold part or all of this envelope month's To Budget for next month.
    func holdBudgetForNextMonth(month: String, amountCents: Int) async throws {
        guard let budget = currentBudgetMonth, budget.month == month, let toBudget = budget.toBudget, amountCents > 0 else { throw BudgetStoreError.invalidAmount }
        guard Self.isValidHoldAmount(amountCents, toBudget: toBudget) else { throw BudgetStoreError.transferAmountExceedsSource }
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setBudgetBuffer(month: month, amount: budget.buffered + amountCents)
        await fetchBudgetMonth(month)
    }

    nonisolated static func isValidHoldAmount(_ amountCents: Int, toBudget: Int) -> Bool {
        amountCents > 0 && toBudget > 0 && amountCents <= toBudget
    }

    func resetBudgetBuffer(month: String) async throws {
        guard currentBudgetMonth?.month == month else { throw BudgetStoreError.invalidAmount }
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setBudgetBuffer(month: month, amount: 0)
        await fetchBudgetMonth(month)
    }

    func disableAutomaticBudgetBuffer(month: String) async throws {
        guard currentBudgetMonth?.month == month else { throw BudgetStoreError.invalidAmount }
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.resetIncomeCarryover(month: month)
        await fetchBudgetMonth(month)
    }

    /// The moves Actual records in the month's note (GH #568): covering an
    /// overspent category or an overbudgeted month, and moving money out of a
    /// category. Handing out To Budget's own surplus isn't one of them.
    enum NotedBudgetMove {
        case cover
        case transfer
    }

    /// Move budgeted funds between categories (GH #128), nil meaning the
    /// month's "To Budget" pool on that side. Writes through the sync engine
    /// (optimistic local-first), then refetches the month so both categories'
    /// published Available figures recompute. A `notedMove` also adds its line
    /// to the month's note.
    func transferBudget(
        month: String,
        fromCategoryId: String?,
        toCategoryId: String?,
        amountCents: Int,
        notedMove: NotedBudgetMove? = nil
    ) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        guard amountCents > 0 else {
            throw BudgetStoreError.transferAmountNotPositive
        }
        // Also rejects To Budget on both sides (nil == nil) — a no-op request.
        guard fromCategoryId != toCategoryId else {
            throw BudgetStoreError.transferCategoriesMatch
        }
        try await syncClient.transferBudget(
            month: month,
            fromCategoryId: fromCategoryId,
            toCategoryId: toCategoryId,
            amount: amountCents,
            monthNoteLine: notedMove.flatMap {
                movementNoteLine($0, fromCategoryId: fromCategoryId, toCategoryId: toCategoryId, amountCents: amountCents)
            }
        )
        if notedMove != nil {
            dataVersion += 1
            await refreshGoalProgress()
        }
        await fetchBudgetMonth(month)
    }

    private func movementNoteLine(
        _ move: NotedBudgetMove,
        fromCategoryId: String?,
        toCategoryId: String?,
        amountCents: Int
    ) -> String? {
        let categories = categoryGroups.flatMap(\.categories)
        func name(_ id: String?, orPool pool: String) -> String? {
            guard let id else { return pool }
            return categories.first { $0.id == id }?.name
        }
        guard let from = name(fromCategoryId, orPool: "To Budget"),
              let to = name(toCategoryId, orPool: move == .cover ? "Overbudgeted" : "To Budget")
        else { return nil }
        // Actual writes the bare number, always with the decimals of the
        // currency: none for these three in its currencies list.
        let amount = CurrencyAmountFormat.string(
            cents: amountCents,
            currencyCode: "",
            narrowSymbol: false,
            wholeUnits: ["IRR", "JPY", "KRW"].contains(currencyCode),
            numberFormat: numberFormat
        )
        return EntityNote.movementLine(amount: amount, from: from, to: to, on: Date())
    }

    // MARK: - Goal Templates (budget goals, GH #371)

    /// Mirror of the web's `flags.goalTemplatesEnabled` synced preference.
    /// Gates all goal UI, exactly as the web's feature flag does.
    @Published private(set) var goalTemplatesEnabled = false {
        didSet {
            // With goals on, the Available tone the widgets show follows
            // each category's goal.
            guard oldValue != goalTemplatesEnabled else { return }
            publishWidgetSnapshot()
        }
    }

    enum GoalTemplateAction {
        case check
        case apply
        case overwrite
    }

    enum GoalTemplateOutcome: Equatable {
        case applied(Int)
        case upToDate
        case checkPassed
        case errors([String])
        case failed(String)
    }

    /// The two Experimental toggles' synced preference ids.
    enum FlagPreference {
        static let goalTemplates = "flags.goalTemplatesEnabled"
        static let goalTemplatesUI = "flags.goalTemplatesUIEnabled"
    }

    /// Non-zero while a write for that preference is in flight. The
    /// `preferences` row stays stale until the write lands, and the write
    /// itself publishes the new value, so a refresh must not put the old one
    /// back over it.
    private var flagWritesInFlight: [String: Int] = [:]

    /// Writes one of the goal-templates flags to the synced `preferences`
    /// table and publishes it, optimistically: the switch, and the value
    /// VoiceOver reads from it, have to follow the tap rather than a CRDT
    /// write that waits its turn on the SyncClient actor.
    private func setSyncedFlag(
        _ keyPath: ReferenceWritableKeyPath<BudgetStore, Bool>,
        id: String,
        enabled: Bool,
        errorFormat: String
    ) async {
        guard let syncClient else { return }
        let budgetId = currentBudgetId
        let activeDatabase = database
        let previous = self[keyPath: keyPath]
        self[keyPath: keyPath] = enabled
        flagWritesInFlight[id, default: 0] += 1
        do {
            try await syncClient.setPreference(id: id, value: enabled ? "true" : "false")
            flagWritesInFlight[id, default: 0] -= 1
        } catch {
            flagWritesInFlight[id, default: 0] -= 1
            // A newer write for this flag owns the value and its outcome.
            guard (flagWritesInFlight[id] ?? 0) == 0 else { return }
            // A budget switched under the write is not this switch's error.
            guard currentBudgetId == budgetId, let activeDatabase,
                  self.database === activeDatabase else { return }
            // The preference and CRDT message can commit before saving the
            // sync clock fails, so read the one row back instead of assuming
            // the rollback took — and publish once, not twice. A missing row
            // reads as off; only a failed read falls back to the old value.
            var stored: Bool?
            do {
                stored = try await activeDatabase.fetchPreference(id: id) == "true"
            } catch {
                // The read failed, so keep the value this write started from.
            }
            // A toggle that started during that read owns the value now.
            guard (flagWritesInFlight[id] ?? 0) == 0,
                  currentBudgetId == budgetId, self.database === activeDatabase else { return }
            self[keyPath: keyPath] = stored ?? previous
            self.error = String(format: errorFormat, error.localizedDescription)
        }
    }

    /// Flip the synced feature flag (the web's Settings → Experimental
    /// features toggle), so all clients agree on whether goals are on.
    func setGoalTemplatesEnabled(_ enabled: Bool) async {
        await setSyncedFlag(
            \.goalTemplatesEnabled,
            id: FlagPreference.goalTemplates,
            enabled: enabled,
            errorFormat: String(localized: "Failed to update goal templates setting: %@")
        )
        await refreshGoalProgress()
    }

    /// Check/apply/overwrite budget templates for a month — the port of
    /// upstream's `budget/check-templates`, `budget/apply-goal-template` and
    /// `budget/overwrite-goal-template` handlers. Passing `categoryId` scopes
    /// the run to one category (`budget/apply-single-category-template`),
    /// which always overwrites, hidden or not — same as the web. `categoryIds`
    /// scopes a month-style run (hidden categories skipped, apply vs overwrite
    /// honored) to one group's categories. Upstream's group action
    /// (`budget/apply-multiple-templates`) always overwrites; the app offers
    /// both, like the month menu, and `.overwrite` matches upstream.
    func runGoalTemplates(
        month: String,
        action: GoalTemplateAction,
        categoryId: String? = nil,
        categoryIds: Set<String>? = nil
    ) async -> GoalTemplateOutcome {
        guard let database, let syncClient else {
            return .failed(BudgetStoreError.syncNotConfigured.localizedDescription)
        }
        do {
            let rows = try await database.fetchGoalTemplateCategories()
            let schedules = try await database.fetchSchedules()
                .filter { $0.name?.isEmpty == false }
                .map {
                    GoalScheduleInfo(
                        id: $0.id, name: $0.name, completed: $0.completed,
                        amount: $0.amount, dateCondition: $0.dateCondition
                    )
                }

            // Notes → templates. UI-managed categories (web template editor)
            // keep their stored goal_def untouched.
            var parsedNotes: [String: [GoalTemplate]] = [:]
            for row in rows where !row.sourceIsUI {
                if let note = row.note, GoalTemplateNotes.noteHasTemplates(note) {
                    let templates = GoalTemplateNotes.parseTemplates(fromNote: note)
                    if !templates.isEmpty {
                        parsedNotes[row.id] = templates
                    }
                }
            }

            if action == .check {
                return checkOutcome(rows: rows, parsedNotes: parsedNotes, schedules: schedules)
            }

            let scope: (String) -> Bool = if let categoryId {
                { $0 == categoryId }
            } else if let categoryIds {
                { categoryIds.contains($0) }
            } else {
                { _ in true }
            }

            // Store the parsed notes into goal_def (upstream storeTemplates),
            // skipping unchanged categories to avoid CRDT churn — the end
            // state is identical.
            var storeUpdates: [(categoryId: String, goalDef: String?)] = []
            for row in rows where scope(row.id) {
                guard let templates = parsedNotes[row.id] else { continue }
                let stored = row.goalDef.flatMap(GoalTemplate.decodeArray(fromJSON:))
                if stored != templates, let encoded = GoalTemplate.encodeArray(templates) {
                    storeUpdates.append((row.id, encoded))
                }
            }
            try await syncClient.storeGoalDefs(storeUpdates)

            // Orphaned defs: notes-managed categories whose notes lost their
            // templates (upstream resetCategoryGoalDefsWithNoTemplates).
            let resetIds = rows.filter {
                scope($0.id) && !$0.sourceIsUI && $0.goalDef != nil && parsedNotes[$0.id] == nil
            }.map(\.id)
            try await database.resetGoalDefs(categoryIds: resetIds)

            // Effective templates per category after the store above.
            var categoryTemplates: [String: [GoalTemplate]] = parsedNotes
            for row in rows where row.sourceIsUI {
                if let stored = row.goalDef.flatMap(GoalTemplate.decodeArray(fromJSON:)),
                   !stored.isEmpty {
                    categoryTemplates[row.id] = stored
                }
            }
            categoryTemplates = categoryTemplates.filter { scope($0.key) }

            // A loan whose target is snoozed contributes nothing this month:
            // YNAB's "skip a payment" without tearing the target down and
            // rebuilding it next month. A snooze is a whole-budget skip; a
            // run for one category is an explicit request, so it goes through.
            let snoozed = categoryId == nil ? snoozedLoanCategoryIds(inMonth: month) : []
            if !snoozed.isEmpty {
                categoryTemplates = categoryTemplates.filter { !snoozed.contains($0.key) }
            }

            let sheet = try await database.fetchGoalTemplateSheet(month: month)
            let allCategories = rows.map {
                GoalTemplateCategory(id: $0.id, name: $0.name, isIncome: $0.isIncome)
            }
            let processCategories: [GoalTemplateCategory] = if let categoryId {
                rows
                    .filter { $0.id == categoryId }
                    .map { GoalTemplateCategory(id: $0.id, name: $0.name, isIncome: $0.isIncome) }
            } else {
                rows
                    .filter { scope($0.id) && !$0.hidden && !$0.groupHidden && (sheet.isTracking || !$0.isIncome) }
                    .map { GoalTemplateCategory(id: $0.id, name: $0.name, isIncome: $0.isIncome) }
            }

            let result = GoalTemplateEngine.run(
                month: month,
                force: action == .overwrite || categoryId != nil,
                categoryTemplates: categoryTemplates,
                categories: processCategories,
                allCategories: allCategories,
                schedules: schedules,
                sheet: sheet
            )

            switch result {
            case .errors(let errors):
                return .errors(errors)
            case .upToDate(let goalResets):
                try await syncClient.applyGoalTemplateWrites(
                    month: month, budgets: [], goals: goalResets
                )
                if !goalResets.isEmpty {
                    await fetchBudgetMonth(month)
                }
                return .upToDate
            case .applied(let count, let budgets, let goals):
                try await syncClient.applyGoalTemplateWrites(
                    month: month, budgets: budgets, goals: goals
                )
                await fetchBudgetMonth(month)
                return .applied(count)
            }
        } catch {
            logger.error("Goal template run failed: \(error.localizedDescription, privacy: .public)")
            return .failed(error.localizedDescription)
        }
    }

    enum CleanupOutcome {
        case completed(CleanupEngine.Notification)
        case failed(String)
    }

    /// Run Actual's end-of-month cleanup for one budget month. Notes-managed
    /// definitions are refreshed first, then every budget change is written
    /// through the same optimistic CRDT batch as goal templates.
    func runCleanup(month: String) async -> CleanupOutcome {
        guard let database, let syncClient else {
            return .failed(BudgetStoreError.syncNotConfigured.localizedDescription)
        }
        do {
            let rows = try await database.fetchGoalTemplateCategories()
            let existingGroups = try await database.fetchCleanupGroups()
            var groupIdsByName = Dictionary(
                existingGroups.map { ($0.name.lowercased(), $0.id) },
                uniquingKeysWith: { first, _ in first }
            )
            var groupNamesById = Dictionary(
                existingGroups.map { ($0.id, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )
            var parsedByCategory: [String: [CleanupNotes.ParsedRow]] = [:]
            var neededGroupNames: [String: String] = [:]

            for row in rows where !row.sourceIsUI {
                let parsed = row.note.map(CleanupNotes.parseRows(fromNote:)) ?? []
                parsedByCategory[row.id] = parsed
                for name in parsed.compactMap(\.groupName) {
                    neededGroupNames[name.lowercased(), default: name] = name
                }
            }

            for (key, name) in neededGroupNames.sorted(by: { $0.key < $1.key })
                where groupIdsByName[key] == nil {
                let id = try await resolveCleanupGroup(name: name)
                try await syncClient.upsertCleanupGroup(id: id, name: name)
                groupIdsByName[key] = id
                groupNamesById[id] = name
            }

            var cleanupByCategory: [String: [CleanupTemplate]] = [:]
            var updates: [(categoryId: String, cleanupDef: String?)] = []
            for row in rows {
                let cleanup: [CleanupTemplate]
                if row.sourceIsUI {
                    cleanup = row.cleanupDef.flatMap(CleanupTemplate.decodeArray(fromJSON:)) ?? []
                } else {
                    cleanup = CleanupNotes.toTemplates(parsedByCategory[row.id] ?? []) {
                        groupIdsByName[$0.lowercased()]
                    }
                    let stored = row.cleanupDef.flatMap(CleanupTemplate.decodeArray(fromJSON:)) ?? []
                    if stored != cleanup || (cleanup.isEmpty && row.cleanupDef != nil) {
                        updates.append((
                            row.id,
                            cleanup.isEmpty ? nil : CleanupTemplate.encodeArray(cleanup)
                        ))
                    }
                }
                cleanupByCategory[row.id] = cleanup
            }
            try await syncClient.storeCleanupDefs(updates)
            try await database.tombstoneOrphanCleanupGroups()

            let result = try await CleanupEngine.run(
                month: month,
                categories: rows.map {
                    .init(
                        id: $0.id, name: $0.name, isIncome: $0.isIncome,
                        cleanup: cleanupByCategory[$0.id] ?? []
                    )
                },
                groupNames: groupNamesById,
                sheet: database.fetchGoalTemplateSheet(month: month)
            )
            try await syncClient.applyGoalTemplateWrites(
                month: month,
                budgets: result.budgets,
                goals: result.goals,
                writeFalseLongGoalsAsZero: true
            )
            await fetchBudgetMonth(month)
            return .completed(result.notification)
        } catch {
            logger.error("Cleanup run failed: \(error.localizedDescription, privacy: .public)")
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Automation editor (goalTemplatesUIEnabled beta)

    /// Mirror of the web's `flags.goalTemplatesUIEnabled` synced preference —
    /// gates the visual automations editor, on top of goalTemplatesEnabled.
    @Published private(set) var goalTemplatesUIEnabled = false

    func setGoalTemplatesUIEnabled(_ enabled: Bool) async {
        await setSyncedFlag(
            \.goalTemplatesUIEnabled,
            id: FlagPreference.goalTemplatesUI,
            enabled: enabled,
            errorFormat: String(localized: "Failed to update automations setting: %@")
        )
    }

    /// Everything the automations editor needs for one category — the port
    /// of BudgetAutomationsModal's load phase.
    struct AutomationEditorData {
        var categoryName = ""
        var entries: [AutomationEntry] = []
        var cleanup = CleanupConfig()
        /// Notes-managed category: saving from the editor migrates it to UI
        /// management, with a warning shown first (web parity).
        var needsMigration = false
        /// The note's original template/cleanup lines, for the warning box.
        var originalNoteLines = ""
        /// Templates contain an error row the editor can't represent — the
        /// web refuses to open the editor in this state.
        var hasUnsupportedTemplates = false
        var existingNote = ""
        var schedules: [GoalScheduleInfo] = []
        /// Percentage sources: special aliases plus income categories.
        var incomeSources: [(id: String, name: String)] = []
        var categoryNames: [String: String] = [:]
        var cleanupGroups: [(id: String, name: String)] = []
        /// Dry-run inputs, fetched once at load: unsaved edits stay local to
        /// the editor, so the sheet snapshot can't drift while it's open.
        var category = GoalTemplateCategory(id: "", name: "", isIncome: false)
        var allCategories: [GoalTemplateCategory] = []
        var sheet = GoalTemplateSheet()
    }

    func loadAutomationEditor(categoryId: String, month: String) async throws -> AutomationEditorData {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let rows = try await database.fetchGoalTemplateCategories()
        guard let row = rows.first(where: { $0.id == categoryId }) else {
            throw BudgetStoreError.syncNotConfigured
        }

        var data = AutomationEditorData()
        data.categoryName = row.name
        data.needsMigration = !row.sourceIsUI
        data.existingNote = row.note ?? ""
        data.schedules = try await database.fetchSchedules()
            .filter { $0.name?.isEmpty == false }
            .map {
                GoalScheduleInfo(
                    id: $0.id, name: $0.name, completed: $0.completed,
                    amount: $0.amount, dateCondition: $0.dateCondition
                )
            }
        data.categoryNames = Dictionary(
            uniqueKeysWithValues: rows.map { ($0.id, $0.name) }
        )
        data.incomeSources = rows.filter(\.isIncome).map { ($0.id, $0.name) }
        data.cleanupGroups = try await database.fetchCleanupGroups()
        data.category = GoalTemplateCategory(id: row.id, name: row.name, isIncome: row.isIncome)
        data.allCategories = rows.map {
            GoalTemplateCategory(id: $0.id, name: $0.name, isIncome: $0.isIncome)
        }
        data.sheet = try await database.fetchGoalTemplateSheet(month: month)

        var templates: [GoalTemplate]
        var cleanup: [CleanupTemplate]
        if data.needsMigration {
            templates = (row.note).map(GoalTemplateNotes.parseTemplates(fromNote:)) ?? []
            let parsedRows = (row.note).map(CleanupNotes.parseRows(fromNote:)) ?? []
            // Resolve note-based pool names locally. New or tombstoned pools
            // are written only if the user saves the editor.
            let neededNames = Set(parsedRows.compactMap(\.groupName))
            var nameToId = Dictionary(
                data.cleanupGroups.map { ($0.name.lowercased(), $0.id) },
                uniquingKeysWith: { first, _ in first }
            )
            for name in neededNames where nameToId[name.lowercased()] == nil {
                let id = try await resolveCleanupGroup(name: name)
                nameToId[name.lowercased()] = id
                data.cleanupGroups.append((id, name))
            }
            cleanup = CleanupNotes.toTemplates(parsedRows) { nameToId[$0.lowercased()] }
            data.originalNoteLines = (row.note ?? "")
                .components(separatedBy: "\n")
                .filter {
                    let trimmed = $0.trimmingCharacters(in: .whitespaces)
                    return trimmed.hasPrefix("#template") || trimmed.hasPrefix("#goal")
                        || trimmed.lowercased().hasPrefix("#cleanup")
                }
                .joined(separator: "\n")
        } else {
            templates = row.goalDef.flatMap(GoalTemplate.decodeArray(fromJSON:)) ?? []
            cleanup = row.cleanupDef.flatMap(CleanupTemplate.decodeArray(fromJSON:)) ?? []
        }

        data.hasUnsupportedTemplates = templates.contains { $0.type == .error }

        // Text templates address income categories by name; the editor works
        // with ids (web resolves the same way before building entries).
        // Duplicate names are possible (categories in different groups);
        // resolve to the first match rather than trapping.
        let incomeNameToId = Dictionary(
            data.incomeSources.map { ($0.name.lowercased(), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        templates = templates.map { template in
            guard template.type == .percentage, let source = template.category,
                  let id = incomeNameToId[source.lowercased()] else { return template }
            var resolved = template
            resolved.category = id
            return resolved
        }

        if !data.hasUnsupportedTemplates {
            data.entries = BudgetAutomations.migrateToEntries(
                templates, schedules: data.schedules, currentMonth: currentMonthString()
            )
        }
        data.cleanup = CleanupConfig.from(cleanup: cleanup)
        return data
    }

    /// Projected budgeted amount and per-entry contributions — the editor's
    /// live "Estimated monthly total" (upstream dry-run-category-template).
    /// Pure computation over the load-time snapshot, so it can run on every
    /// (debounced) edit without touching the database.
    func dryRunAutomations(
        month: String,
        data: AutomationEditorData,
        templates: [GoalTemplate]
    ) -> (budgeted: Int, perTemplate: [Int]) {
        GoalTemplateEngine.dryRun(
            month: month,
            category: data.category,
            templates: templates,
            allCategories: data.allCategories,
            schedules: data.schedules,
            sheet: data.sheet
        )
    }

    /// Save the editor's automations as UI-managed (source 'ui'), which is
    /// also what completes a notes → UI migration.
    func saveAutomations(
        categoryId: String,
        templates: [GoalTemplate],
        cleanup: [CleanupTemplate],
        cleanupGroups: [(id: String, name: String)]
    ) async throws {
        guard let database, let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        try await persistCleanupGroups(cleanup, named: cleanupGroups)
        try await syncClient.storeCategoryAutomations(
            categoryId: categoryId,
            goalDef: templates.isEmpty ? nil : GoalTemplate.encodeArray(templates),
            cleanupDef: cleanup.isEmpty ? nil : CleanupTemplate.encodeArray(cleanup),
            source: "ui"
        )
        dataVersion += 1
        await refreshGoalProgress()
        try await database.tombstoneOrphanCleanupGroups()
    }

    /// Resolve a cleanup pool for local editor state without writing it.
    func resolveCleanupGroup(name: String) async throws -> String {
        guard let database else { throw BudgetStoreError.syncNotConfigured }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let id = try await database.findCleanupGroupId(named: trimmed) {
            return id
        }
        return UUID().uuidString.lowercased()
    }

    private func persistCleanupGroups(
        _ cleanup: [CleanupTemplate],
        named groups: [(id: String, name: String)]
    ) async throws {
        guard let database, let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        let referenced = Set(cleanup.compactMap(\.groupId))
        let live = try await Set(database.fetchCleanupGroups().map(\.id))
        for group in groups where referenced.contains(group.id) && !live.contains(group.id) {
            try await syncClient.upsertCleanupGroup(id: group.id, name: group.name)
        }
    }

    /// The un-migrate note preview: existing note merged with the rendered
    /// `#template`/`#goal`/`#cleanup` lines the automations produce.
    func renderUnmigrateNote(
        data: AutomationEditorData,
        templates: [GoalTemplate],
        cleanup: [CleanupTemplate]
    ) -> String {
        let categoryName: (String) -> String? = { data.categoryNames[$0] }
        let groupName: (String) -> String? = { id in
            data.cleanupGroups.first { $0.id == id }?.name
        }
        let rendered = [
            AutomationSentences.renderNoteTemplates(templates, categoryName: categoryName),
            CleanupNotes.toNotes(cleanup, groupName: groupName),
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        return AutomationSentences.mergeIntoNote(
            existingNote: data.existingNote, rendered: rendered
        )
    }

    /// Hand a UI-managed category back to notes: save the edited note, clear
    /// the UI defs, and re-derive goal_def/cleanup_def from the note — the
    /// web's "Save notes & un-migrate".
    func unmigrateAutomations(categoryId: String, note: String) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try await syncClient.setNote(id: categoryId, note: note)

        let templates = GoalTemplateNotes.noteHasTemplates(note)
            ? GoalTemplateNotes.parseTemplates(fromNote: note) : []
        let cleanupRows = CleanupNotes.parseRows(fromNote: note)
        var cleanup: [CleanupTemplate] = []
        var cleanupGroups: [(id: String, name: String)] = []
        if !cleanupRows.isEmpty {
            let neededNames = Set(cleanupRows.compactMap(\.groupName))
            var nameToId: [String: String] = [:]
            if let database {
                for group in try await database.fetchCleanupGroups() {
                    nameToId[group.name.lowercased()] = group.id
                    cleanupGroups.append(group)
                }
            }
            for name in neededNames where nameToId[name.lowercased()] == nil {
                let id = try await resolveCleanupGroup(name: name)
                nameToId[name.lowercased()] = id
                cleanupGroups.append((id, name))
            }
            cleanup = CleanupNotes.toTemplates(cleanupRows) { nameToId[$0.lowercased()] }
            try await persistCleanupGroups(cleanup, named: cleanupGroups)
        }

        try await syncClient.storeCategoryAutomations(
            categoryId: categoryId,
            goalDef: templates.isEmpty ? nil : GoalTemplate.encodeArray(templates),
            cleanupDef: cleanup.isEmpty ? nil : CleanupTemplate.encodeArray(cleanup),
            source: "notes"
        )
        dataVersion += 1
        await refreshGoalProgress()
        try await database?.tombstoneOrphanCleanupGroups()
    }

    /// Port of upstream `checkTemplateNotes`: surface unparseable lines and
    /// schedule templates naming schedules that don't exist.
    private func checkOutcome(
        rows: [BudgetDatabase.GoalTemplateCategoryRow],
        parsedNotes: [String: [GoalTemplate]],
        schedules: [GoalScheduleInfo]
    ) -> GoalTemplateOutcome {
        let scheduleNames = Set(schedules.compactMap(\.name))
        var errors: [String] = []
        for row in rows {
            guard let templates = parsedNotes[row.id] else { continue }
            for template in templates {
                if template.type == .error {
                    if let message = template.error, message.contains("adjustment") {
                        errors.append("\(row.name): \(template.line ?? "")\nError: \(message)")
                    } else {
                        errors.append("\(row.name): \(template.line ?? "")")
                    }
                } else if template.type == .schedule, let name = template.name,
                          !scheduleNames.contains(name) {
                    errors.append("\(row.name): Schedule \"\(name)\" does not exist")
                }
            }
        }
        return errors.isEmpty ? .checkPassed : .errors(errors)
    }

    // MARK: - Notes

    /// Load the note for a category (GH #131) or account (GH #198), keyed by
    /// that row's id. Reported as `.unsupported` when no budget file is open,
    /// the file has no `notes` table, or the read fails — the note affordance
    /// hides itself in all three cases, which is the right outcome for each and
    /// beats surfacing a banner over a secondary field.
    func fetchNote(id: String) async -> EntityNote {
        guard let database else { return .unsupported }
        do {
            return try await database.fetchNote(id: id)
        } catch {
            logger.error("Failed to read note: \(error.localizedDescription, privacy: .public)")
            return .unsupported
        }
    }

    /// Save a note, syncing back to Actual (GH #131, #198). An empty string
    /// clears it. Throws so the caller can keep the editor open and show the
    /// failure rather than silently dropping what the user typed.
    func saveNote(id: String, note: String) async throws {
        guard let syncClient else {
            throw BudgetStoreError.syncNotConfigured
        }
        try await syncClient.setNote(id: id, note: note)
        dataVersion += 1
        await refreshGoalProgress()
    }

    // MARK: - Rules

    /// Live rules in engine order (GH #222). Loaded on demand by the Rules
    /// screen rather than at budget load — most sessions never open it.
    @Published private(set) var rules: [Rule] = []
    /// Rules a schedule owns: editable, but not deletable, same as upstream.
    @Published private(set) var scheduleOwnedRuleIds: Set<String> = []
    /// False when the open budget file predates the `rules` table, which hides
    /// the whole feature rather than failing at save time.
    @Published private(set) var rulesSupported = false

    func ruleSuggestions() async -> [RuleSuggestion] {
        guard let database, let budgetId = currentBudgetId else { return [] }
        // Read persisted history without changing the shared undo stack.
        let history = HistoryStore()
        history.load(budgetID: budgetId)
        let edits = RuleSuggestion.corrections(in: history.actions)
        // Check the full history only for payees with enough distinct corrections.
        let payeeIds = Dictionary(grouping: edits.values, by: \.payeeId).compactMap { id, rows in
            rows.count >= 3 ? id : nil
        }
        guard !payeeIds.isEmpty, (try? database.rulesTableExists()) == true,
              let live = try? await database.fetchTransactions(payeeIds: payeeIds),
              let existing = try? await database.fetchRulesRanked(),
              currentBudgetId == budgetId, self.database === database else { return [] }
        let validPayees = Set(payees.filter { !$0.tombstone && $0.transferAccountId == nil }.map(\.id))
        let validCategories = Set(categoryGroups.filter { !$0.hidden }.flatMap(\.categories).filter { !$0.hidden }.map(\.id))
        let dismissed = SmartInboxItem.dismissed(in: budgetId)
        return RuleSuggestion.candidates(
            edits: edits, live: live, rules: existing, context: RuleContext(accounts: accounts)
        ).filter {
            validPayees.contains($0.id) && validCategories.contains($0.categoryId) &&
                !dismissed.contains($0.dismissalId)
        }
    }

    func loadRules() async {
        guard let database else {
            rules = []
            scheduleOwnedRuleIds = []
            rulesSupported = false
            return
        }
        do {
            rulesSupported = try database.rulesTableExists()
            rules = rulesSupported ? try await database.fetchRulesRanked() : []
            scheduleOwnedRuleIds = (try? database.scheduleOwnedRuleIds()) ?? []
        } catch {
            logger.error("loadRules failed: \(error.localizedDescription, privacy: .public)")
            rules = []
            scheduleOwnedRuleIds = []
        }
    }

    /// Create or update a rule. Validation mirrors upstream `rule-validate`:
    /// a rule needs at least one condition and one action, and every condition
    /// must use an operator its field supports.
    func saveRule(_ rule: Rule) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        try Self.validate(rule)
        try await syncClient.saveRule(rule)
        await loadRules()
    }

    /// Delete a rule. Refuses when a schedule owns it, like upstream's
    /// `deleteRule`, which returns false rather than orphaning the schedule.
    func deleteRule(_ rule: Rule) async throws {
        guard let syncClient else { throw BudgetStoreError.syncNotConfigured }
        guard !scheduleOwnedRuleIds.contains(rule.id) else {
            throw BudgetStoreError.ruleOwnedBySchedule
        }
        try await syncClient.deleteRule(rule)
        await loadRules()
    }

    static func validate(_ rule: Rule) throws {
        guard !rule.conditions.isEmpty else { throw BudgetStoreError.ruleNeedsCondition }
        guard !rule.actions.isEmpty else { throw BudgetStoreError.ruleNeedsAction }
        guard rule.isSerializable else { throw BudgetStoreError.ruleNotSerializable }

        for condition in rule.conditions {
            guard RuleSchema.isValidOp(field: condition.field, op: condition.op) else {
                throw BudgetStoreError.ruleInvalidCondition(field: condition.field, op: condition.op)
            }
            // Upstream's Condition constructor rejects empty values for
            // non-nullable types, and empty arrays for oneOf/notOneOf.
            switch condition.op {
            case "oneOf", "notOneOf":
                guard condition.value.listValue?.isEmpty == false else {
                    throw BudgetStoreError.ruleEmptyValue(field: condition.field)
                }
            case "onBudget", "offBudget":
                break
            case "isbetween":
                // Upstream's parse asserts a `{num1, num2}` payload; anything
                // else makes `makeRule` return null and the whole rule vanish
                // from the web client.
                guard condition.value.betweenValue != nil else {
                    throw BudgetStoreError.ruleEmptyValue(field: condition.field)
                }
            default:
                let type = RuleSchema.fieldType(condition.field)
                if type == .number || type == .date || type == .boolean {
                    guard !condition.value.isNull else {
                        throw BudgetStoreError.ruleEmptyValue(field: condition.field)
                    }
                }
                // A date condition needs a full YYYY-MM-DD for the comparison
                // ops; `is` also accepts a month or a year, matching upstream's
                // parseDateString.
                if type == .date {
                    let digits = (condition.value.stringValue ?? "")
                        .replacingOccurrences(of: "-", with: "")
                    let allowed = condition.op == "is" ? [4, 6, 8] : [8]
                    guard allowed.contains(digits.count), Int(digits) != nil else {
                        throw BudgetStoreError.ruleEmptyValue(field: condition.field)
                    }
                }
                if ["contains", "doesNotContain", "matches", "hasTags", "hasAnyTag", "hasNoneOfTags"].contains(condition.op) {
                    guard let text = condition.value.stringValue, !text.isEmpty else {
                        throw BudgetStoreError.ruleEmptyValue(field: condition.field)
                    }
                    // Upstream doesn't check this — a bad pattern just fails
                    // silently at apply time. Catching it here is the one place
                    // the user can still do something about it. Compile the
                    // lowercased pattern, which is what the engine will run.
                    if condition.op == "matches" {
                        // No timeout exists for NSRegularExpression, so a
                        // pathological pattern would wedge the sync actor it
                        // runs on. A length bound doesn't make that impossible,
                        // but it rules out the pasted-blob case; the web app has
                        // the same exposure.
                        guard text.count <= 500, (try? NSRegularExpression(pattern: text.lowercased())) != nil else {
                            throw BudgetStoreError.ruleInvalidPattern(pattern: text)
                        }
                    }
                }
            }
        }

        for action in rule.actions where action.op == "set" {
            guard let field = action.field, RuleSchema.fieldType(field) != nil else {
                throw BudgetStoreError.ruleInvalidAction
            }
            // Upstream: `account` may never be set to nothing.
            if field == "account", action.value.stringValue?.isEmpty != false {
                throw BudgetStoreError.ruleEmptyValue(field: field)
            }
        }
    }

    /// Names for everything a rule summary might reference.
    var ruleSummary: RuleSummary {
        let categories = categoryGroups.flatMap(\.categories)
        return RuleSummary(
            names: .init(
                payees: Dictionary(payees.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                categories: Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                categoryGroups: Dictionary(categoryGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                accounts: Dictionary(accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
                accountGroups: Dictionary(accountGroups.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            ),
            formatAmount: { [weak self] cents, locale in
                self?.formatCurrency(cents, locale: locale) ?? "\(cents)"
            }
        )
    }

    // MARK: - Currency Formatting

    /// Format an amount in cents to a currency string using the budget's currency.
    /// - Parameter cents: Amount in cents (e.g., 1050 = $10.50)
    /// - Returns: Formatted currency string (e.g., "$10.50")
    func formatCurrency(_ cents: Int) -> String {
        formatCurrency(cents, locale: .autoupdatingCurrent)
    }

    func formatCurrency(_ cents: Int, locale: Locale) -> String {
        CurrencyAmountFormat.string(cents: cents, currencyCode: currencyCode,
                                    narrowSymbol: useNarrowCurrencySymbol,
                                    numberFormat: numberFormat, locale: locale)
    }

    /// Like `formatCurrency`, but rounded to whole units (e.g., "$1,051").
    /// Used for compact chart annotations where cents add noise.
    func formatCurrencyWholeUnits(_ cents: Int) -> String {
        formatCurrencyWholeUnits(cents, locale: .autoupdatingCurrent)
    }

    func formatCurrencyWholeUnits(_ cents: Int, locale: Locale) -> String {
        CurrencyAmountFormat.string(cents: cents, currencyCode: currencyCode,
                                    narrowSymbol: useNarrowCurrencySymbol, wholeUnits: true,
                                    numberFormat: numberFormat, locale: locale)
    }

    // MARK: - Helpers

    /// Upstream's currentDay() format, used for metadata.json's lastUploaded.
    private static let yearMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// This month's and last month's net spending per category, each from
    /// its 1st through today's day number: on Nov 25 that's Nov 1–25 against
    /// Oct 1–25, and Mar 31 clamps last month to Feb 28. Same rules as
    /// BudgetMonth.totalSpent (split-aware, on-budget accounts, refunds net
    /// out) over `categoryIds`, so month-to-date compares like for like and a
    /// transaction dated later this month stays out of both sides. When the
    /// budget follows the month start day, both months start on it instead.
    nonisolated static func monthToDateSpending(
        in database: BudgetDatabase,
        categoryIds: [String],
        now: Date,
        months: BudgetMonths = .calendar,
        budgetMonths: BudgetMonths? = nil
    ) async throws -> MonthToDateSpending {
        let visible = Set(categoryIds)
        let today = DayDate.today(now: now)
        func spent(in month: String, through day: DayDate, months: BudgetMonths) async throws -> [String: Int] {
            // The grouped read covers every category; keep the visible ones.
            try await database.spentByCategory(month: month, through: day.yyyymmdd, months: months)
                .filter { visible.contains($0.key) }
        }
        let month = months.currentMonth(now)
        let lastMonth = BudgetMonthMath.prevMonth(month)
        let thisMonth = try await spent(in: month, through: today, months: months)
        var budgetTotal: Int?
        if let budgetMonths, budgetMonths != months {
            budgetTotal = try await spent(in: budgetMonths.currentMonth(now), through: today, months: budgetMonths).values.reduce(0, +)
        }
        guard let period = months.period(month), let lastPeriod = months.period(lastMonth) else {
            return MonthToDateSpending(thisMonth: thisMonth, lastMonth: [:], budgetMonth: budgetTotal)
        }
        // As many days in; the month's end stops it in a shorter month.
        let sameDay = lastPeriod.lowerBound.adding(days: period.lowerBound.days(until: today))
        return try await MonthToDateSpending(
            thisMonth: thisMonth, lastMonth: spent(in: lastMonth, through: sameDay, months: months), budgetMonth: budgetTotal
        )
    }

    /// The months the spending widgets count: the budget's when it follows the month start day, else the
    /// reports'.
    var spendingMonths: BudgetMonths {
        spendingMonths(budget: budgetMonths)
    }

    private func spendingMonths(budget: BudgetMonths) -> BudgetMonths {
        budget.followsMonthStart ? budget : BudgetMonths(reportRule: monthStartRule)
    }

    /// Applies a month start changed in Settings without waiting for the next refresh.
    func monthStartRuleChanged() async {
        if budgetMonths.followsMonthStart {
            await reconcileSyncedAppearance()
        } else {
            await refreshWidgetSpending()
        }
    }

    /// Counts the spending widgets again for a new month start.
    private func refreshWidgetSpending() async {
        guard let database, let month = widgetBudgetMonth, !budgetMonths.followsMonthStart else { return }
        let months = spendingMonths
        let spending = try? await Self.monthToDateSpending(
            in: database, categoryIds: month.categoryBudgets.map(\.categoryId), now: Date(),
            months: months, budgetMonths: budgetMonths
        )
        // A later change or refresh counts for itself.
        guard self.database === database, months == spendingMonths else { return }
        widgetMonthToDateSpending = spending
        publishWidgetSnapshot()
    }

    /// The budget month today counts in.
    func currentMonthString() -> String {
        budgetMonths.currentMonth()
    }

    /// Takes newly read budget months. Whoever is looking at the current month stays on it: with day 25,
    /// Dec 10 moves from December to November.
    private func adoptBudgetMonths(_ months: BudgetMonths) {
        guard months != budgetMonths else { return }
        let before = currentMonthString()
        budgetMonths = months
        if requestedBudgetMonth == before {
            requestedBudgetMonth = currentMonthString()
        }
        if lastViewedBudgetMonth == before {
            lastViewedBudgetMonth = currentMonthString()
        }
    }
}

// MARK: - Synced icons and display settings

extension BudgetStore {
    /// Brings icons and the display settings shared with Actua in step with the budget's synced
    /// preferences (`SyncedIcon`, `SyncedSettings`): takes what other devices set, and writes what
    /// this one set that isn't there yet. Failures wait for the next refresh.
    func reconcileSyncedAppearance() async {
        guard isOpenBudgetLoaded, let database, let syncClient, let budgetId = currentBudgetId else { return }
        let iconStore = AccountIconCustomizationStore.shared
        iconStore.setChangeHandler(for: budgetId) { [weak self] change in
            guard let self else { return }
            let previous = iconPushTask
            iconPushTask = Task {
                await previous?.value
                await self.pushIconChange(change)
            }
        }
        do {
            let categoryRows = try await database.fetchPreferenceRows(prefix: SyncedIcon.categoryPrefix)
            let accountRows = try await database.fetchPreferenceRows(prefix: SyncedIcon.accountPrefix)
            let scheduleRows = try await database.fetchPreferenceRows(prefix: SyncedIcon.schedulePrefix)
            guard self.database === database, currentBudgetId == budgetId else { return }
            let categories = SyncedIcon.values(in: categoryRows)
            let accountValues = SyncedIcon.values(in: accountRows)
            iconStore.applySynced(
                categories: categories, accounts: accountValues,
                schedules: SyncedIcon.values(in: scheduleRows), budgetID: budgetId
            )

            // Icons chosen before they synced move into rows that don't exist yet.
            let categoryIds = Set(categoryGroups.flatMap(\.categories).map(\.id))
            for (id, name) in iconStore.categoryIcons(for: budgetId)
                where categoryRows[id] == nil && categoryIds.contains(id) {
                try await syncClient.setPreference(
                    key: SyncedIcon.categoryPrefix + id,
                    value: SyncedIcon.encode(existing: nil, icon: SyncedIcon.syncedKey(forLocal: name), color: nil)
                )
            }
            let scheduleIds = Set(schedules.map(\.id))
            let scheduleIcons = iconStore.scheduleIcons(for: budgetId)
            let scheduleTints = iconStore.scheduleTints(for: budgetId)
            for id in Set(scheduleIcons.keys).union(scheduleTints.keys)
                where scheduleRows[id] == nil && scheduleIds.contains(id) {
                try await syncClient.setPreference(
                    key: SyncedIcon.schedulePrefix + id,
                    value: SyncedIcon.encode(
                        existing: nil, icon: scheduleIcons[id].map(SyncedIcon.syncedKey(forLocal:)), color: nil,
                        tint: scheduleTints[id]?.rawValue
                    )
                )
            }
            for account in accounts where accountRows[account.id] == nil {
                guard let local = iconStore.customization(for: budgetId, accountID: account.id),
                      local.photoFilename == nil || local.logoURL != nil else { continue }
                let syncedIcon = local.logoURL.map(SyncedIcon.syncedLogoKey(forURL:))
                    ?? local.symbolName.map(SyncedIcon.syncedKey(forLocal:))
                try await syncClient.setPreference(
                    key: SyncedIcon.accountPrefix + account.id,
                    value: SyncedIcon.encode(existing: nil, icon: syncedIcon, color: local.tintHex)
                )
            }
            try await reconcileSyncedSettings(database: database, syncClient: syncClient, budgetId: budgetId)
        } catch {
            logger.notice("Synced appearance reconcile failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes an icon the user just chose, keeping any fields another app stored in the same row.
    func pushIconChange(_ change: AccountIconCustomizationStore.Change) async {
        guard isOpenBudgetLoaded, let database, let syncClient, let budgetId = currentBudgetId else { return }
        let prefix: String
        let id: String
        let icon: String?
        let color: String?
        var tint: String?
        var keepingTint = true
        switch change {
        case .category(let budget, let categoryId, let name):
            guard budget == budgetId else { return }
            (prefix, id, icon, color) = (SyncedIcon.categoryPrefix, categoryId, name.map(SyncedIcon.syncedKey(forLocal:)), nil)
        case .account(let budget, let accountId, let name, let tint, let logoURL):
            guard budget == budgetId else { return }
            let syncedIcon = logoURL.map(SyncedIcon.syncedLogoKey(forURL:))
                ?? name.map(SyncedIcon.syncedKey(forLocal:))
            (prefix, id, icon, color) = (SyncedIcon.accountPrefix, accountId, syncedIcon, tint)
        case .schedule(let budget, let scheduleId, let chosen, let accent):
            guard budget == budgetId else { return }
            (prefix, id, icon, color) = (SyncedIcon.schedulePrefix, scheduleId, chosen.map(SyncedIcon.syncedKey(forLocal:)), nil)
            tint = accent?.rawValue
            keepingTint = false
        }
        do {
            let existing = try await database.fetchPreference(id: prefix + id)
            let value = SyncedIcon.encode(existing: existing, icon: icon, color: color, tint: tint, keepingTint: keepingTint)
            guard value != existing else { return }
            try await syncClient.setPreference(key: prefix + id, value: value)
        } catch {
            logger.notice("Could not sync icon: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The display settings shared with Actua (`SyncedSettings`), each under its row's key.
    static let syncedSettings: [(key: String, value: ReferenceWritableKeyPath<BudgetStore, Bool>, defaultValue: Bool)] = [
        ("showHiddenCategories", \.showHiddenCategories, false),
        ("showBudgetProgressBars", \.showBudgetProgressBars, true),
        ("showGroupTotals", \.showGroupTotals, true),
        ("showBalancePills", \.showBalancePills, true),
        ("showGoalIcons", \.showGoalIcons, true),
        ("hideIncomeGroup", \.hideIncomeGroup, false),
        ("showAccountRunningBalance", \.showAccountRunningBalance, true),
        ("conventionalAmountEntry", \.conventionalAmountEntry, false),
    ]

    private func reconcileSyncedSettings(database: BudgetDatabase, syncClient: SyncClient, budgetId: String) async throws {
        let rows = try await database.fetchPreferenceRows(prefix: SyncedSettings.prefix)
        guard self.database === database, currentBudgetId == budgetId else { return }
        let remote = rows.compactMapValues { $0 }
        let baseKey = Self.syncedSettingsBaseKey(for: budgetId)
        let base = UserDefaults.standard.dictionary(forKey: baseKey) as? [String: String] ?? [:]
        var local = Dictionary(uniqueKeysWithValues: Self.syncedSettings.map { ($0.key, String(self[keyPath: $0.value])) })
        local[SyncedSettings.monthStart] = monthStartRule.syncedValue
        let plan = SyncedSettings.plan(local: local, base: base, remote: remote)
        // Applied before the writes suspend, while this budget is still the open one.
        for setting in Self.syncedSettings {
            if let on = plan.apply[setting.key].flatMap(Bool.init) {
                self[keyPath: setting.value] = on
            }
        }
        if var rule = plan.apply[SyncedSettings.monthStart].flatMap(MonthStartRule.init(syncedValue:)) {
            rule.holidays = monthStartRule.holidays
            monthStartRule = rule
        }
        for (key, value) in plan.write {
            try await syncClient.setPreference(key: SyncedSettings.prefix + key, value: value)
        }
        UserDefaults.standard.set(plan.base, forKey: baseKey)
        if plan.apply[SyncedSettings.monthStart] != nil {
            await refreshWidgetSpending()
        }
        // A start day written above moves the months of a budget that follows it.
        if plan.write[SyncedSettings.monthStart] != nil, budgetMonths.followsMonthStart {
            await refreshDataOnly()
        }
    }

    /// Turns "Budget Follows Month Start Day" on or off for this budget on every device. Turning it on
    /// writes the start day too, in one batch, because the budget counts from the synced row.
    func setBudgetFollowsMonthStart(_ follows: Bool) async {
        guard let syncClient else { return }
        var rows: [(key: String, value: String?)] = [
            (SyncedSettings.prefix + SyncedSettings.budgetFollowsMonthStart, String(follows)),
        ]
        if follows {
            rows.append((SyncedSettings.prefix + SyncedSettings.monthStart, monthStartRule.syncedValue))
        }
        do {
            try await syncClient.setPreferences(rows)
        } catch {
            self.error = String(format: String(localized: "Failed to update the budget months: %@"), error.localizedDescription)
        }
        await refreshDataOnly()
    }
}

// MARK: - Saved Insights reports

/// Rows are written only when the user changes a report (`SavedReports`).
extension BudgetStore {
    func fetchInsightsReports() async throws -> SavedReportList {
        guard let database else { return SavedReportList() }
        return try await SavedReports.list(
            rows: database.fetchPreferenceRows(prefix: SavedReports.prefix),
            layout: database.fetchPreference(id: SavedReports.layoutKey)
        )
    }

    /// Adds or updates a report. A new one goes last.
    func saveInsightsReport(_ report: SavedReport) async throws {
        guard let database, let syncClient else { throw SyncError.notConfigured }
        let rows = try await database.fetchPreferenceRows(prefix: SavedReports.prefix)
        let existing = rows[report.id] ?? nil
        let value = try SavedReports.encode(existing: existing, report: report)
        guard value != existing else { return }
        var writes: [(key: String, value: String?)] = [(SavedReports.prefix + report.id, value)]
        if existing == nil {
            let layout = try await database.fetchPreference(id: SavedReports.layoutKey)
            let order = SavedReports.order(rows: rows, layout: layout).filter { $0 != report.id } + [report.id]
            if let newLayout = try SavedReports.encodeLayout(existing: layout, ids: order) {
                writes.append((SavedReports.layoutKey, newLayout))
            }
        }
        try await syncClient.setPreferences(writes)
    }

    /// Clears the report's row, so the delete syncs.
    func deleteInsightsReport(id: String) async throws {
        guard let syncClient else { throw SyncError.notConfigured }
        try await syncClient.setPreference(key: SavedReports.prefix + id, value: nil)
    }

    /// Moves a report one place up or down the list.
    func moveInsightsReport(id: String, up: Bool) async throws {
        guard let database, let syncClient else { throw SyncError.notConfigured }
        let rows = try await database.fetchPreferenceRows(prefix: SavedReports.prefix)
        let layout = try await database.fetchPreference(id: SavedReports.layoutKey)
        let visible = SavedReports.list(rows: rows, layout: layout).reports.map(\.id)
        guard let order = SavedReports.moved(SavedReports.order(rows: rows, layout: layout), visible: visible, id: id, up: up),
              let value = try SavedReports.encodeLayout(existing: layout, ids: order) else { return }
        try await syncClient.setPreference(key: SavedReports.layoutKey, value: value)
    }
}
