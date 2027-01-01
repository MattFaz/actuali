import Foundation

/// Settings shared with Actua through the budget's synced `preferences` table:
/// one row `actuali:setting:<key>` per setting, value `"true"` or `"false"`. The settings that take
/// part are `BudgetStore.syncedSettings`, plus `monthStart`, which holds a `MonthStartRule.syncedValue`.
enum SyncedSettings {
    static let prefix = "actuali:setting:"
    static let monthStart = "monthStart"
    /// Not one of the reconciled settings below: the budget is worked out straight from the synced row,
    /// so there is no device copy to keep in step (`BudgetMonths`).
    static let budgetFollowsMonthStart = "budgetFollowsMonthStart"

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
        for (key, value) in local {
            guard let l = normalized(value, for: key) else { continue }
            let r = remote[key].flatMap { normalized($0, for: key) }
            let b = base[key]
            if remote[key] != nil, r == nil {
                plan.base[key] = b ?? l
            } else if r == nil {
                if let b, b != l {
                    plan.write[key] = l
                }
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

    /// `value` in the one form values are compared and written in, or nil when it isn't valid for `key`.
    private static func normalized(_ value: String, for key: String) -> String? {
        if key == monthStart {
            return MonthStartRule(syncedValue: value)?.syncedValue
        }
        return value == "true" || value == "false" ? value : nil
    }
}
