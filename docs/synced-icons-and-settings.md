# Synced icons and display settings

Icons and a few display settings are stored in the budget's synced `preferences` table, so they follow the budget across devices and are shared with [Actua](https://github.com/azimul-kabir/actua), the Android client. Actual ignores ids it doesn't know. Actua's copies of this contract: `docs/ICON_SYNC.md` and `docs/SETTINGS_SYNC.md`.

## Icons

Rows `actuali:icon:category:<categoryId>` and `actuali:icon:account:<accountId>`, value JSON `{"icon":"emoji:🏠","color":"3478F6"}`.

- `icon` is `<source>:<value>`: `emoji:<emoji>`, `lucide:<name>` or `symbol:<SF Symbol name>` (iOS only; Actua skips it).
- `color` is an optional `RRGGBB` hex account tint. Actua keeps it when it rewrites a row.
- A cleared icon writes a null value, so the clear syncs. Photos stay on the device.
- Local names are a bare emoji, `lucide:<name>` or a bare SF Symbol name; `SyncedIcon` converts. Rows that don't parse are ignored, never deleted.
- Icons chosen before this existed are copied into rows that don't exist yet; a row that exists always wins.

## Display settings

One row per setting, `actuali:setting:<key>`, value `"true"` or `"false"`: `showHiddenCategories`, `showBudgetProgressBars`, `showGroupTotals`, `showBalancePills`, `showGoalIcons`, `hideIncomeGroup`, `showAccountRunningBalance`, `conventionalAmountEntry`. Only add a key when both apps have the same setting with the same meaning.

Each device remembers the value it last synced. Only-here changes are written, only-elsewhere changes applied, a row that does not exist yet is written only once the setting changes here (opening a budget writes nothing), no history takes the row, and if both changed this device wins (`SyncedSettings.plan`).
