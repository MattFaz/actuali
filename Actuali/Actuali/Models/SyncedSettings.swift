import Foundation

/// Display settings shared with Actua through the budget's synced `preferences` table:
/// one row `actuali:setting:<key>` per setting, value `"true"` or `"false"`.
enum SyncedSettings {
    static let prefix = "actuali:setting:"

    static let keys = [
        "showHiddenCategories", "showBudgetProgressBars", "showGroupTotals", "showBalancePills",
        "showGoalIcons", "hideIncomeGroup", "showAccountRunningBalance", "conventionalAmountEntry",
    ]

    /// What to do with each setting, given this device's value (`local`), the value it last synced
    /// (`base`) and the synced rows (`remote`). `apply` is for the device, `write` for the budget,
    /// `base` is the new last-synced snapshot. With no row and no history the value is only
    /// remembered, so opening a budget never writes to it; a row starts when the user changes one.
    struct Plan: Equatable {
        var apply: [String: String] = [:]
        var write: [String: String] = [:]
        var base: [String: String] = [:]
    }

    static func plan(local: [String: String], base: [String: String], remote: [String: String]) -> Plan {
        var plan = Plan()
        for key in keys {
            guard let l = local[key], isValue(l) else { continue }
            let r = remote[key]
            let b = base[key]
            if let r, !isValue(r) {
                plan.base[key] = b ?? l
            } else if r == nil {
                if let b, b != l { plan.write[key] = l }
                plan.base[key] = l
            } else if r == l {
                plan.base[key] = l
            } else if let r, b == nil {
                plan.apply[key] = r
                plan.base[key] = r
            } else if l != b {
                plan.write[key] = l
                plan.base[key] = l
            } else if let r {
                plan.apply[key] = r
                plan.base[key] = r
            }
        }
        return plan
    }

    private static func isValue(_ value: String) -> Bool {
        value == "true" || value == "false"
    }
}
