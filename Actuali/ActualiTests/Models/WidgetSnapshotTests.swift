import Foundation
import Testing
@testable import Actuali

struct WidgetSnapshotTests {
    /// The app writes the snapshot and the two extensions read it, so all three
    /// bundles must carry the same group from ACTUALI_APP_GROUP_ID. A per-target
    /// override leaves them apart and the widgets go blank with no error.
    @Test func everyBundleCarriesTheSameAppGroup() throws {
        let group = try #require(WidgetSnapshotStore.appGroupID)
        for path in ["PlugIns/ActualiWidgets.appex", "Extensions/ActualiWalletDelivery.appex"] {
            let bundle = try #require(Bundle(url: Bundle.main.bundleURL.appendingPathComponent(path)), "\(path)")
            #expect(bundle.object(forInfoDictionaryKey: "ActualiAppGroupID") as? String == group, "\(path)")
        }
    }

    private func makeStore() throws -> WidgetSnapshotStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetSnapshotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return WidgetSnapshotStore(containerURL: dir)
    }

    private func sampleSnapshot() -> WidgetSnapshot {
        WidgetSnapshot(
            month: "2026-08",
            generatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            balancesHidden: false,
            categories: [
                WidgetCategoryBalance(id: "a", name: "Dining Out", available: 12345, formattedAvailable: "$123.45"),
                WidgetCategoryBalance(id: "b", name: "Groceries", available: -2000, formattedAvailable: "-$20.00"),
                WidgetCategoryBalance(id: "c", name: "Fun Money", available: 0, formattedAvailable: "$0.00"),
            ]
        )
    }

    // MARK: - Store

    @Test func readReturnsNilWhenNoSnapshotWritten() throws {
        let store = try makeStore()

        #expect(store.read() == nil)
    }

    @Test func writeThenReadRoundTrips() throws {
        let store = try makeStore()
        let snapshot = sampleSnapshot()

        try store.write(snapshot)

        #expect(store.read() == snapshot)
    }

    @Test func writeReplacesPreviousSnapshot() throws {
        let store = try makeStore()
        try store.write(sampleSnapshot())
        let newer = WidgetSnapshot(
            month: "2026-09",
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            balancesHidden: true,
            categories: []
        )

        try store.write(newer)

        #expect(store.read() == newer)
    }

    @Test func clearRemovesSnapshot() throws {
        let store = try makeStore()
        try store.write(sampleSnapshot())

        store.clear()

        #expect(store.read() == nil)
    }

    @Test func readReturnsNilForCorruptFile() throws {
        let store = try makeStore()

        try Data("not json".utf8).write(to: store.fileURL)

        #expect(store.read() == nil)
    }

    // MARK: - Month staleness

    @Test func snapshotIsCurrentOnlyForItsOwnMonth() {
        let calendar = Calendar.current
        let inAugust = calendar.date(from: DateComponents(year: 2026, month: 8, day: 15))!
        let inSeptember = calendar.date(from: DateComponents(year: 2026, month: 9, day: 1))!

        let snapshot = sampleSnapshot()

        #expect(snapshot.isForMonth(containing: inAugust))
        #expect(!snapshot.isForMonth(containing: inSeptember))
    }

    // MARK: - Category selection

    @Test func selectionPreservesChosenOrderAndDropsUnknownIds() {
        let picked = sampleSnapshot().categories(matching: ["c", "missing", "a"], limit: 4)

        #expect(picked.map(\.id) == ["c", "a"])
    }

    @Test func emptySelectionFallsBackToFirstCategories() {
        let picked = sampleSnapshot().categories(matching: [], limit: 2)

        #expect(picked.map(\.id) == ["a", "b"])
    }

    @Test func selectionIsCappedAtLimit() {
        let picked = sampleSnapshot().categories(matching: ["a", "b", "c"], limit: 2)

        #expect(picked.map(\.id) == ["a", "b"])
    }

    @Test func relativeDateUsesExplicitLocale() {
        let reference = Date(timeIntervalSince1970: 1_750_000_000)
        let date = reference.addingTimeInterval(-2 * 86400)

        #expect(WidgetDateFormatting.relative(
            date,
            relativeTo: reference,
            locale: Locale(identifier: "en_US")
        ) == "2 days ago")
        #expect(WidgetDateFormatting.relative(
            date,
            relativeTo: reference,
            locale: Locale(identifier: "fr_FR")
        ) == "il y a 2 jours")
    }

    /// The gallery's `.sample` entries are dated `.now`, which numeric style
    /// renders as "in 0 seconds"; a future date reads the same as now.
    @Test(arguments: [0.0, 0.3, 300])
    func relativeDateNeverReadsAsFuture(offset: TimeInterval) {
        let reference = Date(timeIntervalSince1970: 1_750_000_000)

        #expect(WidgetDateFormatting.relative(
            reference.addingTimeInterval(offset),
            relativeTo: reference,
            locale: Locale(identifier: "en_US")
        ) == "now")
    }

    // MARK: - BudgetStore publishing

    private func makeBudget(id: String, name: String, month: String) -> CategoryBudget {
        CategoryBudget(
            month: month, categoryId: id, categoryName: name,
            groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 0,
            budgeted: 10000, spent: -5000, available: 5000, carryover: 0
        )
    }

    @Test @MainActor func publishUsesWidgetMonthNotBrowsedMonth() throws {
        let budgetStore = BudgetStore.previewInstance()
        let store = try makeStore()
        budgetStore.widgetSnapshotStore = store
        // The user is browsing January's history while the calendar says August.
        budgetStore.currentBudgetMonth = BudgetMonth(
            month: "2026-01", categoryBudgets: [makeBudget(id: "old", name: "Old", month: "2026-01")]
        )
        budgetStore.widgetBudgetMonth = BudgetMonth(
            month: "2026-08", categoryBudgets: [makeBudget(id: "dining", name: "Dining Out", month: "2026-08")]
        )

        budgetStore.publishWidgetSnapshot()

        #expect(store.read()?.categories.map(\.id) == ["dining"])
    }

    @Test @MainActor func publishExcludesHiddenCategoryRows() throws {
        let budgetStore = BudgetStore.previewInstance()
        let store = try makeStore()
        budgetStore.widgetSnapshotStore = store
        budgetStore.widgetBudgetMonth = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [makeBudget(id: "visible", name: "Visible", month: "2026-08")],
            toBudget: 0,
            hiddenCategoryBudgets: [makeBudget(id: "hidden", name: "Hidden", month: "2026-08")]
        )

        budgetStore.publishWidgetSnapshot()

        #expect(store.read()?.categories.map(\.id) == ["visible"])
    }

    @Test @MainActor func publishIsNoOpBeforeAnyBudgetLoads() throws {
        let budgetStore = BudgetStore.previewInstance()
        let store = try makeStore()
        budgetStore.widgetSnapshotStore = store
        budgetStore.widgetBudgetMonth = nil

        budgetStore.publishWidgetSnapshot()

        #expect(store.read() == nil)
    }

    @Test @MainActor func clearRemovesPublishedSnapshot() throws {
        let budgetStore = BudgetStore.previewInstance()
        let store = try makeStore()
        budgetStore.widgetSnapshotStore = store
        budgetStore.widgetBudgetMonth = BudgetMonth(
            month: "2026-08", categoryBudgets: [makeBudget(id: "dining", name: "Dining Out", month: "2026-08")]
        )
        budgetStore.publishWidgetSnapshot()

        budgetStore.clearWidgetSnapshot()

        #expect(store.read() == nil)
    }

    // MARK: - Building from category budgets

    @Test func makeSortsByGroupThenCategoryOrderAndFormats() {
        // Deliberately out of order: fetchBudgetMonth gives no order
        // guarantee, so make(from:) must sort the way the Budget tab does.
        let budgets = [
            CategoryBudget(
                month: "2026-08", categoryId: "grocery", categoryName: "Groceries",
                groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 1,
                budgeted: 40000, spent: -42000, available: -2000, carryover: 0
            ),
            CategoryBudget(
                month: "2026-08", categoryId: "rent", categoryName: "Rent",
                groupId: "g0", groupName: "Bills", groupSortOrder: -1, categorySortOrder: 5,
                budgeted: 100_000, spent: -100_000, available: 0, carryover: 0
            ),
            CategoryBudget(
                month: "2026-08", categoryId: "dining", categoryName: "Dining Out",
                groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 0,
                budgeted: 30000, spent: -17655, available: 12345, carryover: 0
            ),
        ]
        let generated = Date(timeIntervalSince1970: 1_750_000_000)

        let snapshot = WidgetSnapshot.make(
            from: budgets,
            month: "2026-08",
            balancesHidden: false,
            generatedAt: generated
        ) { cents in "<\(cents)>" }

        #expect(snapshot.month == "2026-08")
        #expect(snapshot.generatedAt == generated)
        #expect(snapshot.balancesHidden == false)
        #expect(snapshot.categories == [
            WidgetCategoryBalance(id: "rent", name: "Rent", available: 0, formattedAvailable: "<0>"),
            WidgetCategoryBalance(id: "dining", name: "Dining Out", available: 12345, formattedAvailable: "<12345>"),
            WidgetCategoryBalance(id: "grocery", name: "Groceries", available: -2000, formattedAvailable: "<-2000>"),
        ])
    }

    // MARK: - Accounts & Net Worth

    @Test func makePopulatesAccountsAndNetWorth() {
        let accounts = [
            Account(id: "closed", name: "Old Checking", type: .checking, offBudget: false, closed: true, sortOrder: 0, balance: 10000),
            Account(id: "savings", name: "Savings", type: .savings, offBudget: false, closed: false, sortOrder: 2, balance: 500_000),
            Account(id: "checking", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 1, balance: 250_000),
        ]

        let snapshot = WidgetSnapshot.make(
            from: [],
            month: "2026-08",
            balancesHidden: false,
            generatedAt: Date(),
            format: { "$\($0)" },
            accounts: accounts
        )

        #expect(snapshot.accounts?.map(\.id) == ["checking", "savings"])
        #expect(snapshot.netWorth == 750_000)
        #expect(snapshot.formattedNetWorth == "$750000")
    }

    @Test func accountSelectionMatching() {
        var snapshot = sampleSnapshot()
        snapshot.accounts = [
            WidgetAccountBalance(id: "1", name: "Checking", balance: 100, formattedBalance: "$1", type: "checking", offBudget: false),
            WidgetAccountBalance(id: "2", name: "Savings", balance: 200, formattedBalance: "$2", type: "savings", offBudget: false),
            WidgetAccountBalance(id: "3", name: "Investment", balance: 300, formattedBalance: "$3", type: "investment", offBudget: true),
        ]

        // Custom selection
        let matched = snapshot.accounts(matching: ["3", "1"], limit: 2)
        #expect(matched.map(\.id) == ["3", "1"])

        // Empty selection falls back to on-budget accounts
        let fallback = snapshot.accounts(matching: [], limit: 4)
        #expect(fallback.map(\.id) == ["1", "2"])
    }

    // MARK: - To Be Budgeted & Spending

    @Test func makePopulatesToBeBudgetedAndSpending() {
        let month = BudgetMonth(
            month: "2026-08",
            categoryBudgets: [
                CategoryBudget(
                    month: "2026-08", categoryId: "c1", categoryName: "Groceries",
                    groupId: "g1", groupName: "Everyday", groupSortOrder: 0, categorySortOrder: 0,
                    budgeted: 200_000, spent: -150_000, available: 50000, carryover: 0
                ),
            ],
            incomeCategories: [
                IncomeCategory(
                    month: "2026-08", categoryId: "i1", categoryName: "Salary",
                    groupName: "Income", sortOrder: 0, budgeted: 0, received: 300_000
                ),
            ],
            toBudget: 45000
        )

        let snapshot = WidgetSnapshot.make(
            from: [],
            month: "2026-08",
            balancesHidden: false,
            generatedAt: Date(),
            format: { "$\($0)" },
            budgetMonth: month
        )

        #expect(snapshot.toBudget == 45000)
        #expect(snapshot.formattedToBudget == "$45000")
        #expect(snapshot.totalBudgeted == 200_000)
        #expect(snapshot.totalSpent == -150_000)
        #expect(snapshot.formattedTotalIncome == "$300000")
    }

    // MARK: - Upcoming Bills

    @Test func makePopulatesUpcomingBills() {
        let accounts = [
            Account(id: "a1", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 1, balance: 100),
            Account(id: "closed-acc", name: "Old", type: .checking, offBudget: false, closed: true, sortOrder: 2, balance: 0),
        ]

        let schedules = [
            ScheduleSummary(
                id: "s1", name: "Electric", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 25), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: nil,
                amount: .fixed(-12000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
            ScheduleSummary(
                id: "s2", name: "Completed Bill", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 20), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: nil,
                amount: .fixed(-5000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: true,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
            ScheduleSummary(
                id: "s3", name: "Internet", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 22), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: nil,
                amount: .fixed(-6000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
            ScheduleSummary(
                id: "s-paid", name: "Rent", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 21), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: nil,
                amount: .fixed(-100_000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
            ScheduleSummary(
                id: "s-closed", name: "Old Bill", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 23), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "closed-acc", payeeId: nil,
                amount: .fixed(-3000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
            ScheduleSummary(
                id: "s-empty-name", name: "", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: 26), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: "p1",
                amount: .fixed(-4000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            ),
        ]

        let payees = [Payee(id: "p1", name: "Netflix", transferAccountId: nil)]

        let snapshot = WidgetSnapshot.make(
            from: [],
            month: "2026-08",
            balancesHidden: false,
            generatedAt: Date(),
            format: { "$\($0)" },
            accounts: accounts,
            schedules: schedules,
            scheduleStatuses: ["s3": .due, "s-paid": .paid],
            payees: payees
        )

        // Paid (s-paid), completed (s2), and closed account (s-closed) are dropped
        #expect(snapshot.upcomingBills?.count == 3)
        #expect(snapshot.upcomingBills?[0].id == "s3") // earlier date (Aug 22 vs Aug 25)
        #expect(snapshot.upcomingBills?[0].status == .due)
        #expect(snapshot.upcomingBills?[1].id == "s1")
        #expect(snapshot.upcomingBills?[1].status == .upcoming)
        #expect(snapshot.upcomingBills?[2].id == "s-empty-name")
        #expect(snapshot.upcomingBills?[2].title == "Netflix") // empty name fell back to payee
    }

    @Test func upcomingBillsMarkMissedOverdueAndCapAtEight() {
        let schedules = (1...10).map { day in
            ScheduleSummary(
                id: "s\(day)", name: "Bill \(day)", ruleId: nil,
                nextDate: DayDate(year: 2026, month: 8, day: day), nextDateRowId: nil, baseNextDateTs: nil,
                accountId: "a1", payeeId: nil,
                amount: .fixed(-1000), amountOp: .isExactly, dateOp: nil,
                dateCondition: nil, postsTransaction: true, completed: false,
                customUpcomingLength: nil, sortOrder: nil, isCustom: false,
                conditionsJSON: nil, actionsJSON: nil
            )
        }

        let snapshot = WidgetSnapshot.make(
            from: [],
            month: "2026-08",
            balancesHidden: false,
            generatedAt: Date(),
            format: { "$\($0)" },
            accounts: [Account(id: "a1", name: "Checking", type: .checking, offBudget: false, closed: false, sortOrder: 1, balance: 0)],
            schedules: schedules.reversed(),
            scheduleStatuses: ["s1": .missed]
        )

        #expect(snapshot.upcomingBills?.map(\.id) == (1...8).map { "s\($0)" })
        #expect(snapshot.upcomingBills?.first?.status == .overdue)
    }
}
