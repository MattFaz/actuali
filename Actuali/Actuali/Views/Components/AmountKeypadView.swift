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
        var configuration = Self.configuration(for: style, glass: glass)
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
        button.accessibilityLabel = label
        if typesText {
            button.accessibilityTraits = .keyboardKey
        }
    }

    private static func configuration(for style: Style, glass: Bool) -> UIButton.Configuration {
        let accent = UIColor(named: "AccentColor") ?? .tintColor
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
                configuration.baseForegroundColor = .white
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
            configuration.baseForegroundColor = .white
        }
        return configuration
    }
}

/// Builds the calculator keypad's equally sized rows.
@MainActor
private func installKeypadRows(_ rows: [[AmountKeypadKey]], in inputView: UIInputView) {
    let spacing: CGFloat = 6
    let rowStacks = rows.map { keys in
        let stack = UIStackView(arrangedSubviews: keys.map(\.button))
        stack.spacing = spacing
        stack.distribution = .fillEqually
        return stack
    }
    let keys = UIStackView(arrangedSubviews: rowStacks)
    keys.axis = .vertical
    keys.spacing = spacing
    keys.distribution = .fillEqually
    keys.translatesAutoresizingMaskIntoConstraints = false
    inputView.addSubview(keys)

    // Same sizing rules as installKeypadColumns: just-under-required key height
    // so the keys give way while the input view animates in, and a width cap on iPad.
    let keyHeight = rows[0][0].button.heightAnchor.constraint(equalToConstant: 48)
    keyHeight.priority = UILayoutPriority(999)
    let fullWidth = keys.widthAnchor.constraint(
        equalTo: inputView.safeAreaLayoutGuide.widthAnchor,
        constant: -2 * spacing
    )
    fullWidth.priority = .defaultHigh
    NSLayoutConstraint.activate([
        keyHeight,
        keys.topAnchor.constraint(equalTo: inputView.topAnchor, constant: spacing),
        keys.bottomAnchor.constraint(equalTo: inputView.safeAreaLayoutGuide.bottomAnchor, constant: -spacing),
        keys.centerXAnchor.constraint(equalTo: inputView.safeAreaLayoutGuide.centerXAnchor),
        keys.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
        fullWidth,
    ])
}


/// Builds equally sized keypad columns. The calculator's last column reserves
/// fixed-size rows for delete and sign, letting Done fill the remaining space.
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

/// The amount field's keyboard, in the calculator layout from Actua:
///
///     7  8  9  ×  ÷
///     4  5  6  +  −
///     1  2  3  ⌫  =
///     .  0  ±  Paste  ✓
///
/// The system decimal pad can't carry operator or Done keys. ± stays in place
/// but is dead where the field has no sign to flip. Holding 0 types 00. On
/// iOS 26 the keys are Liquid Glass.
///
/// The keypad only reports keys; the field's coordinator applies them, so the
/// entry logic (cent shifting, replacing a selected amount) stays in one place.
final class AmountKeypadView: UIInputView, UIInputViewAudioFeedback {
    private var decimalKey: UIButton?
    private var signKey: UIButton?
    private var hasSign = false
    private var typeZero: (@MainActor () -> Void)?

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
        didSet { signKey?.isEnabled = isSignEnabled && hasSign }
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
        onEvaluate: @escaping @MainActor () -> Void,
        onPaste: @escaping @MainActor (String) -> Bool,
        onDone: @escaping @MainActor () -> Void
    ) {
        self.decimalSeparator = decimalSeparator
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 240), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "amountKeypad"

        func key(
            _ id: String,
            title: String? = nil,
            symbol: String? = nil,
            label: String,
            style: AmountKeypadKey.Style,
            typesText: Bool = false,
            action: @escaping @MainActor () -> Void
        ) -> AmountKeypadKey {
            let key = AmountKeypadKey(
                title: title, symbol: symbol, label: label, style: style, typesText: typesText, glass: true, action: action
            )
            key.button.accessibilityIdentifier = "amountKeypad.key.\(id)"
            return key
        }
        func type(_ text: String) -> AmountKeypadKey {
            key(text, title: text, label: text, style: .digit, typesText: true) { onType(text) }
        }
        func operation(_ op: AmountInputField.Coordinator.Operator) -> AmountKeypadKey {
            key("op.\(op.rawValue)", symbol: op.symbolName, label: op.accessibilityLabel, style: .function) { onOperator(op) }
        }
        let decimal = key("decimal", title: decimalSeparator, label: decimalSeparator, style: .digit, typesText: true) {
            onType(".")
        }
        let delete = key("delete", symbol: "delete.left", label: String(localized: "Delete"), style: .digit, typesText: true) {
            onType("")
        }
        let equals = key("equals", symbol: "equal", label: String(localized: "Equals"), style: .function, action: onEvaluate)
        let sign = key("sign", symbol: "plus.forwardslash.minus", label: String(localized: "Flip sign"), style: .digit) {
            onToggleSign?()
        }
        let paste = key("paste", symbol: "doc.on.clipboard", label: String(localized: "Paste amount"), style: .digit) {
            // The clipboard is read only on tap; iOS asks the first time.
            if !onPaste(UIPasteboard.general.string ?? "") {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
        let done = key("done", symbol: "checkmark", label: String(localized: "Done"), style: .done, action: onDone)
        let zero = type("0")
        // 00 is two keystrokes: one replacement string longer than a
        // character reads as a paste.
        zero.button.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(typeDoubleZero(_:))))
        typeZero = { onType("0") }

        let rows: [[AmountKeypadKey]] = [
            [type("7"), type("8"), type("9"), operation(.multiply), operation(.divide)],
            [type("4"), type("5"), type("6"), operation(.add), operation(.subtract)],
            [type("1"), type("2"), type("3"), delete, equals],
            [decimal, zero, sign, paste, done],
        ]
        decimalKey = decimal.button
        signKey = sign.button
        hasSign = onToggleSign != nil
        sign.button.isEnabled = hasSign
        installKeypadRows(rows, in: self)
    }

    @objc private func typeDoubleZero(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        typeZero?()
        typeZero?()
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
