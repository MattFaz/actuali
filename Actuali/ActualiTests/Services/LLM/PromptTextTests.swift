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
