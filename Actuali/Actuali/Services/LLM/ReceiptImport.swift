import Foundation

/// One category's share of an order: what becomes a split line, or the whole
/// transaction when an order has a single category.
struct ReceiptCategoryLine: Equatable, Sendable {
    var categoryId: String?
    var amountCents: Int
    /// The items behind the amount, shown so the line can be recognised.
    var itemNames: [String]
}

/// Where an analysed order goes once the user confirms it.
enum ReceiptTarget: Hashable, Sendable {
    /// Categorise this transaction, already in the budget.
    case existing(transactionId: String)
    case new
    case skip
}

/// An analysed order under review: its lines can be recategorised and its
/// target changed before anything is written.
struct ReceiptDraft: Identifiable {
    let id = UUID()
    /// As read from the photos. The payee and date can be corrected in
    /// review before a new transaction is made from them.
    var order: ReceiptOrder
    /// One line per item; saving merges those that share a category.
    var lines: [ReceiptCategoryLine]
    /// Transactions of the order's amount that it could be, best first.
    private(set) var candidates: [Transaction]
    /// Transactions around the order's date whose amount is only close: the
    /// tip isn't on the receipt, or isn't on the charge yet.
    private(set) var closeMatches: [Transaction]
    /// What the budget had to match against, kept so a corrected payee can
    /// be matched again.
    private let transactions: [Transaction]
    var target: ReceiptTarget
    /// The account a new transaction goes to. Nil until one is picked:
    /// none is assumed, as the account Quick Add happened to be open on has
    /// nothing to do with what the photos show.
    var newAccountId: String?
    /// For a matched transaction of another amount, whether it keeps its own
    /// amount instead of taking the receipt's total. Nil until the user
    /// chooses, which means `ReceiptImport.keepsChargedAmount`.
    var keepsChargedAmount: Bool?

    /// - Parameters:
    ///   - transactions: the budget's transactions to match against.
    ///   - claimed: transactions an earlier draft already preselected. They
    ///     stay pickable but aren't preselected again.
    init(order: ReceiptOrder, transactions: [Transaction], claimed: Set<String> = []) {
        self.order = order
        lines = ReceiptImport.itemLines(for: order)
        // A transaction found twice, by its amount and by its date, is
        // offered once.
        var seen: Set<String> = []
        let transactions = transactions.filter { seen.insert($0.id).inserted }
        self.transactions = transactions
        candidates = ReceiptImport.candidates(for: order, among: transactions)
        closeMatches = ReceiptImport.closeMatches(for: order, among: transactions)
        let match = ReceiptImport.bestMatch(for: order, among: candidates.filter { !claimed.contains($0.id) })
            ?? ReceiptImport.bestCloseMatch(for: order, among: closeMatches.filter { !claimed.contains($0.id) })
        target = match.map { .existing(transactionId: $0.id) } ?? .new
    }

    /// Corrects a payee the model misread, and matches the order again, as
    /// the payee decides which transactions are offered and in what order.
    /// Where the order goes is left as chosen: the payee is corrected while
    /// adding a new transaction, and preselecting a match would take the
    /// field away mid-word. Only a match no longer offered is let go.
    ///
    /// ponytail: a corrected date or total doesn't match again. Those
    /// decide which transactions are fetched, so it would mean asking the
    /// budget afresh rather than sorting what is already here.
    mutating func setPayee(_ payee: String) {
        order.payee = payee
        candidates = ReceiptImport.candidates(for: order, among: transactions)
        closeMatches = ReceiptImport.closeMatches(for: order, among: transactions)
        if case .existing = target, matchedTransaction == nil {
            target = .new
        }
    }

    /// Corrects a total the model misread, keeping the lines in proportion.
    /// A total that isn't a plausible amount is ignored.
    mutating func setTotal(_ totalCents: Int) {
        guard totalCents > 0, totalCents <= ReceiptPrompt.maxCents else { return }
        order.totalCents = totalCents
        lines = ReceiptImport.scaled(lines, to: totalCents)
    }

    func newAccount(in accounts: [Account]) -> Account? {
        accounts.first { $0.id == newAccountId && ReceiptImport.canAddReceipt(to: $0) }
    }

    func needsAccount(in accounts: [Account]) -> Bool {
        target == .new && newAccount(in: accounts) == nil
    }

    /// The transaction the order is set to update, if any.
    var matchedTransaction: Transaction? {
        guard case .existing(let transactionId) = target else { return nil }
        return (candidates + closeMatches).first { $0.id == transactionId }
    }
}

/// Turns analysed orders into budget writes: which transaction an order
/// belongs to, and how its total divides between categories.
enum ReceiptImport {
    /// A card is charged when an order ships, so the transaction can post
    /// well after the order date, and a day early across time zones.
    static let matchWindowDays = -2...21
    /// How far from the order's date a transaction of another amount can be
    /// and still be offered. Tighter than `matchWindowDays`: without the
    /// amount to go on, the date is most of the evidence.
    static let closeMatchDays = 3
    /// How far apart the amounts can be, as a ratio: room for a 30% tip that
    /// only the receipt or only the charge includes.
    static let closeAmountRatio = 1.3

    /// A draft per order with a charge to record, in the order given.
    /// `transactions` finds the budget's transactions to match each against.
    /// A transaction preselected for one order isn't preselected for a later
    /// one, so two orders of the same total don't both land on one charge.
    ///
    /// ponytail: an order whose total isn't positive (a refund, or a total
    /// the model misread) is left out. Supporting refunds would mean matching
    /// them against inflows.
    static func drafts(
        for orders: [ReceiptOrder],
        transactions: (ReceiptOrder) async -> [Transaction]
    ) async -> [ReceiptDraft] {
        var drafts: [ReceiptDraft] = []
        var claimed: Set<String> = []
        for order in orders where order.totalCents > 0 {
            let draft = await ReceiptDraft(order: order, transactions: transactions(order), claimed: claimed)
            if case .existing(let transactionId) = draft.target {
                claimed.insert(transactionId)
            }
            drafts.append(draft)
        }
        return drafts
    }

    /// The order's total divided between its items, a line each, so every
    /// item can be recategorised on its own in review. `merged` then makes
    /// the split's lines of them.
    ///
    /// Item prices exclude tax and shipping, so they rarely add up to what was
    /// charged. Each item takes its proportional share of the total, and the
    /// cents lost to rounding go to the largest remainders, so the lines
    /// always sum exactly to `totalCents` as a split requires.
    static func itemLines(for order: ReceiptOrder) -> [ReceiptCategoryLine] {
        let priced = order.items.filter { $0.amountCents > 0 }.map {
            ReceiptCategoryLine(categoryId: $0.categoryId, amountCents: $0.amountCents, itemNames: [$0.name])
        }
        guard !priced.isEmpty, order.totalCents > 0 else {
            return [ReceiptCategoryLine(
                categoryId: nil,
                amountCents: order.totalCents,
                itemNames: order.items.map(\.name)
            )]
        }
        return scaled(priced, to: order.totalCents)
    }

    /// `lines` in the same proportions, adding up to exactly `totalCents`.
    /// Also fits an order's lines to a matched transaction of another amount,
    /// such as a charge still pending without its tip.
    static func scaled(_ lines: [ReceiptCategoryLine], to totalCents: Int) -> [ReceiptCategoryLine] {
        let linesTotal = lines.reduce(0) { $0 + $1.amountCents }
        guard linesTotal > 0, totalCents > 0 else { return lines }
        var lines = lines
        var remainders: [(index: Int, remainder: Int)] = []
        var assigned = 0
        for index in lines.indices {
            // The product is taken at full width: a total and a line both
            // misread as something huge (a barcode, say) would overflow an
            // `Int` and crash. The quotient always fits, as no line is more
            // than the lines' total.
            let (share, remainder) = linesTotal.dividingFullWidth(
                totalCents.multipliedFullWidth(by: lines[index].amountCents)
            )
            lines[index].amountCents = share
            assigned += share
            remainders.append((index, remainder))
        }
        // Equal remainders keep receipt order.
        let byLargestRemainder = remainders.sorted {
            $0.remainder != $1.remainder ? $0.remainder > $1.remainder : $0.index < $1.index
        }
        for entry in byLargestRemainder.prefix(totalCents - assigned) {
            lines[entry.index].amountCents += 1
        }
        return lines
    }

    /// Lines sharing a category combined into one, in first-seen order. Used
    /// again after the user recategorises lines in review, since a split with
    /// two lines in one category is just noise.
    static func merged(_ lines: [ReceiptCategoryLine]) -> [ReceiptCategoryLine] {
        var result: [ReceiptCategoryLine] = []
        for line in lines {
            if let index = result.firstIndex(where: { $0.categoryId == line.categoryId }) {
                result[index].amountCents += line.amountCents
                result[index].itemNames += line.itemNames
            } else {
                result.append(line)
            }
        }
        return result
    }

    /// Transactions the order could be: a plain outflow of exactly the
    /// order's total, or of the total before its tip, whether or not it has a category yet (a wrong category
    /// is as good a reason to read a receipt as a missing one). Nearest the
    /// order date first, or newest first when the order has no date;
    /// uncategorised ones win ties. Those from the order's payee come before
    /// all the rest.
    static func candidates(for order: ReceiptOrder, among transactions: [Transaction]) -> [Transaction] {
        let matching = transactions.filter {
            order.chargeAmounts.contains(-$0.amount) && order.totalCents > 0 && isPlainCharge($0)
        }
        return matching.sorted { lhs, rhs in
            let (leftPayee, rightPayee) = (payeeMatches(order, lhs), payeeMatches(order, rhs))
            if leftPayee != rightPayee {
                return leftPayee
            }
            if let orderDate = order.date {
                let left = abs(days(from: orderDate, to: lhs.date))
                let right = abs(days(from: orderDate, to: rhs.date))
                if left != right {
                    return left < right
                }
            } else if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.categoryId == nil && rhs.categoryId != nil
        }
    }

    /// A transaction a receipt can be applied to: not part of a split, not a
    /// transfer, and not locked by reconciliation.
    static func isPlainCharge(_ transaction: Transaction) -> Bool {
        !transaction.isParent && transaction.parentId == nil
            && transaction.transferId == nil && transaction.transferAcct == nil
            && !transaction.reconciled && !transaction.tombstone
    }

    /// Transactions that could be the order although the amount differs: a
    /// plain outflow from the order's payee, within a few days of it and
    /// within a tip of its total. A restaurant bill photographed before the
    /// tip was added is charged for more than it shows. Nearest date first,
    /// then nearest amount. Empty for an undated order.
    ///
    /// Without the payee, a date and a rough amount offered whatever else
    /// was bought that week. A charge the bank names nothing like its
    /// receipt is no longer offered here; an equal amount still finds it.
    static func closeMatches(for order: ReceiptOrder, among transactions: [Transaction]) -> [Transaction] {
        guard let orderDate = order.date, order.totalCents > 0 else { return [] }
        let total = Double(order.totalCents)
        let matching = transactions.filter {
            let charged = Double(-$0.amount)
            return isPlainCharge($0) && !order.chargeAmounts.contains(-$0.amount)
                && abs(days(from: orderDate, to: $0.date)) <= closeMatchDays
                && charged >= total / closeAmountRatio && charged <= total * closeAmountRatio
                && payeeMatches(order, $0)
        }
        return matching.sorted { lhs, rhs in
            let left = abs(days(from: orderDate, to: lhs.date))
            let right = abs(days(from: orderDate, to: rhs.date))
            if left != right {
                return left < right
            }
            return abs(-lhs.amount - order.totalCents) < abs(-rhs.amount - order.totalCents)
        }
    }

    /// The dates, as `YYYYMMDD`, a close match can fall on: what to fetch
    /// before `closeMatches` can look. Nil for an undated order.
    static func closeMatchDates(for order: ReceiptOrder) -> ClosedRange<Int>? {
        guard let orderDate = order.date else { return nil }
        let day = Transaction.date(fromYYYYMMDD: orderDate)
        let calendar = Calendar.current
        guard let first = calendar.date(byAdding: .day, value: -closeMatchDays, to: day),
              let last = calendar.date(byAdding: .day, value: closeMatchDays, to: day) else { return nil }
        return Transaction.yyyymmdd(from: first)...Transaction.yyyymmdd(from: last)
    }

    /// The close match to preselect: the only one, and within a day of the
    /// order. With less to go on than an equal amount, anything short of
    /// that is left for the user to pick.
    static func bestCloseMatch(for order: ReceiptOrder, among closeMatches: [Transaction]) -> Transaction? {
        guard let orderDate = order.date, closeMatches.count == 1,
              abs(days(from: orderDate, to: closeMatches[0].date)) <= 1 else { return nil }
        return closeMatches[0]
    }

    /// Whether a matched transaction of another amount keeps its own amount
    /// unless the user says otherwise. What was charged is what the bank
    /// says was paid, so it stays, unless it is exactly the receipt's total
    /// before the tip: a charge still pending without the tip the receipt
    /// shows. A close match is only a guess from the date and a rough
    /// amount, so it must not rewrite the bank's figure by default.
    static func keepsChargedAmount(_ order: ReceiptOrder, on transaction: Transaction) -> Bool {
        !order.chargeAmounts.dropFirst().contains(abs(transaction.amount))
    }

    /// The amount `transaction` has once `order` is applied to it.
    static func appliedAmount(_ order: ReceiptOrder, on transaction: Transaction, keepingCharged: Bool? = nil) -> Int {
        keepingCharged ?? keepsChargedAmount(order, on: transaction) ? abs(transaction.amount) : order.totalCents
    }

    /// The candidate to preselect, when one is a confident match. For a dated
    /// order that is the nearest one inside the window, taking a transaction
    /// that still needs a category over one that already has one; for an
    /// undated order, the only candidate. Candidates from the order's payee
    /// are the only ones considered when there are any. Anything less
    /// certain is left for the user to pick.
    static func bestMatch(for order: ReceiptOrder, among candidates: [Transaction]) -> Transaction? {
        guard let orderDate = order.date else {
            let likely = fromPayee(of: order, among: candidates)
            return likely.count == 1 ? likely[0] : nil
        }
        let inWindow = fromPayee(
            of: order,
            among: candidates.filter { matchWindowDays.contains(days(from: orderDate, to: $0.date)) }
        )
        return inWindow.first { $0.categoryId == nil } ?? inWindow.first
    }

    /// Whether the transaction's payee reads like the order's: the two names
    /// share a word, the start of one ("McDonald's", "MCDONALDS #123"), or a
    /// bank's shortening of one ("AMZN" for Amazon). The bank's own text for
    /// the payee counts too, as the payee may have been renamed since.
    ///
    /// ponytail: word by word. A name of only one- or two-character words
    /// can't be compared, so it matches anything. A bank's name that shares
    /// nothing with the receipt's (a parent company) isn't recognised, and a
    /// generic word two merchants share ("Market") is. The upgrade is asking the model to pick among the
    /// transactions, which means sending them: a new kind of `AIData`.
    static func payeeMatches(_ order: ReceiptOrder, _ transaction: Transaction) -> Bool {
        let wanted = payeeWords(order.payee)
        // Nothing in the order's payee to compare (unread, or all short
        // words like "H-E-B"), so the payee rules nothing out.
        guard !wanted.isEmpty else { return true }
        return [transaction.payeeName, transaction.importedPayee].contains { name in
            payeeWords(name ?? "").contains { word in
                wanted.contains { $0.hasPrefix(word) || word.hasPrefix($0) || shortens(word, $0) || shortens($0, word) }
            }
        }
    }

    /// Whether `short` is `word` with letters left out, as a card statement
    /// shortens a name: the same first letter, then its letters in order.
    /// Four letters at least, as fewer turn up inside most words.
    private static func shortens(_ short: String, _ word: String) -> Bool {
        guard short.count >= 4, short.first == word.first else { return false }
        var rest = word[...]
        return short.allSatisfy { letter in
            guard let found = rest.firstIndex(of: letter) else { return false }
            rest = rest[rest.index(after: found)...]
            return true
        }
    }

    /// The words that tell one payee from another: three characters or more
    /// with a letter among them, so not a store number, and not the filler
    /// any name can carry.
    private static func payeeWords(_ name: String) -> Set<String> {
        let filler: Set = ["the", "and", "inc", "llc", "ltd", "com", "www"]
        let words = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 3 && $0.contains(where: \.isLetter) }
        return Set(words).subtracting(filler)
    }

    /// Those of `transactions` from the order's payee, or all of them when
    /// none is.
    private static func fromPayee(of order: ReceiptOrder, among transactions: [Transaction]) -> [Transaction] {
        let matching = transactions.filter { payeeMatches(order, $0) }
        return matching.isEmpty ? transactions : matching
    }

    /// The form that adds the order as a new transaction.
    static func newTransactionForm(
        order: ReceiptOrder,
        lines: [ReceiptCategoryLine],
        accountId: String,
        today: Date = Date()
    ) -> BudgetStore.TransactionForm {
        var form = BudgetStore.TransactionForm(
            accountId: accountId,
            type: .expense,
            amount: SplitEntryMath.amountString(fromCents: order.totalCents),
            payeeName: order.payee,
            categoryId: nil,
            notes: "",
            date: order.date.map(Transaction.date(fromYYYYMMDD:)) ?? today,
            cleared: false
        )
        // A receipt is read wherever the phone is now, not where the
        // purchase happened.
        form.recordLocation = false
        assign(lines, to: &form)
        return form
    }

    /// Whether applying `order` to `transaction` writes anything: a split, a
    /// category, or another amount. An order nobody categorised that leaves
    /// the amount alone has nothing to write.
    static func changes(
        _ order: ReceiptOrder,
        lines: [ReceiptCategoryLine],
        on transaction: Transaction,
        keepingCharged: Bool? = nil
    ) -> Bool {
        lines.count > 1 || lines.first?.categoryId != nil
            || abs(transaction.amount) != appliedAmount(order, on: transaction, keepingCharged: keepingCharged)
    }

    /// Off-budget saves discard the categories and splits chosen in review.
    static func canAddReceipt(to account: Account) -> Bool {
        !account.closed && !account.offBudget
    }

    /// Gives a draft the account its new transaction goes to. Drafts not yet
    /// given one take it too: photos read together are mostly paid from one
    /// account, and each can still be given its own.
    static func setAccount(_ accountId: String, for draftId: ReceiptDraft.ID, in drafts: inout [ReceiptDraft]) {
        for index in drafts.indices where drafts[index].id == draftId || drafts[index].newAccountId == nil {
            drafts[index].newAccountId = accountId
        }
    }

    /// The transactions more than one draft is set to update. Each draft is
    /// applied to the transaction as it was before any of them, so a second
    /// one would split an already split transaction again and count its
    /// spending twice.
    static func sharedTargets(_ drafts: [ReceiptDraft]) -> Set<String> {
        var seen: Set<String> = []
        var shared: Set<String> = []
        for case .existing(let transactionId) in drafts.map(\.target) where !seen.insert(transactionId).inserted {
            shared.insert(transactionId)
        }
        return shared
    }

    /// The draft at `index` joined onto the one before it, for photos of one
    /// order the model took for two, and matched afresh. A transaction
    /// another draft is set to update isn't preselected for it.
    static func mergedDraft(
        at index: Int,
        in drafts: [ReceiptDraft],
        transactions: (ReceiptOrder) async -> [Transaction]
    ) async -> ReceiptDraft {
        let order = drafts[index - 1].order.merging(drafts[index].order)
        var claimed: Set<String> = []
        for (other, draft) in drafts.enumerated() where other != index - 1 && other != index {
            if case .existing(let transactionId) = draft.target {
                claimed.insert(transactionId)
            }
        }
        var merged = await ReceiptDraft(order: order, transactions: transactions(order), claimed: claimed)
        if drafts[index - 1].newAccountId == drafts[index].newAccountId {
            merged.newAccountId = drafts[index].newAccountId
        }
        return merged
    }

    /// The form that applies an order to an existing transaction: `lines`
    /// become its category or split, fitted to the amount it ends up with
    /// (`appliedAmount`). Everything else about it stays as it is.
    static func updateForm(
        for transaction: Transaction,
        order: ReceiptOrder,
        lines: [ReceiptCategoryLine],
        keepingCharged: Bool? = nil
    ) -> BudgetStore.TransactionForm {
        let amountCents = appliedAmount(order, on: transaction, keepingCharged: keepingCharged)
        var form = BudgetStore.TransactionForm(
            accountId: transaction.accountId,
            type: transaction.amount > 0 ? .income : .expense,
            amount: SplitEntryMath.amountString(fromCents: amountCents),
            payeeName: transaction.payeeName ?? "",
            // Kept unless the lines name one: an order nobody categorised
            // must not wipe the category the transaction already has.
            categoryId: transaction.categoryId,
            notes: transaction.notes ?? "",
            date: Transaction.date(fromYYYYMMDD: transaction.date),
            cleared: transaction.cleared
        )
        form.recordLocation = false
        assign(scaled(lines, to: amountCents), to: &form)
        return form
    }

    private static func assign(_ lines: [ReceiptCategoryLine], to form: inout BudgetStore.TransactionForm) {
        if lines.count > 1 {
            form.categoryId = nil
            form.splits = lines.map {
                BudgetStore.SplitLineForm(
                    categoryId: $0.categoryId,
                    amount: SplitEntryMath.amountString(fromCents: $0.amountCents)
                )
            }
        } else if let categoryId = lines.first?.categoryId {
            form.categoryId = categoryId
            // The user confirmed it in review, so rules must not replace it.
            form.categoryIsExplicit = true
        }
    }

    static func days(from start: Int, to end: Int) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Transaction.date(fromYYYYMMDD: start)),
            to: calendar.startOfDay(for: Transaction.date(fromYYYYMMDD: end))
        ).day ?? 0
    }
}
