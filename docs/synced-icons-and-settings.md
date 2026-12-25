# Synced icons and display settings

Icons and a few display settings are stored in the budget's synced `preferences` table, so they follow the budget across devices and are shared with [Actua](https://github.com/azimul-kabir/actua), the Android client. Actual ignores ids it doesn't know. Actua's copies of this contract: `docs/ICON_SYNC.md` and `docs/SETTINGS_SYNC.md`.

## Icons

Rows `actuali:icon:category:<categoryId>` and `actuali:icon:account:<accountId>`, value JSON `{"icon":"emoji:🏠","color":"3478F6"}`.

- `icon` is `<source>:<value>`: `emoji:<emoji>`, `lucide:<name>` or `symbol:<SF Symbol name>` (iOS only; Actua skips it).
- `color` is an optional `RRGGBB` hex account tint. Actua keeps it when it rewrites a row, so a row can have a color and no icon; the account then keeps the color.
- A cleared icon writes a null value, so the clear syncs. Photos stay on the device.
- Local names are a bare emoji, `lucide:<name>` or a bare SF Symbol name; `SyncedIcon` converts. Rows that don't parse, and icons this device can't draw, are ignored, never deleted.
- Icons chosen before this existed are copied into rows that don't exist yet; a row that exists always wins.

## Display settings

One row per setting, `actuali:setting:<key>`, value `"true"` or `"false"`: `showHiddenCategories`, `showBudgetProgressBars`, `showGroupTotals`, `showBalancePills`, `showGoalIcons`, `hideIncomeGroup`, `showAccountRunningBalance`, `conventionalAmountEntry`. Only add a key when both apps have the same setting with the same meaning.

`actuali:setting:monthStart` holds the month start day, working day adjustment and weekend days in one value, so two devices never mix each other's rule:

```json
{"day":25,"adjustment":"previousWorkingDay","weekend":["fri","sat"]}
```

- `day` is 1 to 31, `adjustment` is `none`, `previousWorkingDay` or `nextWorkingDay`, and `weekend` lists `mon` to `sun` in that order. Names, because the apps number weekdays differently.
- Values are compared after parsing. One that doesn't parse is ignored and never overwritten.
- Holidays stay on the device; the apps store them differently.

`actuali:setting:budgetFollowsMonthStart` (`"true"` or `"false"`, no row means off) makes the budget count from the month start day too:

- It is read straight from the budget, together with the `monthStart` row and never this device's holidays, so every device counts the same amounts. No valid `monthStart` row, or day 1 without an adjustment, means calendar months.
- With day 25, December is December 25 to January 24. Spending, income, balances, templates that count days, weeks or due dates, and the widgets use those days.
- Budgeted amounts, holds, rollover flags and goals keep their month in the budget file. Actual itself always counts calendar months, so it shows different amounts.
- Turning it on writes both rows in one batch.

These settings belong to the budget on the device too (`<key>.<budgetId>` in `UserDefaults`), so one budget never changes another. A budget with no value of its own starts from the older app-wide one. The month start is kept in `reportMonthStartRule.<budgetId>`, and a budget without one uses calendar months.

Each device remembers the value it last synced. Only-here changes are written, only-elsewhere changes applied, a row that does not exist yet is written only once the setting changes here (opening a budget writes nothing), no history takes the row, and if both changed this device wins (`SyncedSettings.plan`).
