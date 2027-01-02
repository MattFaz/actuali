# Design

How Actuali should look, so that screens by different people read as one app. When a screen and this file disagree, fix the screen, or change this file in the same PR and say why.

Follow the system first. A plain `List`, `Form`, toolbar or sheet already has the right look on every iOS version, so only build a custom surface when none of them fits.

## Liquid Glass

Glass is for what floats: it stays put while content scrolls under it. Content itself is never glass. This follows [Apple's guidance](https://developer.apple.com/design/human-interface-guidelines/materials).

| Surface | Look | Use |
|-|-|-|
| Tab bar, toolbar, search | System glass | Nothing to add |
| Bar pinned over scrolling content | System edge effect | `.pinnedBar(edge:)` |
| Control in a pinned bar | Glass | `.glassOnIOS26(in:)`, `.filterChip(isSelected:)`, `.glassButtonStyle()` |
| Summary pinned over scrolling content | Glass card | `.glassSurface(in: .card, fill:)` |
| Toast, floating action bar, overlay | Glass | `.floatingGlass(in:)` |
| Card, list row or form section that scrolls | Flat | `.card()`, or the system's own section |
| The one card a screen leads with | Flat, accent tint | `.heroCard()` |

- Don't put glass on glass.
- One exception: the Compact budget's group headers are glass in the table too, because each one slides into the pinned bar as you scroll and must not change look on the way.
- If a pinned bar has bare text in it, put the page's background behind the bar, so rows can't show through the text. The Compact budget's header does this behind its group name.
- Don't do that behind a glass card: with nothing to show through it, glass is a gray box. Rows that would come back above the card fade out behind it instead. The Clean budget does this under its summary, and its group names scroll along with their rows.
- Tint glass only for the selected or main action.
- Go through these helpers (`Views/Components/GlassBackground.swift`) instead of calling `glassEffect` in a screen. They carry the iOS 18 look.

## Pages and cards

- Every page is `systemGroupedBackground` (gray in light mode). A `List` or `Form` does this itself; a `ScrollView` needs `.background(Color(.systemGroupedBackground))`. So do loading and empty states. The welcome page is the exception: it is plain white, like iOS's own.
- Every card is `.card()` (`Views/Components/Card.swift`): white in light mode, 24 pt corners.
- The Compact budget is an edge-to-edge table, so its rows are white (`CompactBudgetCard.fill`) across the full width instead of in cards, and its summary and group headers have 12 pt corners.
- Use `.card` as the shape wherever a card needs its outline, such as `contentShape`. Don't write a card's corner size by hand. Small things inside a card, such as chips, badges and calendar tiles, keep their own smaller corners.
- Check light mode. In dark mode, the plain and grouped colors are nearly the same, so a wrong page color doesn't show there.

## Color

- The accent color means "you can tap this" or "this is selected".
- Icons in a toolbar or a pinned top bar are neutral (`.primary`), not accent. Before iOS 26, the system tints some toolbar icons with the accent, and that is fine. The arrows beside the Budget month are `.secondary`, so the month itself stands out.
- Never rely on color alone to carry meaning.

## Buttons

- In a floating or pinned bar: `.glassButtonStyle()`, with `prominent: true` for the one main action.
- In scrolling content: `.borderedProminent` for the main action, `.bordered` for the rest.

## Home Screen widgets

- The Actuali widget's Signature themes (Dark, Dynamic, Old Money) are the user's choice and keep their own colors.
- Every other widget uses the system widget background and shares one set of fonts, spacing and colors.

## Known gaps

Screens that don't follow this file yet. Remove a line when you fix it.

- The filter chips on Bills, the spending page of Insights and Credit Cards settings are glass, but they scroll with the page.
- Titles differ between tabs: centered on Bills, leading on Scheduled Transactions, none on Accounts and Reports. There is no rule for this yet.
- The widgets other than Signature haven't been compared side by side.
