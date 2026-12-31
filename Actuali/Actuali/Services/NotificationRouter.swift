import Combine
import Foundation
import UIKit
import UserNotifications

/// Screen a tapped new-transaction notification or an `actuali://` link
/// resolves to. Identifiable so ContentView can drive a sheet from it.
enum NotificationDestination: Identifiable, Equatable {
    case editor(Transaction)
    case uncategorized
    case tag(Tag)

    var id: String {
        switch self {
        case .editor(let transaction): "editor-\(transaction.id)"
        case .uncategorized: "uncategorized"
        case .tag(let tag): "tag-\(tag.id)"
        }
    }
}

/// A PDF statement handed to Actuali from Share / "Open in…" or Shortcuts.
/// `account` is nil until the user picks one in the sheet (or the intent supplies it).
struct IncomingStatement: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var account: Account?
}

/// Routes tapped notifications to pending UI state. New-transaction
/// notifications resolve to a destination (a single transaction opens its
/// editor, a batch — or a transaction that no longer exists — opens the
/// uncategorized list). A log-failure tap opens the add-transaction form with
/// its prefill; a log-success tap navigates to the All Accounts transaction
/// list. Set as the notification-center delegate at launch (via `AppDelegate`)
/// so taps that cold-start the app are delivered.
@MainActor
final class NotificationRouter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    /// From a tapped log-failure notification (Wallet automation).
    @Published var pendingPrefill: TransactionPrefill?
    /// From Share / "Open in…" or `ImportStatementIntent`.
    @Published var pendingStatement: IncomingStatement?
    @Published var pendingAllAccountsNavigation = false

    /// Account whose transaction list should open after a credit card
    /// reminder tap. `MainTabView` reacts by selecting the Accounts tab and
    /// `AccountsListView` consumes the id by pushing the account.
    @Published var pendingAccountNavigation: String?

    /// Tab tag to select for an `actuali://` widget link. Not set by
    /// notifications, but this router is the app's cross-tab navigation
    /// channel; consumed by `MainTabView`.
    @Published var pendingTabNavigation: Int?

    /// Set to open the add-transaction sheet: by the Quick Add button, the
    /// Home Screen quick action and the `actuali://add-transaction` link.
    /// `MainTabView` presents the sheet, and dismissing it clears the flag.
    @Published var pendingAddTransaction = false

    /// The Quick Add button that set `pendingAddTransaction`, for the sheet
    /// to zoom out of. Nil for the ways in that have nothing to zoom out of.
    var addTransactionSourceID: UUID?

    /// The account the add-transaction sheet opens for. Nil for the default one.
    var addTransactionAccountID: String?

    /// The account whose screen is showing, for the + in the tab bar.
    var shownAccountID: String? {
        shownAccount?.id
    }

    private var shownAccount: (id: String, screen: UUID)?

    /// Called by an account's `screen` with its account, or with nil once it
    /// is gone. The next screen can come before that, even for the same
    /// account, so a screen only clears what it set itself.
    func showAccount(_ id: String?, on screen: UUID) {
        if let id {
            shownAccount = (id, screen)
        } else if shownAccount?.screen == screen {
            shownAccount = nil
        }
    }

    /// Opens the add-transaction sheet for a Quick Add button.
    func addTransaction(accountID: String?, sourceID: UUID? = nil) {
        addTransactionAccountID = accountID
        addTransactionSourceID = sourceID
        pendingAddTransaction = true
    }

    /// Requests Quick Add when the system's Lock Screen control is used.
    func openAddTransactionFromControl() {
        pendingAddTransaction = true
    }

    /// From a tapped new-transaction notification.
    @Published var destination: NotificationDestination?

    enum Route: Equatable {
        case editTransaction(id: String)
        case uncategorized
        case tag(name: String)
    }

    /// `actuali://uncategorized` and `actuali://tag/<name>` (GH #919). The tab
    /// links stay with `ContentView.tab(forDeepLink:)`.
    nonisolated static func route(deepLink url: URL) -> Route? {
        switch url.host {
        case "uncategorized":
            return .uncategorized
        case "tag":
            let name = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return name.isEmpty ? nil : .tag(name: name)
        default:
            return nil
        }
    }

    /// Pure mapping from a tapped notification's payload to a route.
    /// Returns nil for notifications this route doesn't own (e.g. the
    /// Wallet-automation banners, which carry a prefill or logged-marker).
    nonisolated static func route(categoryIdentifier: String,
                                  userInfo: [AnyHashable: Any]) -> Route? {
        guard categoryIdentifier == NewTransactionNotifier.categoryIdentifier else { return nil }
        let ids = userInfo[NewTransactionNotifier.transactionIdsKey] as? [String] ?? []
        if ids.count == 1, let id = ids.first {
            return .editTransaction(id: id)
        }
        return .uncategorized
    }

    /// Resolve a route against the store. Waits for the budget to load (a
    /// cold-launch tap arrives before `loadLocalBudget` finishes) and degrades
    /// to the uncategorized list when the transaction has since disappeared.
    /// A tag that doesn't exist resolves to nothing, so the link just opens the app.
    static func destination(for route: Route, in store: BudgetStore) async -> NotificationDestination? {
        switch route {
        case .uncategorized:
            return .uncategorized
        case .editTransaction(let id):
            await store.ensureBudgetReady()
            if let transaction = await store.transaction(withId: id) {
                return .editor(transaction)
            }
            return .uncategorized
        case .tag(let name):
            await store.ensureBudgetReady()
            return store.tagsByName[Tag.normalizeTagName(name).lowercased()].map { .tag($0) }
        }
    }

    /// Shows the route's screen. A route that resolves to nothing leaves an
    /// open sheet alone rather than dismissing it (and any edit in progress).
    func open(_ route: Route, in store: BudgetStore) async {
        if let destination = await Self.destination(for: route, in: store) {
            self.destination = destination
        }
    }

    /// These async delegate methods must stay MainActor-isolated: the bridged
    /// completion handler runs on whatever executor the method finishes on,
    /// and UIKit's post-response work (state restoration, snapshotting)
    /// asserts it is on the main thread. Marking them nonisolated crashes the
    /// app on every notification tap.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        if let newTransactionRoute = Self.route(categoryIdentifier: content.categoryIdentifier,
                                                userInfo: content.userInfo) {
            await open(newTransactionRoute, in: BudgetStore.shared)
            return
        }
        if content.categoryIdentifier == CreditCardDueNotifier.categoryIdentifier {
            await BudgetStore.shared.ensureBudgetReady()
        }
        route(userInfo: content.userInfo, categoryIdentifier: content.categoryIdentifier)
    }

    /// Maps a tapped notification's payload to pending UI state. Internal
    /// so unit tests can drive it without a real UNNotificationResponse.
    func route(userInfo: [AnyHashable: Any], categoryIdentifier: String? = nil) {
        if categoryIdentifier == CreditCardDueNotifier.categoryIdentifier,
           let accountId = userInfo[CreditCardDueNotifier.accountIdKey] as? String {
            pendingAccountNavigation = accountId
        } else if let prefill = TransactionPrefill(userInfo: userInfo) {
            pendingPrefill = prefill
        } else if TransactionLoggedMarker.isPresent(in: userInfo) {
            pendingAllAccountsNavigation = true
        }
    }

    /// Show banners even while the app is foregrounded — without this, iOS
    /// silently drops them and in-app users never see them. Union of both
    /// notification kinds' needs: the automation banners carry sound,
    /// new-transaction summaries are silent and should also land in
    /// Notification Center's list.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
