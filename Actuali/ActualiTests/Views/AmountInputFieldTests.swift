import SwiftUI
import Testing
import UIKit
@testable import Actuali

/// Drives AmountInputField's UITextFieldDelegate coordinator directly,
/// simulating keystrokes the way UIKit delivers them.
@MainActor
struct AmountInputFieldTests {
    final class TextBox {
        var value: String
        init(_ value: String = "") {
            self.value = value
        }
    }

    /// Builds a coordinator wired to a real UITextField, mirroring makeUIView.
    private func makeField(
        initial: String = "",
        allowsNegative: Bool = false,
        conventionalAmountEntry: Bool = false,
        onToggleSign: (@MainActor () -> Void)? = nil
    ) -> (coordinator: AmountInputField.Coordinator, textField: UITextField, box: TextBox) {
        let box = TextBox(initial)
        let field = AmountInputField(
            text: Binding(get: { box.value }, set: { box.value = $0 }),
            conventionalAmountEntry: conventionalAmountEntry,
            allowsNegative: allowsNegative,
            onToggleSign: onToggleSign
        )
        let coordinator = field.makeCoordinator()
        let textField = UITextField()
        textField.text = initial
        coordinator.textField = textField
        coordinator.sync(fromDisplay: initial)
        return (coordinator, textField, box)
    }

    private func type(
        _ string: String,
        into coordinator: AmountInputField.Coordinator,
        _ textField: UITextField
    ) {
        for character in string {
            let end = (textField.text as NSString?)?.length ?? 0
            _ = coordinator.textField(
                textField,
                shouldChangeCharactersIn: NSRange(location: end, length: 0),
                replacementString: String(character)
            )
        }
    }

    private func backspace(
        _ coordinator: AmountInputField.Coordinator,
        _ textField: UITextField
    ) {
        let length = (textField.text as NSString?)?.length ?? 0
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: max(0, length - 1), length: min(1, length)),
            replacementString: ""
        )
    }

    /// Presses a keypad key the way a tap does, found by what VoiceOver reads.
    private func press(_ label: String, on keypad: UIView) {
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
        }
        let key = buttons(in: keypad).first { $0.accessibilityLabel == label }
        #expect(key != nil, "no \(label) key on the keypad")
        key?.performPrimaryAction()
    }

    private func button(withIdentifier identifier: String, in view: UIView) -> UIButton? {
        for subview in view.subviews {
            if let button = subview as? UIButton,
               button.accessibilityIdentifier == identifier {
                return button
            }
            if let button = button(withIdentifier: identifier, in: subview) {
                return button
            }
        }
        return nil
    }

    private func makeKeypad(
        for coordinator: AmountInputField.Coordinator,
        hasSign: Bool = false
    ) -> AmountKeypadView {
        AmountKeypadView(
            decimalSeparator: ".",
            onType: { coordinator.type($0) },
            onOperator: { coordinator.pushOperator($0) },
            onToggleSign: hasSign ? { coordinator.toggleSign() } : nil,
            onPaste: { coordinator.paste($0) },
            onDone: {}
        )
    }

    /// The columns are arranged left-to-right, with each column stacked top-to-bottom.
    private func digitColumns(in keypad: UIView) -> [[String]] {
        guard let keyStack = keypad.subviews.first(where: { $0 is UIStackView }) as? UIStackView else {
            return []
        }
        return keyStack.arrangedSubviews.compactMap { $0 as? UIStackView }.map { column in
            column.arrangedSubviews.prefix(3).compactMap { ($0 as? UIButton)?.accessibilityLabel }
        }
    }

    @Test func calculatorKeypadUsesCalculatorDigitOrder() {
        let keypad = AmountKeypadView(
            decimalSeparator: ".",
            onType: { _ in },
            onOperator: { _ in },
            onToggleSign: nil,
            onPaste: { _ in true },
            onDone: {}
        )

        #expect(Array(digitColumns(in: keypad).prefix(3)) == [
            ["7", "4", "1"],
            ["8", "5", "2"],
            ["9", "6", "3"],
        ])
    }

    /// The keypad's keys run the same entry logic as typing: 1 00 + 2 00 is 3.00, and delete
    /// trims the operand being typed.
    @Test func keypadKeysRunTheFieldsEntryLogic() {
        let (coordinator, textField, box) = makeField()
        let keypad = makeKeypad(for: coordinator)
        for key in ["1", "00", "Add", "2", "00"] {
            press(key, on: keypad)
        }
        #expect(box.value == "3.00")
        press("Delete", on: keypad)
        #expect(box.value == "1.20")
        // The coordinator holds the field weakly; keep it alive to here.
        #expect(textField.text == "1.00 + 0.20")
    }

    /// ± flips a signed field's own text, and on an unsigned field hands the
    /// flip to the caller's sign. 00 stays either way.
    @Test func keypadSignFlipsTheFieldOrTheCallersSign() {
        func labels(in view: UIView) -> [String] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0.accessibilityLabel ?? ""] } ?? labels(in: $0) }
        }
        let (coordinator, textField, box) = makeField(initial: "5.00", allowsNegative: true)
        let keypad = makeKeypad(for: coordinator, hasSign: true)
        #expect(labels(in: keypad).contains("00"))
        press("Flip sign", on: keypad)
        #expect(box.value == "-5.00")
        #expect(textField.text == "-5.00")

        var flips = 0
        let (unsigned, unsignedField, unsignedBox) = makeField(initial: "5.00", onToggleSign: { flips += 1 })
        press("Flip sign", on: makeKeypad(for: unsigned, hasSign: true))
        #expect(flips == 1)
        #expect(unsignedBox.value == "5.00")
        #expect(unsignedField.text == "5.00")

        let (plain, _, _) = makeField()
        #expect(!labels(in: makeKeypad(for: plain)).contains("Flip sign"))
    }

    /// Paste replaces the entry with the clipboard's amount and refuses anything else.
    @Test func pasteReplacesTheEntryWithAValidAmount() {
        let (coordinator, textField, box) = makeField(initial: "5.00")
        #expect(coordinator.paste("1,234.50"))
        #expect(box.value == "1234.50")
        #expect(textField.text == "1,234.50")
        #expect(!coordinator.paste("not an amount"))
        #expect(box.value == "1234.50")
        // The pasted amount's cents are full; the next digit starts over.
        coordinator.type("7")
        #expect(box.value == "0.07")
    }

    /// While the caller's sign can't flip (a transfer with no partner, say),
    /// the keypad's ± goes dead with it, and comes back when it can.
    @Test func keypadSignFollowsTheCallersSignState() {
        func signKey(in view: UIView) -> UIButton? {
            for subview in view.subviews {
                if let button = subview as? UIButton, button.accessibilityLabel == "Flip sign" {
                    return button
                }
                if let found = signKey(in: subview) {
                    return found
                }
            }
            return nil
        }
        let (coordinator, _, _) = makeField(onToggleSign: {})
        let keypad = makeKeypad(for: coordinator, hasSign: true)
        #expect(signKey(in: keypad)?.isEnabled == true)
        keypad.isSignEnabled = false
        #expect(signKey(in: keypad)?.isEnabled == false)
        keypad.isSignEnabled = true
        #expect(signKey(in: keypad)?.isEnabled == true)
    }

    @Test func preferenceSelectsTheInstalledKeypad() {
        let (coordinator, textField, _) = makeField()

        coordinator.parent.configureKeyboard(
            for: textField,
            coordinator: coordinator,
            useCalculatorKeypad: false,
            decimalSeparator: "."
        )
        #expect(textField.inputView is DecimalAmountKeypadView)
        #expect(textField.inputAccessoryView?.accessibilityIdentifier == "amountKeypad.accessory")

        coordinator.parent.configureKeyboard(
            for: textField,
            coordinator: coordinator,
            useCalculatorKeypad: true,
            decimalSeparator: "."
        )
        #expect(textField.inputView is AmountKeypadView)
        #expect(textField.inputAccessoryView == nil)
    }

    /// The compact keypad types digits, and its bar carries the operators and
    /// a ± that goes dead while the caller's sign can't flip.
    @Test func compactKeypadAndBarRunTheFieldsEntryLogic() throws {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        coordinator.parent.canToggleSign = false
        coordinator.parent.configureKeyboard(
            for: textField, coordinator: coordinator, useCalculatorKeypad: false, decimalSeparator: "."
        )
        let keypad = try #require(textField.inputView)
        // A toolbar only adds its items' views on layout, so press them through the items.
        let barKeys = try #require(textField.inputAccessoryView as? UIToolbar).items?
            .compactMap { $0.customView as? UIButton } ?? []
        press("1", on: keypad)
        press("2", on: keypad)
        try #require(barKeys.first { $0.accessibilityLabel == "Add" }).performPrimaryAction()
        press("3", on: keypad)
        #expect(box.value == "0.15")
        #expect(textField.text == "0.12 + 0.03")
        #expect(coordinator.signButton?.accessibilityLabel == "Flip sign")
        #expect(coordinator.signButton?.isEnabled == false)
    }

    /// GH #746: the bar's six keys and the Done pill must fit the narrowest
    /// supported phone (375 pt) without Done falling into an overflow menu.
    @Test func compactBarFitsANarrowPhone() throws {
        let (coordinator, textField, _) = makeField(allowsNegative: true)
        coordinator.parent.configureKeyboard(
            for: textField, coordinator: coordinator, useCalculatorKeypad: false, decimalSeparator: "."
        )
        let bar = try #require(textField.inputAccessoryView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 800))
        window.rootViewController = UIViewController()
        window.isHidden = false
        defer { window.isHidden = true }
        bar.frame.size.width = 375
        window.rootViewController?.view.addSubview(bar)
        bar.layoutIfNeeded()
        func visible(_ view: UIView) -> [UIView] {
            view.isHidden || view.alpha == 0 ? [] : [view] + view.subviews.flatMap(visible)
        }
        let views = visible(bar)
        let labels = Set(views.compactMap { ($0 as? UIButton)?.accessibilityLabel })
        #expect(labels.isSuperset(of: ["Flip sign", "Add", "Subtract", "Multiply", "Divide"]))
        #expect(views.contains { ($0 as? UILabel)?.text == "Done" })
    }

    @Test func keypadDecimalAccessibilityLabelTracksNumberFormat() {
        let (coordinator, _, _) = makeField()
        let calculator = makeKeypad(for: coordinator)
        let calculatorDecimal = button(
            withIdentifier: "amountKeypad.key.decimal",
            in: calculator
        )
        #expect(calculatorDecimal?.accessibilityLabel == ".")
        calculator.decimalSeparator = ","
        #expect(calculatorDecimal?.configuration?.title == ",")
        #expect(calculatorDecimal?.accessibilityLabel == ",")

        let compact = DecimalAmountKeypadView(decimalSeparator: ".", onType: { _ in })
        let compactDecimal = button(
            withIdentifier: "amountKeypad.key.decimal",
            in: compact
        )
        #expect(compactDecimal?.accessibilityLabel == ".")
        compact.decimalSeparator = ","
        #expect(compactDecimal?.configuration?.title == ",")
        #expect(compactDecimal?.accessibilityLabel == ",")
    }

    @Test func calculatorModeShiftsDigitsIntoCents() {
        let (coordinator, textField, box) = makeField()
        type("120", into: coordinator, textField)
        #expect(textField.text == "1.20")
        #expect(box.value == "1.20")
    }

    @Test func selectedDotCommaFormatChangesGroupingAndDecimalSeparator() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .dotComma
        type("123456", into: coordinator, textField)
        #expect(textField.text == "1.234,56")
        #expect(box.value == "1234.56")
    }

    @Test func selectedSpaceCommaFormatUsesNarrowNoBreakSpace() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .spaceComma
        type("123456", into: coordinator, textField)
        #expect(textField.text == "1\u{202F}234,56")
        #expect(box.value == "1234.56")
    }

    @Test func selectedApostropheDotFormatUsesActualApostrophe() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .apostropheDot
        type("123456", into: coordinator, textField)
        #expect(textField.text == "1\u{2019}234.56")
        #expect(box.value == "1234.56")
    }

    @Test func selectedIndianFormatUsesIndianGrouping() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .commaDotIn
        type("123456789", into: coordinator, textField)
        #expect(textField.text == "12,34,567.89")
        #expect(box.value == "1234567.89")
    }

    @Test func pastingSpaceCommaPreservesCanonicalAmount() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .spaceComma
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "1\u{202F}234,56"
        )
        #expect(textField.text == "1\u{202F}234,56")
        #expect(box.value == "1234.56")
    }

    @Test func pastingApostropheDotPreservesCanonicalAmount() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .apostropheDot
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "1\u{2019}234.56"
        )
        #expect(textField.text == "1\u{2019}234.56")
        #expect(box.value == "1234.56")
    }

    // MARK: - Conventional entry

    @Test func conventionalModeEntersWholeDigitsWithoutShiftingCents() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        #expect(textField.text == "12")
        #expect(box.value == "12")
    }

    @Test func pastingGroupedDecimalPreservesTheWholeAmount() {
        let (coordinator, textField, box) = makeField()
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "450,046.23"
        )

        #expect(textField.text == "450,046.23")
        #expect(box.value == "450046.23")
    }

    @Test func pastingConflictingFormatFallsBackToWholeAmount() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .commaDot

        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "1.234,56"
        )

        #expect(textField.text == "1,234.56")
        #expect(box.value == "1234.56")
    }

    @Test func pastingConflictingCommaDotFormatFallsBackToWholeAmount() {
        let (coordinator, textField, box) = makeField()
        coordinator.numberFormat = .dotComma

        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "1,234.56"
        )

        #expect(textField.text == "1.234,56")
        #expect(box.value == "1234.56")
    }

    @Test func pastingAnOversizedNumberIsRejectedInsteadOfCrashing() {
        let (coordinator, textField, box) = makeField()

        let accepted = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "1,000,000,000,000,000,000,000"
        )

        #expect(accepted == false)
        #expect(box.value == "")
        #expect(textField.text == "")
    }

    @Test func pastingGroupedDecimalInConventionalModeKeepsSignAndCents() {
        let (coordinator, textField, box) = makeField(
            allowsNegative: true, conventionalAmountEntry: true
        )
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 0),
            replacementString: "-450,046.23"
        )

        #expect(box.value == "-450046.23")
    }

    @Test func conventionalModeKeepsExplicitDecimalEntry() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12.05", into: coordinator, textField)
        #expect(textField.text == "12.05")
        #expect(box.value == "12.05")
    }

    @Test func conventionalModeLimitsFractionToTwoDigits() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12.056", into: coordinator, textField)
        #expect(textField.text == "12.05")
        #expect(box.value == "12.05")
    }

    @Test func conventionalModeBackspaceWorksThroughDecimalAndDigits() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12.05", into: coordinator, textField)

        backspace(coordinator, textField)
        #expect(box.value == "12")

        backspace(coordinator, textField)
        #expect(box.value == "12")

        backspace(coordinator, textField)
        #expect(box.value == "12")

        backspace(coordinator, textField)
        #expect(box.value == "1")

        backspace(coordinator, textField)
        #expect(box.value == "")
    }

    @Test func conventionalModeKeepsEmptyFieldEmpty() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        backspace(coordinator, textField)
        #expect(textField.text == "")
        #expect(box.value == "")
    }

    @Test func conventionalModeEditsPrefilledAmount() {
        let (coordinator, textField, box) = makeField(
            initial: "12.5", conventionalAmountEntry: true
        )
        type("0", into: coordinator, textField)
        #expect(textField.text == "12.50")
        #expect(box.value == "12.50")
    }

    @Test func conventionalModeSupportsNegativeAmounts() {
        let (coordinator, textField, box) = makeField(
            allowsNegative: true, conventionalAmountEntry: true
        )
        coordinator.toggleSign()
        type("12.05", into: coordinator, textField)
        #expect(textField.text == "-12.05")
        #expect(box.value == "-12.05")
    }

    @Test func conventionalModeAdditionEvaluatesWhenEditingEnds() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("6", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "18")
    }

    @Test func conventionalModeSubtractionEvaluatesWhenEditingEnds() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        coordinator.pushOperator(.subtract)
        type("6", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "6")
    }

    @Test func conventionalModeMultiplicationEvaluatesWhenEditingEnds() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        coordinator.pushOperator(.multiply)
        type("6", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "72")
    }

    @Test func conventionalModeDivisionEvaluatesWhenEditingEnds() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        coordinator.pushOperator(.divide)
        type("6", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "2")
    }

    @Test func conventionalModeEvaluatesLeftToRight() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("2", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("3", into: coordinator, textField)
        coordinator.pushOperator(.multiply)
        type("4", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "20")
    }

    @Test func conventionalModeBindingStaysValidDuringExpression() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("12", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("6", into: coordinator, textField)
        #expect(textField.text == "12 + 6")
        #expect(box.value == "18")
        #expect(Double(box.value) == 18)
    }

    /// A fractional result still carries its cents — the whole-number display
    /// is about not inventing a fraction, not about dropping one.
    @Test func conventionalModeKeepsCentsOnFractionalResult() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("5", into: coordinator, textField)
        coordinator.pushOperator(.divide)
        type("2", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(textField.text == "2.50")
        #expect(box.value == "2.50")
    }

    /// A prefilled whole amount must survive the round trip through
    /// `sync(fromDisplay:)` — the field is handed "%.2f" strings by callers.
    @Test func conventionalModeEditsPrefilledWholeAmount() {
        let (coordinator, textField, box) = makeField(
            initial: "324", conventionalAmountEntry: true
        )
        type("5", into: coordinator, textField)
        #expect(textField.text == "3,245")
        #expect(box.value == "3245")
    }

    @Test func toggleSignNegatesAndRestores() {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        type("5", into: coordinator, textField)
        #expect(box.value == "0.05")
        coordinator.toggleSign()
        #expect(textField.text == "-0.05")
        #expect(box.value == "-0.05")
        coordinator.toggleSign()
        #expect(box.value == "0.05")
    }

    @Test func toggleSignBeforeTypingCarriesIntoAmount() {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        coordinator.toggleSign()
        #expect(textField.text == "-")
        type("250", into: coordinator, textField)
        #expect(box.value == "-2.50")
    }

    /// Reconcile can show a negative balance, so the true signed result stands.
    @Test func prefilledNegativeAmountKeepsSignWhenEdited() {
        let (coordinator, textField, box) = makeField(initial: "-123.4", allowsNegative: true)
        type("5", into: coordinator, textField)
        #expect(box.value == "-123.45")
    }

    /// Tapping the field selects all; the next digit replaces everything.
    @Test func fullReplaceResetsSign() {
        let (coordinator, textField, box) = makeField(initial: "-123.45", allowsNegative: true)
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: 7),
            replacementString: "9"
        )
        #expect(box.value == "0.09")
    }

    @Test func backspaceClearsBareSign() {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        coordinator.toggleSign()
        #expect(textField.text == "-")
        backspace(coordinator, textField)
        #expect(textField.text == "")
        type("7", into: coordinator, textField)
        #expect(box.value == "0.07")
    }

    @Test func hardwareKeyboardMinusTogglesSign() {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        type("120-", into: coordinator, textField)
        #expect(box.value == "-1.20")
    }

    // MARK: - Keypad arithmetic

    @Test func additionEvaluatesWhenEditingEnds() {
        let (coordinator, textField, box) = makeField()
        type("1250", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("600", into: coordinator, textField)
        #expect(textField.text == "12.50 + 6.00")
        coordinator.textFieldDidEndEditing(textField)
        #expect(textField.text == "18.50")
        #expect(box.value == "18.50")
    }

    /// The Save button is an ordinary form row, so it never ends editing —
    /// the binding has to be parseable while the expression is still visible.
    @Test func bindingHoldsEvaluatedValueMidExpression() {
        let (coordinator, textField, box) = makeField()
        type("1250", into: coordinator, textField)
        coordinator.pushOperator(.add)
        #expect(box.value == "12.50")
        type("600", into: coordinator, textField)
        #expect(textField.text == "12.50 + 6.00")
        #expect(box.value == "18.50")
        #expect(Double(box.value) == 18.50)
    }

    @Test func evaluatesLeftToRightWithoutPrecedence() {
        let (coordinator, textField, box) = makeField()
        type("200", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("300", into: coordinator, textField)
        coordinator.pushOperator(.multiply)
        #expect(box.value == "5.00")
        type("400", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "20.00")
    }

    @Test func divisionSplitsAnAmount() {
        let (coordinator, textField, box) = makeField()
        type("4500", into: coordinator, textField)
        coordinator.pushOperator(.divide)
        type("300", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "15.00")
    }

    @Test func divisionByZeroLeavesRunningTotalIntact() {
        let (coordinator, textField, box) = makeField()
        type("1000", into: coordinator, textField)
        coordinator.pushOperator(.divide)
        type("000", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "10.00")
    }

    /// "12.50 ×" then Done must not multiply by an implied zero.
    @Test func danglingOperatorCollapsesToRunningTotal() {
        let (coordinator, textField, box) = makeField()
        type("1250", into: coordinator, textField)
        coordinator.pushOperator(.multiply)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "12.50")
    }

    @Test func secondOperatorSwapsTheArmedOne() {
        let (coordinator, textField, box) = makeField()
        type("1000", into: coordinator, textField)
        coordinator.pushOperator(.add)
        coordinator.pushOperator(.subtract)
        type("400", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "6.00")
    }

    @Test func operatorBeforeAnyInputIsIgnored() {
        let (coordinator, textField, box) = makeField()
        coordinator.pushOperator(.add)
        #expect(textField.text == "")
        type("500", into: coordinator, textField)
        #expect(box.value == "5.00")
    }

    @Test func backspaceThroughEmptyOperandUndoesTheOperator() {
        let (coordinator, textField, box) = makeField()
        type("1250", into: coordinator, textField)
        coordinator.pushOperator(.add)
        #expect(textField.text == "12.50 + ")

        backspace(coordinator, textField)
        #expect(textField.text == "12.50")
        #expect(box.value == "12.50")

        backspace(coordinator, textField)
        #expect(box.value == "12.50")
    }

    @Test func fullReplaceClearsAPendingExpression() {
        let (coordinator, textField, box) = makeField()
        type("1250", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("600", into: coordinator, textField)
        let length = (textField.text as NSString?)?.length ?? 0
        _ = coordinator.textField(
            textField,
            shouldChangeCharactersIn: NSRange(location: 0, length: length),
            replacementString: "9"
        )
        #expect(textField.text == "0.09")
        #expect(box.value == "0.09")
    }

    /// Reconcile can show a negative balance, so the true signed result stands.
    @Test func negativeResultKeepsItsSignWhereAllowed() {
        let (coordinator, textField, box) = makeField(allowsNegative: true)
        type("500", into: coordinator, textField)
        coordinator.pushOperator(.subtract)
        type("2000", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "-15.00")
    }

    /// Elsewhere the sign comes from the expense/income toggle, so the field
    /// carries the magnitude rather than silently zeroing the entry.
    @Test func negativeResultBecomesMagnitudeWhereSignIsNotAllowed() {
        let (coordinator, textField, box) = makeField()
        type("500", into: coordinator, textField)
        coordinator.pushOperator(.subtract)
        type("2000", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(box.value == "15.00")
    }

    @Test func resultStaysEditableAfterEvaluating() {
        let (coordinator, textField, box) = makeField(conventionalAmountEntry: true)
        type("10", into: coordinator, textField)
        coordinator.pushOperator(.add)
        type("8.5", into: coordinator, textField)
        coordinator.textFieldDidEndEditing(textField)
        #expect(textField.text == "18.50")
        #expect(box.value == "18.50")
        backspace(coordinator, textField)
        #expect(box.value == "18.50")
    }

    @Test func minusIsIgnoredWhenNegativeNotAllowed() {
        let (coordinator, textField, box) = makeField(initial: "-1.20")
        type("-", into: coordinator, textField)
        #expect(box.value.hasPrefix("-") == false)
        coordinator.toggleSign()
        // Sign toggle exists but sync/full-replace never mark unsigned fields
        // negative; typed digits keep the amount positive.
        type("5", into: coordinator, textField)
        #expect(textField.text?.hasPrefix("-") == false)
    }
}
