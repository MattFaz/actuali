# Shared report setups (proposal, v1)

Status: proposal for discussion. Nothing reads or writes these rows yet.

Actua (the Android client) is adding Insights: ready-made reports worked out on the device from transactions, budgets, accounts and schedules ([azimul-kabir/actua#2203](https://github.com/azimul-kabir/actua/issues/2203)). Their numbers need no sync, because everything they're computed from already syncs. Only their setup does: which reports exist, their filters and their order. This page proposes one format for that setup, so a report set up in one app shows up in the other. Actua tracks its side in [azimul-kabir/actua#2204](https://github.com/azimul-kabir/actua/issues/2204).

## Where it lives

Rows in the budget's synced `preferences` table, under the `actuali:` prefix the apps already share for icons, settings, loans, credit cards and deposits ([synced-icons-and-settings.md](synced-icons-and-settings.md)). Actual ignores ids it doesn't know.

A new table, or new columns on `custom_reports`, would be safer to query, but Actual before 26.10 rejects a message for an unknown table or column with "invalid-schema" and asks for an update. Storing these as `custom_reports` rows would fill Actual's own Reports list with reports it can't draw.

## Rows

- `actuali:report:<uuid>`: one report, value a JSON object (below).
- `actuali:report_layout`: the order of reports, value `{"v":1,"reports":["<uuid>", …]}`. Reports missing from the list go at the end, in id order. An id with no report row is skipped. An app that rewrites the list keeps the ids of reports it can't show.
- A deleted report writes a null value, as a cleared icon does, so the delete syncs. Its id can stay in the layout until the next layout write.

## A report

```json
{
  "v": 1,
  "type": "spending",
  "name": "Dining by payee",
  "range": { "mode": "relative", "value": "last-3-months" },
  "accounts": ["<accountId>"],
  "groupBy": "payee",
  "categories": ["<categoryId>"],
  "compare": "previous-period",
  "updated": "2026-12-19T11:00:00Z"
}
```

- `v`: the format version. A reader skips a report whose `v` it doesn't know, and never rewrites it.
- `type`: `cash-flow`, `spending`, `category-trend`, `spending-calendar`, `top-payees`, `net-worth`, `balance-forecast` or `budget-pace`.
- `name`: optional. Without one, each app shows the type's own localized title.
- `range`:
  - relative: `{"mode":"relative","value":…}` with `this-month`, `last-month`, `last-3-months`, `last-12-months` or `year-to-date`. All but `last-month` end today, and the 3 and 12 months count the current one: on 19 December, `last-3-months` is 1 October to 19 December. Actual's own "Last 3 months" is different: by default it's the three full months before this one;
  - fixed: `{"mode":"fixed","start":"2026-01-01","end":"2026-03-31"}`, both days included.
- `accounts`: account ids. Absent or empty means every on-budget account (for `net-worth`, every account).
- `groupBy` (`spending` only): `category`, `group`, `payee`, `tag` or `account`.
- `categories`: category ids. For `category-trend`, the first one is the category shown; absent means all spending.
- `compare` (`spending` only): `previous-period`, or absent for no comparison.
- `updated`: when the report last changed, ISO 8601 in UTC.

Ids are Actual's, so they resolve to the same category, account or payee in both apps. Amounts never appear in a setup.

## What each type shows

The two apps can draw them their own way, but the numbers should agree. Both apps already read the same report transactions (no split parents, no deleted rows).

- **Spent** is expense categories net of refunds, plus uncategorized money out. **Income** is income categories plus uncategorized money in.
- Starting balances count as neither, though Actual files them under an income category.
- A transfer between two accounts in the report counts as neither. A transfer out of them counts only when it has a category.
- **Previous period** is the same span one period earlier. This month to the 19th compares with last month to the 19th (or its last day, if it's shorter), and year to date with last year to the same day.
- Grouped by **tag**, a transaction counts once, under the exact set of `#tags` in its note, so the groups add up to the total.
- **`net-worth`** is the sum of account balances. Past month ends are today's balances less later transactions.
- **`balance-forecast`** adds the rest of this month's scheduled transactions to the accounts' balances.
- **`budget-pace`** compares each budgeted category's spending this calendar month with its budget.

## Reading and writing

- Keep unknown fields and write them back unchanged. An app that can't draw a `type` keeps the row and shows nothing, or a "not available in this app" card.
- Write a row only when the user changes that report. Opening a budget writes nothing.
- The last write wins per row, so two devices editing different reports never clash. Editing the same report on both keeps one edit.
- Keep a value under about 2 KB.
- Whether a device shows these reports or Actual's dashboards is a device setting, never synced.

## Open questions

1. Is `actuali:report:` free, or does Actuali plan something else under it?
2. Is the type list right? An Actuali-only type can be added; the other app keeps the row and skips it.
3. Should `range` follow each app's month start day setting, or always use calendar months? Actua's Insights follows it, except in `budget-pace`.
4. Which types use `range`? In Actua today only cash flow, `spending` and `top-payees` do; the rest always show this month or the last 12.
5. What is the previous period of a fixed range: the same number of days, or of months?
6. Are `updated` and the 2 KB limit needed? Sync already orders the writes, so nothing here reads `updated`, and about 45 category ids fill 2 KB.
