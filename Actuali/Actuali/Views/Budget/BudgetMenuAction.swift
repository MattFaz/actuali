import Foundation

/// What the Budget tab's More menu can ask the screen to do.
enum BudgetMenuAction {
    case newCategory
    case newGroup
    case reorder
    case editMonthNote
    case copyLastMonth
    case setToZero
    case checkTemplates
    case applyTemplates
    case overwriteWithTemplates
    case cleanUpMonth
    case expandAllGroups
    case collapseAllGroups
    case showDisplayOptions

    /// The title to ask under when this writes over amounts already budgeted,
    /// nil when it doesn't. The app's History only records transactions, so
    /// these can't be taken back there.
    var replacementTitle: LocalizedStringResource? {
        switch self {
        case .copyLastMonth: "Copy Last Month's Budget"
        case .setToZero: "Set Budgets to Zero"
        case .overwriteWithTemplates: "Overwrite with Budget Template"
        default: nil
        }
    }
}
