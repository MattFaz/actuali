import Foundation
import Testing
@testable import Actuali

/// Rule validation, mirroring upstream `rule-validate` (loot-core
/// server/rules/app.ts): a rule the editor accepts must be one the engine can
/// actually run.
@MainActor
struct BudgetStoreRulesTests {
    private let appBundle = Bundle(identifier: "com.mfazz.ActualiOS")!

    private func rule(
        conditions: [Rule.Condition],
        actions: [Rule.Action] = [.init(op: "set", field: "category",
                                        value: .string("cat-1"), options: nil)]
    ) -> Rule {
        Rule(id: "r-1", stage: .default, conditionsOp: .and,
             conditions: conditions, actions: actions)
    }

    @Test func acceptsAWellFormedRule() throws {
        try BudgetStore.validate(rule(conditions: [
            .init(op: "contains", field: "imported_payee", value: .string("woolworths"), options: nil),
        ]))
    }

    @Test func rejectsRuleWithoutConditions() {
        #expect(throws: BudgetStoreError.ruleNeedsCondition) {
            try BudgetStore.validate(rule(conditions: []))
        }
    }

    @Test func rejectsRuleWithoutActions() {
        #expect(throws: BudgetStoreError.ruleNeedsAction) {
            try BudgetStore.validate(rule(
                conditions: [.init(op: "is", field: "payee", value: .string("p"), options: nil)],
                actions: []
            ))
        }
    }

    /// `notes` disallows oneOf/notOneOf upstream (FIELD_INFO.disallowedOps).
    @Test func rejectsOperatorTheFieldDoesNotSupport() {
        #expect(throws: BudgetStoreError.ruleInvalidCondition(field: "notes", op: "oneOf")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "oneOf", field: "notes", value: .list([.string("a")]), options: nil),
            ]))
        }
    }

    @Test func validationErrorsLocalizeNestedRuleLabels() {
        let locale = Locale(identifier: "fr_FR")
        #expect(BudgetStoreError.ruleInvalidCondition(
            field: "notes", op: "oneOf"
        ).message(locale: locale, bundle: appBundle) == "\"est parmi\" ne peut pas être utilisé avec Notes.")
        #expect(BudgetStoreError.ruleInvalidCondition(
            field: "date", op: "gt"
        ).message(locale: locale, bundle: appBundle) == "\"est après\" ne peut pas être utilisé avec Date.")
        #expect(BudgetStoreError.ruleEmptyValue(field: "notes")
            .message(locale: locale, bundle: appBundle) == "Notes doit avoir une valeur.")
        #expect(BudgetStoreError.ruleEmptyValue(field: "amount")
            .message(locale: Locale(identifier: "en_US"), bundle: appBundle) == "Amount needs a value.")
    }

    @Test func rejectsIsBetweenWithoutARange() {
        // A scalar here makes upstream's parse assert and the whole rule
        // vanish from the web client — it must never save.
        let scalar = rule(conditions: [
            .init(op: "isbetween", field: "amount", value: .number(500), options: nil),
        ])
        #expect(throws: BudgetStoreError.ruleEmptyValue(field: "amount")) {
            try BudgetStore.validate(scalar)
        }
    }

    @Test func acceptsIsBetweenWithARange() throws {
        let ranged = rule(conditions: [
            .init(op: "isbetween", field: "amount",
                  value: .object(["num1": .number(1000), "num2": .number(2000)]), options: nil),
        ])
        try BudgetStore.validate(ranged)
    }

    @Test func rejectsEmptyMultiValue() {
        #expect(throws: BudgetStoreError.ruleEmptyValue(field: "payee")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "oneOf", field: "payee", value: .list([]), options: nil),
            ]))
        }
    }

    @Test func rejectsEmptyContainsValue() {
        #expect(throws: BudgetStoreError.ruleEmptyValue(field: "imported_payee")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "contains", field: "imported_payee", value: .string(""), options: nil),
            ]))
        }
    }

    /// A date condition saved with no date would sync to every client and
    /// silently never match.
    @Test func rejectsIncompleteDateValue() {
        for value in ["", "2026", "2026-05"] {
            #expect(throws: BudgetStoreError.ruleEmptyValue(field: "date")) {
                try BudgetStore.validate(rule(conditions: [
                    .init(op: "gt", field: "date", value: .string(value), options: nil),
                ]))
            }
        }
    }

    @Test func acceptsFullDateValue() throws {
        try BudgetStore.validate(rule(conditions: [
            .init(op: "is", field: "date", value: .string("2026-05-03"), options: nil),
        ]))
    }

    @Test func rejectsUncompilableRegex() {
        #expect(throws: BudgetStoreError.ruleInvalidPattern(pattern: "[")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "matches", field: "notes", value: .string("["), options: nil),
            ]))
        }
    }

    @Test func acceptsAccountGroupAndHasNoneOfTags() throws {
        try BudgetStore.validate(rule(conditions: [
            .init(op: "is", field: "account_group", value: .null, options: nil),
            .init(op: "notOneOf", field: "account_group", value: .list([.string("g")]), options: nil),
            .init(op: "hasNoneOfTags", field: "notes", value: .string("#work"), options: nil),
        ]))
    }

    @Test func rejectsWhatUpstreamRejectsForTheNewConditions() {
        #expect(throws: BudgetStoreError.ruleInvalidCondition(field: "account_group", op: "onBudget")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "onBudget", field: "account_group", value: .null, options: nil),
            ]))
        }
        #expect(throws: BudgetStoreError.ruleInvalidCondition(field: "imported_payee", op: "hasNoneOfTags")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "hasNoneOfTags", field: "imported_payee", value: .string("#a"), options: nil),
            ]))
        }
        #expect(throws: BudgetStoreError.ruleEmptyValue(field: "notes")) {
            try BudgetStore.validate(rule(conditions: [
                .init(op: "hasNoneOfTags", field: "notes", value: .string(""), options: nil),
            ]))
        }
    }

    /// The web app reads `type` back; a field this app doesn't know loses it.
    @Test func savingKeepsAnAccountGroupCondition() throws {
        let json = #"[{"field":"account_group","op":"is","type":"id","value":"g"}]"#
        let rule = try Rule.parse(id: "r", stage: nil, conditionsOp: "and", conditionsJSON: json, actionsJSON: "[]")
        #expect(rule.conditionsJSON == json)
    }

    /// An op the ranker doesn't know resets the score gathered before it.
    @Test func hasNoneOfTagsIsRanked() {
        let ranked = rule(conditions: [
            .init(op: "is", field: "payee", value: .string("p"), options: nil),
            .init(op: "hasNoneOfTags", field: "notes", value: .string("#a"), options: nil),
        ])
        #expect(RuleRanker.score(ranked) == 10)
    }

    @Test func editorOffersNewConditionsOnlyWhereTheServerKnowsThem() {
        #expect(RuleSchema.editorFields(current: "payee", offersActual271: true).contains("account_group"))
        #expect(!RuleSchema.editorFields(current: "payee", offersActual271: false).contains("account_group"))
        #expect(RuleSchema.editorOps(field: "notes", current: "is", offersActual271: true).contains("hasNoneOfTags"))
        #expect(!RuleSchema.editorOps(field: "notes", current: "is", offersActual271: false).contains("hasNoneOfTags"))
        // A synced rule keeps showing what it says.
        #expect(RuleSchema.editorFields(current: "account_group", offersActual271: false).contains("account_group"))
        #expect(RuleSchema.editorOps(field: "notes", current: "hasNoneOfTags", offersActual271: false)
            .contains("hasNoneOfTags"))
    }

    @Test func rejectsSetAccountToNothing() {
        #expect(throws: BudgetStoreError.ruleEmptyValue(field: "account")) {
            try BudgetStore.validate(rule(
                conditions: [.init(op: "is", field: "payee", value: .string("p"), options: nil)],
                actions: [.init(op: "set", field: "account", value: .null, options: nil)]
            ))
        }
    }
}
