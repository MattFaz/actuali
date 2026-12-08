import Foundation

/// A category as the model sees it. `name` carries the group
/// ("Food: Groceries") to tell same-named categories apart.
struct AICategory: Sendable, Equatable {
    let id: String
    let name: String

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
}

/// What the user handed to a feature for one use, as opposed to what the
/// budget holds.
struct AIProvided: Sendable, Equatable {
    var photos: [AIImage] = []
}

/// Everything a feature may put in a prompt for one use. This is the only
/// way the user's data reaches a feature: it is built from what the feature
/// declared and the user left switched on (`AIDataAccess`), so a feature
/// can't send what it wasn't given, and wasn't given what isn't allowed.
///
/// A new kind of data gets a case in `AIData`, a property here, a line in
/// `init` and, for budget data, a method in `AIBudgetData`.
///
/// ponytail: the kinds so far don't refer to one another. Transactions will
/// carry payee and category names, so when they are added this is where a
/// name the user didn't allow has to be left out or replaced by a number,
/// and where a kind that depends on another (transactions on accounts) and
/// a kind with a scope (which accounts) are resolved.
struct AIContext: Sendable, Equatable {
    let feature: AIFeature
    private(set) var photos: [AIImage] = []
    private(set) var categories: [AICategory] = []

    @MainActor
    init(access: AIDataAccess, provided: AIProvided, budget: some AIBudgetData) {
        feature = access.feature
        photos = access.sharing(.chosenPhotos, provided.photos) ?? []
        categories = access.sharing(.categoryNames, budget.aiCategories()) ?? []
    }

    /// What this context holds, for showing the user what is sent.
    var manifest: AIManifest {
        AIManifest(access: AIDataAccess(feature: feature), counts: [
            .chosenPhotos: photos.count,
            .categoryNames: categories.count,
        ])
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
