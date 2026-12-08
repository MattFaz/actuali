import Testing
@testable import Actuali

struct PromptTextTests {
    private struct Account {
        let name: String
        let amounts: [Int]
    }

    /// Loops, filters and conditions are Swift's own; the builder only lays
    /// the result out as lines and titled sections.
    @Test func aPromptIsWrittenWithLoopsFiltersAndConditions() {
        let accounts = [Account(name: "Visa", amounts: [-1250, 300, -80]), Account(name: "Cash", amounts: [-500])]
        let withHint = true

        let prompt = PromptText {
            "Review the outflows."
            if withHint {
                "Amounts are in cents."
            }
            for account in accounts {
                PromptSection("Outflows in \(account.name)") {
                    for amount in account.amounts.filter({ $0 < 0 }) {
                        "\(amount)"
                    }
                }
            }
        }

        #expect(prompt.text == """
        Review the outflows.
        Amounts are in cents.

        ## Outflows in Visa
        -1250
        -80

        ## Outflows in Cash
        -500
        """)
    }

    /// A section a filter left empty is dropped with its heading, and either
    /// branch of a condition can supply a line.
    @Test func anEmptySectionIsLeftOut() {
        let inflows: [Int] = []

        let prompt = PromptText {
            if inflows.isEmpty {
                "There are no inflows."
            } else {
                "List the inflows."
            }
            PromptSection("Inflows") {
                for amount in inflows {
                    "\(amount)"
                }
            }
        }

        #expect(prompt.text == "There are no inflows.")
        #expect(PromptText {}.text.isEmpty)
    }

    private enum Kind {
        case card, cash
    }

    /// A piece shared between prompts: a function returning `PromptText`.
    private func legend(currency: String?) -> PromptText {
        PromptText {
            "Amounts are in cents."
            currency.map { "The currency is \($0)." }
        }
    }

    /// What a template language offers, done with the language itself: a
    /// variable, a partial, a missing value, an index, a switch, sorting,
    /// grouping, joining, and sections inside sections.
    @Test func whatATemplateCanDoIsPlainSwift() {
        let accounts = [(name: "Visa", kind: Kind.card, payees: ["Shell", "Amazon", "Shell"]),
                        (name: "Wallet", kind: Kind.cash, payees: [])]

        let prompt = PromptText {
            let total = accounts.count
            "There are \(total) accounts."
            legend(currency: nil)
            legend(currency: "CAD")
            PromptSection("Accounts") {
                for (index, account) in accounts.enumerated() {
                    switch account.kind {
                    case .card: "\(index + 1). \(account.name) (card)"
                    case .cash: "\(index + 1). \(account.name) (cash)"
                    }
                }
                for account in accounts where !account.payees.isEmpty {
                    PromptSection("Payees in \(account.name)") {
                        "Seen: \(account.payees.joined(separator: ", "))"
                        Dictionary(grouping: account.payees, by: \.self).sorted { $0.key < $1.key }.map {
                            "\($0.key) x\($0.value.count)"
                        }
                    }
                }
            }
        }

        #expect(prompt.text == """
        There are 2 accounts.
        Amounts are in cents.
        Amounts are in cents.
        The currency is CAD.

        ## Accounts
        1. Visa (card)
        2. Wallet (cash)

        ### Payees in Visa
        Seen: Shell, Amazon, Shell
        Amazon x1
        Shell x2
        """)
    }

    /// A section holding only empty sections is itself left out.
    @Test func aSectionOfEmptySectionsIsLeftOut() {
        let prompt = PromptText {
            "Nothing to list."
            PromptSection("Accounts") {
                PromptSection("Payees") {
                    [String]()
                }
            }
        }

        #expect(prompt.text == "Nothing to list.")
    }

    /// Add from Photos lists the offered categories under a heading, and
    /// says so plainly when there are none to offer.
    @Test func theReceiptPromptListsCategoriesUnderAHeading() {
        let categories = [
            AICategory(id: "cat-food", name: "Everyday: Groceries"),
            AICategory(id: "cat-home", name: "Everyday: Household"),
        ]

        #expect(ReceiptPrompt.userText(categories: categories) == """
        Extract the orders shown in the attached images.

        ## Categories (id: name)
        cat-food: Everyday: Groceries
        cat-home: Everyday: Household
        """)
        #expect(ReceiptPrompt.userText(categories: [])
            == "Extract the orders shown in the attached images. There are no categories: use an empty string for every category id.")
    }
}
