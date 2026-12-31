import Foundation
import Testing
@testable import Actuali

@MainActor
struct NotificationRouterTests {
    // MARK: - Quick Add

    @Test func addingOpensTheSheetForTheGivenAccount() {
        let router = NotificationRouter()

        router.addTransaction(accountID: "savings")

        #expect(router.pendingAddTransaction)
        #expect(router.addTransactionAccountID == "savings")
    }

    @Test func theShownAccountFollowsTheAccountScreen() {
        let router = NotificationRouter()

        router.showAccount(from: nil, to: "savings")
        #expect(router.shownAccountID == "savings")

        router.showAccount(from: "savings", to: "checking")
        #expect(router.shownAccountID == "checking")

        router.showAccount(from: "checking", to: nil)
        #expect(router.shownAccountID == nil)
    }

    @Test func anAccountScreenOnItsWayOutLeavesTheNextOneAlone() {
        let router = NotificationRouter()

        router.showAccount(from: nil, to: "savings")
        router.showAccount(from: nil, to: "checking")
        router.showAccount(from: "savings", to: nil)

        #expect(router.shownAccountID == "checking")
    }

    // MARK: - Route parsing (tapped notification -> route)

    @Test func singleTransactionIdRoutesToEditor() {
        let route = NotificationRouter.route(
            categoryIdentifier: NewTransactionNotifier.categoryIdentifier,
            userInfo: [NewTransactionNotifier.transactionIdsKey: ["t1"]]
        )

        #expect(route == .editTransaction(id: "t1"))
    }

    @Test func multipleTransactionIdsRouteToUncategorized() {
        let route = NotificationRouter.route(
            categoryIdentifier: NewTransactionNotifier.categoryIdentifier,
            userInfo: [NewTransactionNotifier.transactionIdsKey: ["t1", "t2"]]
        )

        #expect(route == .uncategorized)
    }

    @Test func missingIdsRouteToUncategorized() {
        let route = NotificationRouter.route(
            categoryIdentifier: NewTransactionNotifier.categoryIdentifier,
            userInfo: [:]
        )

        #expect(route == .uncategorized)
    }

    @Test func unrelatedNotificationCategoryIsIgnored() {
        let route = NotificationRouter.route(
            categoryIdentifier: "SOMETHING_ELSE",
            userInfo: [NewTransactionNotifier.transactionIdsKey: ["t1"]]
        )

        #expect(route == nil)
    }

    // MARK: - Destination resolution (route -> screen)

    private func makeStore() async throws -> BudgetStore {
        let (database, _) = try await makeTestDatabase(TestSchema.core + [
            "INSERT INTO transactions (id, acct, amount, date) VALUES ('t1', 'acct1', -1250, 20260707)",
        ])
        return try await makeTestStore(database: database)
    }

    @Test func resolvesEditorForExistingTransaction() async throws {
        let store = try await makeStore()

        let destination = await NotificationRouter.destination(
            for: .editTransaction(id: "t1"), in: store
        )

        guard case .editor(let transaction) = destination else {
            Issue.record("Expected .editor, got \(destination)")
            return
        }
        #expect(transaction.id == "t1")
    }

    @Test func staleTransactionIdFallsBackToUncategorized() async throws {
        let store = try await makeStore()

        let destination = await NotificationRouter.destination(
            for: .editTransaction(id: "gone"), in: store
        )

        #expect(destination == .uncategorized)
    }

    @Test func uncategorizedRouteResolvesDirectly() async throws {
        let store = try await makeStore()

        let destination = await NotificationRouter.destination(
            for: .uncategorized, in: store
        )

        #expect(destination == .uncategorized)
    }

    // MARK: - Deep links (actuali:// URL -> route)

    @Test func deepLinkMapsUncategorizedAndTagRoutes() throws {
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://uncategorized"))) == .uncategorized)
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://tag/holiday"))) == .tag(name: "holiday"))
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://tag/caf%C3%A9"))) == .tag(name: "café"))
    }

    @Test func deepLinkIgnoresUnknownOrIncompleteRoutes() throws {
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://tag"))) == nil)
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://tag/"))) == nil)
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://budget"))) == nil)
        #expect(try NotificationRouter.route(deepLink: #require(URL(string: "actuali://localhost/openid-cb?token=abc"))) == nil)
    }

    @Test func tagRouteResolvesExistingTagIgnoringCase() async throws {
        let store = try await makeStore()
        store.tags = [Tag(id: "tag1", tag: "Holiday")]

        let destination = await NotificationRouter.destination(for: .tag(name: "holiday"), in: store)

        #expect(destination == .tag(Tag(id: "tag1", tag: "Holiday")))
    }

    /// The app labels tags `#holiday`, so a link built from that label
    /// (`actuali://tag/%23holiday`) still has to find the tag.
    @Test func tagRouteIgnoresLeadingHashAndWhitespace() async throws {
        let store = try await makeStore()
        store.tags = [Tag(id: "tag1", tag: "holiday")]
        let route = try NotificationRouter.route(deepLink: #require(URL(string: "actuali://tag/%23holiday%20")))

        let destination = try await NotificationRouter.destination(for: #require(route), in: store)

        #expect(destination == .tag(Tag(id: "tag1", tag: "holiday")))
    }

    @Test func openingMissingTagKeepsTheOpenSheet() async throws {
        let store = try await makeStore()
        let router = NotificationRouter()
        router.destination = .uncategorized

        await router.open(.tag(name: "groceries"), in: store)

        #expect(router.destination == .uncategorized)
    }

    @Test func openingExistingTagShowsIt() async throws {
        let store = try await makeStore()
        store.tags = [Tag(id: "tag1", tag: "holiday")]
        let router = NotificationRouter()

        await router.open(.tag(name: "holiday"), in: store)

        #expect(router.destination == .tag(Tag(id: "tag1", tag: "holiday")))
    }

    @Test func missingTagRouteResolvesToNothing() async throws {
        let store = try await makeStore()
        store.tags = [Tag(id: "tag1", tag: "Holiday")]

        let destination = await NotificationRouter.destination(for: .tag(name: "groceries"), in: store)

        #expect(destination == nil)
    }
}
