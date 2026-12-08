import Foundation

/// A kind of the user's data that an AI feature may send to a provider.
enum AIData: String, CaseIterable, Sendable {
    /// Photos the user picked or took for the feature.
    case chosenPhotos
    /// The budget's category names, with their groups.
    case categoryNames

    var title: String {
        switch self {
        case .chosenPhotos: String(localized: "Photos You Choose")
        case .categoryNames: String(localized: "Category Names")
        }
    }
}

/// A feature that sends data to the user's AI provider, and what it sends.
/// Settings shows each feature with a switch for every piece of data the
/// user may withhold, so the list here is also the privacy disclosure.
///
/// To add a feature: add a case, declare its data in `required` and
/// `optional` (adding to `AIData` for a kind that isn't there yet), name its
/// model and reference cost for each provider, and build everything it sends
/// from an `AIDataAccess`, as `ReceiptRequest` does. Settings and storage
/// follow from the declaration.
enum AIFeature: String, CaseIterable, Identifiable, Sendable {
    /// Reading receipt photos and order screenshots into transactions.
    case receiptImport

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .receiptImport: String(localized: "Add from Photos")
        }
    }

    /// What the feature can't work without, sent whenever it is used.
    var required: [AIData] {
        switch self {
        case .receiptImport: [.chosenPhotos]
        }
    }

    /// What the feature sends unless the user switches it off.
    var optional: [AIData] {
        switch self {
        case .receiptImport: [.categoryNames]
        }
    }

    /// The model the feature uses with each provider. Fixed, one good
    /// choice per provider instead of a field to fill in, and chosen per
    /// feature because what reads a photo well isn't what suits another job.
    /// Before changing one, compare it with the feature's eval
    /// (`dev/fixtures/ai-eval`).
    func model(for provider: LLMProvider) -> String {
        switch (self, provider) {
        case (.receiptImport, .anthropic): "claude-sonnet-5-5"
        case (.receiptImport, .openRouter): "openai/gpt-6-luna"
        }
    }

    /// What one use cost with each provider's model in December 2026, in US
    /// dollars: for `receiptImport` one photo, Anthropic on a four-item order
    /// screenshot (1179 x 2556 px, twelve categories), OpenRouter averaged
    /// over five small test photos. Shown until the user's own use gives a
    /// real average.
    func referenceCost(for provider: LLMProvider) -> Double {
        switch (self, provider) {
        case (.receiptImport, .anthropic): 0.014
        case (.receiptImport, .openRouter): 0.0001
        }
    }

    /// The label of the cost estimate, which names what one use is.
    var costLabel: String {
        switch self {
        case .receiptImport: String(localized: "Estimated cost per photo")
        }
    }

    /// What a piece of optional data is for and what switching it off
    /// costs, shown under its switch.
    func note(for data: AIData) -> String? {
        switch (self, data) {
        case (.receiptImport, .categoryNames):
            String(localized: "Lets the AI suggest a category for each item. When off, it still reads each order and you pick the categories yourself.")
        case (.receiptImport, .chosenPhotos):
            nil
        }
    }

    /// What the feature never sends.
    var note: String {
        switch self {
        case .receiptImport:
            String(localized: "Your transactions, payees, accounts and balances are never sent: orders are matched to transactions on this device, and nothing is saved until you confirm it.")
        }
    }
}

/// What one feature may send right now: what it declared, less what the user
/// switched off. A feature builds its request through this, so data that
/// isn't allowed has no way into a prompt.
struct AIDataAccess: Sendable, Equatable {
    let feature: AIFeature
    private let withheld: Set<AIData>

    /// - Parameter withheld: the optional data the user switched off.
    init(feature: AIFeature, withheld: Set<AIData> = []) {
        self.feature = feature
        self.withheld = withheld
    }

    /// Whether `data` may be sent. Never true for data the feature didn't
    /// declare, so a feature can't quietly start sending something new.
    func allows(_ data: AIData) -> Bool {
        feature.required.contains(data) || (feature.optional.contains(data) && !withheld.contains(data))
    }

    /// `value` when `data` may be sent, otherwise nil. The value isn't even
    /// worked out when it may not be.
    func sharing<Value>(_ data: AIData, _ value: @autoclosure () -> Value) -> Value? {
        allows(data) ? value() : nil
    }
}
