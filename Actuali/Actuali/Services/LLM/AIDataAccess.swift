import Foundation

/// A kind of the user's data that an AI feature may send to a provider.
enum AIData: String, CaseIterable, Sendable {
    /// Photos the user picked or took for the feature.
    case chosenPhotos
    /// Text or rendered images from a bank/card statement PDF chosen by the user.
    case statementPages
    /// The budget's category names, with their groups.
    case categoryNames
    case rulePair
    case inboxCounts
    case spendingAlert
    case monthlyTrends
    case cashFlow, reportPayees, reportCategories, reportTransactions, balances, allocations, payments, recentQuestions
    case question
    case transactionDescription, payeeNames, accountNames

    var title: String {
        switch self {
        case .rulePair: String(localized: "Suggested payee and category")
        case .spendingAlert: String(localized: "Unusual spending alert")
        case .inboxCounts: String(localized: "Suggestion counts")
        case .monthlyTrends: String(localized: "Monthly trends")
        case .question: String(localized: "Ask a question")
        case .cashFlow: String(localized: "Cash Flow")
        case .reportPayees: String(localized: "Payee Names")
        case .reportCategories: String(localized: "Category Names")
        case .reportTransactions: String(localized: "Transactions")
        case .balances: String(localized: "Account balances")
        case .allocations: String(localized: "Budget and goals")
        case .payments: String(localized: "Upcoming bills")
        case .recentQuestions: String(localized: "Recent questions")
        case .transactionDescription: String(localized: "Transaction Description")
        case .payeeNames: String(localized: "Payee Names")
        case .accountNames: String(localized: "Account Names")
        case .chosenPhotos: String(localized: "Photos You Choose")
        case .statementPages: String(localized: "Statement Pages You Choose")
        case .categoryNames: String(localized: "Category Names")
        }
    }
}

/// A feature that sends data to the user's AI provider. Everything settings
/// and the checks need to know about one is in its `definition`, a single
/// block, so that block is also the privacy disclosure.
///
/// To add a feature: add a case and its `Definition`, build its prompt from
/// an `AIContext` and send it through an `LLMClient`, as `ReceiptReader`
/// does. Its settings page, storage, usage log and connection check follow
/// from the definition. A kind of data that isn't in `AIData` yet is added
/// there and to `AIContext`.
enum AIFeature: String, CaseIterable, Identifiable, Sendable {
    /// Reading receipt photos and order screenshots into transactions.
    case receiptImport
    /// Extracting transactions from a bank or credit card statement PDF.
    case statementReconcile
    case transactionEntry
    case askActuali
    case ruleSuggestions
    case payeeCleanup
    case smartInbox
    case unusualSpending
    case monthlyReview

    /// What a feature declares about itself.
    struct Definition: Sendable {
        /// The model the feature uses with one provider, and what one use
        /// costs with it in US dollars, measured or estimated.
        struct Model: Sendable {
            let name: String
            let referenceCost: Double

            init(_ name: String, referenceCost: Double) {
                self.name = name
                self.referenceCost = referenceCost
            }
        }

        /// Defaults used when the provider has no model override. Compare
        /// changes with the feature's eval (`dev/fixtures/ai-eval`).
        struct Models: Sendable {
            let anthropic: Model
            let openRouter: Model

            subscript(provider: LLMProvider) -> Model {
                switch provider {
                case .anthropic: anthropic
                case .openRouter: openRouter
                // The user names the model, and its price isn't known.
                case .openAICompatible: Model("", referenceCost: 0)
                case .appleIntelligence: Model("Apple Foundation Models", referenceCost: 0)
                }
            }
        }

        let title: String
        /// What the feature can't work without, sent whenever it is used.
        let required: [AIData]
        /// What the feature sends unless the user switches it off, each with
        /// what it is for and what switching it off costs, shown under its
        /// switch.
        let optional: [(data: AIData, note: String)]
        let models: Models
        /// What one use is, as a count's label: "Photos".
        let usesLabel: String
        /// The label of the cost estimate for one use.
        let costLabel: String
        /// What the feature never sends, shown under its switches.
        let neverSent: String
    }

    var definition: Definition {
        Self.definitions[self] ?? built
    }

    /// Built once: settings reads a definition for every row it draws, and
    /// each one looks its strings up in the catalog.
    private static let definitions = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.built) })

    private var reportOptions: [(data: AIData, note: String)] {
        [
            (.cashFlow, String(localized: "Compare income, spending and net cash flow.")),
            (.reportPayees, String(localized: "Identify merchants behind changes and scheduled bills.")),
            (.reportCategories, String(localized: "Explain changes by category.")),
            (.reportTransactions, String(localized: "Include dates and amounts for selected transactions.")),
            (.balances, String(localized: "Include current balances for active budget accounts without account names.")),
            (.allocations, String(localized: "Include allocations, remaining amounts and goal targets.")),
            (.payments, String(localized: "Include upcoming payment dates and amounts.")),
        ]
    }

    private var built: Definition {
        switch self {
        case .ruleSuggestions:
            Definition(
                title: String(localized: "Rule Suggestions"),
                required: [.rulePair], optional: [],
                // Estimated for 300 input and 90 output tokens.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.0015),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.00008)
                ),
                usesLabel: String(localized: "Reviews"),
                costLabel: String(localized: "Estimated cost per review"),
                neverSent: String(localized: "AI receives only the suggested payee and category names. Transactions, amounts and notes stay on this device.")
            )
        case .payeeCleanup:
            Definition(
                title: String(localized: "Payee Cleanup"),
                required: [.transactionDescription, .payeeNames], optional: [],
                // Estimated for 500 input and 20 output tokens.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.002),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.0001)
                ),
                usesLabel: String(localized: "Reviews"),
                costLabel: String(localized: "Estimated cost per review"),
                neverSent: String(localized: "AI receives the selected payee label and up to 30 payee names. Actuali adds no amounts, dates, notes or account details.")
            )
        case .unusualSpending:
            Definition(
                title: String(localized: "Unusual Spending"),
                required: [.spendingAlert], optional: [],
                // Estimated for 300 input and 60 output tokens.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.0012),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.00006)
                ),
                usesLabel: String(localized: "Explanations"),
                costLabel: String(localized: "Estimated cost per explanation"),
                neverSent: String(localized: "AI receives the payee or category name in the alert and how many times its usual amount it is. Amounts, dates, notes and accounts stay on this device.")
            )
        case .smartInbox:
            Definition(
                title: String(localized: "Smart Inbox"),
                required: [.inboxCounts], optional: [],
                // Estimated for 300 input and 90 output tokens.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.0015),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.00008)
                ),
                usesLabel: String(localized: "Reviews"),
                costLabel: String(localized: "Estimated cost per review"),
                neverSent: String(localized: "AI receives only the number of suggestions of each type. Names, amounts and transactions stay on this device.")
            )
        case .monthlyReview:
            Definition(
                title: String(localized: "Monthly review"),
                required: [.monthlyTrends], optional: reportOptions,
                // Estimated for 1500 input and 300 output tokens.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.006),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.0003)
                ),
                usesLabel: String(localized: "Reviews"),
                costLabel: String(localized: "Estimated cost per review"),
                neverSent: String(localized: "Actuali uses monthly trends and the report data you select. Transaction notes and account names stay private.")
            )
        case .askActuali:
            Definition(
                title: String(localized: "Ask Actuali"),
                required: [.question],
                optional: reportOptions + [(.recentQuestions, String(localized: "Use recent questions in this chat to understand follow-ups."))],
                // Estimated for 2200 input and 400 output tokens across two requests.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.0084),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.00042)
                ),
                usesLabel: String(localized: "Questions"),
                costLabel: String(localized: "Estimated cost per question"),
                neverSent: String(localized: "Actuali uses your question and the report data you select. It may request a second, read-only lookup. Transaction notes and account names stay private.")
            )
        case .transactionEntry:
            Definition(
                title: String(localized: "Describe Transaction"),
                required: [.transactionDescription],
                optional: [
                    (.categoryNames, String(localized: "Suggest categories for purchases and splits.")),
                    (.payeeNames, String(localized: "Match nicknames to existing payees.")),
                    (.accountNames, String(localized: "Match informal account names.")),
                ],
                // Estimate for 750 input and 50 output tokens, including the name lists.
                // USD per million in Dec 2026: Sonnet $2/$10, Luna $0.10/$0.50.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.002),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.0001)
                ),
                usesLabel: String(localized: "Descriptions"),
                costLabel: String(localized: "Estimated cost per description"),
                neverSent: String(localized: "Your entire description is included. Actuali never adds balances or transaction history. Review suggestions before saving.")
            )
        case .receiptImport:
            Definition(
                title: String(localized: "Add from Photos"),
                required: [.chosenPhotos],
                optional: [
                    (.categoryNames, String(localized: "Lets the AI suggest a category for each item. When off, it still reads each order and you pick the categories yourself.")),
                ],
                // Measured in December 2026 per photo: Anthropic on a
                // four-item order screenshot (1179 x 2556 px, twelve
                // categories), OpenRouter averaged over five small test
                // photos.
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.014),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.0001)
                ),
                usesLabel: String(localized: "Photos"),
                costLabel: String(localized: "Estimated cost per photo"),
                neverSent: String(localized: "Your transactions, payees, accounts and balances are never sent: orders are matched to transactions on this device, and nothing is saved until you confirm it.")
            )
        case .statementReconcile:
            Definition(
                title: String(localized: "Statement Reconciler"),
                required: [.statementPages],
                optional: [],
                // Estimated per statement page (~1200 input / 600 output tokens).
                models: Definition.Models(
                    anthropic: .init("claude-sonnet-5-5", referenceCost: 0.0084),
                    openRouter: .init("openai/gpt-6-luna", referenceCost: 0.00042)
                ),
                usesLabel: String(localized: "Pages"),
                costLabel: String(localized: "Estimated cost per page"),
                neverSent: String(localized: "Only the statement pages you choose are sent. Existing transactions, payees, accounts, balances and notes stay on this device, and nothing changes until you confirm.")
            )
        }
    }

    var id: String {
        rawValue
    }

    var title: String {
        definition.title
    }

    var required: [AIData] {
        definition.required
    }

    var optional: [AIData] {
        definition.optional.map(\.data)
    }

    func model(for provider: LLMProvider) -> String {
        definition.models[provider].name
    }

    /// Shown as the cost of a use until the user's own use gives a real
    /// average.
    func referenceCost(for provider: LLMProvider) -> Double {
        definition.models[provider].referenceCost
    }

    var usesLabel: String {
        definition.usesLabel
    }

    var costLabel: String {
        definition.costLabel
    }

    func note(for data: AIData) -> String? {
        definition.optional.first { $0.data == data }?.note
    }

    var note: String {
        definition.neverSent
    }
}

/// What one feature may send right now: what it declared, less what the user
/// switched off. An `AIContext` is built through this, so data that isn't
/// allowed has no way into a prompt.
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
