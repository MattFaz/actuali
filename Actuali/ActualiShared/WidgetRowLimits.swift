import Foundation

/// How many rows each widget lists per home screen family. The one source
/// for both the widget providers (WidgetSupport's rows(for:)) and the tests,
/// so a changed limit can't leave the tests checking an old number. Free of
/// WidgetKit, so the app and test targets compile it unchanged. 0 means the
/// family shows no list.
struct WidgetRowLimits: Equatable {
    let small: Int
    let medium: Int

    /// The rows a Large or Extra Large Portrait list is handed, and so
    /// the most each capped snapshot list keeps. Above what Extra Large
    /// Portrait fits at the smallest text size (about 20 single-line rows),
    /// so the height, not this number, decides: the view (WidgetFittedRows)
    /// drops what doesn't fit.
    static let fitted = 24

    static let categoryBalance = WidgetRowLimits(small: 1, medium: 4)
    static let accountBalance = WidgetRowLimits(small: 1, medium: 4)
    static let netWorth = WidgetRowLimits(small: 0, medium: 3)
    static let toBeBudgeted = WidgetRowLimits(small: 0, medium: 0)
    static let spendingSummary = WidgetRowLimits(small: 0, medium: 0)
    static let upcomingBills = WidgetRowLimits(small: 1, medium: 3)
    static let recentTransactions = WidgetRowLimits(small: 3, medium: 4)
    static let largestTransactions = WidgetRowLimits(small: 1, medium: 3)
    static let topSpending = WidgetRowLimits(small: 1, medium: 3)
    /// Small shows the overspent count with the worst category, not a list.
    static let overspentAlerts = WidgetRowLimits(small: 1, medium: 4)

    /// The Overview widget's section sizes. It is Extra Large Portrait only,
    /// so each section has one size rather than one per family.
    struct Overview: Equatable {
        let accounts: Int
        let categories: Int
        let transactions: Int
        let bills: Int

        /// Section caps (accounts, categories, transactions, bills) for the
        /// widget to try in order, from `counts` down to one row each: a row
        /// at a time from the longest section, the later one on a tie.
        /// Categories counts as a row shorter than it is, so it keeps one
        /// more row than the others when the height runs out.
        static func ladder(counts: [Int]) -> [[Int]] {
            var limits = counts.map { max($0, 1) }
            var ladder = [limits]
            let weight = { (section: Int) in limits[section] - (section == 1 ? 1 : 0) }
            // max(by:) keeps the first of equal elements, so walking the
            // indices backwards picks the later section on a tie.
            while let longest = limits.indices.reversed().filter({ limits[$0] > 1 }).max(by: { weight($0) < weight($1) }) {
                limits[longest] -= 1
                ladder.append(limits)
            }
            return ladder
        }
    }

    static let overview = Overview(accounts: 3, categories: 4, transactions: 3, bills: 3)
}
