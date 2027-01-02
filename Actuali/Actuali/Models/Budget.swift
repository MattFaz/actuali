import Foundation

enum BudgetType: String, CaseIterable, Hashable {
    case envelope
    case tracking

    /// Actual used "report" before renaming Tracking Budget.
    static func fromPreference(_ value: String?) -> Self {
        switch value {
        case "tracking", "report":
            .tracking
        default:
            .envelope
        }
    }
}

struct BudgetMonth: Identifiable, Hashable {
    var id: String {
        month
    }

    let month: String // Format: "2025-01"
    var categoryBudgets: [CategoryBudget]

    /// Income categories for the month, shown as their own section below the
    /// expense groups — mirrors the Income group at the bottom of the Actual
    /// web UI's budget table.
    var incomeCategories: [IncomeCategory] = []

    /// Unallocated funds for this month ("To Budget" in Actual): income plus
    /// what last month left over, minus everything budgeted. Only meaningful
    /// for envelope budgets — nil for tracking budgets.
    var toBudget: Int?

    /// Manual `zero_budget_months.buffered` amount held for next month.
    var buffered: Int = 0

    /// Hidden rows stay available to the Budget tab without changing the
    /// visible-row totals or leaking into widgets and intents.
    var hiddenCategoryBudgets: [CategoryBudget] = []
    var hiddenIncomeCategories: [IncomeCategory] = []

    var allCategoryBudgets: [CategoryBudget] {
        categoryBudgets + hiddenCategoryBudgets
    }

    var allIncomeCategories: [IncomeCategory] {
        incomeCategories + hiddenIncomeCategories
    }

    var isTrackingBudget: Bool {
        toBudget == nil
    }

    /// Whether any category, hidden ones included, has an amount budgeted.
    /// Income only counts in tracking budgets, the ones that budget it.
    var hasBudgetedAmounts: Bool {
        allCategoryBudgets.contains { $0.budgeted != 0 }
            || (isTrackingBudget && allIncomeCategories.contains { $0.budgeted != 0 })
    }

    /// Number of expense categories in the red — drives the Budget tab badge.
    var overspentCount: Int {
        categoryBudgets.count(where: \.isOverspent)
    }

    var totalBudgeted: Int {
        categoryBudgets.reduce(0) { $0 + $1.budgeted }
    }

    /// Net activity across expense categories — inflows (refunds,
    /// reimbursements) offset outflows, matching the Spent total in Actual's
    /// web UI (GH #212).
    var totalSpent: Int {
        categoryBudgets.reduce(0) { $0 + $1.spent }
    }

    func totalSpent(excluding categoryIds: Set<String>) -> Int {
        categoryBudgets.reduce(0) { categoryIds.contains($1.categoryId) ? $0 : $0 + $1.spent }
    }

    var totalAvailable: Int {
        categoryBudgets.reduce(0) { $0 + $1.available }
    }

    var totalIncome: Int {
        incomeCategories.reduce(0) { $0 + $1.received }
    }

    /// Sum of budgeted amounts on income categories. Only meaningful for
    /// tracking budgets, which can budget income. Mirrors loot-core
    /// tracking.ts `total-budget-income`.
    var totalBudgetedIncome: Int {
        incomeCategories.reduce(0) { $0 + $1.budgeted }
    }

    /// Actual money kept this month: income received minus what actually went
    /// out. Mirrors loot-core tracking.ts `real-saved`
    /// (`total-income - -total-spent`); `totalSpent` is negative, so this adds.
    var savedActual: Int {
        totalIncome + totalSpent
    }

    /// Actual money kept after excluding the selected categories from spent.
    func savedActual(excluding categoryIds: Set<String>) -> Int {
        totalIncome + totalSpent(excluding: categoryIds)
    }

    /// What the budget projects will be kept: budgeted income minus budgeted
    /// expenses. Mirrors loot-core tracking.ts `total-saved`.
    var projectedSavings: Int {
        totalBudgetedIncome - totalBudgeted
    }
}

struct IncomeCategory: Identifiable, Hashable {
    var id: String {
        "\(month)-\(categoryId)"
    }

    let month: String
    let categoryId: String
    var categoryName: String
    var groupName: String
    var sortOrder: Double
    var budgeted: Int // In cents; only meaningful for tracking budgets
    var received: Int // In cents (positive when money came in)
    var hidden = false
    var groupHidden = false

    var isEffectivelyHidden: Bool {
        hidden || groupHidden
    }
}

struct CategoryBudget: Identifiable, Hashable {
    var id: String {
        "\(month)-\(categoryId)"
    }

    let month: String
    let categoryId: String
    var categoryName: String
    var groupId: String
    var groupName: String
    var groupSortOrder: Double
    var categorySortOrder: Double
    var budgeted: Int // In cents
    var spent: Int // In cents (negative value, net of inflows)
    var available: Int // In cents (budgeted + spent + carryover)
    var carryover: Int
    var hidden = false
    var groupHidden = false

    /// Goal target written by budget templates (`goal` column, cents). nil
    /// when no template has run for this month.
    var goal: Int?
    /// True when the goal came from a `#goal` directive (`long_goal` = 1):
    /// progress is measured against the balance rather than this month's
    /// budgeted amount, mirroring the web's BalanceWithCarryover.
    var longGoal = false

    /// The row's `carryover` flag ("Rollover overspending" in the web's
    /// balance menu): a negative balance rolls into next month instead of
    /// being absorbed by To Budget (envelope) or dropped (tracking). Distinct
    /// from `carryover`, which is the amount that actually rolled in.
    var carryoverEnabled = false

    /// Set for display only when goal templates are enabled.
    var goalTarget: GoalProgressTarget?

    var isEffectivelyHidden: Bool {
        hidden || groupHidden
    }

    /// The value a goal measures — balance for long-term goals, budgeted for
    /// template automations.
    var goalTrackedAmount: Int {
        longGoal ? available : budgeted
    }

    /// Positive = overfunded, negative = underfunded; nil without a goal.
    var differenceToGoal: Int? {
        goal.map { goalTrackedAmount - $0 }
    }

    var isGoalUnderfunded: Bool {
        (differenceToGoal ?? 0) < 0
    }

    var isOverspent: Bool {
        available < 0
    }

    /// The balance shown to the user, for presentation-only status decisions.
    /// Financial rules continue to use `available` and `isOverspent`.
    /// ponytail: use the shared currency-rounding primitive, not a status-specific copy.
    private func displayedAmount(_ cents: Int, hidingDecimalPlaces: Bool) -> Int {
        hidingDecimalPlaces ? CurrencyAmountFormat.roundedToWholeUnits(cents) : cents
    }

    func displayedAvailable(hidingDecimalPlaces: Bool) -> Int {
        displayedAmount(available, hidingDecimalPlaces: hidingDecimalPlaces)
    }

    /// Overspending carried in from earlier months (negative, or 0 when the
    /// carryover is a credit). Actual's web UI doesn't surface this either,
    /// so a category can sit in the red with no visible cause in the current
    /// month — the trigger for GH #138.
    var rolledOverOverspending: Int {
        min(carryover, 0)
    }

    /// What the category actually had to spend this month (spent + remaining
    /// available), so the bar agrees with the displayed Available amount
    /// even when carryover makes it diverge from the budgeted figure.
    private var progressCapacity: Int {
        abs(spent) + max(available, 0)
    }

    /// Spent share of the row's progress bar, 0...1.
    var progressFraction: Double {
        guard progressCapacity > 0 else { return 0 }
        return Double(abs(spent)) / Double(progressCapacity)
    }

    /// Fill for the row's progress bar: spent share, or the remaining share
    /// when inverted. Zero capacity stays empty either way — there is no
    /// money left to draw.
    func progressFraction(inverted: Bool) -> Double {
        if usesGoalProgress {
            return goalFraction
        }
        return inverted && progressCapacity > 0 ? 1 - progressFraction : progressFraction
    }

    /// Healthy but close to running out: at least 80% of what this category
    /// had to spend is gone. Overspent and fully spent categories have their
    /// own status, so they're excluded rather than double-counted here.
    var isApproachingLimit: Bool {
        !isOverspent && available > 0 && spent < 0 && progressFraction >= 0.8
    }

    /// A bar with no budget and no activity carries no information, unless
    /// it shows a goal.
    var showsProgressBar: Bool {
        usesGoalProgress || budgeted != 0 || spent != 0
    }

    /// Whether this row has a bar, given the categories whose bar the user
    /// hid. The Budget tab draws it with Budget Progress Bars on, the widgets
    /// with their own switch on and balances shown.
    func showsProgressBar(hiding hiddenIds: Set<String>) -> Bool {
        showsProgressBar && !hiddenIds.contains(categoryId)
    }

    /// Whether the bar measures the balance against a target, not spending
    /// (Actua's `usesGoalProgress`). A long-term goal always does; by-date and
    /// schedule targets do when nothing else funds the category; with no
    /// templates read, the synced `long_goal` flag decides.
    var usesGoalProgress: Bool {
        switch goalTarget?.mode {
        case .balance, .monthlyRequest: true
        case .spending: false
        case .undecided: longGoal
        case nil: false
        }
    }

    /// The full balance the category works toward: its templates' target, else
    /// the month's synced goal.
    private var effectiveGoal: Int? {
        goalTarget?.balanceGoal ?? goal.flatMap { $0 > 0 ? $0 : nil }
    }

    /// A missing target cannot establish how much of the goal is funded.
    private var goalFraction: Double {
        guard let effectiveGoal else { return 0 }
        return min(max(Double(available) / Double(effectiveGoal), 0), 1)
    }

    var statusState: CategoryProgressState {
        statusState(hidingDecimalPlaces: false)
    }

    func statusState(hidingDecimalPlaces: Bool) -> CategoryProgressState {
        guard usesGoalProgress else { return progressState(hidingDecimalPlaces: hidingDecimalPlaces) }
        guard displayedAvailable(hidingDecimalPlaces: hidingDecimalPlaces) >= 0 else { return .overspent }
        // Until templates have run this month, use the same balance target
        // as the bar. The budgeted amount alone cannot prove a goal was met.
        let tracked: Int
        let target: Int
        if goalTarget?.mode == .monthlyRequest, let goal, goal > 0 {
            tracked = displayedAmount(budgeted, hidingDecimalPlaces: hidingDecimalPlaces)
            target = displayedAmount(goal, hidingDecimalPlaces: hidingDecimalPlaces)
        } else if let effectiveGoal {
            tracked = displayedAmount(available, hidingDecimalPlaces: hidingDecimalPlaces)
            target = displayedAmount(effectiveGoal, hidingDecimalPlaces: hidingDecimalPlaces)
        } else {
            return .goalInProgress
        }
        if tracked > target {
            return .goalOverfunded
        }
        return tracked == target ? .goalReached : .goalInProgress
    }

    /// How far the month's target is funded, for the goal icon beside the
    /// balance (Actua's `balanceGoalProgress`): nil without a target or while
    /// overspent. Balance goals measure the balance; others, what was budgeted.
    var balanceGoalProgress: BalanceGoalProgress? {
        balanceGoalProgress(hidingDecimalPlaces: false)
    }

    func balanceGoalProgress(hidingDecimalPlaces: Bool) -> BalanceGoalProgress? {
        guard displayedAvailable(hidingDecimalPlaces: hidingDecimalPlaces) >= 0 else { return nil }
        let request = goal.flatMap { $0 > 0 ? $0 : nil }
        let targetValue: Int
        let fundedValue: Int
        if usesGoalProgress, goalTarget?.mode != .monthlyRequest {
            guard let effectiveGoal else { return nil }
            (targetValue, fundedValue) = (effectiveGoal, available)
        } else {
            guard let request else { return nil }
            (targetValue, fundedValue) = (request, budgeted)
        }
        let target = displayedAmount(targetValue, hidingDecimalPlaces: hidingDecimalPlaces)
        let funded = displayedAmount(fundedValue, hidingDecimalPlaces: hidingDecimalPlaces)
        if funded > target {
            return BalanceGoalProgress(status: .goalOverfunded, unfinishedFraction: nil)
        }
        if funded >= target {
            return BalanceGoalProgress(status: .goalReached, unfinishedFraction: nil)
        }
        return BalanceGoalProgress(
            status: .goalInProgress,
            unfinishedFraction: Double(max(fundedValue, 0)) / Double(targetValue)
        )
    }

    /// The state that colors the balance pill (Actua's `balancePillStatus`):
    /// overspent, else the target's progress, else the bar's own state.
    var balancePillState: CategoryProgressState {
        balancePillState(hidingDecimalPlaces: false)
    }

    func balancePillState(hidingDecimalPlaces: Bool) -> CategoryProgressState {
        if displayedAvailable(hidingDecimalPlaces: hidingDecimalPlaces) < 0 {
            return .overspent
        }
        return balanceGoalProgress(hidingDecimalPlaces: hidingDecimalPlaces)?.status
            ?? statusState(hidingDecimalPlaces: hidingDecimalPlaces)
    }

    /// A compact, mode-neutral description of where this category stands.
    /// Views translate it into envelope or tracking language as needed.
    var progressState: CategoryProgressState {
        progressState(hidingDecimalPlaces: false)
    }

    func progressState(hidingDecimalPlaces: Bool) -> CategoryProgressState {
        let available = displayedAvailable(hidingDecimalPlaces: hidingDecimalPlaces)
        if available < 0 {
            return .overspent
        }
        if available == 0, spent != 0 {
            return .spent
        }
        if available == 0, budgeted == 0, carryover == 0 {
            return .unassigned
        }
        if spent != 0 {
            return .spending
        }
        return .funded
    }
}

struct BalanceGoalProgress: Equatable {
    /// `.goalInProgress`, `.goalReached` or `.goalOverfunded`.
    let status: CategoryProgressState
    /// The funded share while in progress; nil once reached.
    let unfinishedFraction: Double?
}

/// How a category's templates steer its progress bar, worked out from its
/// note or stored automations (Actua's `usesGoalProgress`,
/// `tracksMonthlyRequest` and `targetBalanceGoal`).
struct GoalProgressTarget: Hashable, Sendable {
    enum Mode: Hashable, Sendable {
        /// Funding that is more than by-date and schedule targets: the bar
        /// stays a spending bar.
        case spending
        /// A long-term goal: the bar and colors follow the balance.
        case balance
        /// Only by-date and schedule targets: the bar follows the balance, the
        /// colors follow this month's request.
        case monthlyRequest
        /// No funding templates: the synced `long_goal` flag decides.
        case undecided
    }

    var mode: Mode
    /// The full target, cents: the goal, else by-date amounts plus schedule amounts.
    var balanceGoal: Int?

    var firstKind: GoalTemplate.Kind?

    init(mode: Mode, balanceGoal: Int?, firstKind: GoalTemplate.Kind? = nil) {
        self.firstKind = firstKind
        self.mode = mode
        self.balanceGoal = balanceGoal
    }

    /// `scheduleAmount` is a schedule template's amount in cents, 0 where its
    /// schedule is unknown.
    init(templates: [GoalTemplate], scheduleAmount: (GoalTemplate) -> Int) {
        firstKind = templates.first?.type
        // A balance cap and a long-term goal are options, not funding.
        let funding = templates.filter {
            $0.type != .goal && $0.type != .limit && !($0.type == .simple && $0.monthly == nil)
        }
        // Synced notes can contain amounts outside the range of integer cents.
        func cents(_ amount: Double) -> Int? {
            Int(exactly: (amount * 100 + 0.5).rounded(.down))
        }
        if let goal = templates.first(where: { $0.type == .goal }) {
            mode = .balance
            balanceGoal = goal.amount.flatMap(cents)
        } else if funding.isEmpty {
            mode = .undecided
            balanceGoal = nil
        } else if funding.allSatisfy({ $0.type == .by || $0.type == .schedule }) {
            mode = .monthlyRequest
            var total = 0
            for template in funding {
                let amount = template.type == .by ? template.amount.flatMap(cents) : scheduleAmount(template)
                guard let amount, amount >= 0, total <= Int.max - amount else {
                    balanceGoal = nil
                    return
                }
                total += amount
            }
            balanceGoal = total
        } else {
            mode = .spending
            balanceGoal = nil
        }
        if let amount = balanceGoal, amount <= 0 {
            balanceGoal = nil
        }
    }
}

struct QuickAssignSuggestion: Identifiable, Equatable {
    enum Kind: String {
        case spentLastMonth
        case averageSpent
        case assignedLastMonth
        case resetAvailable
        case setToZero
    }

    var id: Kind {
        kind
    }

    let kind: Kind
    let amount: Int
}

extension CategoryBudget {
    /// Suggested *final assigned amounts*, never deltas. This keeps the UI on
    /// Actual's existing setBudgetAmount path and makes every choice previewable.
    func quickAssignSuggestions(history: [CategoryBudget]) -> [QuickAssignSuggestion] {
        var suggestions: [QuickAssignSuggestion] = []
        if let lastMonth = history.first {
            let spent = abs(min(lastMonth.spent, 0))
            if spent > 0 {
                suggestions.append(.init(kind: .spentLastMonth, amount: spent))
            }
            if lastMonth.budgeted != 0 {
                suggestions.append(.init(kind: .assignedLastMonth, amount: lastMonth.budgeted))
            }
        }

        // One month of history would just duplicate Spent Last Month.
        let spending = history.map { abs(min($0.spent, 0)) }
        if spending.count >= 2 {
            let average = Int((Double(spending.reduce(0, +)) / Double(spending.count)).rounded())
            if average > 0 {
                suggestions.append(.init(kind: .averageSpent, amount: average))
            }
        }

        if available != 0 {
            suggestions.append(.init(kind: .resetAvailable, amount: budgeted - available))
        }
        if budgeted != 0 {
            suggestions.append(.init(kind: .setToZero, amount: 0))
        }
        return suggestions
    }
}

/// Column sums for one category group, shown in the Compact style's group
/// header the way the PWA's table totals its group rows. Always built from a
/// group's full category list — "Hide Spent Categories" trims which rows are
/// drawn, and a header total that quietly dropped those categories would
/// disagree with the summary card at the top of the table.
struct CategoryGroupTotals: Equatable {
    let budgeted: Int
    let spent: Int
    let balance: Int

    init(_ categories: [CategoryBudget]) {
        budgeted = categories.reduce(0) { $0 + $1.budgeted }
        spent = categories.reduce(0) { $0 + $1.spent }
        balance = categories.reduce(0) { $0 + $1.available }
    }
}
