import Foundation
import Testing
@testable import Actuali

struct AIAssistantSettingsViewTests {
    /// A photo on a cheap model costs a fraction of a cent, which two decimals
    /// would show as $0.00.
    @Test func dollarsKeepEnoughDecimalsForAFractionOfACent() {
        let locale = Locale(identifier: "en_US")

        #expect(AIAssistantSettingsView.dollars(0.0008, locale: locale) == "$0.0008")
        #expect(AIAssistantSettingsView.dollars(1.6, locale: locale) == "$1.60")
    }
}
