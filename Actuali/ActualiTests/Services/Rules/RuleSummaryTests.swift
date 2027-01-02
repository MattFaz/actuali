import Foundation
import Testing
@testable import Actuali

/// The IF/THEN text on the rules list, and the string its search box matches.
struct RuleSummaryTests {
    private let englishLocale = Locale(identifier: "en_US")

    private let summary = RuleSummary(
        names: .init(
            payees: ["payee-1": "Woolworths"],
            categories: ["cat-1": "Groceries"],
            categoryGroups: ["grp-1": "Daily"],
            accounts: ["acct-1": "Checking"],
            accountGroups: ["grp-sav": "Savings"]
        ),
        formatAmount: { cents, _ in "$\(Double(cents) / 100)" }
    )

    private var appBundle: Bundle {
        Bundle(identifier: "com.mfazz.ActualiOS")!
    }

    @Test func namesIdsInsteadOfShowingUUIDs() {
        let condition = Rule.Condition(op: "is", field: "payee",
                                       value: .string("payee-1"), options: nil)
        #expect(summary.condition(condition, locale: englishLocale) == "payee is Woolworths")
    }

    @Test func describesAccountGroupAndHasNoneOfTags() {
        let group = Rule.Condition(op: "isNot", field: "account_group",
                                   value: .string("grp-sav"), options: nil)
        #expect(summary.condition(group, locale: englishLocale, bundle: appBundle) == "account group is not Savings")
        let tags = Rule.Condition(op: "hasNoneOfTags", field: "notes",
                                  value: .string("#work"), options: nil)
        #expect(summary.condition(tags, locale: englishLocale, bundle: appBundle) == "notes has none of tags #work")
    }

    @Test func labelsAmountDirectionFromOptions() {
        let condition = Rule.Condition(op: "gt", field: "amount", value: .number(5000),
                                       options: ["outflow": .bool(true)])
        #expect(summary.condition(condition, locale: englishLocale)
            .hasPrefix("amount (outflow) is greater than"))
    }

    @Test func rendersOpsWithoutAValue() {
        let condition = Rule.Condition(op: "offBudget", field: "account",
                                       value: .null, options: nil)
        #expect(summary.condition(condition, locale: englishLocale) == "account is off budget")
    }

    @Test func describesActions() {
        let action = Rule.Action(op: "set", field: "category",
                                 value: .string("cat-1"), options: nil)
        #expect(summary.action(action, locale: englishLocale) == "set category to Groceries")
    }

    @Test func searchTextCoversConditionsAndActions() {
        let rule = Rule(
            id: "r-1", stage: .default, conditionsOp: .and,
            conditions: [.init(op: "contains", field: "imported_payee",
                               value: .string("WOOLIES"), options: nil)],
            actions: [.init(op: "set", field: "category", value: .string("cat-1"), options: nil)]
        )

        let text = summary.searchText(rule)
        #expect(text.contains("woolies"))
        #expect(text.contains("groceries"))
    }

    @Test func summaryUsesRequestedLocaleForConditionsAndActions() {
        let locale = Locale(identifier: "fr_FR")
        let condition = Rule.Condition(
            op: "gt", field: "date", value: .string("2026-01-01"), options: nil
        )
        let action = Rule.Action(
            op: "set", field: "category", value: .string("cat-1"), options: nil
        )

        #expect(summary.condition(
            condition, locale: locale, bundle: appBundle
        ) == "date est après 2026-01-01")
        #expect(summary.action(
            action, locale: locale, bundle: appBundle
        ) == "définir catégorie sur Groceries")
    }

    @Test(arguments: [
        ("en_US", "IF", "THEN", "and", "or"),
        ("fr_FR", "SI", "ALORS", "et", "ou"),
        ("de_DE", "WENN", "DANN", "und", "oder"),
        ("pt_BR", "SE", "ENTÃO", "e", "ou"),
    ])
    func ruleRowFragmentsUseRequestedLocale(
        identifier: String, ifValue: String, thenValue: String, andValue: String, orValue: String
    ) {
        let locale = Locale(identifier: identifier)
        #expect(RuleRowLocalization.fragment("IF", locale: locale) == ifValue)
        #expect(RuleRowLocalization.fragment("THEN", locale: locale) == thenValue)
        #expect(RuleRowLocalization.joiner(isAnd: true, locale: locale) == andValue)
        #expect(RuleRowLocalization.joiner(isAnd: false, locale: locale) == orValue)
    }
}
