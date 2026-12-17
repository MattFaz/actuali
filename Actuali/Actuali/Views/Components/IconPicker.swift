import SwiftUI

/// Existing account preferences store bare SF Symbol names. Only Lucide needs a namespace.
enum IconChoice {
    static let lucidePrefix = "lucide:"

    static let emoji = [
        "🏦", "💵", "💳", "💰", "🪙", "👛", "💸", "🧾", "📈", "📉",
        "💼", "🏧", "💶", "💷", "💴", "💱",
        "🍕", "🍎", "☕", "🍔", "🛒", "🏠", "🚗", "🚌", "🚲", "✈️",
        "⛽", "💡", "💧", "📱", "💻", "🎮", "🎬", "🎵", "📚", "🎓",
        "👕", "👟", "💊", "🏥", "🐶", "🐱", "🎁", "🎉", "🛠️", "🛡️",
        "🏨", "🧳", "🅿️", "🧺", "🏋️", "🌱", "👶", "🐾", "🏖️", "🍽️",
    ]

    static func isEmoji(_ value: String) -> Bool {
        guard value.count == 1, let first = value.unicodeScalars.first else { return false }
        // Digits, # and * have the emoji property only for keycap sequences.
        if first.isASCII {
            return first.properties.isEmoji && value.unicodeScalars.last == "\u{20E3}"
        }
        if first.properties.isEmojiPresentation {
            return true
        }
        guard first.properties.isEmoji, let next = value.unicodeScalars.dropFirst().first else { return false }
        return next == "\u{FE0F}" || next.properties.isEmojiModifier || next == "\u{200D}"
    }

    /// Whether this device can draw `name`. A newer OS or app version may have synced a symbol or
    /// Lucide icon that isn't here, which would render blank.
    static func isAvailable(_ name: String) -> Bool {
        if name.hasPrefix(lucidePrefix) {
            return UIImage(named: "Lucide/\(name.dropFirst(lucidePrefix.count))") != nil
        }
        return isEmoji(name) || UIImage(systemName: name) != nil
    }

    /// Names of the icons whose name or keywords contain every word of the query.
    static func matching(_ icons: [(name: String, keywords: String)], query: String) -> [String] {
        let words = query.split { $0.isWhitespace || $0 == "." || $0 == "-" }
        return icons.filter { icon in
            let haystack = icon.name.replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: ".", with: " ") + " " + icon.keywords
            return words.allSatisfy { haystack.localizedCaseInsensitiveContains(String($0)) }
        }.map(\.name)
    }

    static let labels: [String: LocalizedStringResource] = [
        "banknote.fill": "Cash",
        "building.columns.fill": "Bank",
        "creditcard.fill": "Credit Card",
        "lock.fill": "Privacy",
        "house.fill": "Home",
        "exclamationmark.triangle.fill": "Warning",
        "chart.line.uptrend.xyaxis": "Investments",
        "dollarsign.circle.fill": "Money",
        "wallet.pass.fill": "Wallet",
        "briefcase.fill": "Work",
        "car.fill": "Car",
        "airplane": "Travel",
        "gift.fill": "Gift",
        "heart.fill": "Heart",
        "star.fill": "Favorite",
        "leaf.fill": "Nature",
        "bolt.fill": "Power",
        "cart.fill": "Shopping Cart",
        "bag.fill": "Shopping Bag",
        "graduationcap.fill": "Education",
        "music.note": "Music",
        "gamecontroller.fill": "Games",
        "pawprint.fill": "Pets",
        "globe.americas.fill": "World",
    ]
}

struct CustomIcon: View {
    let name: String
    let size: CGFloat

    var body: some View {
        if name.hasPrefix(IconChoice.lucidePrefix) {
            let asset = name.dropFirst(IconChoice.lucidePrefix.count)
            Image("Lucide/\(asset)", label: Text(String(localized: String.LocalizationValue(name))))
                .resizable()
                .scaledToFit()
                .frame(width: size * 1.17, height: size * 1.17)
        } else if IconChoice.isEmoji(name) {
            Text(verbatim: name).font(.system(size: size))
        } else {
            Image(systemName: name).font(.system(size: size))
        }
    }
}

/// Emoji, Lucide, a reset tab and SF Symbols. `select(nil)` resets the icon.
struct IconPicker: View {
    private enum Tab { case emoji, lucide, reset, symbols }

    let current: String?
    let tint: Color
    let identifier: String
    let resetTab: LocalizedStringKey
    let resetAction: LocalizedStringKey
    let select: (String?) -> Void
    @State private var tab: Tab
    @State private var query = ""
    @State private var emoji = ""

    init(
        current: String?,
        tint: Color,
        identifier: String,
        resetTab: LocalizedStringKey,
        resetAction: LocalizedStringKey,
        select: @escaping (String?) -> Void
    ) {
        self.current = current
        self.tint = tint
        self.identifier = identifier
        self.resetTab = resetTab
        self.resetAction = resetAction
        self.select = select
        let initial: Tab = if let current, !IconChoice.isEmoji(current) {
            current.hasPrefix(IconChoice.lucidePrefix) ? .lucide : .symbols
        } else {
            .emoji
        }
        _tab = State(initialValue: initial)
    }

    var body: some View {
        Form {
            Section {
                Picker("Icon type", selection: $tab) {
                    Text("Emoji").tag(Tab.emoji)
                    Text("Lucide").tag(Tab.lucide)
                    Text(resetTab).tag(Tab.reset)
                    Text("SF Symbols").tag(Tab.symbols)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("\(identifier).family")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch tab {
            case .emoji:
                emojiSections
            case .lucide:
                searchSections(IconChoice.matching(LucideIconSet.icons, query: query)
                    .map { IconChoice.lucidePrefix + $0 })
            case .symbols:
                searchSections(IconChoice.matching(SymbolIconSet.icons, query: query)
                    .filter { UIImage(systemName: $0) != nil })
            case .reset:
                Section {
                    Button(resetAction, role: .destructive) { select(nil) }
                        .accessibilityIdentifier("\(identifier).reset")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if tab == .lucide || tab == .symbols {
                PickerSearchBar(text: $query, clearButtonIdentifier: "\(identifier).clearSearch") {
                    TextField("Search icons", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("\(identifier).search")
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 8, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var emojiSections: some View {
        Section {
            TextField("Enter an emoji", text: $emoji)
                .accessibilityIdentifier("\(identifier).emoji")
            Button("Use emoji") { select(emoji) }
                .disabled(!IconChoice.isEmoji(emoji))
                .accessibilityIdentifier("\(identifier).useEmoji")
        }
        Section {
            grid(IconChoice.emoji)
        }
    }

    private func searchSections(_ names: [String]) -> some View {
        Section {
            if names.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                grid(names)
            }
        }
    }

    private func grid(_ names: [String]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
            ForEach(names, id: \.self) { name in
                // Keep native VoiceOver descriptions for SF Symbols and emoji without an override.
                let label = IconChoice.labels[name]
                Button { select(name) } label: {
                    CustomIcon(name: name, size: IconChoice.isEmoji(name) ? 22 : 24)
                        .foregroundStyle(tint)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if current == name {
                                RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.25))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label.map { Text($0) } ?? Text(verbatim: ""), isEnabled: label != nil)
                .accessibilityAddTraits(current == name ? .isSelected : [])
                .accessibilityIdentifier("\(identifier).icon.\(name)")
            }
        }
    }
}
