import Testing
@testable import Actuali

struct AccentColorPickerTests {
    @Test func turningOnStartsAtMauveAndKeepsAChoice() {
        #expect(AccentColorPicker.toggled(nil, on: true) == .mauve)
        #expect(AccentColorPicker.toggled(.teal, on: true) == .teal)
    }

    @Test func turningOffRestoresTheDefault() {
        #expect(AccentColorPicker.toggled(.teal, on: false) == nil)
    }
}
