import SwiftUI
import Testing
import UIKit
@testable import Actuali

/// The tile is checked by what it draws where: sample points on a 44 pt tile (51 pt tall at the
/// mockup's 0.86 ratio), inset by `pad` so the badge, which hangs off the corner, is in frame.
@MainActor
struct BillsCalendarDayCellTests {
    private let pad: CGFloat = 8
    private let tileWidth = 44
    private var tileHeight: Int {
        Int((Double(tileWidth) / Double(BillsCalendarTile.aspectRatio)).rounded())
    }

    private func schedule(_ id: String) -> ScheduleSummary {
        ScheduleSummary(
            id: id, name: nil, ruleId: nil, nextDate: nil, nextDateRowId: nil, baseNextDateTs: nil,
            accountId: nil, payeeId: nil, amount: nil, amountOp: .isExactly, dateOp: nil,
            dateCondition: nil, postsTransaction: false, completed: false,
            customUpcomingLength: nil, sortOrder: nil, isCustom: false,
            conditionsJSON: nil, actionsJSON: nil
        )
    }

    private func item(_ id: String, title: String = "Figma", status: ScheduleStatus = .upcoming) -> BillCalendarItem {
        BillCalendarItem(
            id: "\(id)_20261118", date: DayDate(year: 2026, month: 11, day: 18), title: title, amount: -2000,
            categoryName: nil, accountName: nil, accountId: nil, status: status,
            kind: .schedule(schedule(id)), relativeDueText: ""
        )
    }

    private func render(
        _ items: [BillCalendarItem], emojis: [String: String] = [:], today: Bool = false, selected: Bool = false,
        scheme: ColorScheme
    ) throws -> RenderedPixels {
        let cell = BillsCalendarDayCell(
            day: DayDate(year: 2026, month: 11, day: 18), isToday: today, isSelected: selected,
            items: items, emojis: emojis, onTap: {}
        )
        // The app applies its accent as the tint at its root; a bare render would draw system blue.
        let tint = Color(uiColor: UIColor(named: "AccentColor") ?? .systemBlue)
        return try RenderedPixels(cell.padding(pad).tint(tint), scheme: scheme, width: CGFloat(tileWidth) + pad * 2)
    }

    private func style(_ scheme: ColorScheme) -> UIUserInterfaceStyle {
        scheme == .dark ? .dark : .light
    }

    private func resolve(_ color: UIColor, _ scheme: ColorScheme) -> UIColor {
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style(scheme)))
    }

    /// A point inside the tile, in tile coordinates, as image coordinates.
    private func at(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        (x: Int(pad) + x, y: Int(pad) + y)
    }

    /// Whether any pixel in the tile's centre box is `color`: a glyph is drawn there.
    private func centreHas(_ color: UIColor, in pixels: RenderedPixels, tolerance: Double = 0.08) -> Bool {
        for y in (tileHeight / 2 - 10)...(tileHeight / 2 + 10) {
            for x in (tileWidth / 2 - 10)...(tileWidth / 2 + 10) {
                let point = at(x, y)
                if pixels.matches(color, x: point.x, y: point.y, tolerance: tolerance) {
                    return true
                }
            }
        }
        return false
    }

    private func cornerHas(_ color: UIColor, in pixels: RenderedPixels) -> Bool {
        for y in (tileHeight - 16)..<tileHeight {
            for x in (tileWidth - 20)..<tileWidth {
                let point = at(x, y)
                if pixels.matches(color, x: point.x, y: point.y, tolerance: 0.1) {
                    return true
                }
            }
        }
        return false
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func anEmptyDayIsAFaintTileWithNoGlyph(scheme: ColorScheme) throws {
        let pixels = try render([], scheme: scheme)
        let faint = resolve(UIColor.tertiarySystemGroupedBackground, scheme)
        let centre = at(tileWidth / 2, tileHeight / 2)
        #expect(pixels.matches(faint, x: centre.x, y: centre.y))
        let corner = at(tileWidth / 2, 2)
        #expect(pixels.matches(faint, x: corner.x, y: corner.y))
        // Outside the tile nothing is drawn.
        #expect(pixels.color(x: 1, y: 1).a == 0)
    }

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func anOccupiedDayFillsWithItsTintAndDrawsItsGlyph(scheme: ColorScheme, emoji: Bool) throws {
        let bill = item("s1")
        let tile = BillTileStyle(item: bill)
        let pixels = try render([bill], emojis: emoji ? ["s1": "🧩"] : [:], scheme: scheme)
        let fill = BillTileStyle.fillUIColor(tile.accent, in: style(scheme))
        let edge = at(4, tileHeight / 2)
        #expect(pixels.matches(fill, x: edge.x, y: edge.y), "got \(pixels.color(x: edge.x, y: edge.y))")
        let monogram = BillTileStyle.monogramUIColor(tile.accent, in: style(scheme))
        // An emoji replaces the monogram rather than joining it.
        #expect(centreHas(monogram, in: pixels) == !emoji)
        // One item shows no count (the badge hangs off the top-right corner, left of its digit).
        let badge = at(tileWidth - 13, 4)
        #expect(!pixels.matches(.white, x: badge.x, y: badge.y, tolerance: 0.05))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func twoOrMoreItemsGetAWhiteCountBadgeAndTheFirstItemsGlyph(scheme: ColorScheme) throws {
        let first = item("first", title: "Alpha")
        let pixels = try render([first, item("second", title: "Beta")], scheme: scheme)
        let badge = at(tileWidth - 13, 4)
        #expect(pixels.matches(.white, x: badge.x, y: badge.y, tolerance: 0.05), "got \(pixels.color(x: badge.x, y: badge.y))")
        #expect(centreHas(BillTileStyle.monogramUIColor(BillTileStyle(item: first).accent, in: style(scheme)), in: pixels))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func todayIsRingedInTheAppAccentAndSelectedInPrimary(scheme: ColorScheme) throws {
        let top = at(tileWidth / 2, 1)
        let accent = try #require(UIColor(named: "AccentColor")).resolvedColor(with: UITraitCollection(userInterfaceStyle: style(scheme)))
        let plain = try render([item("s1")], scheme: scheme)
        #expect(!plain.matches(accent, x: top.x, y: top.y, tolerance: 0.05))
        let today = try render([item("s1")], today: true, scheme: scheme)
        #expect(today.matches(accent, x: top.x, y: top.y, tolerance: 0.05), "got \(today.color(x: top.x, y: top.y))")
        let selected = try render([item("s1")], today: true, selected: true, scheme: scheme)
        let primary: UIColor = scheme == .dark ? .white : .black
        #expect(selected.matches(primary, x: top.x, y: top.y, tolerance: 0.05), "got \(selected.color(x: top.x, y: top.y))")
        // The old filled accent circle is gone: the tile's own fill is still there inside.
        let inside = at(4, tileHeight / 2)
        #expect(!selected.matches(accent, x: inside.x, y: inside.y, tolerance: 0.05))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func anyMissedItemMakesTheDayRedWhateverItsTints(scheme: ColorScheme) throws {
        let first = item("s1", status: .upcoming)
        let pixels = try render([first, item("s2", title: "Beta", status: .missed)], scheme: scheme)
        let red = BillTileStyle.fillUIColor(.red, in: style(scheme))
        let edge = at(4, tileHeight / 2)
        #expect(pixels.matches(red, x: edge.x, y: edge.y), "got \(pixels.color(x: edge.x, y: edge.y))")
        #expect(centreHas(BillTileStyle.monogramUIColor(.red, in: style(scheme)), in: pixels))
        // The day number is red too.
        #expect(cornerHas(resolve(CatppuccinAccent.red.uiColor, scheme), in: pixels))
        // A day that isn't overdue keeps its own tint.
        let calm = try render([first], scheme: scheme)
        #expect(!calm.matches(red, x: edge.x, y: edge.y))
    }

    @Test func theLabelNamesTheDateTheCountAndTheItemsButNeverTheEmoji() {
        let locale = Locale(identifier: "en_US")
        let empty = BillsCalendarDayCell.accessibilityLabel(day: DayDate(year: 2026, month: 11, day: 18), items: [], locale: locale)
        #expect(empty == "Wednesday, November 18, 2026, no bills")
        let one = BillsCalendarDayCell.accessibilityLabel(day: DayDate(year: 2026, month: 11, day: 18), items: [item("s1")], locale: locale)
        #expect(one == "1 bill on Wednesday, November 18, 2026: Figma")
        let two = BillsCalendarDayCell.accessibilityLabel(
            day: DayDate(year: 2026, month: 11, day: 18), items: [item("s1"), item("s2", title: "Cleaner")], locale: locale
        )
        #expect(two == "2 bills on Wednesday, November 18, 2026: Figma, Cleaner")
        let titled = item("s3", title: "Gym")
        #expect(!BillsCalendarDayCell.accessibilityLabel(day: titled.date, items: [titled], locale: locale).contains("💪"))
    }
}
