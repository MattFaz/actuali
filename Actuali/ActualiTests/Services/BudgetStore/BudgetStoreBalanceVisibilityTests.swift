import Foundation
import Testing
import UIKit
@testable import Actuali

/// The hide-balances privacy mask must replace every formatted amount with
/// the shared placeholder while on, format normally while off, and persist
/// like the other display settings.
@MainActor
struct BudgetStoreBalanceVisibilityTests {
    @Test func balancesShowByDefault() {
        let store = BudgetStore.previewInstance()
        #expect(!store.hideBalances)
        #expect(store.displayBalance(123_456) == store.formatCurrency(123_456))
        #expect(store.displayBalanceWholeUnits(123_456) == store.formatCurrencyWholeUnits(123_456))
    }

    @Test func displayBalanceMasksWhenHidden() {
        let store = BudgetStore.previewInstance()
        store.hideBalances = true
        #expect(store.displayBalance(123_456) == BudgetStore.hiddenBalanceText)
        #expect(store.displayBalanceWholeUnits(123_456) == BudgetStore.hiddenBalanceText)
    }

    /// GH #585: Compact cells showed no currency anywhere on screen. They must
    /// carry the symbol, narrowed when Symbol Only is on, exactly like Clean.
    @Test func budgetCellsShowCurrencySymbol() {
        let store = BudgetStore.previewInstance()
        let enUS = Locale(identifier: "en_US")
        store.currencyCode = "AUD"
        store.hideBalances = false
        store.hideDecimalPlaces = false
        store.useNarrowCurrencySymbol = true
        #expect(store.displayBalance(3_602_718, locale: enUS) == "$36,027.18")
        store.useNarrowCurrencySymbol = false
        #expect(store.displayBalance(3_602_718, locale: enUS) == "A$36,027.18")
    }

    /// The mask must never leak a digit, sign, or currency symbol for any
    /// amount, including the values most likely to hit formatter edge cases.
    @Test(arguments: [0, -1, 1, Int.max, Int.min + 1, -987_654_321])
    func maskIsAmountIndependent(cents: Int) {
        let store = BudgetStore.previewInstance()
        store.hideBalances = true
        #expect(store.displayBalance(cents) == BudgetStore.hiddenBalanceText)
    }

    @Test func togglePersistsToUserDefaults() {
        let store = BudgetStore.previewInstance()
        store.hideBalances = true
        #expect(UserDefaults.standard.object(forKey: "hideBalances") as? Bool == true)
        store.hideBalances = false
        #expect(UserDefaults.standard.object(forKey: "hideBalances") as? Bool == false)
    }

    @Test func decimalPlacePreferenceFormatsDisplayOnlyAsWholeUnits() {
        let store = BudgetStore.previewInstance()
        store.currencyCode = "USD"
        store.useNarrowCurrencySymbol = true
        store.hideDecimalPlaces = true

        #expect(store.displayBalance(123_456) == store.formatCurrencyWholeUnits(123_456))
        // Exact-value workflows such as reconciliation and split remainders
        // deliberately bypass the display preference.
        #expect(store.formatCurrency(123_456) != store.formatCurrencyWholeUnits(123_456))
        #expect(store.displaySpentCaption(-123_456) == store.formatCurrencyWholeUnits(123_456))

        store.hideDecimalPlaces = false
        let standard = CurrencyAmountFormat.string(
            cents: 123_456, currencyCode: store.currencyCode,
            narrowSymbol: store.useNarrowCurrencySymbol
        )
        #expect(store.displayBalance(123_456) == standard)
    }

    @Test func decimalPlacePreferencePersistsToUserDefaults() {
        let store = BudgetStore.previewInstance()
        store.hideDecimalPlaces = true
        #expect(UserDefaults.standard.object(forKey: "hideDecimalPlaces") as? Bool == true)
        store.hideDecimalPlaces = false
        #expect(UserDefaults.standard.object(forKey: "hideDecimalPlaces") as? Bool == false)
    }

    @Test func shakeToHideBalancesDefaultsToFalse() {
        let store = BudgetStore.previewInstance()
        #expect(!store.shakeToHideBalances)
    }

    @Test func shakeToHideBalancesPersistsToUserDefaults() {
        let store = BudgetStore.previewInstance()
        store.shakeToHideBalances = true
        #expect(UserDefaults.standard.object(forKey: "shakeToHideBalances") as? Bool == true)
        store.shakeToHideBalances = false
        #expect(UserDefaults.standard.object(forKey: "shakeToHideBalances") as? Bool == false)
    }

    @Test func handleDeviceShakeTogglesHideBalancesWhenEnabled() {
        let store = BudgetStore.previewInstance()
        store.shakeToHideBalances = true
        store.hideBalances = false

        store.handleDeviceShake()
        #expect(store.hideBalances)
        #expect(store.shakeFeedbackTrigger)

        store.handleDeviceShake()
        #expect(!store.hideBalances)
        #expect(!store.shakeFeedbackTrigger)
    }

    @Test func handleDeviceShakeNoOpsWhenDisabled() {
        let store = BudgetStore.previewInstance()
        store.shakeToHideBalances = false
        store.hideBalances = false

        store.handleDeviceShake()
        #expect(!store.hideBalances)
        #expect(!store.shakeFeedbackTrigger)
    }

    @Test func shakeResponderPreservesTextFieldFocusAfterLateNotifications() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }

        let responder = ShakeResponderView(isEnabled: true) {}
        controller.view.addSubview(responder)
        try #require(responder.isFirstResponder)
        let field = UITextField()
        controller.view.addSubview(field)
        try #require(field.becomeFirstResponder())

        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        #expect(field.isFirstResponder)
        NotificationCenter.default.post(name: UIWindow.didBecomeKeyNotification, object: window)
        #expect(field.isFirstResponder)
        #expect(!responder.isFirstResponder)

        try #require(field.resignFirstResponder())
        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        #expect(responder.isFirstResponder)
    }

    @Test func shakeResponderRoutesOnlyWhileEnabled() {
        var shakeCount = 0
        let responder = ShakeResponderView(isEnabled: true) { shakeCount += 1 }

        responder.motionEnded(.motionShake, with: nil)
        #expect(shakeCount == 1)

        responder.update(isEnabled: false) { shakeCount += 1 }
        responder.motionEnded(.motionShake, with: nil)
        #expect(shakeCount == 1)
    }
}
