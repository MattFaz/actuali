import UIKit

/// One styled key shared by the calculator and compact amount keypads.
@MainActor
private struct AmountKeypadKey {
    enum Style {
        case digit, function, done
    }

    let button: UIButton

    init(
        title: String? = nil,
        symbol: String? = nil,
        label: String,
        style: Style,
        typesText: Bool = false,
        glass: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        let chosen = style == .digit ? nil : CatppuccinAccent.persisted
        var configuration = Self.configuration(for: style, glass: glass, chosen: chosen)
        configuration.title = title
        configuration.image = symbol.flatMap { UIImage(systemName: $0) }
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .title3)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: style == .done ? .headline : .title2)
            return attributes
        }
        button = UIButton(configuration: configuration, primaryAction: UIAction { _ in
            UIDevice.current.playInputClick()
            action()
        })
        // Prominent glass draws in the button's tint, not baseBackgroundColor,
        // and the keypad lives in the keyboard's window, outside SwiftUI's .tint.
        if let chosen {
            button.tintColor = chosen.uiColor
        }
        button.accessibilityLabel = label
        if typesText {
            button.accessibilityTraits = .keyboardKey
        }
    }

    private static func configuration(for style: Style, glass: Bool, chosen: CatppuccinAccent?) -> UIButton.Configuration {
        let accent = chosen?.uiColor ?? UIColor(named: "AccentColor") ?? .tintColor
        let onAccent = chosen?.onAccentUIColor ?? .white
        if glass, #available(iOS 26.0, *) {
            var configuration: UIButton.Configuration = style == .digit ? .glass() : .prominentGlass()
            configuration.cornerStyle = .capsule
            switch style {
            case .digit:
                configuration.baseForegroundColor = .label
            case .function:
                configuration.baseBackgroundColor = accent.withAlphaComponent(0.25)
                configuration.baseForegroundColor = .label
            case .done:
                configuration.baseBackgroundColor = accent
                configuration.baseForegroundColor = onAccent
            }
            return configuration
        }
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .fixed
        configuration.background.cornerRadius = 10
        // Opaque fills keep the tab bar hidden behind the translucent keyboard.
        switch style {
        case .digit:
            configuration.baseBackgroundColor = UIColor {
                $0.userInterfaceStyle == .dark ? UIColor(white: 0.38, alpha: 1) : .white
            }
            configuration.baseForegroundColor = .label
        case .function:
            configuration.baseBackgroundColor = UIColor {
                $0.userInterfaceStyle == .dark ? UIColor(white: 0.24, alpha: 1) : UIColor(white: 0.78, alpha: 1)
            }
            configuration.baseForegroundColor = .label
        case .done:
            configuration.baseBackgroundColor = accent
            configuration.baseForegroundColor = onAccent
        }
        return configuration
    }
}

/// Builds equally sized keypad columns. The calculator's last column reserves
/// fixed-size rows for delete, sign and paste, letting Done fill the remaining space.
@MainActor
private func installKeypadColumns(
    _ columns: [[AmountKeypadKey]],
    fixedRowsInLastColumn: Int = 0,
    in inputView: UIInputView
) {
    let spacing: CGFloat = 6
    let columnStacks = columns.enumerated().map { index, column in
        let stack = UIStackView(arrangedSubviews: column.map(\.button))
        stack.axis = .vertical
        stack.spacing = spacing
        stack.distribution = index == columns.count - 1 && fixedRowsInLastColumn > 0 ? .fill : .fillEqually
        return stack
    }
    let keys = UIStackView(arrangedSubviews: columnStacks)
    keys.spacing = spacing
    keys.distribution = .fillEqually
    keys.translatesAutoresizingMaskIntoConstraints = false
    inputView.addSubview(keys)

    let firstKey = columns[0][0].button
    let fixedKeys = columns.last?.prefix(fixedRowsInLastColumn).map(\.button) ?? []
    // Self-sizing reads height from the keys. Lower priority lets them give
    // way while the input view animates in instead of logging a conflict.
    let keyHeight = firstKey.heightAnchor.constraint(equalToConstant: 50)
    keyHeight.priority = UILayoutPriority(999)
    // Full width on a phone, capped on iPad so the keys don't become too wide.
    let fullWidth = keys.widthAnchor.constraint(
        equalTo: inputView.safeAreaLayoutGuide.widthAnchor,
        constant: -2 * spacing
    )
    fullWidth.priority = .defaultHigh
    NSLayoutConstraint.activate(fixedKeys.map {
        $0.heightAnchor.constraint(equalTo: firstKey.heightAnchor)
    } + [
        keyHeight,
        keys.topAnchor.constraint(equalTo: inputView.topAnchor, constant: spacing),
        keys.bottomAnchor.constraint(equalTo: inputView.safeAreaLayoutGuide.bottomAnchor, constant: -spacing),
        keys.centerXAnchor.constraint(equalTo: inputView.safeAreaLayoutGuide.centerXAnchor),
        keys.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
        fullWidth,
    ])
}

/// The amount field's keyboard, laid out like a calculator (and like YNAB's):
///
///     1  2  3   ÷  ⌫
///     4  5  6   ×  ±
///     7  8  9   −  Paste
///     .  0  00  +  Done
///
/// On iOS 26 the keys are Liquid Glass.
///
/// The system decimal pad can't carry operator or Done keys, and a bar of
/// them floating above it read as a second keyboard. ± only shows where the
/// field has a sign to flip; without it Paste and Done take its row.
///
/// The keypad only reports keys; the field's coordinator applies them, so the
/// entry logic (cent shifting, replacing a selected amount) stays in one place.
final class AmountKeypadView: UIInputView, UIInputViewAudioFeedback {
    private var decimalKey: UIButton?
    private var signKey: UIButton?

    /// Follows the budget's number format, so the key matches what the
    /// field shows. The field accepts either separator.
    var decimalSeparator: String {
        didSet {
            decimalKey?.configuration?.title = decimalSeparator
            decimalKey?.accessibilityLabel = decimalSeparator
        }
    }

    /// Follows the caller's own sign control, so ± can't sit live while the
    /// button beside the field refuses to flip.
    var isSignEnabled = true {
        didSet { signKey?.isEnabled = isSignEnabled }
    }

    var enableInputClicksWhenVisible: Bool {
        true
    }

    /// `onType` gets one character, or "" for delete.
    init(
        decimalSeparator: String,
        onType: @escaping @MainActor (String) -> Void,
        onOperator: @escaping @MainActor (AmountInputField.Coordinator.Operator) -> Void,
        onToggleSign: (@MainActor () -> Void)?,
        onPaste: @escaping @MainActor (String) -> Bool,
        onDone: @escaping @MainActor () -> Void
    ) {
        self.decimalSeparator = decimalSeparator
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 240), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "amountKeypad"

        func type(_ text: String) -> AmountKeypadKey {
            let key = AmountKeypadKey(title: text, label: text, style: .digit, typesText: true, glass: true) {
                // 00 is two keystrokes: one replacement string longer than a
                // character reads as a paste.
                for character in text {
                    onType(String(character))
                }
            }
            key.button.accessibilityIdentifier = "amountKeypad.key.\(text)"
            return key
        }
        let decimal = AmountKeypadKey(
            title: decimalSeparator,
            label: decimalSeparator,
            style: .digit,
            typesText: true,
            glass: true
        ) {
            onType(".")
        }
        decimal.button.accessibilityIdentifier = "amountKeypad.key.decimal"
        let operators: [AmountInputField.Coordinator.Operator] = [.divide, .multiply, .subtract, .add]
        let delete = AmountKeypadKey(
            symbol: "delete.left",
            label: String(localized: "Delete"),
            style: .function,
            typesText: true,
            glass: true
        ) {
            onType("")
        }
        delete.button.accessibilityIdentifier = "amountKeypad.key.delete"
        let sign = onToggleSign.map {
            AmountKeypadKey(
                symbol: "plus.forwardslash.minus",
                label: String(localized: "Flip sign"),
                style: .function,
                glass: true,
                action: $0
            )
        }
        sign?.button.accessibilityIdentifier = "amountKeypad.key.sign"
        let done = AmountKeypadKey(
            title: String(localized: "Done"),
            label: String(localized: "Done"),
            style: .done,
            glass: true,
            action: onDone
        )
        let paste = AmountKeypadKey(
            symbol: "doc.on.clipboard",
            label: String(localized: "Paste amount"),
            style: .function,
            glass: true
        ) {
            // Read only on tap, so iOS's paste prompt shows only then.
            if !onPaste(UIPasteboard.general.string ?? "") {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
        paste.button.accessibilityIdentifier = "amountKeypad.key.paste"
        let operatorColumn = operators.map { op in
            AmountKeypadKey(
                symbol: op.symbolName,
                label: op.accessibilityLabel,
                style: .function,
                glass: true
            ) {
                onOperator(op)
            }
        }
        let lastColumn = [delete] + (sign.map { [$0] } ?? []) + [paste, done]
        let columns: [[AmountKeypadKey]] = [
            [type("1"), type("4"), type("7"), decimal],
            [type("2"), type("5"), type("8"), type("0")],
            [type("3"), type("6"), type("9"), type("00")],
            operatorColumn,
            lastColumn,
        ]
        decimalKey = decimal.button
        signKey = sign?.button
        installKeypadColumns(columns, fixedRowsInLastColumn: 2 + (sign == nil ? 0 : 1), in: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// A compact, app-owned counterpart to the system decimal pad. Keeping the
/// rows inside this input view lets the last row sit directly above the
/// home-indicator safe area instead of inheriting the system keyboard's extra
/// bottom space.
final class DecimalAmountKeypadView: UIInputView, UIInputViewAudioFeedback {
    private var decimalKey: UIButton?

    var decimalSeparator: String {
        didSet {
            decimalKey?.configuration?.title = decimalSeparator
            decimalKey?.accessibilityLabel = decimalSeparator
        }
    }

    var enableInputClicksWhenVisible: Bool {
        true
    }

    init(
        decimalSeparator: String,
        onType: @escaping @MainActor (String) -> Void
    ) {
        self.decimalSeparator = decimalSeparator
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 240), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "amountKeypad"

        func digit(_ value: String) -> AmountKeypadKey {
            let key = AmountKeypadKey(title: value, label: value, style: .digit, typesText: true) {
                onType(value)
            }
            key.button.accessibilityIdentifier = "amountKeypad.key.\(value)"
            return key
        }

        let decimal = AmountKeypadKey(
            title: decimalSeparator,
            label: decimalSeparator,
            style: .digit,
            typesText: true
        ) {
            onType(".")
        }
        decimal.button.accessibilityIdentifier = "amountKeypad.key.decimal"
        let delete = AmountKeypadKey(
            symbol: "delete.left",
            label: String(localized: "Delete"),
            style: .function,
            typesText: true
        ) {
            onType("")
        }
        delete.button.accessibilityIdentifier = "amountKeypad.key.delete"
        let columns: [[AmountKeypadKey]] = [
            [digit("1"), digit("4"), digit("7"), decimal],
            [digit("2"), digit("5"), digit("8"), digit("0")],
            [digit("3"), digit("6"), digit("9"), delete],
        ]
        decimalKey = decimal.button
        installKeypadColumns(columns, in: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
