import Foundation

/// Only the name and its position go to the model. IDs stay local for transaction entry.
struct AINamedItem: Sendable, Equatable {
    let id: String
    let name: String
}

typealias AICategory = AINamedItem

extension AICategory {
    /// The categories a purchase can be given: visible expense categories.
    static func spendable(in groups: [CategoryGroup]) -> [AICategory] {
        groups.filter { !$0.hidden && !$0.isIncome }.flatMap { group in
            group.categories.filter { !$0.hidden }.map {
                AICategory(id: $0.id, name: "\(group.name): \($0.name)")
            }
        }
    }
}

/// Where a context gets the budget's own data. Each kind is fetched only
/// when the feature may send it, so data the user switched off is never even
/// read. `BudgetStore` is the real one; tests use a stand-in.
@MainActor
protocol AIBudgetData {
    func aiCategories() -> [AICategory]
    func aiAccounts() -> [AINamedItem]
    func aiPayees(for description: String, feature: AIFeature) -> [String]
}

/// What the user handed to a feature for one use, as opposed to what the
/// budget holds.
struct AIProvided: Sendable, Equatable {
    var rulePair: RuleSuggestionAI.Pair?
    var spendingAlert: UnusualSpendingAI.Alert?
    var inboxCounts: [SmartInboxAI.Kind: Int] = [:]
    var monthlyTrends: MonthlyReviewAI.Trends?
    var question = ""
    var transactionDescription = ""
    var photos: [AIImage] = []
    var statementPageTexts: [String] = []
    var statementImages: [AIImage] = []
}

/// Everything a feature may put in a prompt for one use. This is the only
/// way the user's data reaches a feature: it is built from what the feature
/// declared and the user left switched on (`AIDataAccess`), so a feature
/// can't send what it wasn't given, and wasn't given what isn't allowed.
///
/// A new kind of data gets a case in `AIData`, a property here, a line in
/// `init`, a disclosure count, and for budget data a method in `AIBudgetData`.
///
struct AIContext: Sendable, Equatable {
    let feature: AIFeature
    let access: AIDataAccess
    private(set) var reportCurrency: String?
    private(set) var report: [AIData: [String]] = [:]
    let rulePair: RuleSuggestionAI.Pair?
    let spendingAlert: UnusualSpendingAI.Alert?
    let inboxCounts: [SmartInboxAI.Kind: Int]
    let monthlyTrends: MonthlyReviewAI.Trends?
    let question: String
    let transactionDescription: String
    let accounts: [AINamedItem]
    let payees: [String]
    private(set) var photos: [AIImage] = []
    private(set) var statementPageTexts: [String] = []
    private(set) var statementImages: [AIImage] = []
    private(set) var categories: [AICategory] = []

    @MainActor
    init(access: AIDataAccess, provided: AIProvided, budget: some AIBudgetData, report source: AIReport? = nil) {
        self.access = access
        if let source {
            report = source.facts(access)
            if !source.planning, report.keys.contains(where: { $0 != .recentQuestions }) {
                reportCurrency = source.currency
            }
        }
        feature = access.feature
        rulePair = access.sharing(.rulePair, provided.rulePair) ?? nil
        spendingAlert = access.sharing(.spendingAlert, provided.spendingAlert) ?? nil
        inboxCounts = access.sharing(.inboxCounts, provided.inboxCounts) ?? [:]
        monthlyTrends = access.sharing(.monthlyTrends, provided.monthlyTrends) ?? nil
        question = access.sharing(.question, provided.question) ?? ""
        transactionDescription = access.sharing(.transactionDescription, provided.transactionDescription) ?? ""
        accounts = access.sharing(.accountNames, budget.aiAccounts()) ?? []
        payees = access.sharing(.payeeNames, budget.aiPayees(for: provided.transactionDescription, feature: access.feature)) ?? []
        photos = access.sharing(.chosenPhotos, provided.photos) ?? []
        statementPageTexts = access.sharing(.statementPages, provided.statementPageTexts) ?? []
        statementImages = access.sharing(.statementPages, provided.statementImages) ?? []
        categories = access.sharing(.categoryNames, budget.aiCategories()) ?? []
    }
}

/// How much of each kind of data a request carries, in the order the feature
/// declares them. Kinds with nothing to send are left out.
struct AIManifest: Sendable, Equatable {
    struct Line: Sendable, Equatable {
        let data: AIData
        let count: Int
    }

    let lines: [Line]

    init(access: AIDataAccess, context: AIContext) {
        // Keep the disclosure exhaustive as new kinds of data are added.
        let counts = Dictionary(uniqueKeysWithValues: AIData.allCases.map { data in
            switch data {
            case .rulePair: (data, context.rulePair == nil ? 0 : 1)
            case .spendingAlert: (data, context.spendingAlert == nil ? 0 : 1)
            case .inboxCounts: (data, context.inboxCounts.count)
            case .cashFlow, .reportPayees, .reportCategories, .reportTransactions, .balances, .allocations, .payments, .recentQuestions:
                (data, context.report[data]?.count ?? 0)
            case .monthlyTrends: (data, context.monthlyTrends == nil ? 0 : 1)
            case .question: (data, context.question.isEmpty ? 0 : 1)
            case .transactionDescription: (data, context.transactionDescription.isEmpty ? 0 : 1)
            case .accountNames: (data, context.accounts.count)
            case .payeeNames: (data, context.payees.count)
            case .categoryNames: (data, context.categories.count)
            case .chosenPhotos: (data, context.photos.count)
            case .statementPages: (data, context.statementPageTexts.count + context.statementImages.count)
            }
        })
        self.init(access: access, counts: counts)
    }

    /// - Parameter counts: how much of each kind there is to send. A kind
    ///   the access doesn't allow is left out whatever its count, which is
    ///   what lets a screen preview a request before building it.
    init(access: AIDataAccess, counts: [AIData: Int]) {
        lines = (access.feature.required + access.feature.optional).compactMap { data in
            guard access.allows(data), let count = counts[data], count > 0 else { return nil }
            return Line(data: data, count: count)
        }
    }
}
