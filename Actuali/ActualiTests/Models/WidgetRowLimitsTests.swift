import Testing
@testable import Actuali

/// The providers read their row counts from WidgetRowLimits, and so do the
/// widget snapshot tests, so the two can't drift apart. These tests pin the
/// table itself: changing a widget's row count has to happen here too.
struct WidgetRowLimitsTests {
    private static let table: [(name: String, limits: WidgetRowLimits)] = [
        ("categoryBalance", .categoryBalance), ("accountBalance", .accountBalance),
        ("netWorth", .netWorth), ("toBeBudgeted", .toBeBudgeted), ("spendingSummary", .spendingSummary),
        ("upcomingBills", .upcomingBills), ("recentTransactions", .recentTransactions),
        ("largestTransactions", .largestTransactions), ("topSpending", .topSpending),
        ("overspentAlerts", .overspentAlerts),
    ]

    /// The gallery's rows for Small and Medium. Large and Extra Large
    /// Portrait have no count of their own: they're handed `fitted` rows and
    /// show as many as their height fits.
    @Test func rowLimitsAreTheWidgetGallerysCounts() {
        let expected: [String: [Int]] = [
            "categoryBalance": [1, 4],
            "accountBalance": [1, 4],
            "netWorth": [0, 3],
            "toBeBudgeted": [0, 0],
            "spendingSummary": [0, 0],
            "upcomingBills": [1, 3],
            "recentTransactions": [3, 4],
            "largestTransactions": [1, 3],
            "topSpending": [1, 3],
            "overspentAlerts": [1, 4],
        ]
        #expect(Set(Self.table.map(\.name)) == Set(expected.keys))
        for (name, limits) in Self.table {
            #expect([limits.small, limits.medium] == expected[name], "\(name)")
        }
    }

    /// More than Extra Large Portrait fits at the smallest text size (about
    /// 20 single-line rows at 500pt), so the height, never the count, is
    /// what stops a list.
    @Test func fittedIsMoreThanAnyFamilyFits() {
        #expect(WidgetRowLimits.fitted >= 20)
    }

    @Test func overviewSectionSizesAreTheGallerysCounts() {
        let overview = WidgetRowLimits.overview
        #expect([overview.accounts, overview.categories, overview.transactions, overview.bills] == [3, 4, 3, 3])
    }

    /// WidgetSnapshotBuilder caps every list at `fitted` (its prefixes and
    /// rankedCategories), so a bigger limit would leave rows empty; and a
    /// larger family never shows fewer rows than a smaller one.
    @Test func noRowLimitAsksForMoreThanTheSnapshotHolds() {
        for (name, limits) in Self.table {
            let counts = [limits.small, limits.medium, WidgetRowLimits.fitted]
            #expect(counts.allSatisfy { (0...WidgetRowLimits.fitted).contains($0) }, "\(name)")
            #expect(counts == counts.sorted(), "\(name)")
        }
        let overview = WidgetRowLimits.overview
        #expect([overview.accounts, overview.categories, overview.transactions, overview.bills]
            .allSatisfy { (1...WidgetRowLimits.fitted).contains($0) })
    }

    /// The Overview steps down a row at a time from the longest section, the
    /// later on a tie, with Categories counted a row short so it keeps one
    /// more; empty sections still get a row for their empty state.
    @Test func overviewLadderDropsARowAtATimeFromTheLongestSection() {
        #expect(WidgetRowLimits.Overview.ladder(counts: [3, 4, 3, 3]) == [
            [3, 4, 3, 3], [3, 4, 3, 2], [3, 4, 2, 2], [3, 3, 2, 2], [2, 3, 2, 2],
            [2, 3, 2, 1], [2, 3, 1, 1], [2, 2, 1, 1], [1, 2, 1, 1], [1, 1, 1, 1],
        ])
        #expect(WidgetRowLimits.Overview.ladder(counts: [0, 2, 0, 0]) == [[1, 2, 1, 1], [1, 1, 1, 1]])
        #expect(WidgetRowLimits.Overview.ladder(counts: [0, 0, 0, 0]) == [[1, 1, 1, 1]])
    }
}
